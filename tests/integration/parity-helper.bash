# What tests/integration/docker-parity.bats is made of, shared with
# docker-differences.bats: a staged world, v1.8.1's launcher and this tree's
# side by side in it, and a record of everything either one does.


parity_setup() {
    common_setup
    export SANDBOX_FAKE_UID; SANDBOX_FAKE_UID=$(id -u)
    export SANDBOX_FAKE_GID; SANDBOX_FAKE_GID=$(id -g)
    export FAKE_DOCKER_NEW_VOL_UID="$SANDBOX_FAKE_UID"
    export FAKE_TMUX_STATE="$TESTDIR/tmux"
    export FAKE_TMUX_LOG="$TESTDIR/tmux.log"
    export FAKE_DOCKER_ARGV="$TESTDIR/docker.argv"
    export FAKE_DOCKER_ENV="$TESTDIR/docker.env"
    export FAKE_CURL_LOG="$TESTDIR/curl.log"
    export FAKE_INSTALLER_DIR="$REPO_ROOT/install"
    FAKE_SOCK="$TESTDIR/docker.sock"
    : > "$FAKE_SOCK"
    export FAKE_DOCKER_ENDPOINT="unix://$FAKE_SOCK"
    export FAKE_CODEX_VERSION=1.2.3

    # The world both launchers run in: installed by this tree's installers,
    # which is what the launcher finds after an upgrade.
    bash "$(installer claude)" >/dev/null 2>&1
    bash "$(installer codex)" >/dev/null 2>&1
    mkdir -p "$TESTDIR/old" "$TESTDIR/new"
    local agent
    for agent in claude codex; do
        extract_launcher "$REPO_ROOT/tests/fixtures/v1.8.1/$agent.sh" "$TESTDIR/old/$agent-sandbox"
        extract_launcher "$REPO_ROOT/install/$agent.sh" "$TESTDIR/new/$agent-sandbox"
    done
    WORLD="$TESTDIR/world"
    cp -R "$FAKE_DOCKER_STATE" "$WORLD"

    PROJECT="$TESTDIR/work/tree/my project"
    mkdir -p "$PROJECT"
    cd "$PROJECT"
}

extract_launcher() {
    sed -n '/^__asset_ASSET_LAUNCHER() {$/,/^__SANDBOX_ASSET_EOF__$/p' "$1" | sed '1,2d;$d' > "$2"
    [ -s "$2" ] || fail_with "no launcher found in $1"
}

# The two things that differ between any two runs, and between any two
# releases, without being a difference: the second a container was named in,
# and the version number.
normalise() {
    local cur
    cur=$(tr -d ' \n' < "$REPO_ROOT/VERSION" | sed 's/\./\\./g')
    sed -E -e 's/^((claude|codex)-testuser-.*)-[0-9]{9,}$/\1-TIME/' \
        -e "s/1\\.8\\.1/@VERSION@/g" -e "s/$cur/@VERSION@/g"
}

# record WHICH AGENT [args...] — run WHICH (old or new) launcher in the staged
# world, and write everything observable about the run to $TESTDIR/WHICH.record.
record() {
    local which=$1 agent=$2; shift 2
    rm -rf "$FAKE_DOCKER_STATE" "$FAKE_TMUX_STATE" "$XDG_CACHE_HOME"
    cp -R "$WORLD" "$FAKE_DOCKER_STATE"
    mkdir -p "$FAKE_TMUX_STATE"
    : > "$FAKE_DOCKER_LOG"; : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"
    : > "$FAKE_TMUX_LOG"; : > "$FAKE_CURL_LOG"
    # At the installed path, so that neither a message nor a tmux command
    # line differs by where the launcher happens to be.
    cp "$TESTDIR/$which/$agent-sandbox" "$HOME/.local/bin/$agent-sandbox"
    # LAUNCH_PATH is the launcher's PATH alone, for a host without some tool:
    # this function needs its own tools either way.
    PATH="${LAUNCH_PATH:-$PATH}" run bash "$HOME/.local/bin/$agent-sandbox" "$@"
    {
        printf '=== status ===\n%s\n' "$status"
        printf '=== output ===\n%s\n' "$output"
        printf '=== docker argv ===\n'; cat "$FAKE_DOCKER_ARGV"
        printf '=== container environment ===\n'; cat "$FAKE_DOCKER_ENV"
        printf '=== tmux ===\n'; cat "$FAKE_TMUX_LOG"
        printf '=== tmux pane ===\n'; cat "$FAKE_TMUX_STATE/pane.out" 2>/dev/null || true
        printf '=== curl ===\n'; cat "$FAKE_CURL_LOG"
        printf '=== volumes afterwards ===\n'; ls "$FAKE_DOCKER_STATE/volumes"
    } | normalise > "$TESTDIR/$which.record"
}

# same AGENT [args...] — both launchers, and the records must be identical.
# RAN_DOCKER is how many docker commands the run made, so that a scenario can
# insist it is comparing what it means to (two empty records are equal too).
same() {
    record old "$@"
    record new "$@"
    if ! diff "$TESTDIR/old.record" "$TESTDIR/new.record" > "$TESTDIR/record.diff"; then
        printf -- '--- v1.8.1 (<) against this tree (>) ---\n' >&2
        cat "$TESTDIR/record.diff" >&2
        fail_with "the launcher does not do what v1.8.1's did for: $*"
    fi
    RAN_DOCKER=$(grep -c '^--- invocation ---$' "$FAKE_DOCKER_ARGV" || true)
}

# A session was started, and so its arguments were among those compared.
assert_session() {
    grep -qx -- '-it' "$FAKE_DOCKER_ARGV" || fail_with "the scenario started no session; it compared nothing"
}

# stage CMD... — run a docker command against the staged world itself.
stage() { FAKE_DOCKER_STATE="$WORLD" FAKE_DOCKER_LOG=/dev/null FAKE_DOCKER_ARGV='' FAKE_DOCKER_ENV='' "$@"; }

# same_except FILTER AGENT [args...] — both launchers, and the records must be
# identical once the one difference FILTER names is taken out of this tree's.
# The difference has to be there to take out: a filter that changed nothing
# means the scenario did not show what it was written to show.
same_except() {
    local filter=$1; shift
    record old "$@"
    record new "$@"
    "$filter" < "$TESTDIR/new.record" > "$TESTDIR/new.filtered"
    if cmp -s "$TESTDIR/new.record" "$TESTDIR/new.filtered"; then
        fail_with "the difference that $filter names is not in this tree's record of: $*"
    fi
    if ! diff "$TESTDIR/old.record" "$TESTDIR/new.filtered" > "$TESTDIR/record.diff"; then
        printf -- '--- v1.8.1 (<) against this tree without the named difference (>) ---\n' >&2
        cat "$TESTDIR/record.diff" >&2
        fail_with "the launcher differs from v1.8.1's by more than $filter for: $*"
    fi
    RAN_DOCKER=$(grep -c '^--- invocation ---$' "$FAKE_DOCKER_ARGV" || true)
}

# When the system in the image was fetched, and which it is, taken out of this
# tree's record: the questions docker is asked for it, doctor's line, and the
# labels and the options that a rebuild for a new Codex has for it. Says so where there is none of it.
image_age() {
    awk '
        function flush() { if (!drop) printf "%s", block; else { found = 1; calls++ } block = ""; drop = 0 }
        /^=== / { flush(); argv = ($0 == "=== docker argv ==="); env = ($0 == "=== container environment ===") }
        # Each call has a line in that section too, with nothing under it here.
        env && calls && $0 == "--- invocation ---" && last == $0 { calls--; next }
        { last = $0 }
        argv && $0 == "--- invocation ---" { flush() }
        !argv && $0 ~ /^  image system        (fetched|of unknown age)/ { found = 1; next }
        argv && context { context = 0; found = 1; next }
        argv && $0 == "--build-context" { context = 1; next }
        argv && $0 == "--label" { if (held) block = block held "\n"; held = $0; next }
        argv && held { if ($0 ~ /^sandbox\.base_(fetched|images)=/) { held = ""; found = 1; next } block = block held "\n"; held = "" }
        argv && $0 ~ /^{{index .Config.Labels "sandbox.base_(fetched|images)"}}$/ { drop = 1 }
        { block = block $0 "\n" }
        END { flush(); if (!found) print "nothing about the age of the image" }'
}
