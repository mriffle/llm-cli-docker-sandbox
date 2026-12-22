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
# that says what changed, and its scenario leaves this file. Those that the
# second runtime brought are in docker-differences.bats, each compared with
# v1.8.1 just as strictly once the one thing it names is taken out.

load '../helper'
load 'parity-helper'

setup() { parity_setup; }
teardown() { common_teardown; }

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
# A launch that makes a tmux session is in docker-differences.bats: the
# pane's command line carries three more settings than v1.8.1's did.

@test "parity: asked for tmux from inside tmux, the session runs directly" {
    TMUX=/tmp/tmux-1000/default,1,0 same claude --sandbox-tmux
    assert_session
}

# --- everything that is not a session ----------------------------------------

# --sandbox-doctor is in docker-differences.bats: on Linux it says one line
# more than v1.8.1's did, about the other runtime.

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

# --sandbox-help is in docker-differences.bats: it describes two more flags.

@test "parity: the version and the update notice" {
    same claude --sandbox-version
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
    # An image that carries Apptainer keeps it through the rebuild.
    printf 'sandbox.apptainer=1\n' >> "$WORLD/images/codex-sandbox-testuser.labels"
    FAKE_CODEX_VERSION=9.9.9 same codex --sandbox-apptainer
}
