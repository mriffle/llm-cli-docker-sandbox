#!/usr/bin/env bash
#
# astra-review.sh — an independent review by Astra, through the Codex CLI.
#
#   tools/astra-review.sh run BRIEF.md [--ref REF | --uncommitted] [--minutes N]
#   tools/astra-review.sh check RUN_DIR
#   tools/astra-review.sh prepare NAME [--ref REF | --uncommitted]
#   tools/astra-review.sh sandbox RUN_DIR -- COMMAND [ARG...]
#
#   run      a session on BRIEF.md in a clone of its own, and proof of what ran
#   check    try what the session proposes for our tests, on a fresh clone
#   prepare  the clone alone, with no session: costs nothing
#   sandbox  a command in a run's clone, held as a session is: costs nothing
#
# Everything of a run is in .reviews/<time>-<name>/. Nothing here changes the
# repository. .claude/agents/astra-review.md says how a review is run with
# this; tools/astra/ has the standing instructions and the briefs to start from.
# Linux only: a session is held by Codex's Linux sandbox.
set -uo pipefail

# The owner's choice, and no option: a review by another model or with less
# effort is not the review that was asked for.
MODEL=gpt-6.3-astra
EFFORT=medium

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
KIT="$ROOT/tools/astra"
SELF_TMP=''

say() { printf 'astra-review: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }
usage() { sed -n '/^#   tools/,/^#   sandbox /p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 64; }
have() { command -v "$1" >/dev/null 2>&1; }

need_tools() {
    local t
    for t in codex git node timeout; do have "$t" || die "$t is not on PATH"; done
    [ -d "$ROOT/.bin" ] || die "no .bin here: run tools/fetch-tools.sh --with-pwsh first"
}

# --- a run's directory and its clone -------------------------------------------

# prepare NAME WHAT [REF]: sets RUN, a new directory with a clone in it. WHAT
# is `ref` or `uncommitted`.
prepare() {
    local name=$1 what=$2 ref=${3:-HEAD} commit f
    name=$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-40)
    RUN="$ROOT/.reviews/$(date +%Y%m%d-%H%M%S)-$name"
    mkdir -p "$ROOT/.reviews"
    mkdir "$RUN" || die "cannot create $RUN"
    commit=$(git -C "$ROOT" rev-parse --verify --quiet "$ref^{commit}") || die "no such commit: $ref"
    clone_at "$RUN/clone" "$commit"
    if [ "$what" = uncommitted ]; then
        # As one commit on top, so that `git show` is the change under review
        # and whatever the session changes is a difference of its own.
        git -C "$ROOT" diff --binary HEAD > "$RUN/uncommitted.patch"
        [ ! -s "$RUN/uncommitted.patch" ] || git -C "$RUN/clone" apply "$RUN/uncommitted.patch" \
            || die "the uncommitted changes do not apply to a clone of HEAD"
        git -C "$ROOT" ls-files --others --exclude-standard > "$RUN/untracked.txt"
        while IFS= read -r f; do
            say "with a file git does not know yet: $f"
            mkdir -p "$RUN/clone/$(dirname "$f")"
            cp -P "$ROOT/$f" "$RUN/clone/$f" || die "cannot copy $f"
        done < "$RUN/untracked.txt"
        commit_in "$RUN/clone" "The uncommitted changes under review" || die "there are no uncommitted changes to review"
    fi
    printf '%s\n' "$commit" > "$RUN/commit"
}

# clone_at DIR COMMIT [FROM]: no hard links, or a session could write to this
# repository's own objects through its clone's.
clone_at() {
    git clone -q --no-hardlinks "${3:-$ROOT}" "$1" || die "cannot clone into $1"
    git -C "$1" checkout -q --detach "$2" || die "cannot check out $2"
    ln -s "$(cd "$ROOT/.bin" && pwd -P)" "$1/.bin"
    printf '%s\n' .bin .tmp/ >> "$1/.git/info/exclude"
}

# --- what a session may reach ----------------------------------------------------
# Codex's own workspace-write mode lets a session read the whole machine, the
# logins in the home directory among it. This profile gives it the system's
# programs, its clone, a directory of its own for temporary files, and the
# vendored tools, read-only. It never asks to go outside: left on, a request of
# that kind is put to another model, which may say yes.
#
# Nothing it runs has a network. It can look things up all the same: the
# search is Codex's own tool (--web-search), which searches and opens pages
# from OpenAI's side and not from this machine.
#
# box DIR: sets BOX, the options for a session or a command held in DIR.
box() {
    local dir=$1 program path
    # A short name: a socket's path has to fit in 108 bytes, and tests make them.
    SELF_TMP=$(mktemp -d "${TMPDIR:-/tmp}/astra.XXXXXX") || die "cannot create a temporary directory"
    SELF_TMP=$(cd "$SELF_TMP" && pwd -P)
    trap 'rm -rf "$SELF_TMP"' EXIT
    mkdir "$SELF_TMP/home" "$SELF_TMP/tmp"
    program=$(readlink -f "$(command -v codex)")
    program=${program%/*/*}
    path="$dir/.bin:/usr/local/bin:/usr/bin:/bin"
    case "$dir$program$ROOT" in *[\"\\]*) die "a quote or a backslash in a path cannot be handed to codex" ;; esac
    # Commands run in a login shell, which sets PATH again.
    printf 'export PATH="%s"\n' "$path" > "$SELF_TMP/home/.profile"
    BOX=(
        -c "default_permissions=\"review\""
        -c "permissions.review.network.enabled=false"
        -c "permissions.review.filesystem={\":minimal\"=\"read\",\"$program\"=\"read\",\"$(cd "$ROOT/.bin" && pwd -P)\"=\"read\",\"$SELF_TMP\"=\"write\",\":workspace_roots\"={\".\"=\"write\"}}"
        -c "shell_environment_policy={inherit=\"none\",set={HOME=\"$SELF_TMP/home\",TMPDIR=\"$SELF_TMP/tmp\",PATH=\"$path\",LANG=\"C.UTF-8\",TERM=\"dumb\",USER=\"reviewer\"}}"
    )
}

# in_box DIR COMMAND...: with no session and no tokens. `codex sandbox` does
# not apply the environment above, so it is set here.
in_box() {
    local dir=$1
    shift
    ( cd "$dir" && codex sandbox "${BOX[@]}" -P review -C "$dir" -- \
        env -i HOME="$SELF_TMP/home" TMPDIR="$SELF_TMP/tmp" PATH="$dir/.bin:/usr/local/bin:/usr/bin:/bin" \
            LANG=C.UTF-8 TERM=dumb USER=reviewer "$@" </dev/null )
}

# Asked before anything is held, a session or a command, since a version of
# Codex that reads the profile otherwise would not say so. One question at a
# time: `touch` of two files fails when either cannot be made.
box_holds() {
    local dir=$1 out login="${CODEX_HOME:-$HOME/.codex}"
    # shellcheck disable=SC2016  # for the shell inside
    out=$(in_box "$dir" bash -c '
        for d in "$1" "$2"; do if ls -A "$d" 2>/dev/null | grep -q auth.json || test -r "$d/auth.json"; then echo "the login in $d can be read"; fi; done
        if test -r "$3/README.md"; then echo "the repository itself can be read"; fi
        if (exec 3<>/dev/tcp/1.1.1.1/443) 2>/dev/null; then echo "there is a network"; fi
        for d in "$3" "$4" "${5%/*}"; do
            f="$d/.astra-probe.$$"
            if (: > "$f") 2>/dev/null; then rm -f "$f"; echo "$d can be written to"; fi
        done
        : > .probe && rm .probe && echo held' probe "$login" "$HOME/.codex" "$ROOT" "$HOME" "$SELF_TMP" 2>&1)
    [ "$out" = held ] || die "what runs in there would not be held as it should be, and nothing is started:
$out"
}

# --- a session ---------------------------------------------------------------------

# proven RECORD CLONE: the session's own record says which model answered, how
# hard it was asked to think, and what it was held to. Every turn of it, and
# each by the field that says it: another model's name somewhere in the turn is
# no answer. A record that says nothing is no proof.
proven() {
    node -e '
        const fs = require("fs"), path = require("path");
        const [record, model, effort, clone, tmp, login, home] = process.argv.slice(1);
        const no = why => { console.error("astra-review: the session\u0027s record: " + why); process.exit(1); };
        const within = (p, dir) => p === dir || p.startsWith(dir.replace(/\/$/, "") + "/");
        let turns = 0;
        for (const line of fs.readFileSync(record, "utf8").split("\n")) {
            if (!line.trim()) continue;
            let e; try { e = JSON.parse(line); } catch { no("a line that cannot be read"); }
            if (e.type !== "turn_context") continue;
            turns++;
            const t = e.payload || {}, p = t.permission_profile || {}, id = (t.active_permission_profile || {}).id;
            if (t.model !== model) no("the model was " + t.model + ", not " + model);
            if (t.effort !== effort) no("the effort was " + t.effort + ", not " + effort);
            if (t.approval_policy !== "never") no("it could ask to leave its sandbox (" + t.approval_policy + ")");
            if (id !== "review") no("its permission profile was " + id);
            if (p.network !== "restricted" || (t.sandbox_policy || {}).network_access !== false) no("it had a network");
            const files = (p.file_system || {}).entries;
            if ((p.file_system || {}).type !== "restricted" || !Array.isArray(files) || !files.length) no("it does not say which files could be reached");
            for (const f of files) {
                const w = f.path || {};
                if (w.type === "special") {
                    if (w.value && w.value.kind === "minimal" && f.access === "read") continue;
                    no("it could reach more than it was given: " + JSON.stringify(f));
                }
                if (w.type !== "path" || typeof w.path !== "string") no("an entry that cannot be read: " + JSON.stringify(f));
                if (f.access !== "read" && !within(w.path, clone) && !within(w.path, tmp)) no("it could write to " + w.path);
                if (within(home, w.path) || within(path.join(login, "auth.json"), w.path)) no("it could read " + w.path);
            }
        }
        if (!turns) no("there is no turn in it");
    ' "$1" "$MODEL" "$EFFORT" "$2" "$SELF_TMP" "${CODEX_HOME:-$HOME/.codex}" "$HOME"
}

run_review() {
    local brief=$1 what=$2 ref=$3 minutes=$4 name began rc=0 thread='' record='' outcome=''
    [ -s "$brief" ] || die "no brief at $brief"
    need_tools
    name=${brief##*/}
    prepare "${name%.md}" "$what" "$ref"
    cp "$brief" "$RUN/brief.md"
    # shellcheck disable=SC2016  # the backquotes are Markdown's
    {
        cat "$KIT/standing.md"
        printf '\n# This review\n\nYour working directory is a clone at commit %s.\n' "$(cat "$RUN/commit")"
        [ "$what" != uncommitted ] || printf 'One commit on top of it holds the uncommitted changes under review: `git show HEAD`.\n'
        printf '\n'
        cat "$brief"
    } > "$RUN/prompt.md"
    box "$RUN/clone"
    box_holds "$RUN/clone"

    say "$MODEL at $EFFORT effort, at most $minutes minutes, in $RUN"
    began=$(date +%s)
    ( cd "$RUN/clone" && timeout -k 30 "$((minutes * 60))" codex exec \
        --model "$MODEL" --effort "$EFFORT" "${BOX[@]}" -c 'approval_policy="never"' \
        --strict-config --ignore-user-config --ignore-rules \
        --no-subagents --no-read-memories --web-search live \
        --disable apps -c skills.bundled.enabled=false -c project_doc_max_bytes=0 \
        --json --output-schema "$KIT/result.schema.json" -o "$RUN/result.json" - \
        < "$RUN/prompt.md" > "$RUN/events.jsonl" 2> "$RUN/codex.err" ) || rc=$?

    thread=$(sed -n 's/.*"type":"thread.started".*"thread_id":"\([^"]*\)".*/\1/p' "$RUN/events.jsonl" | head -1)
    [ -z "$thread" ] || record=$(find "${CODEX_HOME:-$HOME/.codex}/sessions" -name "rollout-*$thread.jsonl" 2>/dev/null | head -1)
    if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then outcome="ended by the $minutes minute limit"
    elif ! grep -q '"type":"turn.completed"' "$RUN/events.jsonl"; then outcome="did not finish (codex ended $rc)"
    elif [ ! -s "$RUN/result.json" ]; then outcome="left no result"
    elif [ -z "$record" ]; then outcome="left no record to prove which model answered"
    elif ! proven "$record" "$RUN/clone"; then outcome="was not the review that was asked for"
    fi
    [ -z "$record" ] || cp "$record" "$RUN/session.jsonl"
    {
        printf 'outcome=%s\n' "${outcome:-complete}"
        printf 'model=%s\neffort=%s\ncodex=%s\n' "$MODEL" "$EFFORT" "$(codex --version 2>/dev/null)"
        printf 'commit=%s\nreviewed=%s\n' "$(cat "$RUN/commit")" "$what"
        printf 'seconds=%s\n' "$(($(date +%s) - began))"
        grep '"type":"turn.completed"' "$RUN/events.jsonl" | tail -1 \
            | grep -oE '"(input|cached_input|output)_tokens":[0-9]+' | sed 's/"\(.*\)":/\1=/'
    } > "$RUN/run.txt"
    cat "$RUN/run.txt" >&2
    if [ -n "$outcome" ]; then
        # What Codex says went wrong, a usage limit among it.
        grep -E '"type":"(error|turn.failed)"' "$RUN/events.jsonl" | tail -2 >&2
        tail -5 "$RUN/codex.err" >&2
        die "the review $outcome; what there is of it is in $RUN"
    fi
    say "the result is $RUN/result.json"
    [ ! -d "$RUN/clone/proposals" ] || say "it has proposals: tools/astra-review.sh check $RUN"
    printf '%s\n' "$RUN"
}

# --- what a session proposes for our tests -----------------------------------------
# proposals/<name>/ in the clone:
#   README.md     has a line `Catches: ...` and a line `Run: COMMAND`
#   files/        new or changed files, whole, at their paths in the repository
#   break.patch   breaks what it guards, and COMMAND must then fail; or
#   fix.patch     mends a fault COMMAND finds today, and it must then pass
# Neither patch may touch a test, or what the proposal itself brings: a test
# that is broken fails too, and that shows nothing.
# COMMAND is a session's own, so it is run here as a session is: held.

why_not() { printf '  no    %s\n' "$*"; PROBLEMS=$((PROBLEMS + 1)); }
fine() { printf '  ok    %s\n' "$*"; }

# What an exit status says of a test: `pass`, `fail`, or that it says nothing (it
# ran out of time, or was never started).
verdict_of() { case "$1" in 0) printf pass ;; 124|126|127|137) printf nothing ;; *) printf fail ;; esac; }

commit_in() {
    git -C "$1" add -A
    git -C "$1" -c user.name=review -c user.email=review@localhost -c commit.gpgsign=false commit -q -m "$2"
}

check_one() {
    local p=$1 base=$2 name=${1##*/} f rel run try patch before after which='' brought
    PROBLEMS=0
    printf '%s\n' "$name"
    [ -f "$p/README.md" ] || { why_not "no README.md"; return 0; }
    grep -q '^Catches: .' "$p/README.md" || why_not "README.md does not say what it catches"
    run=$(sed -n 's/^Run: //p' "$p/README.md" | head -1)
    [ -n "$run" ] || why_not "README.md has no command to run"
    [ -n "$(find "$p" -type l)" ] && { why_not "there is a link in it"; return 0; }
    [ -d "$p/files" ] || { why_not "no files/"; return 0; }

    # On the commit that was reviewed first, for the change alone; that is
    # then put on what the repository is at now. A review of uncommitted
    # changes has a commit of its own for them, which is in its clone and
    # nowhere else, and its proposals are tried on that.
    #
    # Beside the session's clone and not under the temporary directory: git is
    # run in it from out here, and what is held may write there but not to the
    # .git of the clone it is held in, whose configuration can name a command.
    try="$RUN/try"
    rm -rf "$try"
    clone_at "$try" "$base" "$RUN/clone"
    while IFS= read -r f; do
        rel=${f#"$p/files/"}
        case "$rel" in
            tests/fixtures/v1.8.1/*) why_not "$rel is v1.8.1's own, and is never changed"; continue ;;
            tests/*|tools/*) ;;
            # Not copied: .bin is a link to this repository's own tools.
            *) why_not "$rel is not a test or a tool: a fault in the product is a finding"; continue ;;
        esac
        mkdir -p "$try/$(dirname "$rel")" && cp "$f" "$try/$rel"
    done <<FILES
$(find "$p/files" -type f)
FILES
    patch="$RUN/$name.patch"
    git -C "$try" add -A
    git -C "$try" diff --cached --binary HEAD > "$patch"
    [ -s "$patch" ] || { why_not "it changes nothing"; return 0; }
    if grep '^+' "$patch" | grep -qF -e "$HOME" -e "$(id -un)"; then why_not "it names this machine's user"; fi
    if [ "$PROBLEMS" -gt 0 ]; then return 0; fi
    brought=$(git -C "$try" diff --cached --name-only HEAD)
    if [ "$base" = "$(cat "$RUN/commit")" ]; then
        git -C "$try" fetch -q "$ROOT" HEAD || die "cannot fetch what the repository is at"
        git -C "$try" checkout -q -f --detach FETCH_HEAD
        if ! git -C "$try" apply --index --3way "$patch" 2>/dev/null; then why_not "it does not apply to the repository as it is now"; return 0; fi
        fine "applies to $(git -C "$ROOT" rev-parse --short HEAD)"
    else
        fine "applies to the uncommitted changes as they were reviewed"
    fi
    commit_in "$try" proposal

    if in_box "$try" tools/test.sh build lint > "$RUN/$name.lint.log" 2>&1; then fine "build and lint"
    else why_not "build or lint fails: $RUN/$name.lint.log"; fi

    if [ -f "$p/break.patch" ]; then which='break'; elif [ -f "$p/fix.patch" ]; then which='fix'; fi
    if [ -z "$which" ]; then why_not "nothing shows that it can fail: no break.patch and no fix.patch"; return 0; fi
    before=0; after=0
    boxed_run "$try" "$run" > "$RUN/$name.before.log" 2>&1 || before=$?
    # What the command left behind is not the patch's doing.
    git -C "$try" reset -q --hard && git -C "$try" clean -qfd
    if ! git -C "$try" apply "$p/$which.patch" 2>/dev/null; then why_not "$which.patch does not apply"; return 0; fi
    git -C "$try" add -A
    while IFS= read -r rel; do
        case "$rel" in
            tests/*|install/*) why_not "$which.patch changes $rel, which is not what is guarded" ;;
            *) ! printf '%s\n' "$brought" | grep -qxF -- "$rel" || why_not "$which.patch changes $rel, which the proposal brings itself" ;;
        esac
    done <<FILES
$(git -C "$try" diff --cached --no-renames --name-only HEAD)
FILES
    if [ "$PROBLEMS" -gt 0 ]; then return 0; fi
    in_box "$try" tools/build.sh > "$RUN/$name.after.log" 2>&1 || why_not "tools/build.sh fails with $which.patch"
    boxed_run "$try" "$run" >> "$RUN/$name.after.log" 2>&1 || after=$?
    before=$(verdict_of "$before"); after=$(verdict_of "$after")
    case "$which $before $after" in
        'break pass fail') fine "passes, and fails with what it guards broken" ;;
        'fix fail pass')   fine "fails as things are, and passes with the fault mended" ;;
        *' nothing '*|*' nothing') why_not "it ran out of time or was never started, which shows nothing: $RUN/$name.before.log, $RUN/$name.after.log" ;;
        'break fail '*)    why_not "it fails as things are: $RUN/$name.before.log" ;;
        'break '*)         why_not "it passes with what it guards broken too" ;;
        'fix pass '*)      why_not "it passes with the fault still there" ;;
        *)                 why_not "it fails with the fault mended too: $RUN/$name.after.log" ;;
    esac
}

boxed_run() { in_box "$1" timeout -k 30 900 bash -c "$2"; }

check_proposals() {
    local p any='' failed=0
    need_tools
    [ -d "$RUN/clone/proposals" ] || die "no proposals in $RUN"
    box "$RUN/clone"
    box_holds "$RUN/clone"
    for p in "$RUN"/clone/proposals/*/; do
        [ -d "$p" ] || continue
        any=1
        check_one "${p%/}" "$(git -C "$RUN/clone" rev-parse HEAD)"
        if [ "$PROBLEMS" -eq 0 ]; then
            printf '  READY to be read by a person: %s\n' "$RUN/$(basename "$p").patch"
        else
            printf '  NOT READY\n'; failed=1
        fi
    done
    rm -rf "$RUN/try"
    [ -n "$any" ] || die "no proposals in $RUN"
    return "$failed"
}

# --- arguments -----------------------------------------------------------------------

a_run() {
    RUN=$(cd "$1" 2>/dev/null && pwd -P) || RUN=''
    if [ -z "$RUN" ] || [ ! -d "$RUN/clone" ]; then die "not a review's directory: $1"; fi
}

main() {
    local cmd=${1:-} arg what=ref ref=HEAD minutes=30
    [ "$#" -ge 2 ] || usage
    arg=$2
    shift 2
    case "$cmd" in
        run|prepare)
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --ref)         [ -n "${2:-}" ] || usage; ref=$2; shift 2 ;;
                    --uncommitted) what=uncommitted; shift ;;
                    --minutes)     case "${2:-}" in ''|0*|*[!0-9]*) usage ;; esac; minutes=$2; shift 2 ;;
                    *) usage ;;
                esac
            done
            [ "$what" = ref ] || [ "$ref" = HEAD ] || usage
            if [ "$cmd" = run ]; then run_review "$arg" "$what" "$ref" "$minutes"
            else need_tools; prepare "$arg" "$what" "$ref"; printf '%s\n' "$RUN"; fi ;;
        check)
            a_run "$arg"; check_proposals ;;
        sandbox)
            if [ "${1:-}" != -- ] || [ "$#" -lt 2 ]; then usage; fi
            shift
            a_run "$arg"; need_tools; box "$RUN/clone"; box_holds "$RUN/clone"; in_box "$RUN/clone" "$@" ;;
        *) usage ;;
    esac
}

main "$@"
