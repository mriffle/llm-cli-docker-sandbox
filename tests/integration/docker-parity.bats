#!/usr/bin/env bats
# A Docker user sees no regression (APPTAINER-PLAN.md, section 5.10). This is
# the check on the launcher's half of that: what it asks docker and tmux to
# do, what the container would find in its environment, what it prints and
# how it exits are v1.8.1's.
#
# Each scenario is run twice in the same staged world, once by v1.8.1's
# launcher (out of the released installer in tests/fixtures/v1.8.1) and once
# by this tree's, and the two records are compared whole: every docker
# command, argument for argument and in order. A refactor of how the
# arguments are put together passes; a changed, added, dropped or reordered
# argument fails, as does a changed message.
#
# A difference that is meant has no place here. It gets a test of its own
# that says what changed (see "the sandbox's own directory" in launcher.bats),
# and the scenario leaves this file or is compared through a filter that
# names the difference.

load '../helper'

setup() {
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
teardown() { common_teardown; }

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

# --- sessions --------------------------------------------------------------

@test "parity: the comparison notices a difference" {
    # The check on the check: two different launches must not compare equal.
    record old claude
    record new claude --resume
    ! diff -q "$TESTDIR/old.record" "$TESTDIR/new.record" >/dev/null \
        || fail_with "two different launches produced the same record"
}

@test "parity: a plain session, and the agent's own arguments" {
    same claude
    assert_session
    same claude --dangerously-skip-permissions -p "two words" --sandbox-git
    assert_session
}

@test "parity: the git identity" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    same claude
    assert_session
    grep -q '^GIT_CONFIG_VALUE_0=Ada Lovelace$' "$FAKE_DOCKER_ENV" || fail_with "the scenario passed no identity"
    SANDBOX_NO_GIT=1 same claude
    assert_session
}

@test "parity: --sandbox-git from a repository, by flag and by variable" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    same claude --sandbox-git
    assert_session
    grep -q '^SANDBOX_GIT_TOKEN=ghp_parity_token$' "$FAKE_DOCKER_ENV" || fail_with "the scenario forwarded no credential"
    SANDBOX_GIT=1 same claude
    # Nothing to forward, and no credential for the host: both say so.
    FAKE_GIT_ORIGIN="git@github.com:ada/engine.git" same claude --sandbox-git
    unset FAKE_GH_TOKEN
    same claude --sandbox-git
}

@test "parity: --sandbox-git above clones of two hosts" {
    fake_clone "$PROJECT/one" "https://github.com/ada/one.git"
    fake_clone "$PROJECT/two" "https://gitlab.com/ada/two.git"
    fake_clone "$PROJECT/three" "git@example.com:ada/three.git"
    printf 'github.com ada gh-secret\ngitlab.com lovelace gl-secret\n' > "$TESTDIR/creds"
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds" FAKE_GIT_NAME="Ada Lovelace"
    same claude --sandbox-git
    assert_session
    grep -q '^SANDBOX_GIT_TOKEN_2=gl-secret$' "$FAKE_DOCKER_ENV" || fail_with "the scenario forwarded no second credential"
}

@test "parity: --sandbox-ro and --sandbox-rw, in every spelling" {
    mkdir -p "$TESTDIR/data one" "$TESTDIR/data two" "$PROJECT/fixtures"
    : > "$TESTDIR/data one/file.csv"
    same claude --sandbox-ro "$TESTDIR/data one" --sandbox-rw="$TESTDIR/data two" \
        --sandbox-ro=fixtures --sandbox-ro "$TESTDIR/data one/file.csv" --sandbox-ro "$TESTDIR/data one"
    assert_session
    # The physical path, which is what gets mounted: on macOS the temp tree
    # is /private/var/folders, reached as /var/folders.
    local one; one=$(cd "$TESTDIR/data one" && pwd -P)
    grep -qxF -- "$one:$one:ro" "$FAKE_DOCKER_ARGV" || fail_with "the scenario mounted nothing"
    # A directory that contains the project, either way.
    same claude --sandbox-ro ..
    same claude --sandbox-rw ..
}

@test "parity: the mounts that are refused" {
    mkdir -p "$TESTDIR/both"
    # /usr and not /etc: on macOS /etc is a link to /private/etc, which no
    # rule reserves, so there it is mounted and not refused.
    same claude --sandbox-ro /usr
    [ "$RAN_DOCKER" -eq 0 ] || fail_with "a refused mount still ran docker"
    case "$output" in *"is a system path inside the container"*) ;; *) fail_with "the scenario was not refused as a system path" ;; esac
    same claude --sandbox-ro "$HOME"
    same claude --sandbox-rw "$TESTDIR"
    same claude --sandbox-ro .
    same claude --sandbox-ro "$TESTDIR/missing"
    same claude --sandbox-ro "$TESTDIR/both" --sandbox-rw "$TESTDIR/both"
    same claude --sandbox-ro
    mkdir -p "$HOME/.config"
    same claude --sandbox-rw "$HOME/.config"
}

@test "parity: a login profile, new and already there" {
    same claude --sandbox-profile work
    assert_session
    grep -qF 'volume-subpath=projects' "$FAKE_DOCKER_ARGV" || fail_with "the scenario shared nothing"
    stage docker volume create claude-profile-work-testuser >/dev/null
    same claude --sandbox-profile=work
    SANDBOX_PROFILE=work same claude
    SANDBOX_PROFILE=work same claude --sandbox-profile default
    same claude --sandbox-profile Not-A-Name
    FAKE_DOCKER_API_VERSION=1.44 same claude --sandbox-profile other
}

@test "parity: --sandbox-docker" {
    same claude --sandbox-docker
    assert_session
    grep -qxF -- "$FAKE_SOCK:/var/run/docker.sock" "$FAKE_DOCKER_ARGV" || fail_with "the scenario mounted no socket"
    FAKE_DOCKER_SOCK_GID='' same claude --sandbox-docker
    FAKE_DOCKER_ENDPOINT=tcp://10.0.0.1:2375 SANDBOX_DOCKER=1 same claude
}

@test "parity: the GPU, found, required, left out and missing" {
    export SANDBOX_FAKE_NVIDIA_HOST=yes
    FAKE_DOCKER_GPUS='NVIDIA A;NVIDIA B' same claude
    assert_session_flag --gpus claude-sandbox-testuser
    FAKE_DOCKER_GPUS='NVIDIA A' same claude --sandbox-no-gpu
    same claude
    same claude --sandbox-gpu
    SANDBOX_GPU=1 SANDBOX_NO_GPU=1 same claude
}

@test "parity: --sandbox-apptainer, on each kind of daemon" {
    same claude --sandbox-apptainer
    assert_session
    grep -q '^--security-opt=seccomp=' "$FAKE_DOCKER_ARGV" || fail_with "the scenario swapped no seccomp profile"
    FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_APPARMOR_LOADED=sandbox-userns FAKE_DOCKER_USERNS_RESTRICTED=1 \
        same claude --sandbox-apptainer
    FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1 same claude --sandbox-apptainer
    FAKE_DOCKER_APPARMOR=1 same claude --sandbox-apptainer
    FAKE_DOCKER_APPARMOR=1 SANDBOX_APPARMOR_PROFILE=mine same claude --sandbox-apptainer
    FAKE_DOCKER_NO_FUSE=1 same claude --sandbox-apptainer
    FAKE_DOCKER_USERNS_OFF=1 SANDBOX_APPTAINER=1 same claude
}

@test "parity: where the project is mounted" {
    local v
    # SANDBOX_WORKDIR takes any value as given; these are ones in use.
    for v in /workspace /home/agent/proj /srv /mnt "/work space/it's" /opt/proj; do
        SANDBOX_WORKDIR="$v" same claude
        assert_session
        grep -qxF -- "$(pwd -P):$v" "$FAKE_DOCKER_ARGV" || fail_with "SANDBOX_WORKDIR=$v was not used as given"
    done
    # A project at a path the container needs falls back, saying so; one
    # under a system directory mirrors.
    for v in /etc /home/agent /home/agent/proj /opt /; do
        SANDBOX_FAKE_PWD="$v" same claude
        grep -qxF -- "$v:/workspace" "$FAKE_DOCKER_ARGV" || fail_with "a project at $v did not fall back"
    done
    for v in /opt/proj /srv/data/proj /home/agents/proj; do
        SANDBOX_FAKE_PWD="$v" same claude
        grep -qxF -- "$v:$v" "$FAKE_DOCKER_ARGV" || fail_with "a project at $v was not mirrored"
    done
    mkdir -p "$TESTDIR/data"
    SANDBOX_WORKDIR=/workspace same claude --sandbox-ro ..
}

@test "parity: everything at once" {
    mkdir -p "$TESTDIR/data one" "$TESTDIR/data two"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS='NVIDIA A'
    same claude --sandbox-git --sandbox-docker --sandbox-apptainer --sandbox-profile work \
        --sandbox-ro "$TESTDIR/data one" --sandbox-rw "$TESTDIR/data two" --resume "a b"
    assert_session
    same claude --sandbox-rw "$TESTDIR/data two" --sandbox-profile=work --sandbox-apptainer \
        --sandbox-ro "$TESTDIR/data one" --sandbox-docker --sandbox-git
}

# --- tmux ------------------------------------------------------------------

@test "parity: a tmux session, with this launch's settings and not the server's" {
    mkdir -p "$TESTDIR/data one"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    export FAKE_TMUX_SERVER_ENV='SANDBOX_DOCKER=1 SANDBOX_NO_GIT=1 SANDBOX_PROFILE=stale'
    same claude --sandbox-git --sandbox-ro "$TESTDIR/data one" --sandbox-tmux-detached --resume "a b"
    assert_session
    grep -q 'new-session' "$FAKE_TMUX_LOG" || fail_with "the scenario made no tmux session"
    FAKE_TMUX_SERVER_ENV='' SANDBOX_WORKDIR="/work space/x" SANDBOX_DOCKER=1 \
        same claude --sandbox-profile work --sandbox-tmux
    unset FAKE_TMUX_SERVER_ENV
    same claude --sandbox-tmux-detached
    TMUX=/tmp/tmux-1000/default,1,0 same claude --sandbox-tmux
    assert_session
}

# --- everything that is not a session ----------------------------------------

@test "parity: --sandbox-doctor" {
    same claude --sandbox-doctor
    [ "$RAN_DOCKER" -gt 0 ] || fail_with "doctor asked docker nothing"
    mkdir -p "$TESTDIR/data one"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    stage docker volume create claude-profile-work-testuser >/dev/null
    FAKE_DOCKER_GPUS='NVIDIA A' FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_LEGACY_PROJECTS=1 \
        same claude --sandbox-profile work --sandbox-ro "$TESTDIR/data one" --sandbox-rw /usr --sandbox-doctor
    FAKE_DOCKER_API_VERSION=1.44 same claude --sandbox-doctor
    FAKE_DOCKER_INFO_RC=1 same claude --sandbox-doctor
    unset SANDBOX_NO_UPDATE_CHECK
    FAKE_UPSTREAM_VERSION=99.0.0 same claude --sandbox-doctor
}

@test "parity: listing and deleting logins" {
    stage docker volume create claude-profile-work-testuser >/dev/null
    stage docker volume create claude-profile-a-work-testuser >/dev/null
    printf 'Logged in as ada@example.com\n' > "$WORLD/volumes/claude-profile-work-testuser.login"
    same claude --sandbox-list-profiles
    [ "$RAN_DOCKER" -gt 0 ] || fail_with "listing asked docker nothing"
    same claude --sandbox-delete-profile work --yes
    same claude --sandbox-delete-profile work
    same claude --sandbox-delete-profile nobody --yes
    same claude --sandbox-delete-profile default
    same claude --sandbox-delete-profile
    FAKE_DOCKER_VOL_IN_USE=claude-profile-work-testuser same claude --sandbox-delete-profile work --yes
}

@test "parity: help, version and the update notice" {
    same claude --sandbox-help
    same claude --sandbox-version
    same codex --sandbox-help
    unset SANDBOX_NO_UPDATE_CHECK
    FAKE_UPSTREAM_VERSION=99.0.0 same claude
    assert_session
    case "$output" in *"v99.0.0 of the sandbox is available"*) ;; *) fail_with "the scenario printed no update notice" ;; esac
    FAKE_VERSION_FETCH_FAIL=1 same claude
}

@test "parity: no image, no daemon, no docker" {
    rm -f "$WORLD/images/claude-sandbox-testuser.labels"
    same claude
    [ "$status" -ne 0 ] || fail_with "a launch with no image succeeded"
    FAKE_DOCKER_INFO_RC=1 same claude
    FAKE_DOCKER_INFO_RC=1 same claude --sandbox-tmux
    local without
    without=$(path_without docker)
    LAUNCH_PATH="$without" same claude
    [ "$status" -ne 0 ] || fail_with "a launch with no docker succeeded"
    case "$output" in *"docker is not installed"*) ;; *) fail_with "the scenario did not hide docker" ;; esac
    LAUNCH_PATH="$without" same claude --sandbox-doctor
    LAUNCH_PATH="$without" same claude --sandbox-delete-profile work
    LAUNCH_PATH="$(path_without tmux)" same claude --sandbox-tmux
    case "$output" in *"tmux is not installed"*) ;; *) fail_with "the scenario did not hide tmux" ;; esac
}

# --- Codex -----------------------------------------------------------------

@test "parity: a Codex session, a profile, and its logins" {
    same codex
    assert_session
    grep -qxF -- "codex-config-testuser:/home/agent/.codex" "$FAKE_DOCKER_ARGV" || fail_with "not a Codex session"
    same codex --sandbox-profile work exec "do the thing"
    same codex --sandbox-doctor
    same codex --sandbox-list-profiles
}

@test "parity: the Codex rebuild at launch, and each way it does not happen" {
    # The image is labelled 1.2.3 (setup). A newer release rebuilds it.
    FAKE_CODEX_VERSION=9.9.9 same codex
    assert_session
    grep -qxF -- "CODEX_VERSION=9.9.9" "$FAKE_DOCKER_ARGV" || fail_with "the scenario rebuilt nothing"
    FAKE_CODEX_VERSION=9.9.9 FAKE_DOCKER_BUILD_RC=1 same codex
    FAKE_NPM_FAIL=1 same codex
    FAKE_CODEX_VERSION=9.9.9 CODEX_SANDBOX_SRC="$TESTDIR/nowhere" same codex
    FAKE_CODEX_VERSION=9.9.9 FAKE_TMUX_SERVER_ENV='' same codex --sandbox-tmux-detached
    # An image that carries Apptainer keeps it through the rebuild.
    printf 'sandbox.apptainer=1\n' >> "$WORLD/images/codex-sandbox-testuser.labels"
    FAKE_CODEX_VERSION=9.9.9 same codex --sandbox-apptainer
}
