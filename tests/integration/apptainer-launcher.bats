#!/usr/bin/env bats
# The launchers under the Apptainer runtime, against the stand-in apptainer:
# which runtime a launch uses and what it refuses, what a session is started
# with, the proxy's lifetime, logins, the GPU, nesting, Codex, and doctor.
#
# The stand-in says what a machine was understood to do. What a real
# Apptainer does with these arguments is tests/e2e-apptainer/real-apptainer.bats.
#
# Apptainer only ever runs on Linux, and this file runs on the macOS job too:
# the platform is pinned, and nothing here may need a Linux tool to pass. The
# few tests that need flock, which macOS has not, say so and skip there.

load '../helper'

setup() {
    common_setup
    export SANDBOX_FAKE_UNAME_S=Linux
    export FAKE_APPTAINER=1
    export FAKE_APPTAINER_ARGV="$TESTDIR/apptainer.argv"
    export FAKE_APPTAINER_ENV="$TESTDIR/apptainer.env"
    export FAKE_APPTAINER_FULLENV="$TESTDIR/apptainer.fullenv"
    export FAKE_APPTAINER_FDS="$TESTDIR/apptainer.fds"
    export FAKE_APPTAINER_PROXY_PIDFILE="$TESTDIR/proxy.pid"
    export FAKE_DOCKER_ARGV="$TESTDIR/docker.argv"
    export FAKE_DOCKER_ENV="$TESTDIR/docker.env"
    export FAKE_TMUX_STATE="$TESTDIR/tmux"
    export FAKE_TMUX_LOG="$TESTDIR/tmux.log"
    export FAKE_CURL_LOG="$TESTDIR/curl.log"
    export FAKE_INSTALLER_DIR="$REPO_ROOT/install"
    mkdir -p "$FAKE_TMUX_STATE"
    : > "$FAKE_TMUX_LOG"; : > "$FAKE_CURL_LOG"
    : > "$FAKE_APPTAINER_ARGV"; : > "$FAKE_APPTAINER_ENV"; : > "$FAKE_APPTAINER_FULLENV"; : > "$FAKE_APPTAINER_FDS"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"

    STATE="$XDG_DATA_HOME/agent-sandbox/apptainer"
    BASE="$SANDBOX_SESSION_DIR/agent-sandbox-$(id -u)"
    mkdir -p "$HOME/.local/bin"
    local agent
    for agent in claude codex; do
        sed -n '/^__asset_ASSET_LAUNCHER() {$/,/^__SANDBOX_ASSET_EOF__$/p' "$REPO_ROOT/install/$agent.sh" \
            | sed '1,2d;$d' > "$HOME/.local/bin/$agent-sandbox"
        chmod 755 "$HOME/.local/bin/$agent-sandbox"
    done
    LAUNCH="$HOME/.local/bin/claude-sandbox"
    CODEX="$HOME/.local/bin/codex-sandbox"
    stage claude
    PROJECT="$TESTDIR/my project"
    mkdir -p "$PROJECT"
    cd "$PROJECT"
    # The physical path, which is what gets mounted: on macOS the temp tree
    # is /private/var/folders, reached as /var/folders.
    PROJECT_P=$(pwd -P)
    STATE_P=$(cd "$STATE" && pwd -P)
}
teardown() {
    # Nothing a test started may outlive it.
    local f pid
    for f in "$TESTDIR"/*.pid; do
        [ -f "$f" ] || continue
        pid=$(cat "$f" 2>/dev/null)
        case "$pid" in ''|*[!0-9]*) ;; *) kill "$pid" 2>/dev/null || true ;; esac
    done
    # Nor what takes no notice of being asked, as a launcher's watcher does.
    # Under bash 3.2 one left behind has bats's own output open, and holds the
    # whole run until something ends it.
    # shellcheck disable=SC2009  # pgrep takes a pattern, and this is a path
    ps -A -o pid= -o args= 2>/dev/null | grep -F -- "$TESTDIR/" | grep -v -F 'grep -F' \
        | while read -r pid _; do [ "$pid" = "$$" ] || kill -KILL "$pid" 2>/dev/null || true; done
    common_teardown
}

# stage AGENT [installer version [apptainer in the image]] — what the
# installer's --runtime apptainer leaves, without the time it takes: the
# image, its record, the two filters and the login directories. One test
# below runs the installer itself and starts a session from what it made.
stage() {
    local agent=$1 version=${2:-$(tr -d ' \n' < "$REPO_ROOT/VERSION")} nested=${3:-}
    mkdir -p "$STATE"
    chmod 700 "$STATE"
    printf 'fake-sif\nnested=%s\n' "${nested:-0}" > "$STATE/$agent.sif"
    printf 'def_sha=0\ninstaller_version=%s\napptainer=%s\nbuilt_at=2026-01-01T00:00:00Z\n' "$version" "$nested" > "$STATE/$agent.sif.labels"
    cp "$REPO_ROOT/src/assets/seccomp-apptainer-amd64.json" "$STATE/seccomp-amd64.json"
    cp "$REPO_ROOT/src/assets/seccomp-apptainer-nested-amd64.json" "$STATE/seccomp-nested-amd64.json"
    case "$agent" in
        claude) mkdir -p "$STATE/claude-config" "$STATE/claude-local"; chmod 700 "$STATE/claude-config" "$STATE/claude-local" ;;
        codex)  mkdir -p "$STATE/codex-config"; chmod 700 "$STATE/codex-config" ;;
    esac
}

# A Docker sandbox beside it, as the fake docker knows one.
stage_docker() { bash "$(installer claude)" >/dev/null 2>&1; : > "$FAKE_DOCKER_LOG"; : > "$FAKE_DOCKER_ARGV"; }

# Every apptainer invocation of the last launch, apart: $TESTDIR/argv.N and
# $TESTDIR/env.N, numbered alike. An invocation with no arguments, or with no
# variable of Apptainer's, leaves no file.
split_invocations() {
    rm -f "$TESTDIR"/argv.* "$TESTDIR"/env.* "$TESTDIR"/fullenv.*
    awk -v p="$TESTDIR/argv" '/^--- invocation ---$/ { n++; next } { print > (p "." n) }' "$FAKE_APPTAINER_ARGV"
    awk -v p="$TESTDIR/env" '/^--- invocation ---$/ { n++; next } { print > (p "." n) }' "$FAKE_APPTAINER_ENV"
    awk -v p="$TESTDIR/fullenv" '/^--- invocation ---$/ { n++; next } { print > (p "." n) }' "$FAKE_APPTAINER_FULLENV"
}

# launch [args...] — the Claude launcher, under whatever runtime the test's
# environment and arguments name.
launch() { forget; run bash "$LAUNCH" "$@"; split_invocations; }
launch_codex() { forget; run bash "$CODEX" "$@"; split_invocations; }
# What is on record is the last launch's alone.
forget() {
    : > "$FAKE_APPTAINER_ARGV"; : > "$FAKE_APPTAINER_ENV"; : > "$FAKE_APPTAINER_FULLENV"
    : > "$FAKE_APPTAINER_FDS"; : > "$FAKE_APPTAINER_LOG"
}

# The number of the invocation that is the session (the one container given
# a working directory), and of the one that is the proxy.
session_n() { grep -lx -- '--pwd' "$TESTDIR"/argv.* 2>/dev/null | sed 's/.*\.//' | head -1; }
proxy_n() { grep -l 'egress-proxy.js' "$TESTDIR"/argv.* 2>/dev/null | sed 's/.*\.//' | head -1; }

assert_session() { [ -n "$(session_n)" ] || fail_with "no session was started"; }
refute_session() { [ -z "$(session_n)" ] || fail_with "a session was started: $(tr '\n' ' ' < "$TESTDIR/argv.$(session_n)")"; }
refute_container() {
    ! grep -q -e '^apptainer run ' -e '^apptainer exec ' "$FAKE_APPTAINER_LOG" \
        || fail_with "a container was started: $(cat "$FAKE_APPTAINER_LOG")"
}

session_has() {
    grep -qxF -- "$1" "$TESTDIR/argv.$(session_n)" \
        || { printf -- '--- session argv ---\n%s\n' "$(cat "$TESTDIR/argv.$(session_n)")" >&2
             fail_with "expected the session to be started with: $1"; }
}
session_lacks() {
    ! grep -qxF -- "$1" "$TESTDIR/argv.$(session_n)" \
        || fail_with "expected the session NOT to be started with: $1"
}
proxy_has() {
    grep -qxF -- "$1" "$TESTDIR/argv.$(proxy_n)" \
        || { printf -- '--- proxy argv ---\n%s\n' "$(cat "$TESTDIR/argv.$(proxy_n)")" >&2
             fail_with "expected the proxy to be started with: $1"; }
}
proxy_lacks() {
    ! grep -qxF -- "$1" "$TESTDIR/argv.$(proxy_n)" || fail_with "expected the proxy NOT to be started with: $1"
}
session_env_has() {
    grep -qxF -- "APPTAINERENV_$1" "$TESTDIR/env.$(session_n)" \
        || { printf -- '--- session environment ---\n%s\n' "$(cat "$TESTDIR/env.$(session_n)" 2>/dev/null)" >&2
             fail_with "expected the session to be given: $1"; }
}
# A bind, as the launcher writes one.
mount_arg() {
    if [ "${3:-rw}" = ro ]; then printf 'type=bind,"source=%s","destination=%s",ro' "$1" "$2"
    else printf 'type=bind,"source=%s","destination=%s"' "$1" "$2"; fi
}
# The destinations of the session's binds, in the order given. Not those
# under /sys, nor /etc/hosts: every container gets those, and they are looked
# at by themselves.
session_destinations() {
    sed -n 's/^type=bind,"source=.*","destination=\(.*\)"\(,ro\)\{0,1\}$/\1/p' "$TESTDIR/argv.$(session_n)" \
        | grep -v -e '^/sys$' -e '^/sys/' -e '^/etc/hosts$'
}
# wait_for FILE — until something is in it, for ten seconds at most.
wait_for() {
    local i=0
    while [ ! -s "$1" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$1" ] || fail_with "nothing came to be in $1: $(cat "$TESTDIR/out" 2>/dev/null)"
}
# gone PID [tenths] — within ten seconds, or the time given.
gone() {
    local i=0
    while kill -0 "$1" 2>/dev/null && [ "$i" -lt "${2:-100}" ]; do sleep 0.1; i=$((i + 1)); done
    ! kill -0 "$1" 2>/dev/null
}
# What becomes of a session whose launcher is killed with a pipeline still
# around it, or killed outright, is asked on Linux alone, the only place a
# session runs. The launcher's watcher and the stand-in proxy both wait to read
# one fifo. When its last writer goes, Linux tells every reader (tried, 300
# rounds of four). macOS wakes them all and clears the end of file when the
# first has read it (fifo_read in its fifo_vnops.c), so the other waits for
# ever: now one of these tests failed there and now another.
linux_only() { [ "$(uname -s)" = Linux ] || skip "about Linux, where sessions run"; }
# The report ends 0, where it can: with no `script` or `setsid` on the machine
# that runs the suite (macOS has no setsid) it never does, and a test of what
# fails it is held by the machines that have both.
doctor_passes() {
    if command -v setsid >/dev/null 2>&1 && command -v script >/dev/null 2>&1; then assert_success; fi
}

# at_terminal COMMAND — run a shell command on a terminal that script(1)
# makes, which stands for the user's. What it prints is in $output.
at_terminal() {
    script --version 2>/dev/null | grep -q util-linux || skip "no util-linux script here to lend a terminal"
    run script -qec "$1" /dev/null
}
no_session_left() {
    [ -z "$(ls -A "$BASE" 2>/dev/null)" ] || fail_with "left in $BASE: $(ls -A "$BASE")"
}
# Within two seconds: the proxy is told to go by a closed lifeline.
proxy_is_gone() {
    local pid i=0
    pid=$(cat "$FAKE_APPTAINER_PROXY_PIDFILE" 2>/dev/null) || return 0
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
    ! kill -0 "$pid" 2>/dev/null || fail_with "the proxy (process $pid) is still running"
}

# ---------------------------------------------------------------------------
# Which runtime
# ---------------------------------------------------------------------------

@test "runtime: --sandbox-runtime=apptainer starts an Apptainer session, and asks docker nothing" {
    launch --sandbox-runtime=apptainer --resume "a b"
    assert_success
    assert_session
    assert_output_contains "sandbox: Apptainer runtime (apptainer 1.4.5): the network is the sandbox's proxy only"
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    # The agent and its arguments come last, untouched.
    [ "$(tail -n 4 "$TESTDIR/argv.$(session_n)" | tr '\n' '|')" = "$STATE/claude.sif|claude|--resume|a b|" ] \
        || fail_with "the session does not end with the image, the agent and its arguments"
}

@test "runtime: the two-word flag and SANDBOX_RUNTIME mean the same" {
    launch --sandbox-runtime apptainer
    assert_success; assert_session
    SANDBOX_RUNTIME=apptainer launch
    assert_success; assert_session
    [ ! -s "$FAKE_DOCKER_LOG" ]
}

@test "runtime: the flag wins over the variable, in both directions" {
    stage_docker
    SANDBOX_RUNTIME=apptainer launch --sandbox-runtime=docker
    assert_success
    refute_container
    assert_docker_ran "run -it"
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_RUNTIME=docker launch --sandbox-runtime=apptainer
    assert_success; assert_session
    refute_docker_ran "run -it"
}

@test "runtime: a runtime flag with nothing after its equals sign is refused, and is not taken for none" {
    stage_docker
    launch --sandbox-runtime=
    assert_status 1
    assert_output_contains '--sandbox-runtime needs a name: docker or apptainer'
    launch --sandbox-runtime ''
    assert_status 1
    assert_output_contains '--sandbox-runtime needs a name: docker or apptainer'
    refute_container
    ! grep -q '^docker run' "$FAKE_DOCKER_LOG" || fail_with "a Docker session was started for a runtime that was not named"
}

@test "runtime: a name that is not a runtime is refused, and says where it came from" {
    launch --sandbox-runtime=podman
    assert_failure
    assert_output_contains '--sandbox-runtime names "podman", which is not a runtime: it is docker or apptainer'
    SANDBOX_RUNTIME=singularity launch
    assert_failure
    assert_output_contains 'SANDBOX_RUNTIME names "singularity"'
    launch --sandbox-runtime
    assert_failure
    assert_output_contains '--sandbox-runtime needs a name'
    refute_container
    [ ! -s "$FAKE_DOCKER_LOG" ]
}

@test "runtime: no runtime named means Docker, and with Docker missing the launch fails though Apptainer is set up" {
    local without
    without=$(path_without docker)
    : > "$FAKE_APPTAINER_LOG"
    PATH="$without" launch
    assert_status 1
    assert_output_contains 'sandbox: docker is not installed or not on PATH'
    assert_output_contains 'sandbox: Apptainer is also set up here: rerun with --sandbox-runtime=apptainer, or'
    assert_output_contains '`export SANDBOX_RUNTIME=apptainer` (it keeps separate logins and memory).'
    # Told, not switched to; and told from a file, without running anything.
    assert_apptainer_untouched
}

@test "runtime: with the daemon unreachable the hint is the same, and nothing is started" {
    : > "$FAKE_APPTAINER_LOG"
    FAKE_DOCKER_INFO_RC=1 launch
    assert_status 1
    assert_output_contains 'cannot reach the docker daemon'
    assert_output_contains 'Apptainer is also set up here: rerun with --sandbox-runtime=apptainer'
    assert_apptainer_untouched
    FAKE_DOCKER_INFO_RC=1 launch --sandbox-tmux
    assert_status 1
    assert_output_contains 'Apptainer is also set up here'
    ! grep -q new-session "$FAKE_TMUX_LOG"
}

@test "runtime: Apptainer on the machine but never set up gets the installer's command, from its version alone" {
    rm -f "$STATE/claude.sif" "$STATE/claude.sif.labels"
    : > "$FAKE_APPTAINER_LOG"
    PATH="$(path_without docker)" launch
    assert_status 1
    assert_output_contains 'sandbox: docker is not installed or not on PATH'
    assert_output_contains 'sandbox: Apptainer 1.4.5 is installed on this machine. To use it instead:'
    assert_output_contains '/install/claude.sh | bash -s -- --runtime apptainer'
    assert_output_contains 'sandbox:   claude-sandbox --sandbox-runtime=apptainer'
    assert_output_contains 'sandbox: or put `export SANDBOX_RUNTIME=apptainer` in your shell profile.'
    assert_output_contains "sandbox: It keeps its own logins and memory, separate from Docker's."
    [ "$(cat "$FAKE_APPTAINER_LOG")" = 'apptainer --version' ] || fail_with "apptainer was asked more than its version: $(cat "$FAKE_APPTAINER_LOG")"
}

@test "runtime: an Apptainer too old, or SingularityCE, is said to be no way out, and no command is offered" {
    rm -f "$STATE/claude.sif"
    FAKE_APPTAINER_VERSION=1.1.9 PATH="$(path_without docker)" launch
    assert_status 1
    assert_output_contains 'Apptainer 1.1.9 is installed on this machine, but the sandbox needs 1.2 or later'
    refute_output_contains '--runtime apptainer'
    unset FAKE_APPTAINER
    FAKE_SINGULARITY=1 PATH="$(path_without docker)" launch
    assert_status 1
    assert_output_contains 'SingularityCE is installed on this machine (singularity-ce version 4.1.0)'
    refute_output_contains '--runtime apptainer'
}

@test "runtime: a Docker that works but has no image points at an Apptainer that is set up, and only then" {
    stage_docker
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    : > "$FAKE_APPTAINER_LOG"
    launch
    assert_status 1
    assert_output_contains 'sandbox: image claude-sandbox-testuser does not exist.'
    assert_output_contains 'Apptainer is also set up here: rerun with --sandbox-runtime=apptainer'
    assert_apptainer_untouched
    rm -f "$STATE/claude.sif"
    launch
    assert_status 1
    refute_output_contains 'Apptainer'
    assert_apptainer_untouched
}

@test "runtime: on macOS the Docker error never mentions Apptainer" {
    export SANDBOX_FAKE_UNAME_S=Darwin
    : > "$FAKE_APPTAINER_LOG"
    PATH="$(path_without docker)" launch
    assert_status 1
    refute_output_contains 'Apptainer'
    assert_apptainer_untouched
}

@test "runtime: Apptainer is refused on macOS, by the flag and by the variable, each named" {
    export SANDBOX_FAKE_UNAME_S=Darwin
    stage_docker
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-runtime=apptainer: the Apptainer runtime needs Linux, and this is macOS.'
    assert_output_contains 'Leave the flag out to use Docker here.'
    SANDBOX_RUNTIME=apptainer launch
    assert_status 1
    assert_output_contains 'sandbox: SANDBOX_RUNTIME is set to apptainer, and the Apptainer runtime needs Linux: this is macOS.'
    assert_output_contains 'Unset it to use Docker here.'
    SANDBOX_RUNTIME=apptainer launch --sandbox-tmux
    assert_status 1
    refute_container
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run instead: $(docker_log)"
    ! grep -q new-session "$FAKE_TMUX_LOG"
}

@test "runtime: a missing image prints the installer command for this runtime, and builds nothing" {
    rm -f "$STATE/claude.sif"
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "sandbox: image $STATE/claude.sif does not exist."
    assert_output_contains '/install/claude.sh | bash -s -- --runtime apptainer'
    refute_apptainer_ran ' build '
    refute_container
}

@test "runtime: with Apptainer unusable and a Docker sandbox set up, the error says so and does not use it" {
    stage_docker
    rm -f "$STATE/claude.sif"
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'sandbox: Docker is also set up here: a launch that names no runtime uses it'
    refute_docker_ran 'run -it'
    # Not beside an image that is set up and needs putting right: there the
    # way out is the upgrade the message names, and not another runtime.
    stage claude 1.0.0
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'can no longer'
    refute_output_contains 'Docker is also set up here'
    stage claude
    rm -f "$STATE/seccomp-amd64.json"
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'the system-call filter a session runs under is missing'
    refute_output_contains 'Docker is also set up here'
}

@test "runtime: SingularityCE alone is refused by name; with an apptainer beside it, it is an Apptainer machine" {
    unset FAKE_APPTAINER
    FAKE_SINGULARITY=1 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'SingularityCE was found here (singularity-ce version 4.1.0), and it is not supported'
    refute_container
    export FAKE_APPTAINER=1
    FAKE_SINGULARITY=1 launch --sandbox-runtime=apptainer
    assert_success; assert_session
}

@test "runtime: SingularityCE under Apptainer's name is refused by what it says it is, and doctor says the same" {
    export FAKE_APPTAINER_SAYS='singularity-ce version 4.1.0'
    PATH="$(path_without singularity)" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'SingularityCE was found here (singularity-ce version 4.1.0), and it is not supported'
    refute_container
    PATH="$(path_without singularity)" launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  apptainer           NOT INSTALLED — SingularityCE was found (singularity-ce version 4.1.0), and is not supported'
}

@test "runtime: no apptainer, one that does not answer, and one too old are each refused with the reason" {
    PATH="$(path_without apptainer singularity)" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'sandbox: apptainer is not installed or not on PATH'
    # A file of that name on PATH that answers nothing is not an Apptainer.
    unset FAKE_APPTAINER
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains '`apptainer --version` fails'
    export FAKE_APPTAINER=1
    FAKE_APPTAINER_VERSION=1.1.9 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'sandbox: Apptainer 1.1.9 is too old: the sandbox needs 1.2 or later'
    refute_container
}

@test "runtime: a machine there is no filter for is refused" {
    SANDBOX_FAKE_UNAME_M=riscv64 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'the Apptainer runtime is not available on this kind of machine (riscv64)'
    refute_container
}

# ---------------------------------------------------------------------------
# Settings that belong to one runtime
# ---------------------------------------------------------------------------

@test "settings: --sandbox-docker is refused under Apptainer, by the flag and by the variable" {
    launch --sandbox-runtime=apptainer --sandbox-docker
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-docker cannot be used with the Apptainer runtime'
    SANDBOX_DOCKER=1 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'sandbox: SANDBOX_DOCKER is set, and cannot be used with the Apptainer runtime'
    assert_output_contains 'Unset it, or start a Docker session by leaving the runtime out.'
    launch --sandbox-runtime=apptainer --sandbox-docker --sandbox-apptainer --sandbox-tmux
    assert_status 1
    refute_container
    ! grep -q new-session "$FAKE_TMUX_LOG"
}

@test "settings: --sandbox-host-services is an error under Docker, in both forms, and starts nothing" {
    stage_docker
    launch --sandbox-host-services
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-host-services applies only to the Apptainer runtime (--sandbox-runtime=apptainer).'
    assert_output_contains 'A Docker session is not restricted that way'
    refute_docker_ran ' run '
    SANDBOX_HOST_SERVICES=1 launch
    assert_status 1
    assert_output_contains 'sandbox: SANDBOX_HOST_SERVICES is set, and applies only to the Apptainer runtime'
    assert_output_contains 'Unset it to start one.'
    SANDBOX_HOST_SERVICES=1 launch --sandbox-tmux-detached
    assert_status 1
    SANDBOX_HOST_SERVICES=1 launch --sandbox-list-profiles
    assert_status 1
    refute_docker_ran ' run '
    ! grep -q new-session "$FAKE_TMUX_LOG"
}

@test "settings: help, the version and an upgrade are not held up by one, and doctor reports it and goes on" {
    stage_docker
    SANDBOX_HOST_SERVICES=1 launch --sandbox-help
    assert_success
    assert_output_contains '--sandbox-host-services [args...]'
    SANDBOX_HOST_SERVICES=1 launch --sandbox-version
    assert_success
    SANDBOX_HOST_SERVICES=1 launch --sandbox-doctor
    assert_output_contains '  settings            REFUSED — SANDBOX_HOST_SERVICES is set, and applies only to the Apptainer runtime'
    assert_output_contains '  docker              ok'
}

@test "settings: an upgrade is not held up by a setting that belongs to the other runtime" {
    # The test above is titled for it and never asked for one.
    stage_docker
    SANDBOX_HOST_SERVICES=1 launch --sandbox-upgrade --check
    refute_output_contains 'applies only to the Apptainer runtime'
    assert_output_contains 'sandbox: fetching the latest installer'
    assert_output_contains 'Claude Code sandbox — status'
    SANDBOX_DOCKER=1 launch --sandbox-runtime=apptainer --sandbox-upgrade --check
    refute_output_contains 'there is no Docker to hand over'
    assert_output_contains 'Claude Code sandbox — status'
}

@test "settings: --sandbox-host-services reaches the proxy's start under Apptainer, and is absent by default" {
    launch --sandbox-runtime=apptainer
    assert_success
    proxy_lacks --host-services
    launch --sandbox-runtime=apptainer --sandbox-host-services
    assert_success
    proxy_has --host-services
    session_lacks --host-services
    SANDBOX_HOST_SERVICES=1 launch --sandbox-runtime=apptainer
    proxy_has --host-services
}

# ---------------------------------------------------------------------------
# What a session is started with
# ---------------------------------------------------------------------------

@test "session: it is contained, off the network, filtered, and started from the project" {
    launch --sandbox-runtime=apptainer
    assert_success
    local n; n=$(session_n)
    [ "$(sed -n '1,8p' "$TESTDIR/argv.$n" | tr '\n' ' ')" = 'run --containall --no-eval --no-privs --no-mount bind-paths,hostfs --net --network=none ' ] \
        || fail_with "the session does not start with the options every session has: $(sed -n '1,8p' "$TESTDIR/argv.$n" | tr '\n' ' ')"
    session_has --security
    # The filter is a file on this machine: Apptainer reads it before there
    # is a container. The stand-in refuses one that is not there.
    grep -q '^seccomp:/.*/seccomp\.json$' "$TESTDIR/argv.$n" || fail_with "no seccomp profile by path"
    session_has --workdir
    session_has --home
    grep -qx -- "$BASE/s\.[A-Za-z0-9._-]*\.d/home:/home/agent" "$TESTDIR/argv.$n" || fail_with "the home is not a directory of the session's own"
    session_has --pwd
    session_has "$PROJECT_P"
    session_lacks --bind
    session_lacks --env
    session_lacks --nv
}

@test "session: its binds are the project, the login, the binary and the proxy's socket read-only, shallowest first" {
    launch --sandbox-runtime=apptainer
    assert_success
    session_has "$(mount_arg "$PROJECT_P" "$PROJECT_P")"
    session_has "$(mount_arg "$STATE/claude-config" /home/agent/.claude)"
    session_has "$(mount_arg "$STATE/claude-local" /home/agent/.local)"
    grep -qx -- 'type=bind,"source=.*/rt/sock","destination=/egress",ro' "$TESTDIR/argv.$(session_n)" || fail_with "/egress is not bound read-only"
    # Sorted by how deep the destination is.
    local last=0 d depth
    while IFS= read -r d; do
        depth=$(printf '%s' "$d" | tr -cd '/' | wc -c | tr -d ' ')
        [ "$depth" -ge "$last" ] || fail_with "binds are not shallowest first: $(session_destinations | tr '\n' ' ')"
        last=$depth
    done <<EOF
$(session_destinations)
EOF
    [ "$(session_destinations | head -1)" = /egress ]
}

@test "session: the host's /sys is read-only, and every filesystem mounted under it, in each container a session's options are for" {
    # Apptainer binds the host's as it is, and what is the user's own in it (a
    # login's control groups) would be the session's to write. Read-only does
    # not reach a mount under a mount: each is named, parents first.
    launch --sandbox-runtime=apptainer
    assert_success
    local n; n=$(session_n)
    [ "$(grep 'destination=/sys["/]' "$TESTDIR/argv.$n")" = "$(mount_arg /sys /sys ro)
$(mount_arg /sys/fs/bpf /sys/fs/bpf ro)
$(mount_arg /sys/fs/cgroup /sys/fs/cgroup ro)" ] || fail_with "got: $(grep 'destination=/sys' "$TESTDIR/argv.$n")"
    ! grep -q 'destination=/system' "$TESTDIR/argv.$n" || fail_with "a path that only begins like /sys was bound"
    # With nothing to read about mounts, /sys itself all the same.
    SANDBOX_FAKE_MOUNTINFO="$TESTDIR/none" launch --sandbox-runtime=apptainer
    session_has "$(mount_arg /sys /sys ro)"
    # The other containers with a session's options: here, Codex's install.
    stage codex
    launch_codex --sandbox-runtime=apptainer
    assert_success
    grep -qxF -- "$(mount_arg /sys/fs/cgroup /sys/fs/cgroup ro)" "$(grep -l 'npm install' "$TESTDIR"/argv.*)" \
        || fail_with "Codex was installed with a writable /sys"
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains "  the host's /sys     read-only"
    FAKE_APPTAINER_PROBE_SYSFS=/sys/fs/cgroup launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains "  the host's /sys     WRITABLE (/sys/fs/cgroup)"
}

@test "session: a read-only parent given after the project still comes before it" {
    mkdir -p "$TESTDIR/tree/proj" "$TESTDIR/tree/data"
    cd "$TESTDIR/tree/proj"
    PROJECT_P=$(pwd -P)
    launch --sandbox-runtime=apptainer --sandbox-rw "$TESTDIR/tree/data" --sandbox-ro "$TESTDIR/tree"
    assert_success
    local parent; parent=$(cd "$TESTDIR/tree" && pwd -P)
    session_has "$(mount_arg "$parent" "$parent" ro)"
    session_has "$(mount_arg "$parent/data" "$parent/data")"
    local at_parent at_project
    at_parent=$(session_destinations | grep -nxF -- "$parent" | cut -d: -f1)
    at_project=$(session_destinations | grep -nxF -- "$PROJECT_P" | cut -d: -f1)
    [ "$at_parent" -lt "$at_project" ] || fail_with "the read-only parent is applied after the project inside it"
}

@test "session: every container with a session's options has a hosts file that names its own loopback" {
    # The image's /etc/hosts is empty, the site's bind of the host's is
    # switched off, and there is no DNS: `localhost` did not resolve.
    export FAKE_APPTAINER_SESSION_SLEEP=5 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! hosts
    wait_for "$TESTDIR/session.pid"
    split_invocations
    hosts=$(sed -n 's/^type=bind,"source=\(.*\)","destination=\/etc\/hosts",ro$/\1/p' "$TESTDIR/argv.$(session_n)")
    [ -n "$hosts" ] || { kill "$launcher"; fail_with "the session was not given a hosts file: $(grep '^type=bind' "$TESTDIR/argv.$(session_n)")"; }
    # Among the session's own files, which no session is given whole.
    case "$hosts" in "$BASE"/s.*.d/hosts) ;; *) kill "$launcher"; fail_with "it is at $hosts" ;; esac
    grep -qx '127.0.0.1 localhost' "$hosts" || { kill "$launcher"; fail_with "it says: $(cat "$hosts")"; }
    # And the machine's own name, which is the session's: some programs look
    # their own name up before anything else.
    case "$(hostname)" in
        ''|localhost|*[!A-Za-z0-9._-]*) ;;
        *) grep -qx "127.0.1.1 $(hostname)" "$hosts" || { kill "$launcher"; fail_with "the machine's name is not in it: $(cat "$hosts")"; } ;;
    esac
    grep -q '^::1 localhost' "$hosts" || { kill "$launcher"; fail_with "it says: $(cat "$hosts")"; }
    kill -TERM "$launcher"
    gone "$launcher"
    unset FAKE_APPTAINER_SESSION_SLEEP FAKE_APPTAINER_SESSION_PIDFILE
    # Codex's install, which is a container of its own.
    stage codex
    launch_codex --sandbox-runtime=apptainer
    assert_success
    grep -q '^type=bind,"source=.*/hosts","destination=/etc/hosts",ro$' "$(grep -l 'npm install' "$TESTDIR"/argv.*)" \
        || fail_with "Codex was installed in a container with no hosts file"
    no_session_left
}

@test "session: a path with two slashes at its head is refused as the path is, and bound under its one name" {
    # bash's `pwd -P` keeps exactly two leading slashes, and what is refused
    # was not refused in that spelling.
    mkdir -p "$HOME/.ssh" "$TESTDIR/data"
    launch --sandbox-runtime=apptainer --sandbox-rw "/$HOME/.ssh"
    assert_status 1
    assert_output_contains 'is where your host keeps what it runs at login'
    refute_session
    launch --sandbox-runtime=apptainer --sandbox-ro "/$STATE/claude-config"
    assert_status 1
    assert_output_contains 'where the sandbox keeps its image and every login'
    local data; data=$(cd "$TESTDIR/data" && pwd -P)
    launch --sandbox-runtime=apptainer --sandbox-ro "/$TESTDIR/data"
    assert_success
    session_has "$(mount_arg "$data" "$data" ro)"
    ! grep -q -- "source=/$data" "$TESTDIR/argv.$(session_n)" || fail_with "bound with two slashes"
}

@test "session: a filesystem mounted below a --sandbox-ro path is read-only too, and one below a path given read-write is left alone" {
    # Read-only does not reach a mount under a mount, and Docker's does: a
    # bind took what was mounted below it along as it was, writable.
    local d="$TESTDIR/tree" dp info="$TESTDIR/mountinfo" n
    mkdir -p "$d/data/sub/deep" "$d/data/out/scratch" "$d/data/proj/vol" "$d/datax"
    dp=$(cd "$d" && pwd -P)
    {
        cat "$SANDBOX_FAKE_MOUNTINFO"
        printf '50 28 0:40 / %s/data/sub rw,relatime shared:30 - tmpfs tmpfs rw\n' "$dp"
        printf '51 50 0:41 / %s/data/sub/deep rw,relatime shared:31 - tmpfs tmpfs rw\n' "$dp"
        printf '52 28 0:42 / %s/data/out/scratch rw,relatime shared:32 - tmpfs tmpfs rw\n' "$dp"
        printf '53 28 0:43 / %s/data/proj/vol rw,relatime shared:33 - tmpfs tmpfs rw\n' "$dp"
        printf '54 28 0:44 / %s/datax rw,relatime shared:34 - tmpfs tmpfs rw\n' "$dp"
    } > "$info"
    cd "$d/data/proj"
    SANDBOX_FAKE_MOUNTINFO="$info" launch --sandbox-runtime=apptainer --sandbox-ro "$d/data" --sandbox-rw "$d/data/out"
    assert_success
    n=$(session_n)
    session_has "$(mount_arg "$dp/data" "$dp/data" ro)"
    session_has "$(mount_arg "$dp/data/sub" "$dp/data/sub" ro)"
    session_has "$(mount_arg "$dp/data/sub/deep" "$dp/data/sub/deep" ro)"
    session_has "$(mount_arg "$dp/data/out" "$dp/data/out")"
    session_has "$(mount_arg "$dp/data/proj" "$dp/data/proj")"
    # Below the read-write path and below the project: theirs, and writable.
    ! grep -q -e 'destination=.*/data/out/scratch' -e 'destination=.*/data/proj/vol' -e 'destination=.*/datax' "$TESTDIR/argv.$n" \
        || fail_with "bound read-only though it is not the read-only path's: $(grep 'destination=.*/data' "$TESTDIR/argv.$n")"
    # Parents first.
    [ "$(session_destinations | grep -nxF -- "$dp/data/sub" | cut -d: -f1)" -lt "$(session_destinations | grep -nxF -- "$dp/data/sub/deep" | cut -d: -f1)" ]
    refute_output_contains "automounter"

    # What an automounter mounts later cannot be made read-only from here.
    printf '55 28 0:45 / %s/data/auto rw,relatime shared:35 - autofs /etc/auto.lab rw,fd=6\n' "$dp" >> "$info"
    mkdir -p "$d/data/auto"
    SANDBOX_FAKE_MOUNTINFO="$info" launch --sandbox-runtime=apptainer --sandbox-ro "$d/data"
    assert_success
    assert_output_contains "--sandbox-ro: $dp/data/auto is an automounter's"
    SANDBOX_FAKE_MOUNTINFO="$info" launch --sandbox-runtime=apptainer --sandbox-rw "$d/data"
    refute_output_contains "automounter"
}

@test "session: a path with a comma, a colon, a quote and a space is mounted, not refused" {
    local odd="$TESTDIR/we,ird:pa th\"q"
    mkdir -p "$odd/proj" "$odd/data"
    cd "$odd/proj"
    launch --sandbox-runtime=apptainer --sandbox-ro "$odd/data"
    assert_success
    local p; p=$(pwd -P)
    # One argument each, the quote doubled as in a line of CSV.
    session_has "type=bind,\"source=${p//\"/\"\"}\",\"destination=${p//\"/\"\"}\""
    session_has "type=bind,\"source=${p%/proj}/data\",\"destination=${p%/proj}/data\",ro" 2>/dev/null \
        || session_has "$(printf 'type=bind,"source=%s","destination=%s",ro' "$(printf '%s' "${p%/proj}/data" | sed 's/"/""/g')" "$(printf '%s' "${p%/proj}/data" | sed 's/"/""/g')")"
    session_has "$p"
}

@test "session: the git identity, the proxy and the shape of the network arrive as variables, never as arguments" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    launch --sandbox-runtime=apptainer
    assert_success
    session_env_has 'GIT_CONFIG_COUNT=2'
    session_env_has 'GIT_CONFIG_KEY_0=user.name'
    session_env_has 'GIT_CONFIG_VALUE_0=Ada Lovelace'
    session_env_has 'HTTPS_PROXY=http://127.0.0.1:3128'
    session_env_has 'HTTP_PROXY=http://127.0.0.1:3128'
    session_env_has 'https_proxy=http://127.0.0.1:3128'
    session_env_has 'http_proxy=http://127.0.0.1:3128'
    session_env_has 'NO_PROXY=localhost,127.0.0.1,::1'
    session_env_has 'NODE_USE_ENV_PROXY=1'
    session_env_has 'SANDBOX_NETWORK=proxy'
    ! grep -q 'Ada Lovelace' "$FAKE_APPTAINER_ARGV" || fail_with "a variable's value is on a command line"
    SANDBOX_NO_GIT=1 launch --sandbox-runtime=apptainer
    ! grep -q 'GIT_CONFIG' "$TESTDIR/env.$(session_n)" || fail_with "SANDBOX_NO_GIT still passed the identity"
}

@test "session: a git credential is in the session's environment, on no command line, and in no other container's" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN='ghp_s3cret$`x'
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_APPTAINER_GPUS='NVIDIA A'
    launch --sandbox-runtime=apptainer --sandbox-git
    assert_success
    # Byte for byte, with what a shell would have expanded still in it.
    session_env_has 'SANDBOX_GIT_TOKEN=ghp_s3cret$`x'
    session_env_has 'GH_TOKEN=ghp_s3cret$`x'
    session_env_has 'SANDBOX_GIT_USER=x-access-token'
    # shellcheck disable=SC2016  # the helper's own text, expanded in the session
    session_env_has 'GIT_CONFIG_VALUE_1=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f'
    ! grep -q 'ghp_s3cret' "$FAKE_APPTAINER_ARGV" || fail_with "the token is on a command line"
    # The proxy is on the host's network, and the GPU probe ran first: neither has it.
    local f n; n=$(session_n)
    for f in "$TESTDIR"/env.*; do
        [ "$f" != "$TESTDIR/env.$n" ] || continue
        ! grep -q 'ghp_s3cret' "$f" || fail_with "another container was given the token: $f"
    done
    [ "$(proxy_n)" -lt "$n" ] || fail_with "the proxy was not started before the session"
}

@test "session: two hosts below the launch directory get a credential each, as under Docker" {
    fake_clone "$PROJECT/one" "https://github.com/ada/one.git"
    fake_clone "$PROJECT/two" "https://gitlab.com/ada/two.git"
    printf 'github.com ada gh-secret\ngitlab.com lovelace gl-secret\n' > "$TESTDIR/creds"
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    launch --sandbox-runtime=apptainer --sandbox-git
    assert_success
    session_env_has 'SANDBOX_GIT_TOKEN=gh-secret'
    session_env_has 'SANDBOX_GIT_TOKEN_2=gl-secret'
    session_env_has 'SANDBOX_GIT_USER_2=lovelace'
}

@test "session: nothing of the caller's environment reaches apptainer but what it needs" {
    export MODULE_SECRET=hunter2 APPTAINER_BIND=/etc APPTAINERENV_EVIL=1 SINGULARITY_BINDPATH=/home APPTAINER_NV=1 LD_PRELOAD=/x.so
    launch --sandbox-runtime=apptainer
    assert_success
    local n f
    for n in "$(proxy_n)" "$(session_n)"; do
        f="$TESTDIR/fullenv.$n"
        grep -qx PATH "$f" && grep -qx HOME "$f" || fail_with "PATH and HOME did not reach apptainer"
        for name in MODULE_SECRET APPTAINER_BIND APPTAINERENV_EVIL SINGULARITY_BINDPATH APPTAINER_NV LD_PRELOAD \
                    SANDBOX_RUNTIME SANDBOX_SESSION_DIR XDG_DATA_HOME GIT_CONFIG_GLOBAL; do
            ! grep -qx "$name" "$f" || fail_with "$name reached apptainer (invocation $n)"
        done
    done
    # The proxy gets no variable for a container at all.
    ! grep -q '^APPTAINERENV_' "$TESTDIR/fullenv.$(proxy_n)" || fail_with "the proxy was given session variables"
}

@test "session: apptainer is started with six names of the caller's environment and no other" {
    # The list of what is kept, held whole: a seventh name on it (Apptainer's
    # own APPTAINER_CONFIGDIR, say, or a loader's) passed a test that looked
    # for ten names it knew.
    export LD_LIBRARY_PATH=/x APPTAINER_CONFIGDIR=/y APPTAINER_CACHEDIR=/z SOMETHING_ELSE=1 XDG_RUNTIME_DIR="$TESTDIR"
    launch --sandbox-runtime=apptainer
    assert_success
    local n extra
    for n in "$(proxy_n)" "$(session_n)"; do
        # What the launcher sets for the session, what the stand-in is
        # steered by (a seam of this suite's), and what a shell makes for
        # itself are not the caller's.
        extra=$(grep -v -x -E 'PATH|TERM|HOME|USER|LANG|XDG_RUNTIME_DIR|FAKE_[A-Z0-9_]*|APPTAINERENV_[A-Za-z0-9_]*|_|PWD|OLDPWD|SHLVL' "$TESTDIR/fullenv.$n" | tr '\n' ' ')
        [ -z "$extra" ] || fail_with "reached apptainer (invocation $n): $extra"
    done
    grep -qx XDG_RUNTIME_DIR "$TESTDIR/fullenv.$(session_n)" || fail_with "XDG_RUNTIME_DIR, which Apptainer needs, did not reach it"
}

@test "session: a variable whose name bash cannot hold does not reach apptainer either" {
    # bash passes such a name on and cannot un-export it, and Apptainer's own
    # script stops at one: the session came up with no proxy settings.
    FAKE_APPTAINER_RAWENV="$TESTDIR/raw" env 'APPTAINERENV_ODD.NAME=x' 'SINGULARITYENV_a-b=y' \
        "$(command -v bash)" "$LAUNCH" --sandbox-runtime=apptainer
    [ -s "$TESTDIR/raw" ] || fail_with "the stand-in recorded nothing"
    ! grep -E '^(run|exec) .*(ODD|a-b)' "$TESTDIR/raw" || fail_with "it was passed on: $(cat "$TESTDIR/raw")"
}

# The stand-in answers for a container's namespaces with anything but the
# caller's own, which only Linux can name.
has_ns() { [ -r /proc/self/ns/pid ] || skip "no /proc/self/ns here to compare a container's namespaces with"; }

@test "session: a site that gives a container the host's processes, or its IPC, is refused at every launch" {
    # `allow pid ns = no` in a site's apptainer.conf: Apptainer warns, and
    # starts the container among the user's own processes all the same.
    has_ns
    FAKE_APPTAINER_HOST_PIDNS=1 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "this machine's Apptainer does not give a container a namespace of its own (pid):"
    assert_output_contains 'A session is not started without it.'
    refute_session
    [ -z "$(proxy_n)" ] || fail_with "the proxy was started for a session that was refused"
    no_session_left
    FAKE_APPTAINER_HOST_IPCNS=1 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "namespace of its own (ipc):"
    # Which is not seeing a process: what is said is what would be shared.
    assert_output_contains 'a session would share memory segments and message queues with your other programs here, and'
    refute_output_contains 'could signal them'
    refute_session
    FAKE_APPTAINER_HOST_PIDNS=1 FAKE_APPTAINER_HOST_IPCNS=1 launch --sandbox-runtime=apptainer
    assert_output_contains "namespace of its own (pid and ipc):"
    # The listing of logins runs each login's own copy of the agent.
    FAKE_APPTAINER_HOST_PIDNS=1 launch --sandbox-runtime=apptainer --sandbox-list-profiles
    assert_status 1
    assert_output_contains "namespace of its own (pid):"
    refute_apptainer_ran 'claude auth status'
    # No answer is not a pass.
    FAKE_APPTAINER_NS_ERR='could not start, for a reason of its own' launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'a container could not be asked which processes it sees'
    assert_output_contains 'could not start, for a reason of its own'
    refute_session
    no_session_left
    # And with its own, as everywhere so far, nothing is said.
    launch --sandbox-runtime=apptainer
    assert_success
    assert_session
    refute_output_contains 'namespace'
}

@test "session: a filter file that says nothing is no filter, and no session is started on it" {
    # Apptainer takes `{}` for "no filter" and starts the container without
    # one. The file is in the user's own directory; that it is there was all
    # a launch looked at.
    local f
    for f in "$STATE"/seccomp-a*.json; do printf '{}\n' > "$f"; done
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'a container started with the system-call filter is not under it (Seccomp: 0).'
    assert_output_contains 'A session is not started without it.'
    refute_session
    [ -z "$(proxy_n)" ] || fail_with "the proxy was started for a session that was refused"
    no_session_left
}

@test "session: a namespace that could not be read is no answer, for either of the two" {
    has_ns
    FAKE_APPTAINER_HOST_PIDNS=unread launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'a container could not be asked which processes it sees'
    # Such a container (a site that mounts no /proc in one) cannot say what
    # filter it is under either, and that is not a damaged filter file.
    refute_output_contains "The filter's file may be damaged"
    refute_session
    FAKE_APPTAINER_HOST_IPCNS=unread launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'a container could not be asked which processes it sees'
    refute_output_contains "The filter's file may be damaged"
    refute_session
    no_session_left
}

@test "session: every container is started with the host's filesystems kept out, whatever the site mounts" {
    # `mount hostfs = yes` puts every filesystem of the host into a container
    # at its own path, --containall or not.
    stage codex
    launch_codex --sandbox-runtime=apptainer
    assert_success
    local f n=0
    for f in "$TESTDIR"/argv.*; do
        case "$(head -1 "$f")" in run|exec) ;; *) continue ;; esac
        n=$((n + 1))
        grep -A1 -x -- '--no-mount' "$f" | grep -qx 'bind-paths,hostfs' \
            || fail_with "started without it: $(tr '\n' ' ' < "$f" | cut -c1-200)"
    done
    [ "$n" -ge 4 ] || fail_with "only $n containers were looked at"
}

@test "session: no descriptor of the launcher's is open in the proxy or in the session" {
    # bats holds 3; the launcher itself holds 8 (its lock) and 9 (the lifeline).
    forget
    # 12 and 200 as well: a caller may hand a file over on any number
    # (`flock 200> lock claude-sandbox ...`), and closing 3 to 9 alone would
    # leave it open in the session.
    run bash "$LAUNCH" --sandbox-runtime=apptainer 5</dev/null 7</dev/null 12</dev/null 200</dev/null
    assert_success
    # The check on the check: what is not a container was started with them.
    grep -q '^--version open: .*5 7 12 200' "$FAKE_APPTAINER_FDS" || fail_with "the stand-in did not see the descriptors this test opened: $(cat "$FAKE_APPTAINER_FDS")"
    ! grep -E -q '^(run|exec) open: ' "$FAKE_APPTAINER_FDS" \
        || fail_with "a container was started with descriptors open: $(sort -u "$FAKE_APPTAINER_FDS" | tr '\n' ';')"
    # Three of them: the one that is asked about its namespaces, the proxy,
    # and the session.
    [ "$(grep -E -c '^(run|exec) open:$' "$FAKE_APPTAINER_FDS")" -eq 3 ]
}

@test "session: what is asked of git and gh on the host is started without the lifeline and the locks" {
    # git starts the user's own credential helper, and one that leaves a
    # process behind (the cache's daemon) held the lifeline's writing end: the
    # proxy and the watcher never heard that the launcher had gone, and the
    # login stayed in use.
    mkdir -p "$TESTDIR/bin"
    local tool
    for tool in git gh; do
        cat > "$TESTDIR/bin/$tool" <<EOF
#!/usr/bin/env bash
case "\$*" in *'credential fill'*|'auth token'*)
    open=''
    for n in 3 4 5 6 7 8 9; do if ( : >&"\$n" ) 2>/dev/null; then open="\$open \$n"; fi; done
    printf '$tool open:%s\n' "\$open" >> "$TESTDIR/host.fds" ;;
esac
exec "$REPO_ROOT/tests/fixtures/fakebin/$tool" "\$@"
EOF
        chmod 755 "$TESTDIR/bin/$tool"
    done
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GIT_CRED_PASS=s3cret
    forget
    PATH="$TESTDIR/bin:$PATH" run bash "$LAUNCH" --sandbox-runtime=apptainer --sandbox-git 7</dev/null
    assert_success
    split_invocations
    session_env_has 'SANDBOX_GIT_TOKEN=s3cret'
    # The check on the check: 7 is this test's, and each was asked with it open.
    [ "$(grep -c ' 7$' "$TESTDIR/host.fds")" -eq 2 ] || fail_with "the stand-ins did not see the descriptor this test opened: $(tr '\n' ';' < "$TESTDIR/host.fds")"
    # 6 is the login's lock, 8 the session's, 9 the lifeline.
    ! grep -E -q ' (6|8|9)( |$)' "$TESTDIR/host.fds" \
        || fail_with "open in what was asked on the host: $(sort -u "$TESTDIR/host.fds" | tr '\n' ';')"
}

@test "session: the exit status is the session's, and nothing is left behind" {
    FAKE_APPTAINER_SESSION_RC=7 launch --sandbox-runtime=apptainer
    assert_status 7
    assert_session
    no_session_left
    proxy_is_gone
    launch --sandbox-runtime=apptainer
    assert_success
    no_session_left
}

# ---------------------------------------------------------------------------
# The terminal: a session has one of its own, or none, and never the user's
# ---------------------------------------------------------------------------

@test "terminal: at a terminal the session gets another one, its exit status comes back, and an argument arrives whole" {
    export FAKE_APPTAINER_SESSION_TTY="$TESTDIR/tty" FAKE_APPTAINER_SESSION_RC=42
    at_terminal "tty > '$TESTDIR/users'; bash '$LAUNCH' --sandbox-runtime=apptainer --resume \"it's \\\$x \\\"b\\\"\""
    assert_status 42
    split_invocations
    [ "$(sed -n 2,4p "$TESTDIR/tty" | tr '\n' ' ')" = 'out=yes err=yes dev=yes ' ] || fail_with "the session has no terminal: $(cat "$TESTDIR/tty")"
    ! grep -qxF "in=$(tr -d '\r' < "$TESTDIR/users")" "$TESTDIR/tty" || fail_with "the session is on the user's terminal, $(cat "$TESTDIR/users")"
    [ "$(tail -n 2 "$TESTDIR/argv.$(session_n)" | tr '\n' '|')" = "--resume|it's \$x \"b\"|" ] || fail_with "got: $(tail -n 2 "$TESTDIR/argv.$(session_n)")"
    no_session_left
}

@test "terminal: at a terminal no descriptor of the launcher's is open in the session either" {
    # The lifeline in a session's hands would keep the proxy and the watcher
    # from ever hearing that a killed launcher had gone. The check without a
    # terminal does not go this way: script(1) is in between here.
    : > "$FAKE_APPTAINER_FDS"
    at_terminal "bash '$LAUNCH' --sandbox-runtime=apptainer 7</dev/null"
    assert_success
    grep -q '^--version open: .*7' "$FAKE_APPTAINER_FDS" || fail_with "the stand-in did not see the descriptor this test opened: $(cat "$FAKE_APPTAINER_FDS")"
    grep -q '^run open:$' "$FAKE_APPTAINER_FDS" || fail_with "the session was started with descriptors open: $(grep '^run' "$FAKE_APPTAINER_FDS")"
    ! grep -E -q '^(run|exec) open: ' "$FAKE_APPTAINER_FDS" \
        || fail_with "a container was started with descriptors open: $(sort -u "$FAKE_APPTAINER_FDS" | tr '\n' ';')"
}

@test "terminal: with input or output redirected the session has no terminal at all, by any name" {
    command -v setsid >/dev/null 2>&1 || skip "no setsid here"
    export FAKE_APPTAINER_SESSION_TTY="$TESTDIR/tty" FAKE_APPTAINER_SESSION_RC=7
    local how
    for how in '> /dev/null' '< /dev/null' '2> /dev/null < /dev/null' '> /dev/null 2>&1' '| cat; exit ${PIPESTATUS[0]}'; do
        rm -f "$TESTDIR/tty"
        at_terminal "exec bash -c 'bash \"$LAUNCH\" --sandbox-runtime=apptainer $how'"
        assert_status 7
        [ "$(tr '\n' ' ' < "$TESTDIR/tty")" = 'in=no out=no err=no dev=no ' ] || fail_with "with \"$how\" the session has: $(cat "$TESTDIR/tty")"
    done
    no_session_left
}

@test "terminal: a file the caller redirected is not open in the session, and what goes through it is whole" {
    # A process can open its own descriptor again through /proc, with more
    # than it was given it with.
    export FAKE_APPTAINER_SESSION_FILES="$TESTDIR/files" FAKE_APPTAINER_SESSION_COPY=1 FAKE_APPTAINER_SESSION_RC=7
    local i=0 rc
    while [ "$i" -lt 2000 ]; do echo "line $i"; i=$((i + 1)); done > "$TESTDIR/in"
    export FAKE_APPTAINER_PROXY_PIDFILE="$TESTDIR/proxy.pid"

    rc=0; bash "$LAUNCH" --sandbox-runtime=apptainer < "$TESTDIR/in" > "$TESTDIR/o" 2> "$TESTDIR/e" || rc=$?
    [ "$rc" -eq 7 ] || fail_with "status $rc: $(cat "$TESTDIR/e")"
    [ "$(cat "$TESTDIR/files")" = 'files:' ] || fail_with "open in the session: $(cat "$TESTDIR/files")"
    cmp "$TESTDIR/in" "$TESTDIR/o"
    [ "$(grep -c '^seen$' "$TESTDIR/e")" -eq 2000 ] || fail_with "of its errors $(grep -c '^seen$' "$TESTDIR/e") lines arrived"

    # Both into one file: one after the other, as they were written.
    printf 'a\nb\nc\n' > "$TESTDIR/in"
    rc=0; bash "$LAUNCH" --sandbox-runtime=apptainer < "$TESTDIR/in" > "$TESTDIR/both" 2>&1 || rc=$?
    [ "$rc" -eq 7 ] && [ "$(cat "$TESTDIR/files")" = 'files:' ] || fail_with "status $rc, open: $(cat "$TESTDIR/files")"
    [ "$(tail -n 6 "$TESTDIR/both" | tr '\n' ' ')" = 'a seen b seen c seen ' ] || fail_with "got: $(cat "$TESTDIR/both")"

    # One of them alone.
    rc=0; printf 'a\n' | bash "$LAUNCH" --sandbox-runtime=apptainer 2>&1 > "$TESTDIR/o" | cat > "$TESTDIR/e" || rc=$?
    [ "$(cat "$TESTDIR/files")" = 'files:' ] && [ "$(cat "$TESTDIR/o")" = a ] || fail_with "output alone: $(cat "$TESTDIR/files" "$TESTDIR/o")"
    printf 'a\n' | bash "$LAUNCH" --sandbox-runtime=apptainer 2> "$TESTDIR/e" | cat > "$TESTDIR/o"
    [ "$(cat "$TESTDIR/files")" = 'files:' ] && grep -qx seen "$TESTDIR/e" || fail_with "errors alone: $(cat "$TESTDIR/files" "$TESTDIR/e")"
    no_session_left
}

@test "terminal: with only its output redirected, a session reads nothing of what is typed at the terminal" {
    # The terminal is still the launcher's input there. Copied to the session
    # like a file's would be, what the user typed for their own shell while
    # `claude-sandbox ... > out` ran went to the session.
    linux_only
    script --version 2>/dev/null | grep -q util-linux || skip "no util-linux script here to lend a terminal"
    export FAKE_APPTAINER_SESSION_COPY=1 FAKE_APPTAINER_SESSION_SLEEP=2
    { sleep 1; printf 'typed-at-the-terminal\n'; sleep 3; } \
        | script -qec "bash '$LAUNCH' --sandbox-runtime=apptainer > '$TESTDIR/session.out' 2> '$TESTDIR/session.err'" /dev/null > /dev/null 2>&1 || true
    [ -e "$TESTDIR/session.out" ] || fail_with "the launch never ran"
    ! grep -q 'typed-at-the-terminal' "$TESTDIR/session.out" || fail_with "the session read what was typed at the terminal"
    ! grep -qx seen "$TESTDIR/session.err" || fail_with "the session was given input"
    no_session_left
}

@test "terminal: nothing of how the session's terminal is made is in what apptainer is started with" {
    at_terminal "FAKE_APPTAINER_RAWENV='$TESTDIR/raw' bash '$LAUNCH' --sandbox-runtime=apptainer"
    assert_success
    grep -q '^run ' "$TESTDIR/raw" || fail_with "the stand-in recorded no session: $(cut -c1-200 "$TESTDIR/raw")"
    # (PWD and SHLVL are in every record: the stand-in is a shell, and sets
    # them for itself.)
    ! grep -E '^run .*(APT_PTY_SHELL|APT_PTY_RUN|OLDPWD)( |$)' "$TESTDIR/raw" \
        || fail_with "the session's apptainer was started with the launcher's own variables"
}

@test "terminal: a pipe the caller gave is not open in the session either, and what goes through it is whole" {
    # A pipe's reading end opened again through /proc is its writing end: a
    # session wrote into the pipe it was reading from, and whatever read that
    # pipe next (a shell reading its script from it) took what was written.
    linux_only
    export FAKE_APPTAINER_SESSION_IDENT="$TESTDIR/ident" FAKE_APPTAINER_SESSION_COPY=1 FAKE_APPTAINER_SESSION_RC=7
    local i=0 n rc
    while [ "$i" -lt 2000 ]; do echo "line $i"; i=$((i + 1)); done > "$TESTDIR/in"
    : > "$TESTDIR/callers"
    # Three pipes of the caller's: its input, its output and its errors.
    { cat "$TESTDIR/in" | {
        # Each is looked at under another number. Asked for inside $( ), 1
        # is the substitution's own pipe and 2 whatever errors were sent to:
        # the test compared the input alone, and a session handed the
        # caller's own output pipe passed it.
        for n in 0 1 2; do { printf '%s=' "$n"; stat -L -c '%d:%i' /dev/fd/7; } 7<&"$n" >> "$TESTDIR/callers"; done
        rc=0; bash "$LAUNCH" --sandbox-runtime=apptainer || rc=$?
        echo "$rc" > "$TESTDIR/rc"
      } | cat > "$TESTDIR/o"; } 2>&1 | cat > "$TESTDIR/e"
    [ "$(cat "$TESTDIR/rc")" -eq 7 ] || fail_with "status $(cat "$TESTDIR/rc"): $(cat "$TESTDIR/e")"
    # The check on the check: three different pipes went in.
    [ "$(cut -d= -f2 "$TESTDIR/callers" | sort -u | wc -l | tr -d ' ')" -eq 3 ] && ! grep -q '=$' "$TESTDIR/callers" || fail_with "the test's own pipes: $(cat "$TESTDIR/callers")"
    [ "$(wc -l < "$TESTDIR/ident")" -eq 3 ] || fail_with "the stand-in recorded: $(cat "$TESTDIR/ident")"
    for n in 0 1 2; do
        ! grep -qxF "$(grep "^$n=" "$TESTDIR/callers")" "$TESTDIR/ident" \
            || fail_with "descriptor $n of the session is the caller's own pipe: $(cat "$TESTDIR/ident")"
    done
    cmp "$TESTDIR/in" "$TESTDIR/o"
    [ "$(grep -c '^seen$' "$TESTDIR/e")" -eq 2000 ] || fail_with "of its errors $(grep -c '^seen$' "$TESTDIR/e") lines arrived"
    no_session_left
}

@test "terminal: nothing of the caller's environment reaches apptainer at a terminal either" {
    # Every other test of the environment goes through bats' run, which is no
    # terminal: the path every interactive session takes cut nothing down as
    # far as any test could tell, and a module system's APPTAINER_BIND would
    # have bound a directory of the host's into the session.
    export MODULE_SECRET=hunter2 APPTAINER_BIND=/etc APPTAINERENV_EVIL=1 SINGULARITY_BINDPATH=/home APPTAINER_NV=1
    forget
    at_terminal "bash '$LAUNCH' --sandbox-runtime=apptainer"
    assert_success
    split_invocations
    local f="$TESTDIR/fullenv.$(session_n)" name
    [ -s "$f" ] || fail_with "no record of the session's environment"
    for name in MODULE_SECRET APPTAINER_BIND APPTAINERENV_EVIL SINGULARITY_BINDPATH APPTAINER_NV XDG_DATA_HOME GIT_CONFIG_GLOBAL; do
        ! grep -qx "$name" "$f" || fail_with "$name reached the session's apptainer at a terminal"
    done
}

@test "terminal: what copied the caller's input to a session is gone when the session is" {
    # It would wait on the caller's input, and take the next of it from
    # whatever the caller runs afterwards.
    linux_only
    unset FAKE_APPTAINER_SESSION_COPY
    mkfifo "$TESTDIR/feed"
    # Held open for writing here, so that nothing reading it sees its end.
    exec 4<> "$TESTDIR/feed"
    local pipe p left='' i=0
    {
        pipe=$(readlink /proc/self/fd/0)
        bash "$LAUNCH" --sandbox-runtime=apptainer > /dev/null 2>&1
        while [ "$i" -lt 30 ]; do
            left=''
            for p in /proc/[0-9]*; do
                [ "$(readlink "$p/fd/0" 2>/dev/null)" = "$pipe" ] && [ "$(cat "$p/comm" 2>/dev/null)" = cat ] && left="$left ${p#/proc/}"
            done
            [ -n "$left" ] || break
            sleep 0.1; i=$((i + 1))
        done
        printf '%s' "$left" > "$TESTDIR/left"
    } < "$TESTDIR/feed"
    exec 4>&-
    [ ! -s "$TESTDIR/left" ] || { kill $(cat "$TESTDIR/left") 2>/dev/null; fail_with "still reading the caller's input after the session: process$(cat "$TESTDIR/left")"; }
    no_session_left
}

@test "terminal: without setsid a launch at a terminal is refused too, and so is the listing of logins" {
    # The session's own terminal is script's doing. What else runs a login's
    # files is kept off the user's by setsid alone, and went ahead without it.
    local path; path=$(path_without setsid)
    at_terminal "PATH='$path' bash '$LAUNCH' --sandbox-runtime=apptainer"
    assert_status 1
    assert_output_contains '`setsid` is not installed'
    refute_container
    no_session_left
    at_terminal "PATH='$path' bash '$LAUNCH' --sandbox-runtime=apptainer --sandbox-list-profiles"
    assert_status 1
    assert_output_contains '`setsid` is not installed'
    refute_container
    # Where the launcher has no terminal there is none to keep anything from.
    PATH="$path" launch --sandbox-runtime=apptainer < /dev/null
    assert_success
    assert_session
}

@test "terminal: what is run to ask about a login has no terminal either" {
    # It is the login's own copy of the agent, which a session can change.
    command -v setsid >/dev/null 2>&1 || skip "no setsid here"
    export FAKE_APPTAINER_AUX_TTY="$TESTDIR/aux"
    at_terminal "bash '$LAUNCH' --sandbox-runtime=apptainer --sandbox-list-profiles"
    assert_success
    [ "$(sort -u "$TESTDIR/aux")" = no ] || fail_with "it could open the user's terminal: $(cat "$TESTDIR/aux")"
}

@test "terminal: without script a launch at a terminal is refused before anything is made, and one that is redirected goes ahead" {
    local path; path=$(path_without script)
    at_terminal "PATH='$path' bash '$LAUNCH' --sandbox-runtime=apptainer"
    assert_status 1
    assert_output_contains '`script` is not installed'
    refute_container
    no_session_left
    PATH="$path" launch --sandbox-runtime=apptainer
    assert_success
    assert_session
}

@test "terminal: a session that stops itself is set going again, and the launcher never gives the terminal back meanwhile" {
    export FAKE_APPTAINER_SESSION_SLEEP=2 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid" FAKE_APPTAINER_SESSION_RC=5
    # As kill(0, SIGSTOP) from inside: its whole process group.
    ( wait_for "$TESTDIR/session.pid"; sleep 0.3
      kill -STOP -- "-$(ps -o pgid= -p "$(cat "$TESTDIR/session.pid")" | tr -d ' ')" ) 3>&- &
    at_terminal "bash -ic 'bash \"$LAUNCH\" --sandbox-runtime=apptainer; echo status=\$?; jobs'"
    assert_output_contains 'status=5'
    no_session_left
}

@test "session: status 255 is passed on, with where to look" {
    FAKE_APPTAINER_SESSION_RC=255 launch --sandbox-runtime=apptainer
    assert_status 255
    assert_output_contains 'sandbox: apptainer ended with status 255.'
    assert_output_contains 'claude-sandbox --sandbox-runtime=apptainer --sandbox-doctor checks what this machine'
}

@test "session: a session without a network or a filter is never started when Apptainer refuses one" {
    # Refused by Apptainer itself, which is the last word: the launcher has
    # exactly one way of starting a session and does not try another.
    FAKE_APPTAINER_NO_NETNS=1 launch --sandbox-runtime=apptainer
    assert_status 255
    [ "$(grep -c -- '^apptainer run ' "$FAKE_APPTAINER_LOG")" -eq 1 ] || fail_with "the session was tried more than once"
    session_has --net
    session_has --network=none
    rm -f "$STATE/seccomp-amd64.json"
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'the system-call filter a session runs under is missing'
    assert_output_contains 'a session is never started without it'
    refute_container
}

@test "session: the project at a path Apptainer uses falls back, saying so; under Docker it is mirrored there" {
    stage_docker
    local v
    for v in /egress /environment /singularity /.singularity.d; do
        SANDBOX_FAKE_PWD="$v" launch --sandbox-runtime=apptainer
        assert_success
        assert_output_contains "cannot mirror $v inside the container; using /workspace"
        session_has "$(mount_arg "$v" /workspace)"
        : > "$FAKE_DOCKER_ARGV"
        SANDBOX_FAKE_PWD="$v" launch
        assert_success
        grep -qxF -- "$v:$v" "$FAKE_DOCKER_ARGV" || fail_with "under Docker a project at $v was not mirrored"
        refute_output_contains 'cannot mirror'
    done
}

@test "session: SANDBOX_WORKDIR is refused where it would hide what Apptainer uses, and only under Apptainer" {
    stage_docker
    SANDBOX_WORKDIR=/egress/x launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'SANDBOX_WORKDIR=/egress/x would mount the project over a path that Apptainer and the sandbox use inside a session'
    refute_container
    SANDBOX_WORKDIR=/opt/agent-sandbox/x launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'would mount the project over /opt/agent-sandbox'
    # Under Docker these are values like any other.
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_WORKDIR=/egress/x launch
    assert_success
    grep -qxF -- "$PROJECT_P:/egress/x" "$FAKE_DOCKER_ARGV"
    SANDBOX_WORKDIR=/srv launch --sandbox-runtime=apptainer
    assert_success
    session_has "$(mount_arg "$PROJECT_P" /srv)"
}

@test "session: SANDBOX_WORKDIR with a slash after it is refused as without, for Apptainer's own paths too" {
    local v
    for v in /egress/ /egress// /.singularity.d/ /opt/ /opt/agent-sandbox/; do
        SANDBOX_WORKDIR=$v launch --sandbox-runtime=apptainer
        assert_status 1
        assert_output_contains "SANDBOX_WORKDIR=$v would mount the project over "
        refute_container
    done
}

@test "session: a mount that takes in the sandbox's own files is refused, read-only too" {
    mkdir -p "$HOME/proj"
    cd "$HOME"
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'the project directory cannot be mounted'
    assert_output_contains 'where the sandbox keeps its image and every login'
    cd "$PROJECT"
    launch --sandbox-runtime=apptainer --sandbox-ro "$HOME/.local/share"
    assert_status 1
    assert_output_contains '--sandbox-ro:'
    assert_output_contains 'where the sandbox keeps its image and every login'
    launch --sandbox-runtime=apptainer --sandbox-ro "$SANDBOX_SESSION_DIR" --sandbox-tmux
    assert_status 1
    assert_output_contains "where a session's own files are kept"
    refute_container
    ! grep -q new-session "$FAKE_TMUX_LOG"
}

@test "session: a project or a mount inside the sandbox's own files is refused too, at any depth" {
    # From inside the shared store a session could put a link where the next
    # session's bind has its source; from inside a login, read its credentials.
    local dir
    mkdir -p "$STATE/claude-shared/plans" "$STATE/claude-profile-work"
    for dir in "$STATE" "$STATE/claude-shared" "$STATE/claude-shared/plans" "$STATE/claude-config" "$STATE/claude-profile-work"; do
        cd "$dir"
        launch --sandbox-runtime=apptainer
        assert_status 1
        assert_output_contains 'the project directory cannot be mounted'
        assert_output_contains 'where the sandbox keeps its image and every login'
        refute_container
        launch --sandbox-runtime=apptainer --sandbox-tmux-detached
        assert_status 1
        ! grep -q new-session "$FAKE_TMUX_LOG" || fail_with "a tmux session was made for a refused launch"
    done
    cd "$PROJECT"
    launch --sandbox-runtime=apptainer --sandbox-ro "$STATE/claude-config"
    assert_status 1
    assert_output_contains "--sandbox-ro: $(cd "$STATE" && pwd -P)/claude-config is inside "
    refute_container
    # And where the sessions' own files are.
    mkdir -p "$BASE/x"
    launch --sandbox-runtime=apptainer --sandbox-rw "$BASE/x"
    assert_status 1
    assert_output_contains "where sessions' own files are kept"
    refute_container
    # A neighbour whose name begins the same is not inside.
    mkdir -p "$TESTDIR/near"; mkdir -p "$XDG_DATA_HOME/agent-sandbox/apptainer-notes"
    cd "$XDG_DATA_HOME/agent-sandbox/apptainer-notes"
    launch --sandbox-runtime=apptainer
    assert_success
}

@test "session: a mount that takes in what a login's link leads to is refused, as one that takes in the login is" {
    # A login kept on scratch space, by a home with a quota, is a link in the
    # state directory. The refusals judged the state directory and not where
    # its links lead: a session started at the top of the scratch space was
    # given the login's directory, another login's credentials with it, and
    # could put a link there for the next session's bind to follow.
    local far
    mkdir -p "$TESTDIR/scratch/logins" "$TESTDIR/scratch/work" "$TESTDIR/elsewhere"
    mv "$STATE/claude-config" "$TESTDIR/scratch/logins/claude-config"
    ln -s "$TESTDIR/scratch/logins/claude-config" "$STATE/claude-config"
    far=$(cd "$TESTDIR/scratch/logins/claude-config" && pwd -P)
    # From above the far end, under any login.
    cd "$TESTDIR/scratch"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_status 1
    assert_output_contains "the project directory cannot be mounted: $(pwd -P) contains $far, which $STATE_P/claude-config is a link to"
    refute_container
    launch --sandbox-runtime=apptainer --sandbox-tmux-detached
    assert_status 1
    ! grep -q new-session "$FAKE_TMUX_LOG" || fail_with "a tmux session was made for a refused launch"
    # From inside it.
    mkdir -p "$TESTDIR/scratch/logins/claude-config/projects"
    cd "$TESTDIR/scratch/logins/claude-config/projects"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_status 1
    assert_output_contains "is inside $far, which $STATE_P/claude-config is a link to"
    refute_container
    # As a mount, read-only too.
    cd "$PROJECT"
    launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/scratch"
    assert_status 1
    assert_output_contains "--sandbox-ro: $(cd "$TESTDIR/scratch" && pwd -P) contains $far, which"
    refute_container
    # Doctor says what a launch says.
    cd "$TESTDIR/scratch"
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  project mount       REFUSED — '
    assert_output_contains "contains $far, which"
    # Beside it, and anywhere else, nothing changes: the login behind the
    # link is the session's own.
    cd "$TESTDIR/scratch/work"
    launch --sandbox-runtime=apptainer
    assert_success
    refute_output_contains 'is a link to'
    assert_session
    cd "$PROJECT"
    launch --sandbox-runtime=apptainer
    assert_success
    assert_session
}

@test "session: a session's own files are not kept inside a login, by a setting or through a link" {
    # The session writes its login's directory: the files it is ended by,
    # the script its terminal runs and its copy of the filter would be there.
    mkdir -p "$STATE/claude-config/tmp" "$TESTDIR/scratch/login/tmp" "$STATE/claude-profile-work"
    SANDBOX_SESSION_DIR="$STATE/claude-config/tmp" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "a session's own files cannot be kept in $STATE_P/claude-config/tmp: that is inside $STATE_P,"
    refute_container
    SANDBOX_SESSION_DIR="$STATE/claude-config/tmp" launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains "a session's own files cannot be kept in"
    rmdir "$STATE/claude-profile-work"
    ln -s "$TESTDIR/scratch/login" "$STATE/claude-profile-work"
    SANDBOX_SESSION_DIR="$TESTDIR/scratch/login/tmp" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "that is inside $(cd "$TESTDIR/scratch/login" && pwd -P),"
    assert_output_contains "which $STATE_P/claude-profile-work is a link to"
    refute_container
    # Beside it, as anywhere else, a session starts.
    mkdir -p "$TESTDIR/scratch/tmp"
    SANDBOX_SESSION_DIR="$TESTDIR/scratch/tmp" launch --sandbox-runtime=apptainer
    assert_success
    assert_session
}

@test "session: a login behind a relative link is judged where that link leads" {
    # Read from the directory the link is in, as the kernel reads it. Read
    # from the root, it led nowhere, and a launch from above the login went
    # ahead.
    local far
    mkdir -p "$TESTDIR/scratch/logins" "$TESTDIR/scratch/work"
    mv "$STATE/claude-config" "$TESTDIR/scratch/logins/claude-config"
    # $STATE is $HOME/.local/share/agent-sandbox/apptainer, and $HOME is in $TESTDIR.
    ln -s ../../../../../scratch/logins/claude-config "$STATE/claude-config"
    far=$(cd "$STATE/claude-config" && pwd -P)
    [ "$far" = "$(cd "$TESTDIR/scratch/logins/claude-config" && pwd -P)" ] || fail_with "the link does not lead to the login; the test proves nothing: $far"
    cd "$TESTDIR/scratch"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_status 1
    assert_output_contains "the project directory cannot be mounted: $(pwd -P) contains $far, which $STATE_P/claude-config is a link to"
    refute_container
    cd "$TESTDIR/scratch/work"
    launch --sandbox-runtime=apptainer
    assert_success
    assert_session
}

@test "session: a link on the way to a login is as good as the login to a session that is given its directory" {
    # state/claude-config -> links/cfg -> store/login: whoever can write
    # `links` can point cfg somewhere else, and the next bind goes there. And
    # a directory on the way that is itself a link (area/via -> store) is
    # the same, to whoever can write `area`.
    local links area store
    mkdir -p "$TESTDIR/links" "$TESTDIR/area" "$TESTDIR/store" "$TESTDIR/beside"
    mv "$STATE/claude-config" "$TESTDIR/store/login"
    ln -s "$TESTDIR/store" "$TESTDIR/area/via"
    ln -s "$TESTDIR/area/via/login" "$TESTDIR/links/cfg"
    ln -s "$TESTDIR/links/cfg" "$STATE/claude-config"
    links=$(cd "$TESTDIR/links" && pwd -P); area=$(cd "$TESTDIR/area" && pwd -P); store=$(cd "$TESTDIR/store" && pwd -P)
    cd "$TESTDIR/links"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_status 1
    assert_output_contains "the project directory cannot be mounted: $links contains $links/cfg, a link on the way to where $STATE_P/claude-config leads"
    refute_container
    cd "$TESTDIR/area"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_status 1
    assert_output_contains "$area contains $area/via, a link on the way to where $STATE_P/claude-config leads"
    refute_container
    cd "$TESTDIR/store"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_status 1
    assert_output_contains "$store contains $store/login, which $STATE_P/claude-config is a link to"
    refute_container
    cd "$PROJECT"
    launch --sandbox-runtime=apptainer --sandbox-rw "$TESTDIR/area"
    assert_status 1
    assert_output_contains "--sandbox-rw: $area contains $area/via, a link on the way"
    # Beside all of it nothing is refused, and the login is the one at the end.
    cd "$TESTDIR/beside"
    launch --sandbox-runtime=apptainer
    assert_success
    refute_output_contains 'a link'
    assert_session
}

@test "session: a login's link that cannot be followed from here is judged by what it says" {
    [ "$(id -u)" -ne 0 ] || skip "root reads everything"
    # A closed directory is the user's own, and a session that is given it
    # can open it again.
    mkdir -p "$TESTDIR/scratch/closed/login" "$STATE/claude-profile-work"
    rmdir "$STATE/claude-profile-work"
    ln -s "$TESTDIR/scratch/closed/login" "$STATE/claude-profile-work"
    chmod 000 "$TESTDIR/scratch/closed"
    cd "$TESTDIR/scratch"
    launch --sandbox-runtime=apptainer
    chmod 700 "$TESTDIR/scratch/closed"
    assert_status 1
    assert_output_contains "contains $(cd "$TESTDIR/scratch" && pwd -P)/closed/login, which $STATE_P/claude-profile-work is a link to"
    refute_container
    # Through a second link that is somewhere else, the same: it is followed
    # a step at a time, and judged by the last place the links name.
    mkdir -p "$TESTDIR/links"
    ln -s "$TESTDIR/scratch/closed/login" "$TESTDIR/links/cfg"
    rm "$STATE/claude-profile-work"
    ln -s "$TESTDIR/links/cfg" "$STATE/claude-profile-work"
    chmod 000 "$TESTDIR/scratch/closed"
    launch --sandbox-runtime=apptainer
    chmod 700 "$TESTDIR/scratch/closed"
    assert_status 1
    assert_output_contains "contains $(cd "$TESTDIR/scratch" && pwd -P)/closed/login, which $STATE_P/claude-profile-work is a link to"
    refute_container
    # A link to nothing takes nothing in, and stops no launch.
    rm "$STATE/claude-profile-work"
    ln -s "$TESTDIR/not-mounted/login" "$STATE/claude-profile-work"
    cd "$PROJECT"
    launch --sandbox-runtime=apptainer
    assert_success
    assert_session
}

@test "session: a project or a mount that is replaced while the session starts is not mounted" {
    # By another session, in a directory above. The check that refuses a path
    # is made before the proxy is started, and Apptainer follows a link.
    mkdir -p "$TESTDIR/top/sub" "$TESTDIR/top/data" "$TESTDIR/elsewhere"
    cd "$TESTDIR/top/sub"
    FAKE_APPTAINER_PROXY_SWAP="$TESTDIR/top/sub
$TESTDIR/elsewhere" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'was replaced while the session was starting'
    refute_session
    proxy_is_gone
    no_session_left
    cd "$PROJECT"
    FAKE_APPTAINER_PROXY_SWAP="$TESTDIR/top/data
$TESTDIR/elsewhere" launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/top/data"
    assert_status 1
    assert_output_contains '--sandbox-ro: '
    assert_output_contains 'was replaced while the session was starting'
    refute_session
    no_session_left
}

@test "session: a link in the project to a file of a login's is refused as that file is" {
    # A file had only its directory resolved, so the link's own name was what
    # was judged, and Apptainer follows a link at a bind's source: a
    # profile's session was given the default login's credentials.
    echo secret > "$STATE/claude-config/.credentials.json"
    ln -s "$STATE/claude-config/.credentials.json" "$PROJECT/notes.txt"
    launch --sandbox-runtime=apptainer --sandbox-profile work --sandbox-ro "$STATE/claude-config/.credentials.json"
    assert_status 1
    assert_output_contains "--sandbox-ro: $STATE_P/claude-config/.credentials.json is inside "
    launch --sandbox-runtime=apptainer --sandbox-profile work --sandbox-ro ./notes.txt
    assert_status 1
    assert_output_contains "--sandbox-ro: $STATE_P/claude-config/.credentials.json is inside "
    refute_container
    # And one to a file that may be shared is mounted as that file.
    mkdir -p "$TESTDIR/data"; echo shared > "$TESTDIR/data/in.csv"
    ln -s "$TESTDIR/data/in.csv" "$PROJECT/in.csv"
    local d; d=$(cd "$TESTDIR/data" && pwd -P)
    launch --sandbox-runtime=apptainer --sandbox-ro ./in.csv
    assert_success
    session_has "$(mount_arg "$d/in.csv" "$d/in.csv" ro)"
    ! grep -q "source=$PROJECT_P/in.csv" "$TESTDIR/argv.$(session_n)" || fail_with "the link itself was bound"
}

@test "session: a file that is replaced by a link while the session starts is not mounted" {
    # The path is looked at again directly before the start. For a file that
    # look resolved the directory alone, and a link put at the file's own name
    # was the same path to it.
    mkdir -p "$TESTDIR/top" "$TESTDIR/elsewhere"
    echo shared > "$TESTDIR/top/in.csv"; echo other > "$TESTDIR/elsewhere/secret"
    FAKE_APPTAINER_PROXY_SWAP="$TESTDIR/top/in.csv
$TESTDIR/elsewhere/secret" launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/top/in.csv"
    assert_status 1
    assert_output_contains '--sandbox-ro: '
    assert_output_contains 'was replaced while the session was starting'
    refute_session
    no_session_left
}

@test "session: that refusal sees through a link to where the session's files are kept" {
    # Mount sources are physical paths. What they are compared with has to
    # be too, or a scratch directory reached through a link is not noticed:
    # on macOS every temporary directory is one.
    mkdir -p "$TESTDIR/real-scratch" "$TESTDIR/real-scratch/data"
    ln -s "$TESTDIR/real-scratch" "$TESTDIR/scratch-link"
    SANDBOX_SESSION_DIR="$TESTDIR/scratch-link" launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/real-scratch"
    assert_status 1
    assert_output_contains "where a session's own files are kept"
    refute_container
    # Beside it is fine.
    SANDBOX_SESSION_DIR="$TESTDIR/scratch-link" launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/real-scratch/data"
    assert_success
    assert_session
}

@test "session: with no setting, its files are kept under TMPDIR, which is where a scheduler wants a job's" {
    unset SANDBOX_SESSION_DIR
    mkdir -p "$TESTDIR/job"
    TMPDIR="$TESTDIR/job" launch --sandbox-runtime=apptainer
    assert_success
    local job; job=$(cd "$TESTDIR/job" && pwd)
    grep -qx -- "$job/agent-sandbox-$(id -u)/s\.[A-Za-z0-9._-]*\.d/home:/home/agent" "$TESTDIR/argv.$(session_n)" \
        || fail_with "the session's home is not under TMPDIR: $(grep ':/home/agent' "$TESTDIR/argv.$(session_n)")"
    [ -z "$(ls -A "$TESTDIR/job/agent-sandbox-$(id -u)")" ] || fail_with "left under TMPDIR: $(ls -A "$TESTDIR/job/agent-sandbox-$(id -u)")"
    TMPDIR="$TESTDIR/job" launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains "  session files       $job/agent-sandbox-$(id -u) ("
    # The setting still wins.
    SANDBOX_SESSION_DIR="$TESTDIR/sessions" TMPDIR="$TESTDIR/job" launch --sandbox-runtime=apptainer
    grep -q -- "$TESTDIR/sessions/agent-sandbox-$(id -u)/s\..*\.d/home:/home/agent" "$TESTDIR/argv.$(session_n)"
}

@test "session: a tmux pane keeps its files where the launch said, not where the tmux server's TMPDIR points" {
    unset SANDBOX_SESSION_DIR
    mkdir -p "$TESTDIR/job"
    # The server was started in a job that is over; its directory is gone.
    export FAKE_TMUX_SERVER_ENV="TMPDIR=$TESTDIR/yesterdays-job"
    TMPDIR="$TESTDIR/job" launch --sandbox-runtime=apptainer --sandbox-tmux-detached
    assert_success
    assert_session
    grep -q -- "$TESTDIR/job/agent-sandbox-$(id -u)/s\..*\.d/home:/home/agent" "$TESTDIR/argv.$(session_n)" \
        || fail_with "the pane did not keep its files in this launch's TMPDIR: $(grep ':/home/agent' "$TESTDIR/argv.$(session_n)")"
    # And a Docker launch hands a pane nothing of the kind.
    stage_docker
    : > "$FAKE_TMUX_LOG"
    TMPDIR="$TESTDIR/job" launch --sandbox-tmux-detached
    assert_success
    grep -q "SANDBOX_SESSION_DIR='' " "$FAKE_TMUX_LOG" || fail_with "a Docker pane was handed a session directory: $(cat "$FAKE_TMUX_LOG")"
}

@test "session: a session directory Apptainer cannot be given, or that is somebody else's, is refused" {
    mkdir -p "$TESTDIR/a:b"
    SANDBOX_SESSION_DIR="$TESTDIR/a:b" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'Apptainer cannot be given a path with a comma or a colon in it'
    SANDBOX_SESSION_DIR="$TESTDIR/nowhere" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'not a writable directory (SANDBOX_SESSION_DIR names another place)'
    mkdir -p "$TESTDIR/squat" "$TESTDIR/real"
    ln -s "$TESTDIR/real" "$TESTDIR/squat/agent-sandbox-$(id -u)"
    SANDBOX_SESSION_DIR="$TESTDIR/squat" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'exists and is not a directory of yours'
    refute_container
    # A file at the name is no directory either.
    mkdir -p "$TESTDIR/squat2"
    : > "$TESTDIR/squat2/agent-sandbox-$(id -u)"
    SANDBOX_SESSION_DIR="$TESTDIR/squat2" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'exists and is not a directory of yours'
    refute_container
    # One that is there and is one's own is used, and closed to others.
    mkdir -p "$TESTDIR/own/agent-sandbox-$(id -u)"
    chmod 755 "$TESTDIR/own/agent-sandbox-$(id -u)"
    SANDBOX_SESSION_DIR="$TESTDIR/own" launch --sandbox-runtime=apptainer
    assert_success
    assert_session
    [ "$(stat -c '%a' "$TESTDIR/own/agent-sandbox-$(id -u)" 2>/dev/null || stat -f '%Lp' "$TESTDIR/own/agent-sandbox-$(id -u)")" = 700 ] \
        || fail_with "the session directory was left open to others"
}

# ---------------------------------------------------------------------------
# The proxy's lifetime
# ---------------------------------------------------------------------------

@test "proxy: it is started with the three options it knows, the resolver's files, and no network option" {
    launch --sandbox-runtime=apptainer
    assert_success
    local n; n=$(proxy_n)
    [ "$(sed -n '1,6p' "$TESTDIR/argv.$n" | tr '\n' ' ')" = 'exec --containall --no-eval --no-privs --no-mount bind-paths,hostfs ' ] \
        || fail_with "the proxy does not start with the options every container has"
    proxy_has "$(mount_arg /etc/resolv.conf /etc/resolv.conf ro)"
    proxy_has "$(mount_arg /etc/hosts /etc/hosts ro)"
    grep -qx -- 'type=bind,"source=.*/rt/sock","destination=/egress"' "$TESTDIR/argv.$n" || fail_with "the proxy's socket directory is not bound writable"
    grep -qx -- 'type=bind,"source=.*/rt/life.fifo","destination=/egress-life"' "$TESTDIR/argv.$n" || fail_with "the lifeline is not bound"
    [ "$(tail -n 6 "$TESTDIR/argv.$n" | tr '\n' ' ')" = 'node /opt/agent-sandbox/egress-proxy.js --socket /egress/e.sock --lifeline /egress-life ' ] \
        || fail_with "the proxy is not started as its contract says: $(tail -n 6 "$TESTDIR/argv.$n" | tr '\n' ' ')"
    # On the host's network: that is what it is for.
    proxy_lacks --net
    proxy_lacks --network=none
    proxy_has --security
}

@test "proxy: one that does not start refuses the launch, shows what it said, and starts no session" {
    FAKE_APPTAINER_PROXY_RC=70 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "sandbox: the session's proxy did not start, and a session is not started without its network:"
    assert_output_contains 'sandbox:   egress-proxy: failing on purpose'
    refute_session
    no_session_left
}

@test "proxy: where the session directory takes no socket, the runtime directory is tried, then the state directory" {
    export XDG_RUNTIME_DIR="$TESTDIR/run"
    mkdir -p "$XDG_RUNTIME_DIR"
    FAKE_APPTAINER_PROXY_NO_SOCKET="$SANDBOX_SESSION_DIR" launch --sandbox-runtime=apptainer
    assert_success
    assert_session
    grep -q "\"source=$XDG_RUNTIME_DIR/agent-sandbox/s\\.[A-Za-z0-9._-]*/sock\",\"destination=/egress\",ro" "$TESTDIR/argv.$(session_n)" \
        || fail_with "the socket was not moved to the runtime directory"
    [ -z "$(ls -A "$XDG_RUNTIME_DIR/agent-sandbox" 2>/dev/null)" ] || fail_with "left in the runtime directory: $(ls -A "$XDG_RUNTIME_DIR/agent-sandbox")"
    unset XDG_RUNTIME_DIR
    FAKE_APPTAINER_PROXY_NO_SOCKET="$SANDBOX_SESSION_DIR" launch --sandbox-runtime=apptainer
    assert_success
    grep -q "\"source=$STATE/run/s\\.[A-Za-z0-9._-]*/sock\",\"destination=/egress\",ro" "$TESTDIR/argv.$(session_n)" \
        || fail_with "the socket was not moved to the state directory"
    [ -z "$(ls -A "$STATE/run" 2>/dev/null)" ] || fail_with "left in the state directory: $(ls -A "$STATE/run")"
    no_session_left
}

@test "proxy: a launcher that is stopped ends its session, its proxy and its directory" {
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! i=0 session
    while [ ! -s "$TESTDIR/session.pid" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$TESTDIR/session.pid" ] || fail_with "no session came up: $(cat "$TESTDIR/out")"
    session=$(cat "$TESTDIR/session.pid")
    kill -TERM "$launcher"
    i=0
    while kill -0 "$launcher" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    ! kill -0 "$launcher" 2>/dev/null || fail_with "the launcher is still running 10 s after SIGTERM"
    ! kill -0 "$session" 2>/dev/null || fail_with "the session outlived its launcher"
    proxy_is_gone
    no_session_left
}

@test "proxy: a session whose launcher is stopped is asked to end before it is made to" {
    # SIGTERM first: a session that is only ever killed outright gets no
    # chance to save what it was doing.
    linux_only
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid" FAKE_APPTAINER_SESSION_ASKED="$TESTDIR/asked"
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$!
    wait_for "$TESTDIR/session.pid"
    kill -TERM "$launcher"
    gone "$launcher" || fail_with "the launcher is still running 10 s after SIGTERM"
    gone "$(cat "$TESTDIR/session.pid")" || fail_with "the session outlived its launcher"
    [ "$(cat "$TESTDIR/asked" 2>/dev/null)" = asked ] || fail_with "the session was ended without having been asked to"
}

@test "proxy: a session that ignores SIGTERM is ended all the same when its launcher is stopped" {
    export FAKE_APPTAINER_SESSION_SLEEP=60 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid" FAKE_APPTAINER_SESSION_STUBBORN=1
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$!
    wait_for "$TESTDIR/session.pid"
    kill -TERM "$launcher"
    gone "$launcher" || fail_with "the launcher is still running 10 s after SIGTERM"
    ! kill -0 "$(cat "$TESTDIR/session.pid")" 2>/dev/null || fail_with "the session outlived its launcher"
    no_session_left
}

@test "proxy: a launcher that is killed takes its session with it when its input is a pipe that stays open" {
    linux_only
    # What copies the caller's input to the session holds the lifeline and
    # the locks unless it lets go of them, and with a pipe that never ends it
    # never goes: the session outlived a killed launcher for as long as the
    # caller's pipe stayed open. The other tests of a killed launcher give it
    # a file or nothing to read, and the copier has gone by then.
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    mkfifo "$TESTDIR/feed"
    # Held open for writing here, so that the copier never sees its end.
    exec 4<> "$TESTDIR/feed"
    bash -c "exec bash '$LAUNCH' --sandbox-runtime=apptainer > /dev/null 2>&1" < "$TESTDIR/feed" 3>&- 4>&- &
    local launcher=$! i=0
    wait_for "$TESTDIR/session.pid"
    kill -KILL "$launcher"
    gone "$(cat "$TESTDIR/session.pid")" || { exec 4>&-; fail_with "the session outlived its launcher"; }
    exec 4>&-
    while [ -n "$(ls -A "$BASE")" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    no_session_left
}

@test "proxy: a launcher that is killed outright takes its session, its proxy and its directory with it" {
    linux_only
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! i=0
    while [ ! -s "$TESTDIR/session.pid" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$TESTDIR/session.pid" ] || fail_with "no session came up: $(cat "$TESTDIR/out")"
    kill -KILL "$launcher"
    # The launcher cleaned up nothing. What waits for it to be gone did.
    proxy_is_gone
    gone "$(cat "$TESTDIR/session.pid")" || fail_with "the session outlived its launcher"
    i=0
    while [ -n "$(ls -A "$BASE")" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    no_session_left
}

@test "proxy: a launcher whose whole process group is killed outright still takes its session with it" {
    # What waits for the launcher to be gone was in the launcher's own
    # process group, and what kills a launcher outright often kills the
    # group: `timeout -s KILL`, `kill -9 %1`, a scheduler. The session, which
    # is in a session of its own, went on with nobody to end it.
    linux_only
    command -v setsid >/dev/null 2>&1 || skip "no setsid here"
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    setsid bash -c "echo \$\$ > '$TESTDIR/group.pid'; exec bash '$LAUNCH' --sandbox-runtime=apptainer" > "$TESTDIR/out" 2>&1 3>&- < /dev/null &
    local i=0
    wait_for "$TESTDIR/session.pid"
    kill -KILL -- "-$(cat "$TESTDIR/group.pid")"
    gone "$(cat "$TESTDIR/session.pid")" || fail_with "the session outlived a launcher whose group was killed"
    proxy_is_gone
    while [ -n "$(ls -A "$BASE")" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    no_session_left
}

@test "proxy: ending a session ends what its first process started too, though that will not go when asked" {
    # On the Apptainer this was measured on, the container goes with its
    # first process. This is for one where it does not.
    linux_only
    export FAKE_APPTAINER_SESSION_SLEEP=60 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid" FAKE_APPTAINER_SESSION_STUBBORN=1
    export FAKE_APPTAINER_SESSION_CHILD_PIDFILE="$TESTDIR/child.pid"
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$!
    wait_for "$TESTDIR/session.pid"; wait_for "$TESTDIR/child.pid"
    kill -TERM "$launcher"
    gone "$launcher" || fail_with "the launcher is still running 10 s after SIGTERM"
    gone "$(cat "$TESTDIR/child.pid")" 20 || { kill -KILL "$(cat "$TESTDIR/child.pid")"; fail_with "what the session's first process had started was left running"; }
    no_session_left
}

@test "proxy: one that does not leave when its lifeline closes is ended by the launcher" {
    export FAKE_APPTAINER_PROXY_STAYS=1
    local began=$SECONDS
    launch --sandbox-runtime=apptainer
    assert_success
    # Ended, and not waited for: the stand-in would have gone by itself after
    # half a minute.
    [ "$((SECONDS - began))" -lt 15 ] || fail_with "the launcher waited $((SECONDS - began)) s for a proxy that was not leaving"
    proxy_is_gone
    no_session_left
}

@test "session: what a session left in its home that its owner cannot write to is removed all the same" {
    # Go's module cache is read-only on purpose, and cargo's registry too.
    # Left where it was, the directory of every session that had used one
    # stayed, and no later launch could sweep it either.
    FAKE_APPTAINER_SESSION_LEAVE_RO=1 launch --sandbox-runtime=apptainer
    assert_success
    no_session_left
}

@test "session: an interrupt reaches a session that had stopped itself, when it has no terminal" {
    # It is passed on to the session's group, and a stopped process takes no
    # signal until it is set going: without that the launch hung.
    linux_only
    command -v setsid >/dev/null 2>&1 || skip "no setsid here"
    # A command started in the background by a script has the interrupt
    # switched off, for good: it is switched back on for this one.
    env --default-signal=INT true 2>/dev/null || skip "this env cannot give a signal back its default"
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid" FAKE_APPTAINER_SESSION_STOP=1
    # In a process group of its own, as at a terminal, and the interrupt to
    # the whole group, as Ctrl-C is: the launcher's own shells are several.
    setsid env --default-signal=INT,QUIT bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- < /dev/null &
    local launcher=$! i=0
    wait_for "$TESTDIR/session.pid"
    while [ "$i" -lt 50 ] && ! grep -q '^State:[[:space:]]*T' "/proc/$(cat "$TESTDIR/session.pid")/status" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
    grep -q '^State:[[:space:]]*T' "/proc/$(cat "$TESTDIR/session.pid")/status" || fail_with "the session did not stop; the test proves nothing"
    [ "$(ps -o pgid= -p "$launcher" | tr -d ' ')" = "$launcher" ] || fail_with "the launcher is not in a group of its own; the test would interrupt itself"
    kill -INT -- "-$launcher"
    gone "$launcher" 50 || { kill -KILL "$launcher" "$(cat "$TESTDIR/session.pid")"; fail_with "the launcher was still waiting for a stopped session 5 s after the interrupt"; }
    no_session_left
}

@test "session: SANDBOX_SESSION_DIR has to be an absolute path, and nothing is made for one that is not" {
    SANDBOX_SESSION_DIR=../relative launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'SANDBOX_SESSION_DIR has to be an absolute path, and is "../relative"'
    refute_container
    [ ! -e "$TESTDIR/relative" ] || fail_with "a directory was made at the relative path"
    SANDBOX_SESSION_DIR=sessions launch --sandbox-runtime=apptainer --sandbox-list-profiles
    assert_status 1
    assert_output_contains 'SANDBOX_SESSION_DIR has to be an absolute path'
    [ ! -e "$PROJECT/sessions" ] || fail_with "a directory was made in the project"
}

@test "session: a launch whose output the caller closed is started, and not on a descriptor of nothing" {
    # `>&-`: the plumbing that puts a pipe in front of the errors failed on
    # the closed output before any session was started.
    linux_only
    local rc=0
    bash "$LAUNCH" --sandbox-runtime=apptainer >&- 2> "$TESTDIR/err" < /dev/null || rc=$?
    [ "$rc" -eq 0 ] || fail_with "status $rc: $(cat "$TESTDIR/err")"
    split_invocations
    assert_session
    ! grep -q 'Bad file descriptor' "$TESTDIR/err" || fail_with "it said: $(cat "$TESTDIR/err")"
    rc=0
    bash "$LAUNCH" --sandbox-runtime=apptainer >&- 2>&- <&- || rc=$?
    [ "$rc" -eq 0 ] || fail_with "with all three closed: status $rc"
    no_session_left
}

@test "proxy: a launcher killed while something of its own runs takes that with it too" {
    linux_only
    # Codex's install, in a container of its own before there is a session.
    stage codex
    export FAKE_APPTAINER_NPM_SLEEP=30 FAKE_APPTAINER_NPM_PIDFILE="$TESTDIR/npm.pid"
    bash "$CODEX" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! i=0
    wait_for "$TESTDIR/npm.pid"
    kill -KILL "$launcher"
    gone "$(cat "$TESTDIR/npm.pid")" || fail_with "the install outlived its launcher"
    proxy_is_gone
    while [ -n "$(ls -A "$BASE")" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    no_session_left
}

@test "proxy: a launcher killed while a login is asked who it is, or while doctor tries the proxy, takes that with it" {
    linux_only
    # Each is asked inside a command substitution, which is a shell of its
    # own with the lifeline open: unless it lets go, nobody hears that the
    # launcher has gone until the answer comes.
    export FAKE_APPTAINER_ASK_SLEEP=30 FAKE_APPTAINER_ASK_PIDFILE="$TESTDIR/ask.pid"
    local how launcher i
    for how in --sandbox-list-profiles --sandbox-doctor; do
        rm -f "$TESTDIR/ask.pid"
        bash "$LAUNCH" --sandbox-runtime=apptainer "$how" > "$TESTDIR/out" 2>&1 3>&- &
        launcher=$!
        wait_for "$TESTDIR/ask.pid"
        kill -KILL "$launcher"
        gone "$(cat "$TESTDIR/ask.pid")" || fail_with "with $how what was being asked outlived its launcher"
        proxy_is_gone
        i=0
        while [ -n "$(ls -A "$BASE")" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        no_session_left
    done
}

@test "codex: the registry is asked for the newest Codex without the lifeline and the locks" {
    stage codex
    mkdir -p "$TESTDIR/bin"
    cat > "$TESTDIR/bin/curl" <<EOF
#!/usr/bin/env bash
open=''
for n in 3 4 5 6 7 8 9; do if ( : >&"\$n" ) 2>/dev/null; then open="\$open \$n"; fi; done
printf 'curl open:%s\n' "\$open" >> "$TESTDIR/host.fds"
exec "$REPO_ROOT/tests/fixtures/fakebin/curl" "\$@"
EOF
    chmod 755 "$TESTDIR/bin/curl"
    forget
    PATH="$TESTDIR/bin:$PATH" run bash "$CODEX" --sandbox-runtime=apptainer
    assert_success
    [ -s "$TESTDIR/host.fds" ] || fail_with "curl was never asked; the test proves nothing"
    # 6 is the login's lock, 8 the session's, 9 the lifeline.
    ! grep -E -q ' (6|8|9)( |$)' "$TESTDIR/host.fds" \
        || fail_with "open in curl: $(sort -u "$TESTDIR/host.fds" | tr '\n' ';')"
}

@test "codex: the wait for another install's lock is without the lifeline and the session's locks" {
    # flock is a process: for as long as it waits it held them open after a
    # launcher that had been killed.
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    stage codex
    mkdir -p "$TESTDIR/bin"
    local real; real=$(command -v flock)
    cat > "$TESTDIR/bin/flock" <<EOF
#!/usr/bin/env bash
if [ "\$1" = -w ]; then
    open=''
    for n in 6 8 9; do if ( : >&"\$n" ) 2>/dev/null; then open="\$open \$n"; fi; done
    printf 'flock open:%s\n' "\$open" >> "$TESTDIR/host.fds"
fi
exec "$real" "\$@"
EOF
    chmod 755 "$TESTDIR/bin/flock"
    forget
    PATH="$TESTDIR/bin:$PATH" run bash "$CODEX" --sandbox-runtime=apptainer
    assert_success
    [ -s "$TESTDIR/host.fds" ] || fail_with "the wait was never made; the test proves nothing"
    [ "$(sort -u "$TESTDIR/host.fds")" = 'flock open:' ] || fail_with "open while it waits: $(sort -u "$TESTDIR/host.fds")"
}

@test "proxy: a launcher that is killed takes its session with it wherever its input and output go" {
    linux_only
    # Each of these is a pipeline, and each part of one a shell that would
    # keep the launcher's lifeline open after it: nobody would see it had gone.
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    local how launcher i
    echo in > "$TESTDIR/in"
    for how in "< '$TESTDIR/in' > '$TESTDIR/out' 2> '$TESTDIR/err'" "> '$TESTDIR/out' 2>&1" \
               "> '$TESTDIR/out' 2> /dev/null" "2> '$TESTDIR/out' > /dev/null"; do
        rm -f "$TESTDIR/session.pid"
        bash -c "exec bash '$LAUNCH' --sandbox-runtime=apptainer $how" 3>&- &
        launcher=$!
        wait_for "$TESTDIR/session.pid"
        kill -KILL "$launcher"
        gone "$(cat "$TESTDIR/session.pid")" || fail_with "with $how the session outlived its launcher"
        i=0
        while [ -n "$(ls -A "$BASE")" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        no_session_left
    done
}

@test "proxy: what a killed launcher was only starting is ended too" {
    # The shell that is to be the session writes its process ID down first.
    # Here it does so when the launcher is already gone and has been noticed.
    linux_only
    mkdir -p "$TESTDIR/s.d/rt"; : > "$TESTDIR/s"; mkfifo "$TESTDIR/s.d/rt/life.fifo"
    cat > "$TESTDIR/dying" <<EOF
. "$REPO_ROOT/src/lib/shared.sh"; . "$REPO_ROOT/src/assets/launcher-common.sh"; . "$REPO_ROOT/src/assets/launcher-apptainer.sh"
AGENT=claude; APT_LOCK="$TESTDIR/s"; APT_SESS="$TESTDIR/s.d"; APT_RT="$TESTDIR/s.d/rt"
exec 9<> "\$APT_RT/life.fifo"
apptainer_watch
( exec 9>&-; sleep 0.3; sh -c 'echo "\$PPID"' > "\$APT_SESS/session.pid"; cp "\$APT_SESS/session.pid" "$TESTDIR/late.pid"; exec sleep 60 ) &
kill -KILL \$\$
EOF
    bash "$TESTDIR/dying" > /dev/null 2>&1 3>&- || true
    wait_for "$TESTDIR/late.pid"
    gone "$(cat "$TESTDIR/late.pid")" 60 || fail_with "it was started and nobody ended it"
    local i=0
    while [ -e "$TESTDIR/s" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    [ ! -e "$TESTDIR/s.d" ] || fail_with "its directory is still there"
}

@test "proxy: what waits for the launcher to be gone is not ended by the signals that end the launcher" {
    # A terminal that hangs up signals everything on it. The watcher is all
    # that is left when the launcher has been killed outright.
    linux_only
    export FAKE_APPTAINER_SESSION_SLEEP=30 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! i=0 p watcher=''
    wait_for "$TESTDIR/session.pid"
    for p in $(pgrep -P "$launcher"); do
        case "$(readlink "/proc/$p/fd/5" 2>/dev/null)" in */life.fifo) watcher=$p ;; esac
    done
    [ -n "$watcher" ] || fail_with "no child of the launcher is waiting on the lifeline"
    kill -HUP "$watcher"; kill -TERM "$watcher"; kill -INT "$watcher"; kill -QUIT "$watcher"
    sleep 0.3
    kill -0 "$watcher" 2>/dev/null || fail_with "the watcher was ended by a signal"
    kill -KILL "$launcher"
    proxy_is_gone
    gone "$(cat "$TESTDIR/session.pid")" || fail_with "the session outlived its launcher"
    while [ -n "$(ls -A "$BASE")" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    no_session_left
}

@test "proxy: a second signal while the launcher cleans up does not cut the cleaning short" {
    # A terminal that closes sends SIGTERM and then SIGHUP. With nothing else
    # left to do it (the watcher is killed here first), the launcher's own
    # cleanup has to get to its end: the session ended, its directory gone.
    linux_only
    export FAKE_APPTAINER_SESSION_SLEEP=60 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid" FAKE_APPTAINER_SESSION_STUBBORN=1
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! i=0 p watcher=''
    wait_for "$TESTDIR/session.pid"
    for p in $(pgrep -P "$launcher"); do
        case "$(readlink "/proc/$p/fd/5" 2>/dev/null)" in */life.fifo) watcher=$p ;; esac
    done
    [ -n "$watcher" ] || fail_with "no child of the launcher is waiting on the lifeline"
    kill -KILL "$watcher"
    kill -TERM "$launcher"
    # The session ignores SIGTERM, so the cleanup is still waiting for it.
    sleep 0.5
    kill -0 "$launcher" 2>/dev/null || fail_with "the launcher had finished already; the second signal proves nothing"
    kill -HUP "$launcher" 2>/dev/null || true
    kill -INT "$launcher" 2>/dev/null || true
    gone "$launcher" || fail_with "the launcher is still running 10 s after SIGTERM"
    ! kill -0 "$(cat "$TESTDIR/session.pid")" 2>/dev/null || fail_with "the session outlived its launcher"
    proxy_is_gone
    no_session_left
}

@test "terminal: an interrupt sent to the launcher itself does not end it under a session at a terminal" {
    # Ctrl-C is the session's. A launcher that died of one took the proxy and
    # the session's home away from a session that had carried on.
    linux_only
    export FAKE_APPTAINER_SESSION_SLEEP=3 FAKE_APPTAINER_SESSION_RC=7 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    (
        i=0
        while [ ! -s "$TESTDIR/session.pid" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
        sleep 0.3
        kill -INT "$(cat "$TESTDIR/launcher.pid")" 2>/dev/null
        kill -QUIT "$(cat "$TESTDIR/launcher.pid")" 2>/dev/null
        : > "$TESTDIR/sent"
    ) 3>&- &
    at_terminal "echo \$\$ > '$TESTDIR/launcher.pid'; exec bash '$LAUNCH' --sandbox-runtime=apptainer"
    [ -e "$TESTDIR/sent" ] || fail_with "the session was over before the interrupt was sent; the test proves nothing"
    assert_status 7
    no_session_left
}

@test "terminal: what made the session's terminal is ended with the launcher, though it will not go when asked" {
    linux_only
    script --version 2>/dev/null | grep -q util-linux || skip "no util-linux script here to lend a terminal"
    # A stand-in for script that starts nothing and ignores being asked to go.
    mkdir -p "$TESTDIR/bin"
    cat > "$TESTDIR/bin/script" <<EOF
#!/usr/bin/env bash
trap '' TERM HUP INT
echo "\$\$" > "$TESTDIR/standin.pid"
i=0
while [ "\$i" -lt 600 ]; do sleep 0.1; i=\$((i + 1)); done
EOF
    chmod 755 "$TESTDIR/bin/script"
    local real; real=$(command -v script)
    "$real" -qec "echo \$\$ > '$TESTDIR/launcher.pid'; PATH='$TESTDIR/bin':\"\$PATH\" exec bash '$LAUNCH' --sandbox-runtime=apptainer" /dev/null > "$TESTDIR/out" 2>&1 3>&- &
    wait_for "$TESTDIR/standin.pid"
    kill -TERM "$(cat "$TESTDIR/launcher.pid")"
    gone "$(cat "$TESTDIR/launcher.pid")" || fail_with "the launcher is still running 10 s after SIGTERM"
    gone "$(cat "$TESTDIR/standin.pid")" 20 || { kill -KILL "$(cat "$TESTDIR/standin.pid")"; fail_with "what holds the user's terminal outlived the launcher"; }
    no_session_left
}

@test "session: a shell function the caller exported does not reach apptainer" {
    # They travel in the environment too. A module system's `module` does.
    cat > "$TESTDIR/with-function" <<EOF
module() { echo from-the-host; }
export -f module
FAKE_APPTAINER_RAWENV="$TESTDIR/raw" exec bash "$LAUNCH" --sandbox-runtime=apptainer
EOF
    run bash "$TESTDIR/with-function"
    assert_success
    # The check on the check: the launcher itself was started with it.
    grep -q '^--version .*BASH_FUNC_module' "$TESTDIR/raw" || fail_with "the stand-in never saw the function: $(cut -c1-200 "$TESTDIR/raw")"
    ! grep -E '^(run|exec) .*BASH_FUNC_module' "$TESTDIR/raw" || fail_with "a container was started with the caller's function"
}

@test "proxy: a lock file that is swept in the moment before it is locked is not taken for a lock" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    # A stand-in for flock that plays the other launch's sweep, once: the
    # newest lock file goes, and then the lock is taken on what is left.
    mkdir -p "$TESTDIR/bin"
    local real; real=$(command -v flock)
    cat > "$TESTDIR/bin/flock" <<EOF
#!/usr/bin/env bash
if [ "\$*" = '-n 8' ]; then
    echo asked >> "$TESTDIR/flock.log"
    if [ "\$(wc -l < "$TESTDIR/flock.log")" -eq 1 ]; then
        newest=\$(ls -t "$BASE"/s.* 2>/dev/null | head -1)
        echo "\$newest" > "$TESTDIR/swept"
        command rm -f "\$newest"
    fi
fi
exec "$real" "\$@"
EOF
    chmod 755 "$TESTDIR/bin/flock"
    PATH="$TESTDIR/bin:$PATH" launch --sandbox-runtime=apptainer
    assert_success
    [ -s "$TESTDIR/swept" ] || fail_with "the stand-in swept nothing; the test proves nothing"
    [ "$(wc -l < "$TESTDIR/flock.log")" -eq 2 ] || fail_with "the launcher went on with a lock on a file that was gone (asked $(wc -l < "$TESTDIR/flock.log") time)"
    # The session ran in the directory of the second lock, not the first.
    ! grep -qF -- "$(cat "$TESTDIR/swept").d/" "$TESTDIR/argv.$(session_n)" || fail_with "the session was given the directory of the lock that was swept"
    no_session_left
}

@test "logins: a login that is being deleted, or has just been, is not started under" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    launch --sandbox-runtime=apptainer
    assert_success
    # Somebody holds it whole: --sandbox-delete-profile, asking its question.
    ( exec 6<> "$STATE/locks/claude-config"; flock -n 6 || exit 1; echo held > "$TESTDIR/held"; sleep 5 ) 3>&- &
    wait_for "$TESTDIR/held"
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "this login is being deleted: $STATE_P/claude-config"
    refute_session
    no_session_left
    wait
    # And one that went between the look at it and the lock on it: the lock
    # is taken on nothing.
    mkdir -p "$TESTDIR/bin"
    local real; real=$(command -v flock)
    cat > "$TESTDIR/bin/flock" <<EOF
#!/usr/bin/env bash
if [ "\$*" = '-s -n 6' ]; then mv "$STATE/claude-config" "$TESTDIR/deleted"; fi
exec "$real" "\$@"
EOF
    chmod 755 "$TESTDIR/bin/flock"
    PATH="$TESTDIR/bin:$PATH" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "this login has just been deleted: $STATE_P/claude-config"
    refute_session
    no_session_left
}

@test "logins: a link put where a shared directory belongs while the session is starting is not mounted" {
    # They are looked at when the launch begins, and again directly before the
    # binds are written: the proxy takes a moment to start, and Codex's
    # install a minute.
    mkdir -p "$TESTDIR/elsewhere"
    launch --sandbox-runtime=apptainer
    assert_success
    FAKE_APPTAINER_PROXY_SWAP="$STATE/claude-shared/plans
$TESTDIR/elsewhere" launch --sandbox-runtime=apptainer
    assert_status 1
    refute_session
    ! grep -q "source=$TESTDIR/elsewhere" "$FAKE_APPTAINER_ARGV" || fail_with "what the link named was bound"
    no_session_left
}

@test "proxy: a session directory that could not be removed keeps its lock file, and the next launch removes both" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    # The lock file is how a later launch finds a directory to sweep. Removed
    # while the directory stayed, nothing ever tried again.
    mkdir -p "$TESTDIR/bin"
    local real; real=$(command -v rm)
    cat > "$TESTDIR/bin/rm" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in "$BASE"/s.*.d) echo refused >> "$TESTDIR/rm.log"; exit 1 ;; esac
done
exec "$real" "\$@"
EOF
    chmod 755 "$TESTDIR/bin/rm"
    PATH="$TESTDIR/bin:$PATH" launch --sandbox-runtime=apptainer
    assert_success
    [ -s "$TESTDIR/rm.log" ] || fail_with "the stand-in never refused; the test proves nothing"
    local left; left=$(ls "$BASE" | grep -c '\.d$' || true)
    [ "$left" -eq 1 ] || fail_with "expected the directory to be left: $(ls -A "$BASE")"
    [ "$(ls "$BASE" | grep -c -v '\.d$' || true)" -eq 1 ] || fail_with "its lock file went, so nothing will find it again: $(ls -A "$BASE")"
    # With a working rm, the next launch sweeps it.
    launch --sandbox-runtime=apptainer
    assert_success
    no_session_left
}

@test "session: a directory for sessions' files that is already there and open to others is closed" {
    mkdir -p "$BASE"
    chmod 755 "$BASE"
    export FAKE_APPTAINER_SESSION_SLEEP=3 FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$!
    wait_for "$TESTDIR/session.pid"
    local mode; mode=$(stat -c '%a' "$BASE" 2>/dev/null || stat -f '%Lp' "$BASE")
    kill -TERM "$launcher"; gone "$launcher"
    [ "$mode" = 700 ] || fail_with "a session's home was kept in a directory of mode $mode"
}

@test "session: a directory for sessions' files on a filesystem mounted noexec is said, by a launch and by doctor" {
    # A session's home and /tmp are directories there: nothing that npm or
    # cargo installs under the home could be run, and nothing said why. A
    # noexec /tmp is ordinary hardening on a shared machine.
    local info="$TESTDIR/mountinfo" parent
    parent=$(cd "$SANDBOX_SESSION_DIR" && pwd -P)
    {
        cat "$SANDBOX_FAKE_MOUNTINFO"
        printf '60 28 0:50 / %s rw,nosuid,nodev,noexec,relatime shared:40 - tmpfs tmpfs rw\n' "$parent"
    } > "$info"
    SANDBOX_FAKE_MOUNTINFO="$info" launch --sandbox-runtime=apptainer
    assert_success
    assert_output_contains "sandbox: $SANDBOX_SESSION_DIR is on a filesystem mounted noexec: nothing in a session's home or /tmp can be run"
    assert_output_contains 'sandbox:   SANDBOX_SESSION_DIR names another directory, on a local disk.'
    [ -n "$(session_n)" ] || fail_with "the session was not started"
    SANDBOX_FAKE_MOUNTINFO="$info" launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains "                      $SANDBOX_SESSION_DIR is on a filesystem mounted noexec"
    # A mount of that kind somewhere else, and one above that a nearer mount
    # hides, say nothing.
    {
        cat "$SANDBOX_FAKE_MOUNTINFO"
        # The nearer one is listed first: it is the deepest mount that
        # decides, not the last in the list.
        printf '61 60 0:51 / %s rw,relatime shared:41 - tmpfs tmpfs rw\n' "$parent"
        printf '60 28 0:50 / %s rw,noexec shared:40 - tmpfs tmpfs rw\n' "${parent%/*}"
        printf '62 28 0:52 / %s-other rw,noexec shared:42 - tmpfs tmpfs rw\n' "$parent"
    } > "$info"
    SANDBOX_FAKE_MOUNTINFO="$info" launch --sandbox-runtime=apptainer
    assert_success
    refute_output_contains 'noexec'
    launch --sandbox-runtime=apptainer
    refute_output_contains 'noexec'
}

@test "session: a directory for sessions' files on a filesystem without locks is refused with its reason, and nothing is left there" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    # Any failure of flock was taken for "a sweep has it": five tries, then
    # "cannot create a session directory", with no word of why and five lock
    # files left that no sweep could take either.
    mkdir -p "$TESTDIR/bin"
    cat > "$TESTDIR/bin/flock" <<'EOF'
#!/usr/bin/env bash
echo "flock: 8: Function not implemented" >&2
exit 65
EOF
    chmod 755 "$TESTDIR/bin/flock"
    PATH="$TESTDIR/bin:$PATH" launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains "is on a filesystem that gives no file locks (flock ended 65)"
    assert_output_contains 'SANDBOX_SESSION_DIR names another directory, on a local disk.'
    refute_session
    [ -z "$(ls -A "$BASE" 2>/dev/null)" ] || fail_with "left in $BASE: $(ls -A "$BASE")"
}

@test "session: a login reached through a link is judged by the directory, not by the link" {
    # A link has every bit set in its own mode: read without following it, a
    # private login kept elsewhere was "open to other users (mode 777)" at
    # every launch, and doctor ended non-zero for it.
    mkdir -p "$TESTDIR/elsewhere"
    mv "$STATE/claude-config" "$TESTDIR/elsewhere/login"
    chmod 700 "$TESTDIR/elsewhere/login"
    ln -s "$TESTDIR/elsewhere/login" "$STATE/claude-config"
    launch --sandbox-runtime=apptainer
    assert_success
    refute_output_contains 'open to other users'
    launch --sandbox-runtime=apptainer --sandbox-doctor
    refute_output_contains 'OPEN TO OTHER USERS'
    refute_output_contains 'mode 777'
}

@test "proxy: a session that is running is not swept by another launch" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    export FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    FAKE_APPTAINER_SESSION_SLEEP=30 bash "$LAUNCH" --sandbox-runtime=apptainer > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! i=0 first
    while [ ! -s "$TESTDIR/session.pid" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$TESTDIR/session.pid" ] || fail_with "no session came up: $(cat "$TESTDIR/out")"
    first=$(ls "$BASE" | grep '\.d$')
    unset FAKE_APPTAINER_SESSION_PIDFILE
    launch --sandbox-runtime=apptainer
    assert_success
    [ -d "$BASE/$first/home" ] || fail_with "a second launch removed the first one's session"
    kill -TERM "$launcher"
    i=0
    while kill -0 "$launcher" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    no_session_left
}

@test "proxy: what a killed launcher of this machine left is swept, and another machine's is not looked at" {
    command -v flock >/dev/null 2>&1 || skip "no flock here: a directory is never swept on a guess"
    local host mine theirs
    host=$(uname -n | tr -c 'A-Za-z0-9._-' '_' | cut -c1-64)
    mkdir -p "$BASE"
    mine="$BASE/s.$host.AAAAAAAA"; theirs="$BASE/s.another-node.BBBBBBBB"
    # Neither is locked: on this machine that is a launcher that is gone. On
    # a filesystem two nodes share it may be a lock this node cannot see.
    : > "$mine"; mkdir -p "$mine.d/home/.cargo"; chmod 500 "$mine.d/home/.cargo"
    : > "$theirs"; mkdir -p "$theirs.d/home"
    launch --sandbox-runtime=apptainer
    assert_success
    [ ! -e "$mine" ] && [ ! -e "$mine.d" ] || fail_with "this machine's stale session was not swept"
    [ -d "$theirs.d/home" ] && [ -f "$theirs" ] || fail_with "another machine's session was swept"
    # The session's own names carry this machine's too.
    grep -q -- "$BASE/s\.$host\.[A-Za-z0-9]*\.d/work" "$TESTDIR/argv.$(session_n)" || fail_with "the session directory is not named for this machine"
}

# ---------------------------------------------------------------------------
# Logins
# ---------------------------------------------------------------------------

@test "profile: a new one is announced and made private, and gets the four shared directories, never the default login whole" {
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_success
    assert_output_contains 'sandbox: profile work is new: it starts with no login and no settings of its own'
    assert_output_contains 'remove it with: claude-sandbox --sandbox-runtime=apptainer --sandbox-delete-profile work'
    assert_file_mode 700 "$STATE/claude-profile-work"
    session_has "$(mount_arg "$STATE/claude-profile-work" /home/agent/.claude)"
    session_has "$(mount_arg "$STATE/claude-local" /home/agent/.local)"
    local dir
    for dir in projects file-history plans paste-cache; do
        session_has "$(mount_arg "$STATE/claude-shared/$dir" "/home/agent/.claude/$dir")"
        [ -d "$STATE/claude-shared/$dir" ] || fail_with "the shared $dir was not made"
    done
    assert_file_mode 700 "$STATE/claude-shared"
    # The default login's directory holds its credentials. No bind of this
    # session has it as a source, or anything in it.
    ! grep -qF "\"source=$STATE/claude-config" "$TESTDIR/argv.$(session_n)" \
        || fail_with "the default login's directory, or something in it, is bound into a profile's session"
    # The shared directories land on top of the profile's own.
    local at_login at_shared
    at_login=$(session_destinations | grep -nx /home/agent/.claude | cut -d: -f1)
    at_shared=$(session_destinations | grep -nx /home/agent/.claude/projects | cut -d: -f1)
    [ "$at_login" -lt "$at_shared" ]
}

@test "profile: one that exists is named, the default login gets the same four directories, and a bad name is refused" {
    mkdir -p "$STATE/claude-profile-work"
    launch --sandbox-runtime=apptainer --sandbox-profile=work
    assert_success
    assert_output_contains 'sandbox: profile work'
    refute_output_contains 'is new'
    SANDBOX_PROFILE=work launch --sandbox-runtime=apptainer --sandbox-profile default
    assert_success
    session_has "$(mount_arg "$STATE/claude-config" /home/agent/.claude)"
    local dir
    for dir in projects file-history plans paste-cache; do
        session_has "$(mount_arg "$STATE/claude-shared/$dir" "/home/agent/.claude/$dir")"
        # And somewhere for each to land, in the login's own directory.
        [ -d "$STATE/claude-config/$dir" ] || fail_with "no $dir in the login for the shared one to be mounted on"
    done
    launch --sandbox-runtime=apptainer --sandbox-profile Not-A-Name
    assert_status 1
    refute_container
}

# Apptainer follows a link at the source of a bind, on the host. So a bind's
# source must be something no session can replace: nothing that is inside a
# directory a session has to write. The shared directories were, once, in the
# default login's own, and a default session that left a link where `plans`
# had been handed the next profile's session whatever the link pointed at.
@test "profile: no session is given a source it could have replaced, or the directory the shared ones are in" {
    local login n src
    for login in '' work; do
        if [ -n "$login" ]; then launch --sandbox-runtime=apptainer --sandbox-profile "$login"
        else launch --sandbox-runtime=apptainer; fi
        assert_success
        n=$(session_n)
        # The three directories a Claude session can write, and the store.
        for src in "$STATE/claude-config" "$STATE/claude-profile-work" "$STATE/claude-local"; do
            ! grep -qF "\"source=$src/" "$TESTDIR/argv.$n" \
                || fail_with "a bind's source is inside $src, which a session can write: $(grep -F "source=$src/" "$TESTDIR/argv.$n")"
        done
        ! grep -qF "\"source=$STATE/claude-shared\"" "$TESTDIR/argv.$n" \
            || fail_with "the directory the shared ones are in is bound into a session whole"
        ! grep -qF "\"source=$STATE\"" "$TESTDIR/argv.$n" || fail_with "the state directory is bound into a session"
    done
}

@test "profile: a link or a file where a shared directory belongs stops the launch, in the store and in the login" {
    local where
    mkdir -p "$STATE/claude-shared" "$TESTDIR/elsewhere"
    for where in "$STATE/claude-shared/plans" "$STATE/claude-config/plans"; do
        # A link to a directory, which a plain test for a directory accepts.
        rm -rf "$where"; ln -s "$TESTDIR/elsewhere" "$where"
        launch --sandbox-runtime=apptainer
        assert_status 1
        assert_output_contains "sandbox: $where is a link or a file, and has to be a directory"
        assert_output_contains "    rm '$where'"
        refute_session
        # Doctor asks the same function, and does not end 0 for a login that
        # no launch can use.
        launch --sandbox-runtime=apptainer --sandbox-doctor
        assert_status 1
        assert_output_contains '                      REFUSED, and so is every launch under this login:'
        assert_output_contains "$where is a link or a file, and has to be a directory"
        launch --sandbox-runtime=apptainer --sandbox-profile work
        if [ "$where" = "$STATE/claude-shared/plans" ]; then
            assert_status 1
            refute_session
        else
            # The default login's own directory is nothing to a profile.
            assert_success
        fi
        # A link to nothing, and a file.
        rm -f "$where"; ln -s "$TESTDIR/not-there" "$where"
        launch --sandbox-runtime=apptainer
        assert_status 1
        refute_session
        [ ! -e "$TESTDIR/not-there" ] || fail_with "the launcher made a directory at the far end of a link"
        rm -f "$where"; : > "$where"
        launch --sandbox-runtime=apptainer
        assert_status 1
        refute_session
        rm -f "$where"
    done
    [ -z "$(ls -A "$TESTDIR/elsewhere")" ] || fail_with "something was made through the link: $(ls -A "$TESTDIR/elsewhere")"
    # Nothing of a refused launch is left behind.
    no_session_left
    launch --sandbox-runtime=apptainer
    assert_success
    launch --sandbox-runtime=apptainer --sandbox-doctor
    refute_output_contains 'REFUSED, and so is every launch'
}

@test "profile: a login, or what is kept beside it, whose link leads nowhere from here is refused with where it leads, by a launch and by doctor" {
    # Kept on scratch space by a home with a quota, and that is not mounted.
    local dir far="$TESTDIR/scratch/kept"
    ln -s "$far" "$TESTDIR/on-the-way"
    for dir in claude-config claude-local claude-shared codex-config codex-bin; do
        local run=launch
        case "$dir" in codex-*) stage codex; run=launch_codex ;; esac
        rm -rf "${STATE:?}/$dir"
        ln -s "$TESTDIR/on-the-way" "$STATE/$dir"
        "$run" --sandbox-runtime=apptainer
        assert_status 1
        assert_output_contains "sandbox: $STATE/$dir is a link to $(cd "$TESTDIR" && pwd -P)/scratch/kept,"
        refute_output_contains 'mkdir:'
        refute_container
        [ -L "$STATE/$dir" ] || fail_with "$dir: the link was taken away"
        "$run" --sandbox-runtime=apptainer --sandbox-doctor
        assert_status 1
        assert_output_contains '                      REFUSED, and so is every launch under this login:'
        assert_output_contains "                      $STATE/$dir is a link to $(cd "$TESTDIR" && pwd -P)/scratch/kept,"
        case "$dir" in
            *-config|*-local) assert_output_contains "  login directory     $STATE/$dir CANNOT BE USED" ;;
        esac
        # Something that is no directory at all.
        rm "$STATE/$dir"; : > "$STATE/$dir"
        "$run" --sandbox-runtime=apptainer
        assert_status 1
        assert_output_contains "sandbox: $STATE/$dir is not a directory, and has to be one"
        refute_container
        "$run" --sandbox-runtime=apptainer --sandbox-doctor
        assert_status 1
        assert_output_contains "                      $STATE/$dir is not a directory, and has to be one"
        # One that is only not there yet is made, and is no fault.
        rm "$STATE/$dir"
        "$run" --sandbox-runtime=apptainer --sandbox-doctor
        doctor_passes
        "$run" --sandbox-runtime=apptainer
        assert_success
        assert_session
        [ -d "$STATE/$dir" ] || fail_with "$dir was not made"
    done
    # A profile's is not said to be new, nor to be made by the first launch.
    ln -s "$far" "$STATE/claude-profile-work"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_status 1
    refute_output_contains 'is new'
    launch --sandbox-runtime=apptainer --sandbox-profile work --sandbox-doctor
    assert_status 1
    refute_output_contains 'not created yet'
    # And with the storage there, the login is used where it is.
    mkdir -p "$far"
    launch --sandbox-runtime=apptainer --sandbox-profile work
    assert_success
    session_has "$(mount_arg "$STATE/claude-profile-work" /home/agent/.claude)"
}

@test "profile: a login directory open to others is closed again, out loud" {
    chmod 755 "$STATE/claude-config"
    # Doctor says so, changes nothing, and does not end as though all were well.
    SANDBOX_FAKE_UNAME_S=Linux launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains "$STATE/claude-config OPEN TO OTHER USERS (mode 755) — the next launch closes it"
    [ "$status" -ne 0 ] || fail_with "doctor ended 0 for a login that others can read"
    assert_file_mode 755 "$STATE/claude-config"
    launch --sandbox-runtime=apptainer
    assert_success
    assert_output_contains "$STATE/claude-config was open to other users (mode 755); it is private again"
    assert_file_mode 700 "$STATE/claude-config"
}

@test "profile: listing asks the agent about each login, with the binary bound and through the proxy" {
    mkdir -p "$STATE/claude-profile-work" "$STATE/claude-profile-Bad-Name"
    printf 'Logged in as ada@example.com\n' > "$STATE/claude-profile-work/.fake-login"
    launch --sandbox-runtime=apptainer --sandbox-list-profiles
    assert_success
    assert_output_contains 'Claude Code logins for testuser (Apptainer runtime)'
    assert_output_contains "  default        $STATE/claude-config"
    assert_output_contains '                 not logged in'
    assert_output_contains "  work           $STATE/claude-profile-work"
    assert_output_contains '                 Logged in as ada@example.com'
    refute_output_contains 'Bad-Name'
    # What the proxy variables make Claude Code say is not about the login.
    refute_output_contains 'Proxy:'
    refute_output_contains 'moving Claude Code'
    refute_session
    no_session_left
    proxy_is_gone
    # Each was asked in a container without a network of its own.
    local f
    for f in $(grep -l 'auth' "$TESTDIR"/argv.*); do
        grep -qx -- '--network=none' "$f" || fail_with "a login was asked about with a network"
        grep -q 'destination=/egress",ro' "$f" || fail_with "a login was asked about without the proxy"
    done
}

@test "profile: the listing shows what a login's own agent says without its control characters" {
    printf 'Logged in as ada@example.com%s]0;owned%s\n%s[2Jsecond line\n' "$(printf '\033')" "$(printf '\007')" "$(printf '\033')" \
        > "$STATE/claude-config/.fake-login"
    launch --sandbox-runtime=apptainer --sandbox-list-profiles
    assert_success
    assert_output_contains '                 Logged in as ada@example.com]0;owned'
    assert_output_contains '                 [2Jsecond line'
    ! printf '%s' "$output" | LC_ALL=C grep -q "$(printf '[\033\007]')" || fail_with "a control character reached the terminal"
}

@test "profile: deleting one asks, wants --yes without a terminal, and refuses the default" {
    mkdir -p "$STATE/claude-profile-work/sub"
    : > "$STATE/claude-profile-work/.credentials.json"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work
    assert_status 1
    assert_output_contains "this deletes the Claude Code login \"work\""
    assert_output_contains "(directory $STATE/claude-profile-work)"
    assert_output_contains 'not deleting without being asked to: add --yes'
    [ -d "$STATE/claude-profile-work" ]
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_success
    assert_output_contains 'sandbox: deleted profile work'
    [ ! -e "$STATE/claude-profile-work" ]
    [ -d "$STATE/claude-config" ]
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_status 1
    assert_output_contains 'there is no profile called work'
    assert_output_contains 'claude-sandbox --sandbox-runtime=apptainer --sandbox-list-profiles shows the ones there are'
    launch --sandbox-runtime=apptainer --sandbox-delete-profile default
    assert_status 1
    assert_output_contains 'the default login is not a profile'
    refute_container
}

@test "profile: one whose link leads where nobody can read is not said to be deleted" {
    [ "$(id -u)" -ne 0 ] || skip "root reads everything"
    mkdir -p "$TESTDIR/scratch/work-login"
    echo token > "$TESTDIR/scratch/work-login/.credentials.json"
    ln -s "$TESTDIR/scratch/work-login" "$STATE/claude-profile-work"
    chmod 000 "$TESTDIR/scratch/work-login"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    chmod 700 "$TESTDIR/scratch/work-login"
    assert_status 1
    assert_output_contains "could not delete $STATE/claude-profile-work: it is a link, and where it leads cannot be read. The login is still there."
    refute_output_contains 'deleted profile work'
    [ -L "$STATE/claude-profile-work" ] || fail_with "the link went, and with it the only name the login had"
    [ -f "$TESTDIR/scratch/work-login/.credentials.json" ] || fail_with "the login went"
}

@test "profile: a login that another is kept in the same place as is not deleted, and it says which" {
    # Both by links, the profile's directory around the default login's: the
    # default login went with the profile, unnamed.
    local far="$TESTDIR/scratch/all"
    mkdir -p "$far/default" "$STATE"
    [ ! -d "$STATE/claude-config" ] || mv "$STATE/claude-config" "$TESTDIR/was"
    ln -s "$far/default" "$STATE/claude-config"
    ln -s "$far" "$STATE/claude-profile-work"
    echo secret > "$far/default/.credentials.json"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_failure
    assert_output_contains 'claude-config is kept in the same place'
    [ -f "$far/default/.credentials.json" ] || fail_with "the default login went with the profile"
    [ -L "$STATE/claude-profile-work" ] || fail_with "the link went, and the login it led to is still there"
}

@test "profile: deleting one that is a link deletes the login it leads to, and says so first" {
    # A login kept elsewhere, by a link (a home with a quota). Removed by its
    # name, the link went, the profile was "deleted", and the account stayed
    # at the far end where nothing names it.
    mkdir -p "$TESTDIR/scratch/work-login/sub"
    echo token > "$TESTDIR/scratch/work-login/.credentials.json"
    chmod 500 "$TESTDIR/scratch/work-login/sub"
    ln -s "$TESTDIR/scratch/work-login" "$STATE/claude-profile-work"
    local far; far=$(cd "$TESTDIR/scratch/work-login" && pwd -P)
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work
    assert_status 1
    assert_output_contains "(directory $STATE/claude-profile-work, a link to $far,"
    assert_output_contains 'which is deleted with it)'
    [ -e "$TESTDIR/scratch/work-login/.credentials.json" ] || fail_with "deleted without being asked to"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_success
    assert_output_contains "sandbox: deleted profile work, and $far, which its directory was a link to"
    [ ! -e "$TESTDIR/scratch/work-login" ] || fail_with "the login is still at the far end of the link: $(ls -A "$TESTDIR/scratch/work-login")"
    [ ! -L "$STATE/claude-profile-work" ] || fail_with "the link is still there"
    [ -d "$TESTDIR/scratch" ]
    # A link to something the home directory is in is no login.
    ln -s "$HOME" "$STATE/claude-profile-odd"
    : > "$HOME/keep-me"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile odd --yes
    assert_status 1
    assert_output_contains 'which is no login'
    [ -e "$HOME/keep-me" ] || fail_with "the home directory was emptied"
    # Nor is the directory the logins are kept in, wherever that is.
    export SANDBOX_STATE_DIR="$TESTDIR/kept-elsewhere"
    mkdir -p "$SANDBOX_STATE_DIR/apptainer/claude-config"
    echo token > "$SANDBOX_STATE_DIR/apptainer/claude-config/.credentials.json"
    ln -s "$SANDBOX_STATE_DIR/apptainer" "$SANDBOX_STATE_DIR/apptainer/claude-profile-loop"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile loop --yes
    assert_status 1
    assert_output_contains 'which is no login'
    [ -s "$SANDBOX_STATE_DIR/apptainer/claude-config/.credentials.json" ] || fail_with "the default login went with it"
    # And the home directory still is not, with the logins kept outside it.
    ln -s "$HOME" "$SANDBOX_STATE_DIR/apptainer/claude-profile-odd"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile odd --yes
    assert_status 1
    assert_output_contains 'which is no login'
    [ -e "$HOME/keep-me" ] || fail_with "the home directory was emptied"
}

@test "profile: a link that leads elsewhere by the time of the deleting deletes neither" {
    # What was shown to the user is one login, and what the name leads to now
    # another. tail is what the last look before the deleting runs.
    local d bin="$TESTDIR/swap" real
    real=$(command -v tail)
    mkdir -p "$TESTDIR/scratch/work" "$TESTDIR/scratch/other" "$bin" "$STATE"
    for d in work other; do echo token > "$TESTDIR/scratch/$d/.credentials.json"; done
    ln -s "$TESTDIR/scratch/work" "$STATE/claude-profile-work"
    cat > "$bin/tail" <<EOF
#!/bin/sh
rm -f "$STATE/claude-profile-work"; ln -s "$TESTDIR/scratch/other" "$STATE/claude-profile-work"
echo swapped > "$TESTDIR/swapped"
exec "$real" "\$@"
EOF
    chmod +x "$bin/tail"
    PATH="$bin:$PATH" launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    [ -e "$TESTDIR/swapped" ] || fail_with "the link was never changed: this shows nothing"
    assert_status 1
    assert_output_contains "did not delete $STATE/claude-profile-work: it does not lead where it did when you were shown it"
    refute_output_contains 'deleted profile'
    for d in work other; do
        [ -f "$TESTDIR/scratch/$d/.credentials.json" ] || fail_with "the login in $d went"
    done
}

@test "profile: one that cannot be deleted says why" {
    [ "$(id -u)" -ne 0 ] || skip "root can delete anything"
    mkdir -p "$STATE/claude-profile-work" "$STATE/locks"
    : > "$STATE/locks/claude-profile-work"
    chmod 500 "$STATE"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    chmod 700 "$STATE"
    assert_status 1
    assert_output_contains 'ermission denied'
    assert_output_contains "could not delete $STATE/claude-profile-work"
    # And one that is kept elsewhere, by a link.
    rmdir "$STATE/claude-profile-work"
    mkdir -p "$TESTDIR/scratch/work"
    ln -s "$TESTDIR/scratch/work" "$STATE/claude-profile-work"
    chmod 500 "$TESTDIR/scratch"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    chmod 700 "$TESTDIR/scratch"
    assert_status 1
    assert_output_contains 'ermission denied'
    assert_output_contains 'the login is still there'
}

@test "profile: one with a session running under it on this machine is not deleted" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    export FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    FAKE_APPTAINER_SESSION_SLEEP=30 bash "$LAUNCH" --sandbox-runtime=apptainer --sandbox-profile work > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$! i=0
    while [ ! -s "$TESTDIR/session.pid" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ -s "$TESTDIR/session.pid" ] || fail_with "no session came up: $(cat "$TESTDIR/out")"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_status 1
    assert_output_contains 'a session is still running under that profile'
    [ -d "$STATE/claude-profile-work" ]
    # From a shell that keeps its sessions' files somewhere else, as a login
    # shell does beside a scheduler's job.
    mkdir -p "$TESTDIR/elsewhere"
    SANDBOX_SESSION_DIR="$TESTDIR/elsewhere" launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_status 1
    assert_output_contains 'a session is still running under that profile'
    [ -d "$STATE/claude-profile-work" ]
    kill -TERM "$launcher"
    i=0
    while kill -0 "$launcher" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_success
}

@test "profile: a login in use is known on NFS too, where a shared lock wants the file open for reading" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    [ -r /proc/self/fdinfo/0 ] || skip "no /proc to see how a file was opened"
    # As the kernel's NFS client answers: EBADF for a lock of a kind the
    # descriptor was not opened for.
    mkdir -p "$TESTDIR/nfs"
    cat > "$TESTDIR/nfs/flock" <<EOF
#!/usr/bin/env bash
for fd in "\$@"; do :; done
mode=\$(sed -n 's/^flags:.*\\(.\\)\$/\\1/p' "/proc/self/fdinfo/\$fd" 2>/dev/null)
case " \$* " in *' -s '*) bad=1 ;; *) bad=0 ;; esac
[ "\$mode" != "\$bad" ] || { echo "flock: \$fd: Bad file descriptor" >&2; exit 65; }
exec $(command -v flock) "\$@"
EOF
    chmod 755 "$TESTDIR/nfs/flock"
    PATH="$TESTDIR/nfs:$PATH"
    # What is claimed is so: it refuses a shared lock on a write-only file.
    ! ( flock -s -n 6 ) 6>> "$TESTDIR/lock" 2>/dev/null || fail_with "the stand-in does not refuse what NFS does"
    export FAKE_APPTAINER_SESSION_PIDFILE="$TESTDIR/session.pid"
    FAKE_APPTAINER_SESSION_SLEEP=30 bash "$LAUNCH" --sandbox-runtime=apptainer --sandbox-profile work > "$TESTDIR/out" 2>&1 3>&- &
    local launcher=$!
    wait_for "$TESTDIR/session.pid"
    ! grep -q 'flock:' "$TESTDIR/out" || fail_with "the launch complained: $(cat "$TESTDIR/out")"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_status 1
    assert_output_contains 'a session is still running under that profile'
    [ -d "$STATE/claude-profile-work" ]
    kill -TERM "$launcher"
    gone "$launcher"
}

@test "profile: where it cannot be told whether one is in use, deleting it says so" {
    mkdir -p "$STATE/claude-profile-work"
    PATH="$(path_without flock)" launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    assert_success
    assert_output_contains 'whether a session is still running under work cannot be told here'
}

# ---------------------------------------------------------------------------
# tmux
# ---------------------------------------------------------------------------

@test "tmux: an Apptainer launch gets a session of its own, named for the runtime; Docker's keeps its name" {
    stage_docker
    launch --sandbox-runtime=apptainer --sandbox-tmux-detached
    assert_success
    grep -q 'new-session -d -s claude-my-project+apptainer ' "$FAKE_TMUX_LOG" || fail_with "not named for the runtime: $(cat "$FAKE_TMUX_LOG")"
    launch --sandbox-runtime=apptainer --sandbox-profile work --sandbox-tmux-detached
    grep -q 'new-session -d -s claude-my-project@work+apptainer ' "$FAKE_TMUX_LOG"
    launch --sandbox-tmux-detached
    assert_success
    grep -q 'new-session -d -s claude-my-project ' "$FAKE_TMUX_LOG" || fail_with "a Docker session is not named as it always was"
}

@test "tmux: the runtime and its settings reach the pane, which is where the session starts" {
    export FAKE_TMUX_SERVER_ENV=''
    launch --sandbox-runtime=apptainer --sandbox-host-services --sandbox-tmux-detached --resume "a b"
    assert_success
    # The launch that made the pane started no container; the pane did.
    assert_session
    proxy_has --host-services
    [ "$(tail -n 3 "$TESTDIR/argv.$(session_n)" | tr '\n' '|')" = "claude|--resume|a b|" ]
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    grep -q "SANDBOX_RUNTIME=apptainer SANDBOX_HOST_SERVICES=1 SANDBOX_SESSION_DIR=" "$FAKE_TMUX_LOG"
}

@test "tmux: a git token reaches an Apptainer session from the launching shell, and nothing else that is started" {
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git"
    export FAKE_TMUX_SERVER_ENV='GH_TOKEN=the-servers'
    GH_TOKEN=the-callers launch --sandbox-runtime=apptainer --sandbox-git --sandbox-tmux-detached
    assert_success
    session_env_has 'SANDBOX_GIT_TOKEN=the-callers'
    ! grep -q 'the-callers' "$FAKE_APPTAINER_ARGV" "$FAKE_TMUX_LOG" || fail_with "the token is on a command line"
    local f n; n=$(session_n)
    # Nor has either container's apptainer the variable itself.
    for f in "$TESTDIR/fullenv.$n" "$TESTDIR/fullenv.$(proxy_n)"; do
        grep -qx PATH "$f" || fail_with "the record of names is not one"
        ! grep -qx 'GH_TOKEN' "$f" || fail_with "apptainer was started with GH_TOKEN itself: $f"
    done
    for f in "$TESTDIR"/env.*; do
        [ "$f" != "$TESTDIR/env.$n" ] || continue
        ! grep -q 'the-callers' "$f" || fail_with "another container was given the token: $f"
    done
}

@test "tmux: the pane finds apptainer where the launch found it, whatever PATH the tmux server was started with" {
    # `module load apptainer` after the server was started: the launch found
    # it, said "started", and the pane's own launch failed for want of it.
    local bare; bare=$(path_without apptainer singularity)
    case "$bare" in *' '*) skip "a directory with a space in its name cannot be given to the stand-in server" ;; esac
    export FAKE_TMUX_SERVER_ENV="PATH=$bare"
    launch --sandbox-runtime=apptainer --sandbox-tmux-detached
    assert_success
    assert_output_contains 'in the background'
    [ -n "$(session_n)" ] || fail_with "no session was started in the pane: $(cat "$FAKE_TMUX_STATE/pane.out" 2>/dev/null)"
    ! grep -q 'not installed' "$FAKE_TMUX_STATE/pane.out" || fail_with "the pane said: $(cat "$FAKE_TMUX_STATE/pane.out")"
    # A Docker pane's command line is as it was: no PATH in it.
    stage_docker
    : > "$FAKE_TMUX_LOG"
    launch --sandbox-tmux-detached
    assert_success
    ! grep -q ' PATH=' "$FAKE_TMUX_LOG" || fail_with "a Docker pane was given a PATH: $(cat "$FAKE_TMUX_LOG")"
}

@test "tmux: the pane uses the install the launch checked, whatever data directory the tmux server was started with" {
    # The pane worked the state directory out again, from the server's
    # XDG_DATA_HOME and HOME: with a second install on the machine, the
    # session ran under other logins than the launch had announced.
    mkdir -p "$TESTDIR/other-data"
    export FAKE_TMUX_SERVER_ENV="XDG_DATA_HOME=$TESTDIR/other-data"
    launch --sandbox-runtime=apptainer --sandbox-tmux-detached
    assert_success
    [ -n "$(session_n)" ] || fail_with "no session was started in the pane: $(cat "$FAKE_TMUX_STATE/pane.out" 2>/dev/null)"
    session_has "$(mount_arg "$STATE_P/claude-config" /home/agent/.claude)" 2>/dev/null \
        || session_has "$(mount_arg "$STATE/claude-config" /home/agent/.claude)"
    ! grep -q 'does not exist' "$FAKE_TMUX_STATE/pane.out" || fail_with "the pane said: $(cat "$FAKE_TMUX_STATE/pane.out")"
}

@test "tmux: a server started under Docker settings does not undo an Apptainer launch" {
    export FAKE_TMUX_SERVER_ENV='SANDBOX_RUNTIME=docker SANDBOX_DOCKER=1'
    SANDBOX_RUNTIME=apptainer launch --sandbox-tmux-detached
    assert_success
    assert_session
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    ! grep -q 'cannot be used with the Apptainer runtime' "$FAKE_TMUX_STATE/pane.out" \
        || fail_with "the pane took the server's SANDBOX_DOCKER"
}

# ---------------------------------------------------------------------------
# The GPU
# ---------------------------------------------------------------------------

@test "gpu: found by a container under the session's options, and then the session has --nv" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_APPTAINER_GPUS='NVIDIA A;NVIDIA B'
    launch --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'sandbox: GPU: NVIDIA A, NVIDIA B (--sandbox-no-gpu to leave it out)'
    session_has --nv
    local probe
    probe=$(grep -l 'nvidia-smi' "$TESTDIR"/argv.*)
    grep -qx -- '--network=none' "$probe" && grep -qx -- '--security' "$probe" && grep -qx -- '--nv' "$probe" \
        || fail_with "the GPU was not looked for under the session's own options"
    ! grep -q 'dxg' "$TESTDIR/argv.$(session_n)"
}

@test "gpu: under WSL2 the device and the libraries are bound as well, and the library path set" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_APPTAINER_GPUS='NVIDIA A' SANDBOX_FAKE_WSL_GPU=yes
    launch --sandbox-runtime=apptainer
    assert_success
    session_has --nv
    session_has "$(mount_arg /dev/dxg /dev/dxg)"
    session_has "$(mount_arg /usr/lib/wsl /usr/lib/wsl ro)"
    session_env_has 'LD_LIBRARY_PATH=/usr/lib/wsl/lib:/.singularity.d/libs'
}

@test "gpu: under WSL2 a session that could not be given the GPU gets neither the device nor the libraries" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes SANDBOX_FAKE_WSL_GPU=yes
    launch --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'an NVIDIA driver is on this host, but apptainer could not pass a GPU through:'
    assert_session
    # The look itself had them: without them it could not have found one.
    grep -qxF -- "$(mount_arg /dev/dxg /dev/dxg)" "$(grep -l 'nvidia-smi' "$TESTDIR"/argv.*)" \
        || fail_with "the look for a GPU was made without the device, and the case proves nothing"
    session_lacks '--nv'
    session_lacks "$(mount_arg /dev/dxg /dev/dxg)"
    session_lacks "$(mount_arg /usr/lib/wsl /usr/lib/wsl ro)"
    ! grep -q 'LD_LIBRARY_PATH' "$TESTDIR/env.$(session_n)" || fail_with "the session was given the GPU's library path"
}

@test "gpu: --sandbox-no-gpu on a host that shows no driver starts no container to ask" {
    export FAKE_APPTAINER_GPUS='NVIDIA A'
    launch --sandbox-runtime=apptainer --sandbox-no-gpu
    assert_success
    assert_session
    ! grep -q 'nvidia-smi' "$FAKE_APPTAINER_LOG" || fail_with "a GPU was looked for on a host that shows no driver"
}

@test "gpu: none is no --nv, no driver on the host is no probe, and --sandbox-gpu without one is refused" {
    launch --sandbox-runtime=apptainer
    assert_success
    session_lacks --nv
    ! grep -q 'nvidia-smi' "$FAKE_APPTAINER_LOG" || fail_with "a GPU was looked for on a host that shows no driver"
    SANDBOX_FAKE_NVIDIA_HOST=yes launch --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'an NVIDIA driver is on this host, but apptainer could not pass a GPU through:'
    session_lacks --nv
    launch --sandbox-runtime=apptainer --sandbox-gpu
    assert_status 1
    assert_output_contains '--sandbox-gpu: apptainer could not give this session a GPU:'
    refute_session
    no_session_left
}

@test "gpu: --sandbox-no-gpu is an error where every container is given the GPU, by the flag and by the variable" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_APPTAINER_GPUS='NVIDIA A' FAKE_APPTAINER_ALWAYS_NV=1
    launch --sandbox-runtime=apptainer --sandbox-no-gpu
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-no-gpu: this Apptainer installation gives every container the GPU'
    assert_output_contains 'so it cannot be left out here.'
    assert_output_contains 'A session started without that setting will have: NVIDIA A'
    refute_session
    SANDBOX_NO_GPU=1 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'sandbox: SANDBOX_NO_GPU is set, but this Apptainer installation gives every container the GPU'
    refute_session
    # It was found in a container that asked for no GPU.
    ! grep -qx -- '--nv' "$(grep -l 'nvidia-smi' "$TESTDIR"/argv.*)" || fail_with "the check asked for the GPU"
    no_session_left
}

@test "gpu: --sandbox-no-gpu where it can be honoured starts a session without one, and nothing else is checked for it" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_APPTAINER_GPUS='NVIDIA A'
    launch --sandbox-runtime=apptainer --sandbox-no-gpu
    assert_success
    session_lacks --nv
    refute_output_contains 'GPU:'
    [ "$(grep -c 'nvidia-smi' "$FAKE_APPTAINER_LOG")" -eq 1 ] || fail_with "expected one look, in a container that asked for no GPU"
    # A launch that does not ask for "no GPU" makes no such check: one probe, with --nv.
    launch --sandbox-runtime=apptainer
    assert_success
    [ "$(grep -c 'nvidia-smi' "$FAKE_APPTAINER_LOG")" -eq 1 ] || fail_with "expected one probe"
    grep 'nvidia-smi' "$FAKE_APPTAINER_LOG" | grep -q -- ' --nv ' || fail_with "the probe did not ask for the GPU"
    stage_docker
    export FAKE_DOCKER_GPUS='NVIDIA A'
    launch --sandbox-no-gpu
    assert_success
    refute_session_flag --gpus claude-sandbox-testuser
}

# ---------------------------------------------------------------------------
# Apptainer inside the session
# ---------------------------------------------------------------------------

@test "nested: the session gets the nested filter and /dev/fuse, after a container has shown it works" {
    stage claude '' 1
    launch --sandbox-runtime=apptainer --sandbox-apptainer
    assert_success
    assert_output_contains '--sandbox-apptainer: this session can create user namespaces and mount'
    local n probe; n=$(session_n)
    grep -q '^seccomp:/.*/seccomp-nested\.json$' "$TESTDIR/argv.$n" || fail_with "the session is not under the nested filter"
    session_has "$(mount_arg /dev/fuse /dev/fuse)"
    # One container is asked two things: whether it is under the filter it
    # was started with, and then for the namespace.
    probe=$(grep -l 'exec unshare -Urpfm --mount-proc true$' "$TESTDIR"/argv.* | sed 's/.*\.//')
    [ -n "$probe" ] && [ "$probe" -lt "$n" ] || fail_with "the session was started before the probe"
    grep -q '^sed -n "s/^Seccomp:' "$TESTDIR/argv.$probe" || fail_with "the probe does not ask about the filter: $(cat "$TESTDIR/argv.$probe")"
    grep -q '^seccomp:/.*/seccomp-nested\.json$' "$TESTDIR/argv.$probe" || fail_with "the probe is not under the nested filter"
    # The proxy keeps the session's own filter.
    grep -q '^seccomp:/.*/seccomp\.json$' "$TESTDIR/argv.$(proxy_n)"
    # Without the flag, the session's own filter and no fuse.
    launch --sandbox-runtime=apptainer
    grep -q '^seccomp:/.*/seccomp\.json$' "$TESTDIR/argv.$(session_n)"
    # By the mount itself: "fuse" alone is in any path with "refused" in it.
    ! grep -q 'destination=/dev/fuse' "$TESTDIR/argv.$(session_n)"
}

@test "nested: an image without Apptainer, a machine without /dev/fuse, and one that will not nest are each refused" {
    launch --sandbox-runtime=apptainer --sandbox-apptainer
    assert_status 1
    assert_output_contains '--sandbox-apptainer: this image has no Apptainer in it. Add it with:'
    assert_output_contains 'claude-sandbox --sandbox-runtime=apptainer --sandbox-upgrade --with-apptainer'
    refute_container
    stage claude '' 1
    SANDBOX_FAKE_DEV_FUSE=no launch --sandbox-runtime=apptainer --sandbox-apptainer
    assert_status 1
    assert_output_contains 'this machine has no /dev/fuse'
    refute_container
    FAKE_APPTAINER_NO_USERNS=1 SANDBOX_APPTAINER=1 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains '--sandbox-apptainer: apptainer could not start a session that can run Apptainer:'
    assert_output_contains 'unshare: unshare failed: Operation not permitted'
    refute_session
    # A namespace refused without a word: the container's answer about its
    # filter is not passed off as the reason.
    FAKE_APPTAINER_NO_USERNS=silent SANDBOX_APPTAINER=1 launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'the probe container failed without saying why'
    refute_output_contains 'seccomp='
    refute_session
    no_session_left
}

@test "nested: the filter for nested containers is checked to be in force too, by the launch and by doctor" {
    # The launch's check of the filter is made under the ordinary one, and
    # the nested one is swapped in after it. A nested file that says nothing
    # is no filter to Apptainer; the namespace probe passes all the more, and
    # the session was started with no filter at all, doctor saying "ok".
    stage claude '' 1
    local f
    for f in "$STATE"/seccomp-nested-a*.json; do printf '{}\n' > "$f"; done
    launch --sandbox-runtime=apptainer --sandbox-apptainer
    assert_status 1
    assert_output_contains '--sandbox-apptainer: a container started with the filter for nested containers is not under it (Seccomp: 0); the file may be damaged:'
    assert_output_contains 'A session is not started without it.'
    refute_output_contains 'User namespaces may be switched off'
    refute_session
    no_session_left
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  nested containers   UNAVAILABLE (a container started with the filter for nested containers is not under it (Seccomp: 0);'
    refute_output_contains 'are user namespaces switched off'
    # Without the flag, a session under the ordinary filter is as it was.
    launch --sandbox-runtime=apptainer
    assert_success
}

@test "nested: a filter for nested containers that is missing or is not a filter at all is said to be that, and not a machine that will not nest" {
    # Only `{}` was known for a damaged file. One that is gone, empty or not
    # JSON was refused too, but as "user namespaces may be switched off",
    # and doctor ended 0 for it.
    stage claude '' 1
    local form
    for form in gone empty words; do
        case "$form" in
            gone)  rm -f "$STATE/seccomp-nested-amd64.json" "$STATE/seccomp-nested-arm64.json" ;;
            empty) : > "$STATE/seccomp-nested-amd64.json"; : > "$STATE/seccomp-nested-arm64.json" ;;
            words) echo 'not json' > "$STATE/seccomp-nested-amd64.json"; echo 'not json' > "$STATE/seccomp-nested-arm64.json" ;;
        esac
        launch --sandbox-runtime=apptainer --sandbox-apptainer
        assert_status 1
        refute_output_contains 'User namespaces may be switched off'
        assert_output_contains 'A session is not started without it.'
        case "$form" in
            gone) assert_output_contains '--sandbox-apptainer: the filter for nested containers cannot be read:' ;;
            *)    assert_output_contains '--sandbox-apptainer: a container could not be started under the filter for nested containers (FATAL:   decoding seccomp profile failed'
                  refute_output_contains 'seccomp=' ;;
        esac
        refute_session
        launch --sandbox-runtime=apptainer --sandbox-doctor
        assert_status 1
        assert_output_contains '  nested containers   UNAVAILABLE ('
        refute_output_contains 'are user namespaces switched off'
    done
    no_session_left
}

# ---------------------------------------------------------------------------
# Codex
# ---------------------------------------------------------------------------

@test "codex: the first launch installs Codex beside the image, through the proxy, and binds it read-only" {
    stage codex
    export FAKE_CODEX_VERSION=1.2.3
    launch_codex --sandbox-runtime=apptainer exec "do the thing"
    assert_success
    assert_output_contains 'sandbox: Codex 1.2.3 available (have: none); installing it'
    assert_output_contains 'sandbox: now on Codex 1.2.3'
    [ "$(readlink "$STATE/codex-bin/current")" = 1.2.3 ]
    [ -x "$STATE/codex-bin/1.2.3/bin/codex" ]
    session_has "$(mount_arg "$STATE/codex-config" /home/agent/.codex)"
    session_has "$(mount_arg "$STATE/codex-bin/1.2.3" /opt/agent-sandbox/codex ro)"
    [ "$(tail -n 4 "$TESTDIR/argv.$(session_n)" | tr '\n' '|')" = "$STATE/codex.sif|codex|exec|do the thing|" ]
    # The install: under a session's own options, with the proxy and nothing
    # writable but the new version's own directory.
    local npm; npm=$(grep -l 'npm install' "$TESTDIR"/argv.*)
    grep -qx -- '--network=none' "$npm" && grep -qx -- '--security' "$npm" || fail_with "Codex was installed outside a session's confinement"
    grep -q 'destination=/egress",ro' "$npm"
    [ "$(grep '^type=bind' "$npm" | grep -c -v -e 'destination=/sys["/]' -e 'destination=/etc/hosts"')" -eq 2 ] || fail_with "the install was given more than the proxy and its own directory"
    [ "${npm##*.}" -gt "$(proxy_n)" ]
    # Not Docker's way of doing it.
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    [ -z "$(ls -A "$STATE/codex-bin" | grep '^\.new')" ]
}

@test "codex: the same version installs nothing; a new one is switched to, and the one before it is kept" {
    stage codex
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer
    : > "$FAKE_APPTAINER_LOG"
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer
    assert_success
    refute_apptainer_ran 'npm install'
    refute_output_contains 'installing it'
    FAKE_CODEX_VERSION=1.1.0 launch_codex --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'sandbox: Codex 1.1.0 available (have: 1.0.0); installing it'
    [ "$(readlink "$STATE/codex-bin/current")" = 1.1.0 ]
    session_has "$(mount_arg "$STATE/codex-bin/1.1.0" /opt/agent-sandbox/codex ro)"
    [ -d "$STATE/codex-bin/1.0.0" ] || fail_with "the version before was removed while a session may be running from it"
    FAKE_CODEX_VERSION=1.2.0 launch_codex --sandbox-runtime=apptainer
    assert_success
    [ -d "$STATE/codex-bin/1.1.0" ] && [ -d "$STATE/codex-bin/1.2.0" ]
    [ ! -e "$STATE/codex-bin/1.0.0" ] || fail_with "a version two releases old was kept"
}

@test "codex: an install that fails runs the version there is, and with none there is nothing to run" {
    stage codex
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer
    FAKE_CODEX_VERSION=1.1.0 FAKE_APPTAINER_NPM_RC=1 launch_codex --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'sandbox:   npm error 503 Service Unavailable'
    assert_output_contains 'sandbox: could not install Codex 1.1.0; running the installed Codex 1.0.0'
    session_has "$(mount_arg "$STATE/codex-bin/1.0.0" /opt/agent-sandbox/codex ro)"
    [ "$(readlink "$STATE/codex-bin/current")" = 1.0.0 ]
    [ -z "$(ls -A "$STATE/codex-bin" | grep '^\.new')" ]
    rm -rf "$STATE/codex-bin"
    FAKE_APPTAINER_NPM_RC=1 launch_codex --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'Codex is not installed yet, and installing it failed (above); there is nothing to run'
    refute_session
    no_session_left
}

@test "codex: a version from the registry that is no version is neither a directory's name nor an argument to npm" {
    stage codex
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer
    assert_success
    local bad
    for bad in '1.0.1/../../../evil' '1.0.1;evil' '1.0.1$(evil)'; do
        forget
        FAKE_CODEX_VERSION=$bad launch_codex --sandbox-runtime=apptainer
        assert_success
        assert_output_contains 'sandbox: npm version check failed; running the installed Codex 1.0.0'
        refute_apptainer_ran 'npm install'
        [ "$(readlink "$STATE/codex-bin/current")" = 1.0.0 ]
        [ ! -e "$STATE/evil" ] && [ ! -e "$STATE/../evil" ] || fail_with "something was made outside codex-bin"
    done
}

@test "codex: with the registry out of reach the installed version runs, and with none the latest is asked for" {
    stage codex
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer
    : > "$FAKE_APPTAINER_LOG"
    FAKE_NPM_FAIL=1 launch_codex --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'sandbox: npm version check failed; running the installed Codex 1.0.0'
    refute_apptainer_ran 'npm install'
    rm -rf "$STATE/codex-bin"
    FAKE_NPM_FAIL=1 FAKE_CODEX_VERSION=2.0.0 launch_codex --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'sandbox: Codex is not installed yet; installing the latest release'
    grep -qx latest "$(grep -l 'npm install' "$TESTDIR"/argv.*)" || fail_with "npm was not asked for the latest release"
    [ "$(readlink "$STATE/codex-bin/current")" = 2.0.0 ]
}

@test "codex: the installed version is a name in Codex's own directory, and a link that leads out of it is none" {
    # What `current` says becomes the source of a bind. Only a bare name is
    # a version: one with a slash in it would be some other directory.
    stage codex
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer
    assert_success
    mkdir -p "$STATE/outside/bin"
    printf '#!/bin/sh\n' > "$STATE/outside/bin/codex"
    chmod 755 "$STATE/outside/bin/codex"
    rm "$STATE/codex-bin/current"
    ln -s ../outside "$STATE/codex-bin/current"
    FAKE_NPM_FAIL=1 FAKE_CODEX_VERSION=2.0.0 launch_codex --sandbox-runtime=apptainer
    assert_output_contains 'sandbox: Codex is not installed yet; installing the latest release'
    refute_output_contains 'running the installed Codex'
    ! grep -q 'outside' "$TESTDIR"/argv.* || fail_with "a directory outside Codex's own was bound into a container"
}

@test "codex: a profile is its own login directory, and listing asks Codex about each" {
    stage codex
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer --sandbox-profile work
    assert_success
    assert_output_contains 'profile work is new'
    session_has "$(mount_arg "$STATE/codex-profile-work" /home/agent/.codex)"
    ! grep -q 'codex-config' "$TESTDIR/argv.$(session_n)" || fail_with "a Codex profile was given the default login"
    printf 'Logged in using ChatGPT\n' > "$STATE/codex-profile-work/.fake-login"
    launch_codex --sandbox-runtime=apptainer --sandbox-list-profiles
    assert_success
    assert_output_contains 'Codex CLI logins for testuser (Apptainer runtime)'
    assert_output_contains '                 not logged in'
    assert_output_contains '                 Logged in using ChatGPT'
    no_session_left
}

# ---------------------------------------------------------------------------
# Upgrades, and images built by an older release
# ---------------------------------------------------------------------------

@test "upgrade: --sandbox-upgrade under Apptainer hands the installer its runtime; under Docker its arguments are what they were" {
    launch --sandbox-runtime=apptainer --sandbox-upgrade --no-path-edit
    assert_success
    assert_output_contains 'Under Apptainer'
    assert_apptainer_ran 'apptainer build --fakeroot --ignore-fakeroot-command'
    refute_docker_ran 'build'
    grep -q '^runtimes=apptainer$' "$XDG_DATA_HOME/agent-sandbox/claude.manifest"
    # The variable form, for someone who lives in it.
    : > "$FAKE_APPTAINER_LOG"
    SANDBOX_RUNTIME=apptainer launch --sandbox-upgrade --no-path-edit --force
    assert_success
    assert_apptainer_ran 'apptainer build --fakeroot --ignore-fakeroot-command'
    # A plain upgrade, with both set up: Docker's image, and no Apptainer build.
    : > "$FAKE_APPTAINER_LOG"
    launch --sandbox-upgrade --no-path-edit
    assert_success
    assert_docker_ran 'build'
    refute_apptainer_ran ' build '
    grep -q '^runtimes=docker apptainer$' "$XDG_DATA_HOME/agent-sandbox/claude.manifest"
}

@test "upgrade: --sandbox-upgrade --uninstall under Apptainer is not handed a runtime, which an uninstall refuses" {
    # Nobody typed --runtime, and the installer said "run it again without".
    launch --sandbox-runtime=apptainer --sandbox-upgrade --no-path-edit
    assert_success
    SANDBOX_RUNTIME=apptainer launch --sandbox-upgrade --uninstall
    assert_success
    refute_output_contains '--uninstall takes no --runtime'
    assert_output_contains 'Removing the Claude Code sandbox'
    [ ! -e "$XDG_DATA_HOME/agent-sandbox/claude.manifest" ] || fail_with "the manifest is still there"
}

@test "upgrade: a --runtime typed after --sandbox-upgrade wins over the one the launcher hands on" {
    launch --sandbox-runtime=apptainer --sandbox-upgrade --runtime all --no-path-edit
    assert_success
    assert_docker_ran 'build'
    assert_apptainer_ran 'apptainer build --fakeroot --ignore-fakeroot-command'
    grep -q '^runtimes=docker apptainer$' "$XDG_DATA_HOME/agent-sandbox/claude.manifest" \
        || fail_with "the manifest says: $(grep '^runtimes=' "$XDG_DATA_HOME/agent-sandbox/claude.manifest")"
}

@test "upgrade: the update notice names the command for the runtime in use" {
    unset SANDBOX_NO_UPDATE_CHECK
    export FAKE_UPSTREAM_VERSION=99.0.0
    launch --sandbox-runtime=apptainer
    assert_success
    assert_output_contains 'sandbox: upgrade with: claude-sandbox --sandbox-runtime=apptainer --sandbox-upgrade   (or SANDBOX_NO_UPDATE_CHECK=1 to silence)'
    rm -rf "$XDG_CACHE_HOME"
    SANDBOX_RUNTIME=apptainer launch
    assert_output_contains 'sandbox: upgrade with: claude-sandbox --sandbox-runtime=apptainer --sandbox-upgrade'
    rm -rf "$XDG_CACHE_HOME"
    stage_docker
    launch
    assert_success
    assert_output_contains 'sandbox: upgrade with: claude-sandbox --sandbox-upgrade   (or SANDBOX_NO_UPDATE_CHECK=1 to silence)'
}

@test "upgrade: an image built by an older release still runs, with the command to rebuild it; one too old does not" {
    local cur; cur=$(tr -d ' \n' < "$REPO_ROOT/VERSION")
    stage claude "$cur"
    launch --sandbox-runtime=apptainer
    assert_success
    refute_output_contains 'older release'
    # A launcher from a later release than the image.
    sed "s/^SANDBOX_VERSION=.*/SANDBOX_VERSION=\"99.0.0\"/" "$LAUNCH" > "$TESTDIR/later"
    run bash "$TESTDIR/later" --sandbox-runtime=apptainer
    split_invocations
    assert_success
    assert_session
    assert_output_contains "sandbox: the Apptainer image was built by an older release (v$cur; this launcher is v99.0.0)."
    assert_output_contains 'It still works. Rebuild it with: claude-sandbox --sandbox-runtime=apptainer --sandbox-upgrade'
    stage claude 1.0.0
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'the image was built by installer v1.0.0'
    assert_output_contains 'can no longer'
    refute_container
}

@test "install, then launch: what the installer sets up is what the launcher starts a session from" {
    rm -rf "$XDG_DATA_HOME/agent-sandbox" "$HOME/.local/bin"
    run bash "$(installer claude)" --runtime apptainer --no-path-edit
    assert_success
    run bash "$(installer codex)" --runtime apptainer --no-path-edit
    assert_success
    : > "$FAKE_APPTAINER_ARGV"; : > "$FAKE_APPTAINER_ENV"; : > "$FAKE_APPTAINER_FULLENV"
    launch --sandbox-runtime=apptainer
    assert_success
    assert_session
    session_has "$(mount_arg "$STATE/claude-config" /home/agent/.claude)"
    : > "$FAKE_APPTAINER_ARGV"; : > "$FAKE_APPTAINER_ENV"; : > "$FAKE_APPTAINER_FULLENV"
    launch_codex --sandbox-runtime=apptainer
    assert_success
    assert_session
    # And the installer knows what the launcher added.
    PATH="$HOME/.local/bin:$PATH" run bash "$(installer codex)" --check
    assert_output_contains "Codex               1.2.3 (installed by the launcher, in $STATE/codex-bin)"
    run bash "$(installer codex)" --uninstall --yes
    assert_success
    [ ! -e "$STATE/codex-bin" ] || fail_with "Codex was left behind by --uninstall"
}

# ---------------------------------------------------------------------------
# Doctor
# ---------------------------------------------------------------------------

@test "doctor: under Apptainer it reports the runtime, the image, the protections and the proxy, and does not stop for Docker" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    # A Linux host has these two; a Mac, and a small image, need not.
    local path tool; path=$(path_without docker)
    for tool in script setsid; do
        [ -e "$path/$tool" ] || { printf '#!/bin/sh\nexec "$@"\n' > "$path/$tool"; chmod 755 "$path/$tool"; }
    done
    PATH="$path" launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_success
    assert_output_contains '  runtime             apptainer'
    assert_output_contains '  terminal            one of its own'
    assert_output_contains '  apptainer           1.4.5 (unprivileged)'
    assert_output_contains "  image               $STATE/claude.sif"
    assert_output_contains "  image built by      installer v$(tr -d ' \n' < "$REPO_ROOT/VERSION")"
    assert_output_contains '  apptainer in image  no — add it with: claude-sandbox --sandbox-runtime=apptainer --sandbox-upgrade --with-apptainer'
    assert_output_contains "  seccomp profile     $STATE/seccomp-amd64.json"
    assert_output_contains "  login directory     $STATE/claude-config (private)"
    assert_output_contains "  session files       $BASE ("
    assert_output_contains '  system-call filter  on'
    assert_output_contains '  privileges          none, and none can be gained'
    assert_output_contains '  network of its own  none'
    assert_output_contains '  proxy               ok — reached api.anthropic.com through it'
    assert_output_contains "  host services       refused — this machine's own addresses are out of reach"
    assert_output_contains '  gpu                 none'
    assert_output_contains '  nested containers   ok — run Apptainer with --sandbox-apptainer'
    assert_output_contains '  git identity        Ada Lovelace <ada@example.com>'
    refute_output_contains 'docker '
    refute_session
    no_session_left
    proxy_is_gone
}

@test "doctor: with SANDBOX_NO_GIT set it says git is switched off, under Apptainer too" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  git identity        Ada Lovelace <ada@example.com>'
    SANDBOX_NO_GIT=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  git                 switched off for this launch (SANDBOX_NO_GIT): no identity and no credential is passed'
    refute_output_contains 'git identity'
    refute_output_contains 'git credential'
}

@test "doctor: a mount that every launch from here would be refused for is said to be refused, not to go ahead" {
    # Doctor showed `project mount X -> X` and ended 0 where the launch said
    # "the project directory cannot be mounted".
    cd "$HOME"
    launch --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'the project directory cannot be mounted:'
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  project mount       REFUSED — '
    assert_output_contains 'where the sandbox keeps its image and every login'
    refute_output_contains "  project mount       $(pwd -P) -> "
    cd "$PROJECT"
    launch --sandbox-runtime=apptainer --sandbox-ro "$HOME/.local/share" --sandbox-doctor
    assert_status 1
    assert_output_contains "  read-only mount     $HOME/.local/share REFUSED — "
    # Under Docker the same path is shown as it is mounted, as in v1.8.1.
    stage_docker
    launch --sandbox-ro "$HOME/.local/share" --sandbox-doctor
    refute_output_contains 'REFUSED'
}

@test "doctor and a launch call a login's directory private when only its set-group-ID bit is set" {
    launch --sandbox-runtime=apptainer
    assert_success
    chmod g+s "$STATE/claude-config" 2>/dev/null || skip "this filesystem will not set the bit"
    case "$(stat -c '%a' "$STATE/claude-config" 2>/dev/null || stat -f '%Mp%Lp' "$STATE/claude-config")" in
        2700|02700) ;; *) skip "the bit did not stay" ;;
    esac
    launch --sandbox-runtime=apptainer
    assert_success
    refute_output_contains 'was open to other users'
    # (Not its status: on a machine without script and setsid, a Mac, doctor
    # ends non-zero for that.)
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains "  login directory     $STATE/claude-config (private)"
    refute_output_contains 'OPEN TO OTHER USERS'
    # One that is open is still closed.
    chmod 2750 "$STATE/claude-config"
    launch --sandbox-runtime=apptainer
    # (BSD's stat gives the three low digits alone.)
    printf '%s\n' "$output" | grep -E -q 'was open to other users \(mode 2?750\); it is private again' \
        || fail_with "a directory that is open to its group was not closed, or not said to be"
}

@test "doctor: each missing protection is named, and the report fails" {
    PATH="$(path_without script)" launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains 'script or setsid is NOT INSTALLED'
    FAKE_APPTAINER_PROBE_SECCOMP=0 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  system-call filter  MISSING (Seccomp: 0, expected 2)'
    FAKE_APPTAINER_PROBE_CAPS=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  privileges          NOT DROPPED'
    FAKE_APPTAINER_PROBE_PRIVS=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  privileges          NOT DROPPED (NoNewPrivs: 0'
    if [ -r /proc/self/ns/pid ]; then
        FAKE_APPTAINER_HOST_PIDNS=1 launch --sandbox-runtime=apptainer --sandbox-doctor
        assert_status 1
        assert_output_contains '  processes           SHARED WITH THIS MACHINE (pid) — a session here would see your other processes, and could signal them'
        FAKE_APPTAINER_HOST_IPCNS=1 launch --sandbox-runtime=apptainer --sandbox-doctor
        assert_status 1
        assert_output_contains '  processes           SHARED WITH THIS MACHINE (ipc) — a session here would share memory segments and message queues with your other programs'
        refute_output_contains 'could signal them'
    fi
    # A connection, or a route of either kind, each by itself; and a count
    # that could not be read.
    local what
    for what in route v4route v6route unread; do
        FAKE_APPTAINER_PROBE_NET=$what launch --sandbox-runtime=apptainer --sandbox-doctor
        assert_status 1
        assert_output_contains '  network of its own  PRESENT (interfaces: lo '
    done
    # Idle tunnel devices are no network: they are in every new namespace of
    # a machine that has the modules loaded, and nothing is routed over them.
    FAKE_APPTAINER_PROBE_NET=idle launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  network of its own  none (it has lo tunl0 sit0, with no route: idle devices the kernel puts in every namespace)'
    refute_output_contains 'network of its own  PRESENT'
    FAKE_APPTAINER_PROBE_NET=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  network of its own  PRESENT (interfaces: lo eth0 )'
    no_session_left
}

@test "doctor: an Apptainer that will not take one of a session's options is told apart from one that starts nothing" {
    FAKE_APPTAINER_NO_NETNS=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  session             REFUSED — this Apptainer will not start a container without a network'
    FAKE_APPTAINER_NO_SECCOMP=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  session             REFUSED — this Apptainer will not apply a system-call filter'
    FAKE_APPTAINER_RUN_ERR='Failed to create user namespace: not allowed' launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  session             NO CONTAINER STARTS on this machine'
    assert_output_contains 'Failed to create user namespace: not allowed'
    no_session_left
}

@test "doctor: a proxy that cannot reach the API, and one that does not start, are reported and not fatal to the report" {
    FAKE_APPTAINER_CONNECT='HTTP/1.1 502 Bad Gateway' launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  proxy               COULD NOT REACH api.anthropic.com (HTTP/1.1 502 Bad Gateway)'
    assert_output_contains '  manifest'
    FAKE_APPTAINER_PROXY_RC=70 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  proxy               DID NOT START'
    assert_output_contains 'egress-proxy: failing on purpose'
    assert_output_contains '  nested containers'
    no_session_left
}

@test "doctor: what is exported for Apptainer, the site's configuration, a setuid install and a Docker beside it are all said" {
    stage_docker
    printf '# comment\nalways use nv = yes\nbind path = /etc/localtime\nallow pid ns = no\nallow ipc ns = yes\nmount hostfs = yes\nmount home = yes\n' > "$TESTDIR/apptainer.conf"
    mkdir -p "$TESTDIR/libexec/apptainer/bin"
    : > "$TESTDIR/libexec/apptainer/bin/starter-suid"
    export FAKE_APPTAINER_CONF="$TESTDIR/apptainer.conf" FAKE_APPTAINER_LIBEXEC="$TESTDIR/libexec"
    export APPTAINER_BIND=/scratch APPTAINERENV_FOO=1 SINGULARITY_CACHEDIR=/x
    launch --sandbox-runtime=apptainer --sandbox-host-services --sandbox-doctor
    assert_output_contains '  apptainer           1.4.5 (setuid starter installed)'
    assert_output_contains '  environment         set here and kept out of a session: APPTAINERENV_FOO APPTAINER_BIND SINGULARITY_CACHEDIR'
    assert_output_contains '  site configuration  always use nv = yes'
    assert_output_contains '  site configuration  bind path = /etc/localtime'
    # The settings that take a protection away, when they are set that way,
    # and not the ones that are as they should be.
    assert_output_contains '  site configuration  allow pid ns = no'
    assert_output_contains '  site configuration  mount hostfs = yes'
    refute_output_contains 'allow ipc ns'
    refute_output_contains 'mount home'
    assert_output_contains '  docker runtime      also set up — a launch that names no runtime uses it'
    assert_output_contains "  host services       allowed for this launch"
}

@test "doctor: the GPU, with and without a way to leave it out, and a machine that will not nest" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_APPTAINER_GPUS='NVIDIA A'
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  gpu                 NVIDIA A — passed through'
    launch --sandbox-runtime=apptainer --sandbox-no-gpu --sandbox-doctor
    assert_output_contains '  gpu                 NVIDIA A — left out, SANDBOX_NO_GPU is set'
    doctor_passes
    # One this host shows no driver for is not passed unasked, and is said.
    SANDBOX_FAKE_NVIDIA_HOST=no launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  gpu                 NVIDIA A — pass it with --sandbox-gpu'
    FAKE_APPTAINER_ALWAYS_NV=1 launch --sandbox-runtime=apptainer --sandbox-no-gpu --sandbox-doctor
    assert_output_contains '  gpu                 NVIDIA A — CANNOT BE LEFT OUT: this installation gives every container the GPU'
    # Such a launch is refused, and so the report does not end 0.
    assert_status 1
    FAKE_APPTAINER_ALWAYS_NV=1 launch --sandbox-runtime=apptainer --sandbox-no-gpu
    assert_status 1
    FAKE_APPTAINER_NO_USERNS=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  nested containers   UNAVAILABLE (unshare: unshare failed: Operation not permitted)'
    SANDBOX_FAKE_DEV_FUSE=no launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  nested containers   UNAVAILABLE — this machine has no /dev/fuse'
}

@test "doctor: no Apptainer, SingularityCE in its place, no image, and macOS each end the report with the reason" {
    rm -f "$STATE/claude.sif"
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains "  image               MISSING ($STATE/claude.sif)"
    assert_output_contains '| bash -s -- --runtime apptainer'
    assert_output_contains '  manifest'
    refute_container
    unset FAKE_APPTAINER
    FAKE_SINGULARITY=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  apptainer           NOT INSTALLED — SingularityCE was found (singularity-ce version 4.1.0), and is not supported'
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  apptainer           NOT INSTALLED'
    export SANDBOX_FAKE_UNAME_S=Darwin
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  settings            REFUSED — --sandbox-runtime=apptainer: the Apptainer runtime needs Linux, and this is macOS.'
}

@test "doctor: for Codex it says which Codex is installed, or that the first session installs it" {
    stage codex
    launch_codex --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  codex               not installed yet — the first session installs it'
    assert_output_contains '  proxy               ok — reached api.openai.com through it'
    FAKE_CODEX_VERSION=1.0.0 launch_codex --sandbox-runtime=apptainer
    launch_codex --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains "  codex               1.0.0 (in $STATE/codex-bin)"
}

@test "doctor: a missing filter fails the report by itself, on a machine that cannot nest anyway" {
    # The status was set by the nesting line that follows, wherever that
    # failed too.
    SANDBOX_FAKE_DEV_FUSE=no launch --sandbox-runtime=apptainer --sandbox-doctor
    doctor_passes
    SANDBOX_FAKE_DEV_FUSE=no FAKE_APPTAINER_PROBE_SECCOMP=0 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  system-call filter  MISSING (Seccomp: 0, expected 2)'
    assert_status 1
}

@test "doctor: an image too old for this launcher, which every launch is refused for, fails the report" {
    launch --sandbox-runtime=apptainer --sandbox-doctor
    doctor_passes
    stage claude 1.0.0
    launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains 'TOO OLD for this launcher'
    assert_status 1
}

@test "profiles: --sandbox-delete-profile takes a profile's name and nothing else" {
    # The name goes into a path. One with a slash in it named the default
    # login, from under a profile's directory.
    mkdir -p "$STATE/claude-profile-x"
    echo token > "$STATE/claude-config/.credentials.json"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile 'x/../claude-config' --yes
    assert_status 1
    assert_output_contains 'is not a profile name'
    [ -f "$STATE/claude-config/.credentials.json" ] || fail_with "the default login was deleted by a name that is no profile's"
    [ -d "$STATE/claude-profile-x" ] || fail_with "a profile was deleted by a name that is not its own"
}

@test "profiles: a profile whose far end could not be removed is not said to be deleted, and keeps its name" {
    [ "$(id -u)" -ne 0 ] || skip "root removes everything"
    # `rm -rf` answers 0 for a link whose target it never touched: "deleted"
    # is said after looking.
    mkdir -p "$TESTDIR/scratch/work-login"
    echo token > "$TESTDIR/scratch/work-login/.credentials.json"
    ln -s "$TESTDIR/scratch/work-login" "$STATE/claude-profile-work"
    chmod 500 "$TESTDIR/scratch"
    launch --sandbox-runtime=apptainer --sandbox-delete-profile work --yes
    chmod 700 "$TESTDIR/scratch"
    assert_status 1
    assert_output_contains 'the login is still there'
    refute_output_contains 'deleted profile work'
    [ -L "$STATE/claude-profile-work" ] || fail_with "the link went, and what it led to is still there: $(ls -d "$TESTDIR/scratch/work-login")"
}

@test "session: the directory the logins are in is closed again at a launch" {
    chmod 755 "$STATE"
    launch --sandbox-runtime=apptainer
    assert_success
    [ "$(stat -c '%a' "$STATE" 2>/dev/null || stat -f '%Lp' "$STATE")" = 700 ] || fail_with "the state directory was left open"
}

@test "doctor: what every such launch is refused for fails the report: a workdir, a path that is not there, the other runtime's setting" {
    # Each printed its REFUSED line and the report ended 0.
    launch --sandbox-runtime=apptainer --sandbox-doctor
    doctor_passes
    SANDBOX_WORKDIR=/opt launch --sandbox-runtime=apptainer
    assert_status 1
    SANDBOX_WORKDIR=/opt launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  project mount       REFUSED — '
    assert_status 1
    launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/not-there"
    assert_status 1
    launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/not-there" --sandbox-doctor
    assert_output_contains "  read-only mount     $TESTDIR/not-there REFUSED — does not exist"
    assert_status 1
    SANDBOX_DOCKER=1 launch --sandbox-runtime=apptainer
    assert_status 1
    SANDBOX_DOCKER=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_output_contains '  settings            REFUSED — '
    assert_status 1
}

@test "doctor: what this launch asks for and cannot have fails the report: nesting, a GPU, one path in both modes" {
    # Each of these launches is refused, and the report for it ended 0.
    launch --sandbox-runtime=apptainer --sandbox-apptainer
    assert_status 1
    assert_output_contains '--sandbox-apptainer: this image has no Apptainer in it'
    launch --sandbox-runtime=apptainer --sandbox-apptainer --sandbox-doctor
    assert_output_contains '  apptainer in image  NO, and --sandbox-apptainer needs it — add it with: '
    assert_status 1
    # With Apptainer in the image, and no /dev/fuse on the machine.
    stage claude "$(tr -d ' \n' < "$REPO_ROOT/VERSION")" 1
    SANDBOX_FAKE_DEV_FUSE=no launch --sandbox-runtime=apptainer --sandbox-apptainer
    assert_status 1
    SANDBOX_FAKE_DEV_FUSE=no launch --sandbox-runtime=apptainer --sandbox-apptainer --sandbox-doctor
    assert_output_contains '  nested containers   UNAVAILABLE — this machine has no /dev/fuse'
    assert_status 1
    # And on a machine that will not let a container make a namespace.
    FAKE_APPTAINER_NO_USERNS=1 launch --sandbox-runtime=apptainer --sandbox-apptainer
    assert_status 1
    FAKE_APPTAINER_NO_USERNS=1 launch --sandbox-runtime=apptainer --sandbox-apptainer --sandbox-doctor
    assert_output_contains '  nested containers   UNAVAILABLE (unshare'
    assert_status 1
    FAKE_APPTAINER_NO_USERNS=1 launch --sandbox-runtime=apptainer --sandbox-doctor
    doctor_passes
    stage claude
    # A GPU asked for by name where there is none, with and without a driver.
    launch --sandbox-runtime=apptainer --sandbox-gpu
    assert_status 1
    launch --sandbox-runtime=apptainer --sandbox-gpu --sandbox-doctor
    assert_output_contains '  gpu                 NONE, and --sandbox-gpu asks for one'
    assert_status 1
    SANDBOX_FAKE_NVIDIA_HOST=yes launch --sandbox-runtime=apptainer --sandbox-gpu --sandbox-doctor
    assert_output_contains '  gpu                 an NVIDIA driver is on this host, but apptainer cannot pass it'
    assert_status 1
    # One path given to both flags.
    mkdir -p "$TESTDIR/data"
    launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/data" --sandbox-rw "$TESTDIR/data"
    assert_status 1
    assert_output_contains 'is also given to --sandbox-ro; pick one'
    launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/data" --sandbox-rw "$TESTDIR/data" --sandbox-doctor
    assert_output_contains "  read-write mount    $TESTDIR/data REFUSED — is also given to --sandbox-ro; pick one"
    assert_status 1
    # Without the setting, none of the three says anything is wrong.
    launch --sandbox-runtime=apptainer --sandbox-ro "$TESTDIR/data" --sandbox-doctor
    assert_output_contains '  apptainer in image  no — add it with: '
    assert_output_contains '  gpu                 none'
    refute_output_contains 'REFUSED'
    doctor_passes
    # Under Docker the report says of a path in both modes what v1.8.1's said.
    stage_docker
    launch --sandbox-ro "$TESTDIR/data" --sandbox-rw "$TESTDIR/data" --sandbox-doctor
    refute_output_contains 'REFUSED'
}

# refused_by_both WHAT [args...]: with the environment as it is, the launch is
# refused, and the report for the same launch does not end 0 either.
refused_by_both() {
    local what=$1 said
    shift
    launch --sandbox-runtime=apptainer "$@"
    [ "$status" -ne 0 ] || fail_with "$what: the launch was not refused, and the case proves nothing"
    refute_session
    said=$output
    launch --sandbox-runtime=apptainer "$@" --sandbox-doctor
    [ "$status" -ne 0 ] || fail_with "$what: the launch is refused ($(printf '%s' "$said" | tail -1)), and the report for it ended 0"
}

@test "doctor: wherever a launch is refused before a session starts, the report for that launch does not end 0" {
    # The two were worked out apart, and each review found another setting
    # that a launch refused and doctor let through. Each is one function
    # now, asked by both; this is every such refusal the stand-in can stage,
    # one after another, asked of both.
    local uid; uid=$(id -u)
    mkdir -p "$TESTDIR/data" "$TESTDIR/squat" "$TESTDIR/a,b" "$STATE/claude-config/tmp"

    # The runtime and the image.
    FAKE_APPTAINER='' refused_by_both "no Apptainer"
    FAKE_APPTAINER='' FAKE_SINGULARITY=1 refused_by_both "SingularityCE in its place"
    FAKE_APPTAINER_VERSION=1.1.9 refused_by_both "an Apptainer too old"
    SANDBOX_FAKE_UNAME_M=riscv64 refused_by_both "a machine there is no filter for"
    SANDBOX_FAKE_UNAME_S=Darwin refused_by_both "macOS"
    stage claude 1.0.0
    refused_by_both "an image too old for the launcher"
    stage claude
    mv "$STATE/seccomp-amd64.json" "$TESTDIR/filter.kept"
    refused_by_both "no filter file"
    mv "$TESTDIR/filter.kept" "$STATE/seccomp-amd64.json"
    mv "$STATE/claude.sif" "$TESTDIR/sif.kept"
    refused_by_both "no image"
    mv "$TESTDIR/sif.kept" "$STATE/claude.sif"

    # Settings, the project and the mounts.
    SANDBOX_DOCKER=1 refused_by_both "the other runtime's setting"
    SANDBOX_WORKDIR=/opt refused_by_both "a working directory that is refused"
    refused_by_both "a path that is not there" --sandbox-ro "$TESTDIR/not-there"
    refused_by_both "one path given to both flags" --sandbox-ro "$TESTDIR/data" --sandbox-rw "$TESTDIR/data"
    refused_by_both "a mount that takes in the logins" --sandbox-ro "$HOME/.local/share"
    refused_by_both "the home directory, writable" --sandbox-rw "$HOME"
    cd "$STATE/claude-config"
    refused_by_both "a project inside a login"
    cd "$PROJECT"

    # Where a session's own files are kept.
    SANDBOX_SESSION_DIR=relative/dir refused_by_both "a relative session directory"
    SANDBOX_SESSION_DIR="$STATE/claude-config/tmp" refused_by_both "a session directory inside a login"
    SANDBOX_SESSION_DIR="$TESTDIR/a,b" refused_by_both "a session directory Apptainer cannot be given"
    SANDBOX_SESSION_DIR="$TESTDIR/nowhere" refused_by_both "a session directory that is not there"
    ln -s "$TESTDIR/data" "$TESTDIR/squat/agent-sandbox-$uid"
    SANDBOX_SESSION_DIR="$TESTDIR/squat" refused_by_both "a session directory that is somebody else's"

    # What a container says of itself.
    FAKE_APPTAINER_PROBE_SECCOMP=0 refused_by_both "a filter that is not in force"
    if [ -r /proc/self/ns/pid ]; then
        FAKE_APPTAINER_HOST_PIDNS=1 refused_by_both "the host's processes"
        FAKE_APPTAINER_HOST_IPCNS=1 refused_by_both "the host's IPC"
        FAKE_APPTAINER_HOST_PIDNS=unread refused_by_both "a container that cannot say"
    fi
    FAKE_APPTAINER_RUN_ERR='container creation failed' refused_by_both "no container starts"

    # What the launch asks for and cannot have.
    refused_by_both "nesting with no Apptainer in the image" --sandbox-apptainer
    refused_by_both "a GPU that is not there" --sandbox-gpu
    SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_APPTAINER_GPUS='NVIDIA A' FAKE_APPTAINER_ALWAYS_NV=1 \
        refused_by_both "a GPU that cannot be left out" --sandbox-no-gpu
    stage claude "$(tr -d ' \n' < "$REPO_ROOT/VERSION")" 1
    SANDBOX_FAKE_DEV_FUSE=no refused_by_both "nesting with no /dev/fuse" --sandbox-apptainer
    FAKE_APPTAINER_NO_USERNS=1 refused_by_both "nesting on a machine that will not" --sandbox-apptainer
    stage claude

    # The login.
    mkdir -p "$STATE/claude-shared"
    rm -rf "$STATE/claude-shared/plans"
    ln -s "$TESTDIR/data" "$STATE/claude-shared/plans"
    refused_by_both "a link where a shared directory belongs"
    rm "$STATE/claude-shared/plans"
    mv "$STATE/claude-config" "$TESTDIR/login.kept"
    ln -s "$TESTDIR/not-mounted" "$STATE/claude-config"
    refused_by_both "a login on storage that is not mounted"
    rm "$STATE/claude-config"
    mv "$TESTDIR/login.kept" "$STATE/claude-config"
    mv "$STATE/claude-shared" "$TESTDIR/shared.kept"
    ln -s "$TESTDIR/not-mounted" "$STATE/claude-shared"
    refused_by_both "what logins share on storage that is not mounted"
    rm "$STATE/claude-shared"
    mv "$TESTDIR/shared.kept" "$STATE/claude-shared"

    # The proxy.
    FAKE_APPTAINER_PROXY_RC=70 refused_by_both "a proxy that does not start"

    # And with none of it, both go ahead.
    launch --sandbox-runtime=apptainer
    assert_success
    assert_session
    launch --sandbox-runtime=apptainer --sandbox-doctor
    doctor_passes
    # A reason is what a *_refusal printed, and nothing a program it ran
    # said on its error stream: with a library named in the caller's
    # LD_PRELOAD that is not there, the loader says so for every program
    # that is started, and that was once read as a refusal.
    LD_PRELOAD="$TESTDIR/not-there.so" launch --sandbox-runtime=apptainer
    assert_success
    assert_session
    LD_PRELOAD="$TESTDIR/not-there.so" launch --sandbox-runtime=apptainer --sandbox-doctor
    doctor_passes
}

@test "doctor: a session directory no launch can use, and a container that cannot say what it sees, are rows of their own" {
    SANDBOX_SESSION_DIR=relative/dir launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  session files       REFUSED, and so is every launch:'
    assert_output_contains '                      SANDBOX_SESSION_DIR has to be an absolute path, and is "relative/dir"'
    refute_container
    # Somebody else's, at a name that can be guessed: a row of the report,
    # and not the launch's own message in the middle of it.
    mkdir -p "$TESTDIR/squat"
    ln -s "$TESTDIR" "$TESTDIR/squat/agent-sandbox-$(id -u)"
    SANDBOX_SESSION_DIR="$TESTDIR/squat" launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  session files       REFUSED, and so is every launch:'
    assert_output_contains "                      $TESTDIR/squat/agent-sandbox-$(id -u) exists and is not a directory of yours"
    refute_container
    has_ns
    FAKE_APPTAINER_HOST_PIDNS=unread launch --sandbox-runtime=apptainer --sandbox-doctor
    assert_status 1
    assert_output_contains '  processes           COULD NOT BE ASKED — the container did not say which it sees, and a session is not started on that'
    refute_output_contains 'SHARED WITH THIS MACHINE'
}
