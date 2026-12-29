#!/usr/bin/env bats
# This project's own tools, where a fault in one would be believed: the check
# for what macOS cannot run, and the script that has another model review us.

load '../helper'

setup() {
    REAL_PATH=$PATH
    common_setup
}
teardown() { common_teardown; }

# --- tools/check-portability.sh ----------------------------------------------

# A repository of the files it looks through, all of them innocent.
portability_tree() {
    TREE="$TESTDIR/tree"
    mkdir -p "$TREE/tools" "$TREE/install" "$TREE/src/lib" "$TREE/src/assets" "$TREE/tests"
    cp "$REPO_ROOT/tools/check-portability.sh" "$TREE/tools/"
    local f
    for f in install/claude.sh install/codex.sh src/lib/common.sh src/lib/shared.sh src/assets/launcher-common.sh \
             src/assets/launcher-apptainer.sh src/assets/claude-sandbox src/assets/codex-sandbox tests/helper.bash; do
        printf 'echo innocent\n' > "$TREE/$f"
    done
}

@test "portability: every rule finds what it is for" {
    # Two of them had a | in their expression, which was also what the list was
    # cut at: grep could not read what was left, said so to nobody, and the
    # rule said "ok" whatever was there.
    portability_tree
    run bash "$TREE/tools/check-portability.sh"
    assert_success
    # Written in two halves, since the check reads this file too.
    local d='$' q='' n=0 name line
    while IFS='@' read -r name line; do
        [ -n "$name" ] || continue
        n=$((n + 1))
        printf '%s\n' "$line" > "$TREE/src/lib/common.sh"
        run bash "$TREE/tools/check-portability.sh"
        assert_failure
        assert_output_contains "FAIL $name ("
        [ "$(printf '%s\n' "$output" | grep -c 'FAIL')" -eq 1 ] || fail_with "$line: more than one rule: $output"
    done <<LINES
associative arrays@decl${q}are -A seen
associative arrays@loc${q}al -A seen
lowercase expansion@echo "${d}{name,,}"
lowercase expansion@echo "${d}{name^^}"
map${q}file/read${q}array@map${q}file -t lines < f
map${q}file/read${q}array@    read${q}array lines
nameref locals@loc${q}al -n out=x
append-both redirect@make &${q}> /dev/null; make &${q}>> log
sed in place@se${q}d -i s/a/b/ f
readl${q}ink -f@readl${q}ink -f x
GNU stat@sta${q}t -c %u x
sha${q}256sum without fallback@sha256${q}sum x
LINES
    [ "$n" -eq 12 ]
    local rules
    rules=$(sed -n "/^CHECKS='/,/^'/p" "$REPO_ROOT/tools/check-portability.sh" | grep -c '@')
    # One more than the rules: associative arrays, lowercase expansion and
    # mapfile are each tried twice.
    [ "$rules" -eq "$((n - 3))" ] || fail_with "$rules rules, and this tries $((n - 3)) of them"
}

@test "portability: what could not be looked through is not taken for clean" {
    portability_tree
    rm "$TREE/src/lib/shared.sh"
    run bash "$TREE/tools/check-portability.sh"
    assert_failure
    assert_output_contains 'src/lib/shared.sh: could not be looked through'
}

# --- tools/astra-review.sh ------------------------------------------------------
# Against a stand-in for codex, in a small repository of its own: no session is
# started and nothing is sent. What the real one makes of these options was
# measured by hand; the script asks it again before every session.

review_tree() {
    [ "$(uname -s)" = Linux ] || skip "the tool is for Linux alone: Codex holds a session with Linux's own means"
    PATH=$REAL_PATH
    TREE="$TESTDIR/repo"
    mkdir -p "$TREE/tools" "$TREE/tests" "$TREE/src" "$TREE/.bin" "$TESTDIR/bin"
    cp "$REPO_ROOT/tools/astra-review.sh" "$TREE/tools/"
    cp -R "$REPO_ROOT/tools/astra" "$TREE/tools/"
    cp "$REPO_ROOT/.gitignore" "$TREE/"
    printf 'exit 0\n' > "$TREE/src/product.sh"
    printf '#!/bin/sh\nexit 0\n' > "$TREE/tools/build.sh"
    printf '#!/bin/sh\nexit "${LINT_RC:-0}"\n' > "$TREE/tools/test.sh"
    chmod +x "$TREE"/tools/*.sh
    git -C "$TREE" init -q
    git -C "$TREE" config user.name t
    git -C "$TREE" config user.email t@localhost
    git -C "$TREE" add -A
    git -C "$TREE" commit -qm base
    printf 'Is it sound?\n' > "$TESTDIR/brief.md"
    mkdir -p "$HOME/.codex"
    export FAKE_CODEX="$TESTDIR/codex"
    mkdir -p "$FAKE_CODEX"
    cat > "$TESTDIR/bin/codex" <<'FAKE'
#!/bin/bash
# FAKE_TURN: what the record says of the turn, over the right answer.
[ "$1" = --version ] && { echo 'codex-cli 9.9.9'; exit 0; }
if [ "$1" = sandbox ]; then
    printf '%s\n' "$@" >> "$FAKE_CODEX/sandbox.argv"
    case " $* " in *' probe '*) printf '%s\n' "${FAKE_HELD:-held}"; exit 0 ;; esac
    while [ "$1" != -- ]; do shift; done
    shift
    exec "$@"
fi
printf '%s\n' "$@" > "$FAKE_CODEX/argv"
cat > "$FAKE_CODEX/prompt"
pwd > "$FAKE_CODEX/pwd"
echo '{"type":"thread.started","thread_id":"t-1"}'
[ -z "${FAKE_ERROR:-}" ] || { printf '{"type":"turn.failed","error":{"message":"%s"}}\n' "$FAKE_ERROR"; exit 1; }
if [ -z "${FAKE_NO_RECORD:-}" ]; then
    d="$HOME/.codex/sessions/2026/01/01"; mkdir -p "$d"
    good='"approval_policy":"never","active_permission_profile":{"id":"review"},"model":"gpt-6.3-astra","effort":"medium","sandbox_policy":{"network_access":false},"permission_profile":{"network":"restricted","file_system":{"type":"restricted","entries":[{"path":{"type":"special","value":{"kind":"minimal"}},"access":"read"},{"path":{"type":"path","path":"'$PWD'"},"access":"write"}]}}'
    printf '{"type":"turn_context","payload":{%s}}\n' "$good" > "$d/rollout-x-t-1.jsonl"
    [ -z "${FAKE_TURN:-}" ] || printf '%s\n' "$good" | sed "$FAKE_TURN" | sed 's/^/{"type":"turn_context","payload":{/; s/$/}}/' >> "$d/rollout-x-t-1.jsonl"
fi
[ -z "${FAKE_SLEEP:-}" ] || exec sleep "$FAKE_SLEEP"
while [ $# -gt 0 ]; do [ "$1" = -o ] && printf '{"verdict":"v"}\n' > "$2"; shift; done
[ -n "${FAKE_CUT:-}" ] || echo '{"type":"turn.completed","usage":{"input_tokens":70,"cached_input_tokens":50,"output_tokens":7}}'
FAKE
    chmod +x "$TESTDIR/bin/codex"
    PATH="$TESTDIR/bin:$PATH"
}
review() { run "$TREE/tools/astra-review.sh" "$@"; }
the_run() { printf '%s' "$TREE"/.reviews/*-"${1:-brief}"; }
# An option and its value, one after the other.
given() {
    grep -A1 -xF -- "$1" "$FAKE_CODEX/argv" | grep -qxF -- "$2" || fail_with "codex was not given $1 $2: $(cat "$FAKE_CODEX/argv")"
}

@test "review: a session is Astra 6.3 at medium, held, on the brief, in a clone of its own" {
    review_tree
    review run "$TESTDIR/brief.md"
    assert_success
    given --model gpt-6.3-astra
    given --effort medium
    given -c 'approval_policy="never"'
    given -c 'default_permissions="review"'
    given -c 'permissions.review.network.enabled=false'
    # It can look things up, by Codex's own search and by no command of its own.
    given --web-search live
    local o
    for o in --strict-config --ignore-user-config --ignore-rules --no-subagents --no-read-memories; do
        grep -qxF -- "$o" "$FAKE_CODEX/argv" || fail_with "codex was not given $o"
    done
    ! grep -q -e 'danger' -e 'bypass' -e '^--approve-for-me$' -e '^--sandbox$' -e '^-s$' "$FAKE_CODEX/argv" \
        || fail_with "an option that loosens it: $(cat "$FAKE_CODEX/argv")"
    # What it may reach: nothing of the home directory by name.
    grep -qF '":minimal"="read"' "$FAKE_CODEX/argv"
    ! grep '^permissions.review.filesystem=' "$FAKE_CODEX/argv" | grep -qF "\"$HOME" || fail_with "the home directory is in the profile"
    grep -qF 'shell_environment_policy={inherit="none"' "$FAKE_CODEX/argv"
    # The clone, and not this repository or a hard link to its objects.
    [ "$(cat "$FAKE_CODEX/pwd")" = "$(the_run)/clone" ]
    [ -z "$(find "$(the_run)/clone/.git/objects" -type f -links +1)" ] || fail_with "the clone shares files with the repository"
    grep -qF 'Standing instructions' "$FAKE_CODEX/prompt"
    grep -qF 'Is it sound?' "$FAKE_CODEX/prompt"
    # Where it is, last and alone on stdout.
    grep -qx 'outcome=complete' "$(the_run)/run.txt"
    cp "$TESTDIR/brief.md" "$TESTDIR/again.md"
    local said; said=$("$TREE/tools/astra-review.sh" run "$TESTDIR/again.md" 2>/dev/null)
    [ "$said" = "$(the_run again)" ] || fail_with "stdout: $said"
    [ -z "$(git -C "$TREE" status --porcelain)" ] || fail_with "the repository was changed: $(git -C "$TREE" status --porcelain)"
}

@test "review: one whose record does not prove what ran is not taken for a review" {
    review_tree
    local turn
    for turn in 's/gpt-6.3-astra/gpt-6-luna/' 's/medium/low/' 's/never/on-request/' 's/"review"/":workspace"/' 's/access":false/access":true/' 's/"model":[^,]*,//' \
                's/"model":"gpt-6.3-astra"/"model":"gpt-6-luna","was":{"model":"gpt-6.3-astra"}/' 's/network":"restricted"/network":"enabled"/' 's/"kind":"minimal"/"kind":"root"/' \
                's/,"permission_profile".*}}/}/' "s|\"path\":\"/[^\"]*\"|\"path\":\"/srv\"|" "s|\"path\":\"/[^\"]*\"},\"access\":\"write\"|\"path\":\"$HOME/.codex\"},\"access\":\"read\"|"; do
        # The first turn of the record is right, and a later one is not.
        FAKE_TURN=$turn review run "$TESTDIR/brief.md"
        assert_failure
        assert_output_contains 'was not the review that was asked for'
        rm -rf "$TREE/.reviews" "$HOME/.codex/sessions"
    done
    FAKE_NO_RECORD=1 review run "$TESTDIR/brief.md"
    assert_failure
    assert_output_contains 'left no record to prove which model answered'
}

@test "review: a session that failed, was cut short or ran out of time says so, with Codex's own words" {
    review_tree
    FAKE_ERROR='You have hit your usage limit' review run "$TESTDIR/brief.md"
    assert_failure
    assert_output_contains 'did not finish (codex ended 1)'
    assert_output_contains 'You have hit your usage limit'
    rm -rf "$TREE/.reviews"
    FAKE_CUT=1 review run "$TESTDIR/brief.md"
    assert_failure
    assert_output_contains 'did not finish'
    rm -rf "$TREE/.reviews"
    # The limit is in minutes; a stand-in for `timeout` makes them short.
    printf '#!/bin/sh\nshift 3\nexec %s 1 "$@"\n' "$(command -v timeout)" > "$TESTDIR/bin/timeout"
    chmod +x "$TESTDIR/bin/timeout"
    FAKE_SLEEP=20 review run "$TESTDIR/brief.md" --minutes 1
    assert_failure
    assert_output_contains 'ended by the 1 minute limit'
}

@test "review: where a session would not be held, none is started" {
    review_tree
    FAKE_HELD='there is a network
held' review run "$TESTDIR/brief.md"
    assert_failure
    assert_output_contains 'there is a network'
    assert_file_missing "$FAKE_CODEX/argv"
    # Nor is a command, or what a session proposes.
    FAKE_HELD='there is a network' review sandbox "$(the_run)" -- touch "$TESTDIR/ran"
    assert_failure
    assert_file_missing "$TESTDIR/ran"
    propose p tests/p.sh
    FAKE_HELD='there is a network' review check "$(the_run)"
    assert_failure
    refute_output_contains 'applies'
}

@test "review: the question whether it is held is asked of each place by itself" {
    # Run for real, outside, where everything can be reached: every line of it
    # has to come back. `touch` of two files at once said "held" where one of
    # them could be written.
    review_tree
    # The stand-in, but for the probe: that is run as it is.
    sed "s/^    case .* probe .*$//" "$TESTDIR/bin/codex" > "$TESTDIR/bin/codex.new"
    mv "$TESTDIR/bin/codex.new" "$TESTDIR/bin/codex"; chmod +x "$TESTDIR/bin/codex"
    : > "$HOME/.codex/auth.json"
    : > "$TREE/README.md"
    review prepare brief
    chmod a-w "$TREE"
    review sandbox "$(the_run)" -- true
    chmod u+w "$TREE"
    assert_failure
    assert_output_contains "the login in $HOME/.codex can be read"
    assert_output_contains 'the repository itself can be read'
    assert_output_contains "$HOME can be written to"
    refute_output_contains "$TREE can be written to"
    [ -z "$(find "$HOME" "$TREE" -maxdepth 1 -name '.astra-probe*')" ] || fail_with "the question left something behind"
}

@test "review: uncommitted changes go along as one commit, new files named, and the repository keeps them as they were" {
    review_tree
    review run "$TESTDIR/brief.md" --uncommitted
    assert_failure
    assert_output_contains 'there are no uncommitted changes to review'
    rm -rf "$TREE/.reviews"
    printf 'exit 3\n' > "$TREE/src/product.sh"
    printf 'new\n' > "$TREE/tests/a new one.bats"
    local before; before=$(git -C "$TREE" status --porcelain)
    review run "$TESTDIR/brief.md" --uncommitted
    assert_success
    assert_output_contains 'with a file git does not know yet: tests/a new one.bats'
    grep -qF 'git show HEAD' "$FAKE_CODEX/prompt"
    local clone; clone="$(the_run)/clone"
    [ "$(git -C "$clone" show --name-only --format= HEAD | sort | tr '\n' ' ')" = 'src/product.sh tests/a new one.bats ' ]
    [ -z "$(git -C "$clone" status --porcelain)" ] || fail_with "left over in the clone: $(git -C "$clone" status --porcelain)"
    [ "$(git -C "$TREE" status --porcelain)" = "$before" ]
}

# propose NAME FILE — a proposal that holds: a test of the product, at FILE.
propose() {
    P="$(the_run)/clone/proposals/$1"
    mkdir -p "$P/files/$(dirname "$2")"
    printf 'Catches: a product that fails\nRun: sh %s\n' "$2" > "$P/README.md"
    printf 'sh src/product.sh\n' > "$P/files/$2"
    printf -- '--- a/src/product.sh\n+++ b/src/product.sh\n@@ -1 +1 @@\n-exit 0\n+exit 1\n' > "$P/break.patch"
}

@test "review: a proposal is ready when it passes, and fails with the product broken; and it is not put in" {
    review_tree
    review prepare brief
    assert_success
    assert_file_missing "$FAKE_CODEX/argv"
    propose good tests/good.sh
    review check "$(the_run)"
    assert_success
    assert_output_contains 'passes, and fails with what it guards broken'
    assert_output_contains "READY to be read by a person: $(the_run)/good.patch"
    grep -qF '+sh src/product.sh' "$(the_run)/good.patch"
    [ -z "$(git -C "$TREE" status --porcelain)" ] || fail_with "the repository was changed"
    # Its command ran held, and nowhere else.
    grep -qxF 'sh tests/good.sh' "$FAKE_CODEX/sandbox.argv" || fail_with "the proposal's command was not run through the sandbox"

    # One for a fault that is there today.
    printf 'exit 1\n' > "$TREE/src/product.sh"
    git -C "$TREE" commit -qam 'a fault'
    rm -rf "$TREE/.reviews"
    review prepare brief
    propose finds tests/finds.sh
    rm "$P/break.patch"
    printf -- '--- a/src/product.sh\n+++ b/src/product.sh\n@@ -1 +1 @@\n-exit 1\n+exit 0\n' > "$P/fix.patch"
    review check "$(the_run)"
    assert_success
    assert_output_contains 'fails as things are, and passes with the fault mended'
}

@test "review: what a review of uncommitted changes proposes is tried on those changes" {
    review_tree
    printf 'exit 0 # not committed\n' > "$TREE/src/product.sh"
    review prepare brief --uncommitted
    propose good tests/good.sh
    printf -- '--- a/src/product.sh\n+++ b/src/product.sh\n@@ -1 +1 @@\n-exit 0 # not committed\n+exit 1\n' > "$P/break.patch"
    review check "$(the_run)"
    assert_success
    assert_output_contains 'applies to the uncommitted changes as they were reviewed'
    assert_output_contains 'READY'
    ! grep -q 'product.sh b/' "$(the_run)/good.patch" || fail_with "the change under review is in the proposal's patch"
}

@test "review: a proposal that proves nothing, or reaches where it should not, is not ready, with the reason" {
    review_tree
    review prepare brief
    not_ready() {
        review check "$(the_run)"
        assert_failure
        assert_output_contains 'NOT READY'
        assert_output_contains "$1"
        rm -rf "$P"
    }
    propose p tests/p.sh; printf 'exit 0\n' > "$P/files/tests/p.sh"
    not_ready 'it passes with what it guards broken too'
    propose p tests/p.sh; printf 'exit 1\n' > "$P/files/tests/p.sh"
    not_ready 'it fails as things are'
    propose p tests/p.sh; rm "$P/break.patch"
    not_ready 'nothing shows that it can fail'
    propose p tests/p.sh; printf 'Run: true\n' > "$P/README.md"
    not_ready 'README.md does not say what it catches'
    # A test that is broken fails, and so does one that is never started.
    propose p tests/p.sh; printf -- '--- a/tests/p.sh\n+++ b/tests/p.sh\n@@ -1 +1 @@\n-sh src/product.sh\n+exit 1\n' > "$P/break.patch"
    not_ready 'break.patch changes tests/p.sh, which is not what is guarded'
    propose p tools/p.sh; printf -- '--- a/tools/p.sh\n+++ b/tools/p.sh\n@@ -1 +1 @@\n-sh src/product.sh\n+exit 1\n' > "$P/break.patch"
    not_ready 'break.patch changes tools/p.sh, which the proposal brings itself'
    propose p tests/p.sh; printf 'sh src/product.sh || exit 127\n' > "$P/files/tests/p.sh"
    not_ready 'which shows nothing'
    # Nothing is written through .bin, a link to this repository's own tools.
    propose p .bin/planted
    not_ready '.bin/planted is not a test or a tool'
    assert_file_missing "$TREE/.bin/planted"
    propose p src/product.sh
    not_ready 'src/product.sh is not a test or a tool'
    propose p tests/fixtures/v1.8.1/claude.sh
    not_ready 'is never changed'
    propose p tests/p.sh; printf '# %s/x\n' "$HOME" >> "$P/files/tests/p.sh"
    not_ready "it names this machine's user"
    propose p tests/p.sh; ln -s /etc/passwd "$P/files/tests/l"
    not_ready 'there is a link in it'
    propose p tests/p.sh
    printf '#!/bin/sh\nexit 1\n' > "$TREE/tools/test.sh"
    git -C "$TREE" commit -qam 'lint fails'
    not_ready 'build or lint fails'
}

@test "review: the agent, the briefs and CLAUDE.md name what is there" {
    local agent="$REPO_ROOT/.claude/agents/astra-review.md" f
    assert_file_contains "$agent" 'model: sonnet'
    for f in "$agent" "$REPO_ROOT/CLAUDE.md"; do assert_file_contains "$f" 'tools/astra-review.sh'; done
    assert_executable "$REPO_ROOT/tools/astra-review.sh"
    for f in brief-review.md brief-audit.md brief-usability.md standing.md; do
        assert_file_contains "$agent" "$f"
        assert_file_exists "$REPO_ROOT/tools/astra/$f"
    done
    # What the owner chose, in the one place that decides it.
    assert_file_contains "$REPO_ROOT/tools/astra-review.sh" 'MODEL=gpt-6.3-astra'
    assert_file_contains "$REPO_ROOT/tools/astra-review.sh" 'EFFORT=medium'
    refute_file_contains "$REPO_ROOT/tools/astra/standing.md" '@@'
}
