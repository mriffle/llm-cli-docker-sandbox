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

# --- Apptainer's rendering of the same lists ---------------------------------
# src/assets/launcher-apptainer.sh, sourced beside the fragment above. The
# values that matter are the ones Apptainer's own options split on: a comma,
# a colon and a quote in a path, and anything at all in a variable's value.

apptainer_fragment() {
    # shellcheck disable=SC1091
    source "$REPO_ROOT/src/assets/launcher-apptainer.sh"
}

@test "apptainer lists: a bind is one --mount argument, each field quoted, read-only marked" {
    apptainer_fragment
    [ "$(apptainer_mount_arg /data /data rw)" = 'type=bind,"source=/data","destination=/data"' ]
    [ "$(apptainer_mount_arg /data /mnt/data ro)" = 'type=bind,"source=/data","destination=/mnt/data",ro' ]
}

@test "apptainer lists: a comma, a colon and a space pass through, and a quote is doubled" {
    apptainer_fragment
    [ "$(apptainer_mount_arg '/a,b:c d' '/a,b:c d' ro)" = 'type=bind,"source=/a,b:c d","destination=/a,b:c d",ro' ]
    # As in a line of CSV, which is what Apptainer reads the value as.
    [ "$(apptainer_mount_arg '/say "hi"' '/x' rw)" = 'type=bind,"source=/say ""hi""","destination=/x"' ] \
        || fail_with "got: $(apptainer_mount_arg '/say "hi"' '/x' rw)"
    [ "$(apptainer_mount_arg '/a' '/q"' rw)" = 'type=bind,"source=/a","destination=/q"""' ]
}

@test "apptainer lists: binds come out shallowest destination first, and equals keep their order" {
    apptainer_fragment
    APT_BINDS=()
    apptainer_bind /p/proj /p/proj rw
    apptainer_bind /s/login /home/agent/.claude rw
    apptainer_bind /s/shared /home/agent/.claude/projects rw
    apptainer_bind /s/sock /egress ro
    apptainer_bind /p /p ro
    apptainer_bind /s/local /home/agent/.local rw
    apptainer_mount_args
    [ "$(lines "${APT_MOUNT_ARGS[@]}" | sed -n 's/.*"destination=\(.*\)".*/\1/p' | tr '\n' ' ')" \
        = '/egress /p /p/proj /home/agent/.claude /home/agent/.local /home/agent/.claude/projects ' ] \
        || fail_with "got: $(lines "${APT_MOUNT_ARGS[@]}")"
    # Every other argument is the option itself.
    [ "${APT_MOUNT_ARGS[0]}" = --mount ] && [ "${APT_MOUNT_ARGS[2]}" = --mount ]
    [ "${#APT_MOUNT_ARGS[@]}" -eq 12 ]
}

@test "apptainer lists: with no binds there are no arguments, and set -u survives" {
    run bash -uc 'AGENT=claude; source "$1"; source "$2"; APT_BINDS=(); apptainer_mount_args; echo "${#APT_MOUNT_ARGS[@]}"' _ \
        "$REPO_ROOT/src/assets/launcher-common.sh" "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    assert_success
    [ "$output" = 0 ] || fail_with "expected no arguments, got: $output"
}

@test "apptainer lists: the session's variables are exported one each, whatever is in the value, and the caller's are not" {
    apptainer_fragment
    export CALLERS_OWN=secret APPTAINERENV_EVIL=1 APPTAINER_BIND=/etc
    session_env_reset
    session_env_add PLAIN one
    # shellcheck disable=SC2016  # the literal text is the point
    session_env_add AWKWARD 'a$HOME`id`"q"'"'"'s'"'"',c:d \e'
    session_secret_add SANDBOX_GIT_TOKEN 'tok,en'
    local out
    out=$( apptainer_env_scrub; apptainer_env_export; env )
    printf '%s\n' "$out" | grep -qx 'APPTAINERENV_PLAIN=one'
    # shellcheck disable=SC2016
    printf '%s\n' "$out" | grep -qxF 'APPTAINERENV_AWKWARD=a$HOME`id`"q"'"'"'s'"'"',c:d \e' || fail_with "the awkward value did not arrive whole"
    printf '%s\n' "$out" | grep -qx 'APPTAINERENV_SANDBOX_GIT_TOKEN=tok,en'
    ! printf '%s\n' "$out" | grep -q -e '^CALLERS_OWN=' -e '^APPTAINERENV_EVIL=' -e '^APPTAINER_BIND=' || fail_with "the caller's environment got through"
    printf '%s\n' "$out" | grep -q '^PATH='
    # In this shell nothing was exported, and nothing lost.
    [ "$CALLERS_OWN" = secret ]
    ! env | grep -q '^APPTAINERENV_PLAIN=' || fail_with "the session's variables were exported in the launcher itself"
}

@test "apptainer lists: an exported variable that shares a name with one of the launcher's own does not take it away" {
    # Un-exported, not unset: the scrub happens in the shell that goes on to
    # use these.
    run bash -uc 'export AGENT=claude APT_SIF=/from/the/environment; source "$1"; source "$2"
        APT_SIF=/the/image; ( apptainer_env_scrub; echo "$AGENT $APT_SIF"; env | grep -c "^APT_SIF=" )' _ \
        "$REPO_ROOT/src/assets/launcher-common.sh" "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    [ "$(printf '%s\n' "$output" | head -1)" = 'claude /the/image' ] || fail_with "got: $output"
    [ "$(printf '%s\n' "$output" | sed -n 2p)" = 0 ]
}

@test "apptainer lists: what counts as inside a directory" {
    apptainer_fragment
    path_within /a/b /a/b
    path_within /a/b/c /a/b
    path_within /a/b /
    ! path_within /a/bc /a/b
    ! path_within /a /a/b
}

@test "apptainer lists: the paths Apptainer uses are reserved under its runtime, and are ordinary under Docker" {
    local p
    RUNTIME=apptainer
    for p in /egress /egress/x /environment /singularity /.singularity.d /.singularity.d/env; do
        reserved_container_path "$p" || fail_with "$p is not reserved under Apptainer"
    done
    ! reserved_container_path /egress-data || fail_with "/egress-data is reserved, and is nobody's"
    RUNTIME=docker
    for p in /egress /environment /singularity /.singularity.d; do
        ! reserved_container_path "$p" || fail_with "$p is reserved under Docker"
    done
    reserved_container_path /opt/agent-sandbox
}

@test "apptainer lists: a session's files go where SANDBOX_SESSION_DIR says, then under TMPDIR, then under /tmp" {
    apptainer_fragment
    mkdir -p "$TESTDIR/job" "$TESTDIR/named"
    # The scheduler's directory for a job, when there is one.
    unset SANDBOX_SESSION_DIR
    TMPDIR="$TESTDIR/job"
    [ "$(session_parent)" = "$TESTDIR/job" ]
    [ "$(session_base)" = "$TESTDIR/job/agent-sandbox-$(id -u)" ]
    # As macOS writes it.
    TMPDIR="$TESTDIR/job/"
    [ "$(session_parent)" = "$TESTDIR/job" ]
    unset TMPDIR
    [ "$(session_parent)" = /tmp ]
    # The setting wins, and is taken as given: it is refused later if it
    # cannot be used, and never passed over.
    TMPDIR="$TESTDIR/job"
    SANDBOX_SESSION_DIR="$TESTDIR/named"
    [ "$(session_parent)" = "$TESTDIR/named" ]
    SANDBOX_SESSION_DIR="$TESTDIR/not-there"
    [ "$(session_parent)" = "$TESTDIR/not-there" ]
}

@test "apptainer lists: a TMPDIR that cannot be used is passed over for /tmp" {
    apptainer_fragment
    unset SANDBOX_SESSION_DIR
    local bad
    mkdir -p "$TESTDIR/a:b" "$TESTDIR/c,d"
    : > "$TESTDIR/a-file"
    # Stale, as a job's directory is once the job has ended; a file; a name
    # Apptainer cannot be given; a relative path; and empty.
    for bad in "$TESTDIR/gone" "$TESTDIR/a-file" "$TESTDIR/a:b" "$TESTDIR/c,d" relative/path ''; do
        TMPDIR=$bad
        [ "$(session_parent)" = /tmp ] || fail_with "TMPDIR=$bad gave $(session_parent)"
    done
}

# ---------------------------------------------------------------------------
# Asking git for a credential, with the real git. The project's .git/config is
# the session's to write, and git runs what it names.
# ---------------------------------------------------------------------------

real_git() {
    PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin")
    command -v git >/dev/null 2>&1 || skip "git is not installed"
    mkdir -p "$TESTDIR/work/proj"
    cd "$TESTDIR/work/proj"
    git init -q .
    git remote add origin https://example.invalid/x.git
}

@test "git: a credential helper or a prompt program left in the project is not run on the host" {
    real_git
    printf '#!/bin/sh\n: > "%s/ran"\necho planted\n' "$TESTDIR" > "$TESTDIR/planted"
    chmod 755 "$TESTDIR/planted"
    git config credential.helper "!f(){ '$TESTDIR/planted'; echo username=u; echo password=planted; }; f"
    git config credential.https://example.invalid.helper "!'$TESTDIR/planted'"
    git config core.askPass "$TESTDIR/planted"
    printf '[credential]\n\thelper = "!%s/planted"\n' "$TESTDIR" > "$TESTDIR/work/proj/more"
    git config include.path ../more
    # As it would have been: the test plants something that works.
    printf 'protocol=https\nhost=example.invalid\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill >/dev/null 2>&1 || true
    [ -e "$TESTDIR/ran" ] || fail_with "nothing planted here runs; the test proves nothing"
    rm -f "$TESTDIR/ran"
    ! git_resolve_cred example.invalid || fail_with "a credential came from the project: $GIT_CRED_TOKEN"
    [ ! -e "$TESTDIR/ran" ] || fail_with "what the project named was run on the host"
}

@test "git: of two accounts on one host, the one the repository names is asked for" {
    real_git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://work:second@example.invalid\n' > "$HOME/.git-credentials"
    git_resolve_cred example.invalid || fail_with "the store was not asked"
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = personal:first ] || fail_with "got $GIT_CRED_USER:$GIT_CRED_TOKEN"
    git config credential.https://example.invalid.username work
    git_resolve_cred example.invalid || fail_with "the store was not asked for the account"
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = work:second ] || fail_with "another account's token: $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # For that host and no other, and one the store has nothing for is no
    # credential, not somebody else's.
    ! git_resolve_cred other.invalid || fail_with "got $GIT_CRED_USER:$GIT_CRED_TOKEN for another host"
    git config credential.https://example.invalid.username nobody
    ! git_resolve_cred example.invalid || fail_with "got $GIT_CRED_USER:$GIT_CRED_TOKEN for an account that has none"
}

@test "apptainer: a directory is itself under another name, above and below" {
    # shellcheck disable=SC1091
    source "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    # A second name that is no link, as a filesystem mounted twice has, cannot
    # be made here. A link that nothing has resolved stands in for one: it is
    # another path to the same directory.
    mkdir -p "$TESTDIR/home/state/apptainer" "$TESTDIR/top" "$TESTDIR/other"
    ln -s "$TESTDIR/home" "$TESTDIR/top/again"
    path_within "$TESTDIR/top/again/state/apptainer/x" "$TESTDIR/home/state/apptainer" || fail_with "inside, by its other name"
    path_within "$TESTDIR/home/state/apptainer" "$TESTDIR/top/again" || fail_with "containing it, by its other name"
    ! path_within "$TESTDIR/home/state/apptainer" "$TESTDIR/other" || fail_with "something else"
    ! path_within "$TESTDIR/home/state/apptainer-not" "$TESTDIR/home/state/apptainer" || fail_with "a name that only begins the same"
    path_within /anything / || fail_with "everything is inside /"
    # And a mount somewhere below what is bound, which a bind takes along.
    export SANDBOX_FAKE_MOUNTINFO="$TESTDIR/mountinfo"
    : > "$SANDBOX_FAKE_MOUNTINFO"
    ! path_shows "$TESTDIR/top" "$TESTDIR/home/state/apptainer" || fail_with "nothing is mounted there"
    printf '40 1 8:1 / %s rw - ext4 none rw\n' "$TESTDIR/top/again" > "$SANDBOX_FAKE_MOUNTINFO"
    path_shows "$TESTDIR/top" "$TESTDIR/home/state/apptainer" || fail_with "a mount below the bind was not seen"
    ln -s "$TESTDIR/home" "$TESTDIR/top/a gain"
    printf '40 1 8:1 / %s rw - ext4 none rw\n' "$TESTDIR/top/a\\040gain" > "$SANDBOX_FAKE_MOUNTINFO"
    path_shows "$TESTDIR/top" "$TESTDIR/home/state/apptainer" || fail_with "nor one with a space in its name"
}

@test "git: the user's own helper still answers, also one chosen by directory, and once" {
    real_git
    git config --global credential.helper "!f(){ echo asked >> '$TESTDIR/asked'; echo username=ada; echo password=first; }; f"
    git_resolve_cred example.invalid || fail_with "the user's helper was not asked"
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = ada:first ] || fail_with "got $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # A second account for the projects in one directory, as includeIf is used.
    local v; v=$(git --version | sed 's/[^0-9]*\([0-9]*\.[0-9]*\).*/\1/')
    ! version_gt 2.31 "$v" || skip "git $v cannot be handed settings in its environment"
    printf '[credential]\n\thelper =\n\thelper = "!f(){ echo asked >> \\"%s/asked\\"; echo username=ada; echo password=work; }; f"\n' "$TESTDIR" > "$TESTDIR/work.inc"
    git config --global "includeIf.gitdir:$(cd "$TESTDIR/work" && pwd -P)/.path" "$TESTDIR/work.inc"
    [ "$(git config --get-all credential.helper | grep -c 'password=work')" -eq 1 ] || skip "this git does not take the condition"
    : > "$TESTDIR/asked"
    git_resolve_cred example.invalid || fail_with "nothing answered"
    [ "$GIT_CRED_TOKEN" = work ] || fail_with "the account for this directory was not used: $GIT_CRED_TOKEN"
    [ "$(grep -c asked "$TESTDIR/asked")" -eq 1 ] || fail_with "a helper was asked more than once"
    # Nothing of this stays in the launcher's own environment.
    [ -z "${GIT_CONFIG_COUNT:-}" ] || fail_with "GIT_CONFIG_COUNT was left set"
}
