#!/usr/bin/env bats
# What a session is given is collected in lists that belong to no container
# runtime (src/assets/launcher-common.sh, "what a session is given"), and only
# turned into docker's arguments at the end. These exercise the lists and
# docker's rendering of them directly, with the values that are awkward to
# stage through a whole launch. That the launcher as a whole still passes
# docker what v1.8.1's did is tests/integration/docker-parity.bats.
#
# The fragment is sourced as it is: it only defines things. The macOS job runs
# this under bash 3.2, which is where an empty array under `set -u` bites.

load '../helper'

setup() {
    common_setup
    AGENT=claude
    # shellcheck disable=SC1091
    source "$REPO_ROOT/src/assets/launcher-common.sh"
}
teardown() { common_teardown; }

# One element per line, so that an element holding a space reads as one.
lines() { [ $# -eq 0 ] || printf '%s\n' "$@"; }

@test "lists: with nothing to give, docker gets no arguments, and set -u survives" {
    run bash -uc 'source "$1"; session_env_reset; docker_env_args; docker_bind_args
        echo "${#DOCKER_ENV_ARGS[@]} ${#DOCKER_BIND_ARGS[@]}"' _ "$REPO_ROOT/src/assets/launcher-common.sh"
    assert_success
    [ "$output" = "0 0" ] || fail_with "expected no arguments"
}

@test "lists: a plain value is rendered as -e NAME=value, in the order it was added" {
    session_env_reset
    session_env_add FIRST one
    session_env_add SECOND 'two words'
    session_env_add THIRD ''
    docker_env_args
    [ "$(lines "${DOCKER_ENV_ARGS[@]}")" = '-e
FIRST=one
-e
SECOND=two words
-e
THIRD=' ] || fail_with "got: $(lines "${DOCKER_ENV_ARGS[@]}")"
}

@test "lists: a value is passed as it is, whatever is in it" {
    local v='a=b $HOME `id` "q" '"'"'s'"'"' \e ,c:d
second line'
    session_env_reset
    session_env_add AWKWARD "$v"
    docker_env_args
    [ "${#DOCKER_ENV_ARGS[@]}" -eq 2 ] || fail_with "one value became ${#DOCKER_ENV_ARGS[@]} arguments"
    [ "${DOCKER_ENV_ARGS[1]}" = "AWKWARD=$v" ] || fail_with "the value was changed: ${DOCKER_ENV_ARGS[1]}"
}

@test "lists: a secret is rendered by name only, and its value is in docker's environment" {
    session_env_reset
    session_env_add GIT_CONFIG_KEY_0 user.name
    session_secret_add SANDBOX_GIT_TOKEN 's3cret $x `y`'
    session_env_add GIT_CONFIG_COUNT 1
    # Collecting it must not be what exports it: until the container is
    # started, nothing the launcher runs has any business holding it.
    run bash -c 'printenv SANDBOX_GIT_TOKEN'
    assert_failure
    docker_env_args
    [ "$(lines "${DOCKER_ENV_ARGS[@]}")" = '-e
GIT_CONFIG_KEY_0=user.name
-e
SANDBOX_GIT_TOKEN
-e
GIT_CONFIG_COUNT=1' ] || fail_with "got: $(lines "${DOCKER_ENV_ARGS[@]}")"
    case "${DOCKER_ENV_ARGS[*]}" in *s3cret*) fail_with "the secret is in the arguments" ;; esac
    run bash -c 'printenv SANDBOX_GIT_TOKEN'
    assert_success
    [ "$output" = 's3cret $x `y`' ] || fail_with "docker would not find the secret in its environment"
}

@test "lists: the git part is what v1.8.1 passed, credential and all" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_unit_token"
    SANDBOX_GIT=1
    session_env_reset
    git_session_env
    docker_env_args
    [ "$(lines "${DOCKER_ENV_ARGS[@]}")" = '-e
GIT_CONFIG_KEY_0=user.name
-e
GIT_CONFIG_VALUE_0=Ada Lovelace
-e
GIT_CONFIG_KEY_1=user.email
-e
GIT_CONFIG_VALUE_1=ada@example.com
-e
SANDBOX_GIT_USER
-e
SANDBOX_GIT_TOKEN
-e
GIT_CONFIG_KEY_2=credential.https://github.com.helper
-e
GIT_CONFIG_VALUE_2=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f
-e
GIT_CONFIG_COUNT=3' ] || fail_with "got: $(lines "${DOCKER_ENV_ARGS[@]}")"
}

@test "lists: a second launch's list does not carry the first one's" {
    session_env_reset
    session_secret_add SANDBOX_GIT_TOKEN old
    session_env_reset
    session_env_add ONLY this
    docker_env_args
    [ "$(lines "${DOCKER_ENV_ARGS[@]}")" = '-e
ONLY=this' ] || fail_with "got: $(lines "${DOCKER_ENV_ARGS[@]}")"
}

@test "lists: a bind is three entries, and docker's -v says :ro only for a read-only one" {
    HOST_BINDS=("/data/one two" "/data/one two" ro  /srv/out /srv/out rw  /a/file.csv /a/file.csv ro)
    docker_bind_args
    [ "$(lines "${DOCKER_BIND_ARGS[@]}")" = '-v
/data/one two:/data/one two:ro
-v
/srv/out:/srv/out
-v
/a/file.csv:/a/file.csv:ro' ] || fail_with "got: $(lines "${DOCKER_BIND_ARGS[@]}")"
}

@test "lists: --sandbox-ro and --sandbox-rw fill the bind list, read-only ones first" {
    mkdir -p "$TESTDIR/ro dir" "$TESTDIR/rw dir" "$TESTDIR/proj"
    cd "$TESTDIR/proj"
    RO_PATHS=("$TESTDIR/ro dir"); RW_PATHS=("$TESTDIR/rw dir")
    local ro rw
    ro=$(cd "$TESTDIR/ro dir" && pwd -P); rw=$(cd "$TESTDIR/rw dir" && pwd -P)
    host_mount_args 2>/dev/null
    [ "$(lines "${HOST_BINDS[@]}")" = "$ro
$ro
ro
$rw
$rw
rw" ] || fail_with "got: $(lines "${HOST_BINDS[@]}")"
    [ "$(lines "${HOST_MOUNT_FLAGS[@]}")" = "--sandbox-ro=$ro
--sandbox-rw=$rw" ] || fail_with "got: $(lines "${HOST_MOUNT_FLAGS[@]}")"
}

# --- the sandbox's own directory ---------------------------------------------

@test "reserved: /opt/agent-sandbox and everything in it, and nothing beside it" {
    local p
    for p in /opt/agent-sandbox /opt/agent-sandbox/x /opt/agent-sandbox/codex/bin /opt /home/agent /etc relative; do
        reserved_container_path "$p" || fail_with "$p should be reserved"
    done
    for p in /opt/agent-sandboxes /opt/agent-sandbox-data/x /opt/proj /srv/x /home/agents/x /workspace; do
        ! reserved_container_path "$p" || fail_with "$p should not be reserved"
    done
}

@test "reserved: SANDBOX_WORKDIR is refused only where it would hide the sandbox's own directory" {
    local v
    for v in /opt/agent-sandbox /opt/agent-sandbox/x /opt; do
        SANDBOX_WORKDIR=$v
        case "$(workdir_refusal)" in
            "SANDBOX_WORKDIR=$v would mount the project over /opt/agent-sandbox"*) ;;
            *) fail_with "SANDBOX_WORKDIR=$v should be refused" ;;
        esac
    done
    # Everything else is used as given, the reserved paths included: that is
    # what v1.8.1 did, and people have these set.
    for v in '' /workspace /home/agent/proj /srv /mnt /etc /opt/proj /opt/agent-sandboxes /OPT/agent-sandbox; do
        SANDBOX_WORKDIR=$v
        [ -z "$(workdir_refusal)" ] || fail_with "SANDBOX_WORKDIR=$v should be accepted"
    done
}
