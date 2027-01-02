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
    # What the launcher shares with the installer, which the build splices
    # into launcher-common.sh, and launcher-common.sh itself.
    # shellcheck disable=SC1091
    source "$REPO_ROOT/src/lib/shared.sh"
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

@test "lists: the git part is what v1.8.1 passed, credential and all, and gh's login" {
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
GH_TOKEN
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
    ! path_within /a/bc /a/b || false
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

@test "apptainer lists: a link is followed as the kernel follows it: relative, through .., to nothing, and round in a circle" {
    apptainer_fragment
    # link_trail takes a path a step at a time where `cd && pwd -P` would
    # do, so that it can name every link on the way and a far end that
    # cannot be entered. Where the kernel can answer, the two must agree.
    local base s got want
    base=$(cd "$TESTDIR" && pwd -P)
    s="$base/a/b/state"
    mkdir -p "$s" "$base/a/store/login" "$base/deep/inner" "$base/deep/store2/login" "$base/area"
    end_of() { link_trail "$s" "$1" | awk 'prev == "end" { print } { prev = $0 }'; }
    links_of() { link_trail "$s" "$1" | awk 'prev == "link" { print } { prev = $0 }'; }

    # A relative link is read from the directory the link is in.
    ln -s ../../store/login "$s/rel"
    want=$(cd "$s/rel" && pwd -P)
    [ "$want" = "$base/a/store/login" ] || fail_with "the test's own tree: $want"
    [ "$(end_of rel)" = "$want" ] || fail_with "a relative link led to: $(end_of rel)"
    [ -z "$(links_of rel)" ] || fail_with "one link, and more were named: $(links_of rel)"

    # `..` after a link is the parent of where the link led, not of where it
    # was: via -> ../deep/inner, so via/.. is deep.
    ln -s ../deep/inner "$base/area/via"
    ln -s "$base/area/via/../store2/login" "$s/up"
    want=$(cd "$s/up" && pwd -P)
    [ "$want" = "$base/deep/store2/login" ] || fail_with "the test's own tree: $want"
    [ "$(end_of up)" = "$want" ] || fail_with "through .. after a link it led to: $(end_of up)"
    [ "$(links_of up)" = "$base/area/via" ] || fail_with "the link on the way: $(links_of up)"

    # And `..` in a relative link's own text, above the state directory.
    ln -s ../state/../../store/./login "$s/dots"
    [ "$(end_of dots)" = "$(cd "$s/dots" && pwd -P)" ] || fail_with "with dots in it, it led to: $(end_of dots)"

    # To nothing: as the link writes it, from the last place that is there.
    ln -s ../../store/nothing/login "$s/gone"
    [ "$(end_of gone)" = "$base/a/store/nothing/login" ] || fail_with "a link to nothing led to: $(end_of gone)"

    # Round in a circle: it ends, having followed no more links than a
    # kernel would, and names no far end.
    ln -s "$base/l2" "$base/l1"
    ln -s "$base/l1" "$base/l2"
    ln -s "$base/l1" "$s/loop"
    got=$(link_trail "$s" loop)
    [ -z "$(printf '%s\n' "$got" | awk 'prev == "end" { print } { prev = $0 }')" ] || fail_with "a circle of links has a far end: $got"
    [ "$(printf '%s\n' "$got" | grep -c '^link$')" -le 40 ] || fail_with "more links were followed than a kernel follows"
}

@test "apptainer lists: the machine's name goes into a session's hosts file only when it is a plain name" {
    apptainer_fragment
    APT_SESS="$TESTDIR"
    # What `hostname` prints is written into a file as a line of its own.
    hostname() { printf 'node07.example\n'; }
    apptainer_hosts_file
    grep -qx '127.0.1.1 node07.example' "$TESTDIR/hosts" || fail_with "a plain name is not in it: $(cat "$TESTDIR/hosts")"
    hostname() { printf 'odd name\n10.0.0.1 registry.example\n'; }
    apptainer_hosts_file
    [ "$(cat "$TESTDIR/hosts")" = '127.0.0.1 localhost
::1 localhost ip6-localhost ip6-loopback' ] || fail_with "a name that is no name wrote: $(cat "$TESTDIR/hosts")"
    hostname() { printf 'a b\n'; }
    apptainer_hosts_file
    ! grep -q '127.0.1.1' "$TESTDIR/hosts" || fail_with "a name with a space in it: $(cat "$TESTDIR/hosts")"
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

@test "git: the account a remote's own URL names is the one asked for, as git asks" {
    real_git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://work:second@example.invalid\nhttps://me%%40corp.example:third@example.invalid\n' > "$HOME/.git-credentials"
    git remote set-url origin https://work@example.invalid/x.git
    # What git itself answers for that URL: the test stages what it says.
    [ "$(printf 'url=https://work@example.invalid/x.git\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill | sed -n 's/^password=//p')" = second ] \
        || fail_with "git does not pick the account from the URL here; the test proves nothing"
    git_resolve_cred example.invalid || fail_with "the store was not asked"
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = work:second ] || fail_with "another account's token: $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # Before an account that a setting names, as git has it.
    git config credential.https://example.invalid.username personal
    git_resolve_cred example.invalid
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = work:second ] || fail_with "the setting won over the URL: $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # A password in the URL is not part of the name.
    git remote set-url origin https://work:hunter2@example.invalid/x.git
    git_resolve_cred example.invalid
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = work:second ] || fail_with "with a password in the URL: $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # An address for a name, written as a URL writes it.
    git remote set-url origin 'https://me%40corp.example@example.invalid/x.git'
    git_resolve_cred example.invalid
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = 'me@corp.example:third' ] || fail_with "an encoded name: $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # A name with a line break in it is no name: nothing of it reaches the
    # request, and the setting is what is left.
    git remote set-url origin 'https://x%0ahost=other.invalid@example.invalid/x.git'
    [ -z "$(git_url_user "$(git config --get remote.origin.url)")" ] || fail_with "a name with a line break in it was taken"
    git_resolve_cred example.invalid
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = personal:first ] || fail_with "after a name that is none: $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # The URL of one host says nothing about another.
    git remote set-url origin https://work@example.invalid/x.git
    ! git_resolve_cred other.invalid || fail_with "got $GIT_CRED_USER:$GIT_CRED_TOKEN for another host"
    # And the parts by themselves.
    [ "$(git_url_user https://ada@h.example/x)" = ada ]
    [ -z "$(git_url_user https://h.example/x)" ]
    [ -z "$(git_url_user git@h.example:x/y.git)" ]
    [ -z "$(git_url_user 'https://@h.example/x')" ]
    [ -z "$(git_url_user 'https://100%@h.example/x')" ]
    [ -z "$(git_url_user 'https://a%zzb@h.example/x')" ]
    [ -z "$(git_url_user 'https://a%00b@h.example/x' 2>&1)" ]
    [ "$(git_url_user 'https://a%2Fb@h.example/x')" = a/b ]
    # A line break at the end is a control character like any other: `$( )`
    # dropped it before it was looked for, and the name was `work`.
    [ -z "$(git_url_user 'https://work%0A@h.example/x')" ] || fail_with "a name that ends in a line break was taken"
    [ -z "$(git_url_user 'https://work%0a%0A@h.example/x')" ] || fail_with "a name that ends in two line breaks was taken"
    # A backslash is a character of the name (a Windows domain's), not the
    # beginning of an escape for printf to read.
    [ "$(git_url_user 'https://CORP\jdoe@h.example/x')" = 'CORP\jdoe' ] || fail_with "a backslash in a name: $(git_url_user 'https://CORP\jdoe@h.example/x')"
    [ "$(git_url_user 'https://a\x41b@h.example/x')" = 'a\x41b' ] || fail_with "an escape of printf's own was read in a name"
    [ "$(git_url_user 'https://a\nb@h.example/x')" = 'a\nb' ] || fail_with "a backslash and an n became a line break"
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
    path_within /anything // || fail_with "everything is inside the root, however it is spelled"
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

@test "git: a repository that clears the helpers gets no credential, as in v1.8.1" {
    # `helper =` with nothing after it is how a repository says "no helper
    # here". Passed over with the repository's other settings, it left the
    # user's own helper to answer, and a token was forwarded where v1.8.1
    # found none.
    real_git
    local v; v=$(git --version | sed 's/[^0-9]*\([0-9]*\.[0-9]*\).*/\1/')
    ! version_gt 2.31 "$v" || skip "git $v cannot be handed settings in its environment"
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\n' > "$HOME/.git-credentials"
    git_resolve_cred example.invalid || fail_with "the store was not asked"
    git config credential.helper ''
    # As git itself answers in the repository: nothing.
    [ -z "$(printf 'protocol=https\nhost=example.invalid\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null | grep '^password=')" ] \
        || fail_with "git itself finds a credential here; the test proves nothing"
    ! git_resolve_cred example.invalid || fail_with "a token was found though the repository cleared the helpers: $GIT_CRED_TOKEN"
    # It is no helper that was passed over: nothing to say.
    ! git_repo_passed example.invalid || fail_with "a note about: ${GIT_REPO_PASSED[*]}"
    # Under a URL it clears for that host alone, and git does the matching.
    git config --unset credential.helper
    git config credential.https://other.invalid.helper ''
    git_resolve_cred example.invalid || fail_with "cleared for another host, and nothing answered for this one"
    git config credential.https://example.invalid.helper ''
    ! git_resolve_cred example.invalid || fail_with "cleared under the host's URL, and still answered: $GIT_CRED_TOKEN"
    # A helper after the empty one is the repository's own, and is not run.
    printf '#!/bin/sh\n: > "%s/ran"\n' "$TESTDIR" > "$TESTDIR/planted"; chmod 755 "$TESTDIR/planted"
    git config --add credential.https://example.invalid.helper "!'$TESTDIR/planted'"
    ! git_resolve_cred example.invalid || fail_with "answered: $GIT_CRED_TOKEN"
    [ ! -e "$TESTDIR/ran" ] || fail_with "the repository's helper ran"
    git_repo_passed example.invalid && [ "${GIT_REPO_PASSED[*]}" = credential.helper ] || fail_with "said: ${GIT_REPO_PASSED[*]-nothing}"
}

@test "git: a setting of the repository's that is passed over is named, whatever it is" {
    # The user's own helper may read such a setting for itself (Git Credential
    # Manager reads credential.namespace), and asked from outside the
    # repository it no longer finds it: another token than v1.8.1 forwarded,
    # and nothing said.
    real_git
    git config --global credential.helper "!f(){ echo username=ada; echo password=first; }; f"
    GIT_CRED_ASKED=1
    run git_repo_note example.invalid
    [ -z "$output" ] || fail_with "said, with nothing set: $output"
    # The account's name is used, so there is nothing to say about it.
    git config credential.https://example.invalid.username ada
    run git_repo_note example.invalid
    [ -z "$output" ] || fail_with "said of the account's name: $output"
    git config credential.namespace work
    run git_repo_note example.invalid
    [ "$output" = 'sandbox: --sandbox-git: the credential.namespace this repository sets is not used for example.invalid,
sandbox:   because a session can change it. Set it in your global git config instead.' ] || fail_with "got: $output"
    # With a helper, which comes first, and the rest in the order git has
    # them; a second of one name is said once; and one under another host's
    # URL is not this host's.
    git config credential.helper "!true"
    git config credential.https://example.invalid.useHttpPath true
    git config credential.https://example.invalid/x.namespace other
    git config credential.https://other.invalid.provider github
    run git_repo_note example.invalid
    [ "$output" = 'sandbox: --sandbox-git: the credential.helper, credential.usehttppath and credential.namespace this repository sets are not used for example.invalid,
sandbox:   because a session can change them. Set them in your global git config instead.' ] || fail_with "got: $output"
    # The user's own settings are theirs, and used.
    git config --unset-all credential.helper; git config --unset credential.namespace
    git config --unset credential.https://example.invalid.useHttpPath; git config --unset credential.https://example.invalid/x.namespace
    git config --global credential.namespace mine
    run git_repo_note example.invalid
    [ -z "$output" ] || fail_with "said of the user's own setting: $output"
    # And nothing is said when git's helpers were not asked at all.
    git config credential.namespace work
    GIT_CRED_ASKED=''
    run git_repo_note example.invalid
    [ -z "$output" ] || fail_with "said though no helper was asked: $output"
}

@test "git: a caller whose environment names the repository does not have its helper run" {
    # GIT_DIR in the environment is where git looks, wherever it is started.
    real_git
    printf '#!/bin/sh\n: > "%s/ran"\necho username=u; echo password=planted\n' "$TESTDIR" > "$TESTDIR/planted"
    chmod 755 "$TESTDIR/planted"
    git config credential.helper "!'$TESTDIR/planted'"
    export GIT_DIR="$TESTDIR/work/proj/.git" GIT_WORK_TREE="$TESTDIR/work/proj"
    # As it would have been: with these set, git asked from / still asks here.
    ( cd / && printf 'protocol=https\nhost=example.invalid\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill >/dev/null 2>&1 ) || true
    [ -e "$TESTDIR/ran" ] || fail_with "nothing planted here runs; the test proves nothing"
    rm -f "$TESTDIR/ran"
    ! git_resolve_cred example.invalid || fail_with "a credential came from the project: $GIT_CRED_TOKEN"
    [ ! -e "$TESTDIR/ran" ] || fail_with "the project's helper ran on the host"
    # The caller's own are as they were.
    [ "$GIT_DIR" = "$TESTDIR/work/proj/.git" ] || fail_with "GIT_DIR was changed for the caller"
}

@test "git: an account name with a line break in it is not put into the request" {
    # The name is the repository's to set, and the request is lines of
    # key=value: a name that went on to say `host=` asked for another host's
    # credential, and that host's token was forwarded for this one.
    real_git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://bob:others@other.invalid\n' > "$HOME/.git-credentials"
    printf '[credential "https://example.invalid"]\n\tusername = "alice\\nhost=other.invalid\\nusername=bob"\n' >> .git/config
    # The check on the check: git does read it as three lines.
    [ "$(git config --get-urlmatch credential.username https://example.invalid | wc -l)" -eq 3 ] \
        || fail_with "this git does not give the name back with its line breaks; the test proves nothing"
    git_resolve_cred example.invalid || fail_with "nothing answered"
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = personal:first ] || fail_with "got $GIT_CRED_USER:$GIT_CRED_TOKEN"
}

@test "git: a helper of the user's own that has no answer is asked once, not twice" {
    # The user's settings are handed over, and git reads them from the user's
    # own files besides: the empty value in front is what keeps a helper from
    # being on the list twice. One that answers ends the asking, so only one
    # that has nothing to say shows it.
    real_git
    local v; v=$(git --version | sed 's/[^0-9]*\([0-9]*\.[0-9]*\).*/\1/')
    ! version_gt 2.31 "$v" || skip "git $v cannot be handed settings in its environment"
    git config --global credential.helper "!f(){ echo asked >> '$TESTDIR/asked'; }; f"
    : > "$TESTDIR/asked"
    ! git_resolve_cred example.invalid || fail_with "a credential from a helper that gives none: $GIT_CRED_TOKEN"
    [ "$(grep -c asked "$TESTDIR/asked")" -eq 1 ] || fail_with "the helper was asked $(grep -c asked "$TESTDIR/asked") times"
}

@test "git: a helper the caller set in the environment or on git's own command line still answers" {
    # Settings of the scope git calls "command". They are the caller's, like
    # the ones in their files, and are behind the empty value that clears the
    # list: left out there, they were cleared with it.
    real_git
    local v; v=$(git --version | sed 's/[^0-9]*\([0-9]*\.[0-9]*\).*/\1/')
    ! version_gt 2.31 "$v" || skip "git $v cannot be handed settings in its environment"
    # With a helper in the user's own file as well, one that has no answer:
    # it is what puts the empty value on the list at all.
    git config --global credential.helper "!f(){ :; }; f"
    export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=credential.helper
    export GIT_CONFIG_VALUE_0='!f(){ echo username=ada; echo password=from-the-environment; }; f'
    # As git itself answers here.
    [ "$(printf 'protocol=https\nhost=example.invalid\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null | sed -n 's/^password=//p')" = from-the-environment ] \
        || fail_with "git itself does not use it; the test proves nothing"
    git_resolve_cred example.invalid || fail_with "the caller's own helper was not asked"
    [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = ada:from-the-environment ] || fail_with "got $GIT_CRED_USER:$GIT_CRED_TOKEN"
    # And the caller's own are as they were afterwards.
    [ "$GIT_CONFIG_COUNT" = 1 ] && [ "$GIT_CONFIG_KEY_0" = credential.helper ] || fail_with "the caller's settings were changed"
}

@test "git: a count in the environment that git takes and that is no plain number does not stop the asking" {
    # git reads " 0" and "+0" as 0. Put into a variable's name as it stands,
    # either is no name, and the settings that follow have no first one.
    real_git
    local v c; v=$(git --version | sed 's/[^0-9]*\([0-9]*\.[0-9]*\).*/\1/')
    ! version_gt 2.31 "$v" || skip "git $v cannot be handed settings in its environment"
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\n' > "$HOME/.git-credentials"
    for c in ' 0' '+0'; do
        export GIT_CONFIG_COUNT="$c"
        git config --get credential.helper >/dev/null 2>&1 || skip "this git does not take \"$c\" for a count"
        git_resolve_cred example.invalid || fail_with "nothing answered with GIT_CONFIG_COUNT=\"$c\""
        [ "$GIT_CRED_TOKEN" = first ] || fail_with "got $GIT_CRED_TOKEN"
    done
}

# A git that lacks what an old one lacks, in front of the real one: before
# 2.31 git takes no settings from the environment, and before 2.26 it cannot
# say whose a setting is either. Ubuntu 20.04 has 2.25. Call after real_git.
old_git() {
    local real; real=$(command -v git)
    mkdir -p "$TESTDIR/oldgit"
    {
        printf '#!/bin/sh\nunset GIT_CONFIG_COUNT\n'
        if [ "$1" = 2.25 ]; then
            # shellcheck disable=SC2016  # the wrapper's own text
            printf 'for a in "$@"; do [ "$a" != --show-scope ] || { echo "error: unknown option" >&2; exit 129; }; done\n'
            printf 'case "$1" in --version) echo "git version 2.25.1"; exit 0 ;; esac\n'
        else
            printf 'case "$1" in --version) echo "git version 2.30.2"; exit 0 ;; esac\n'
        fi
        printf 'exec "%s" "$@"\n' "$real"
    } > "$TESTDIR/oldgit/git"
    chmod 755 "$TESTDIR/oldgit/git"
    PATH="$TESTDIR/oldgit:$PATH"
    GIT_KNOWS=''
}

@test "git: one too old to be handed settings is asked only where nothing would be lost by it" {
    # git_host_fill hands the user's own settings to a git started outside
    # the project. An old git ignores them, and answered from the user's
    # unconditional helper: another account than the directory's, or a token
    # for a repository that had said "no helper here", and nothing said.
    real_git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\n' > "$HOME/.git-credentials"
    # The current git: able, and asked as ever.
    git_knows || skip "this git is itself too old to be handed settings"
    git_resolve_cred example.invalid || fail_with "the store was not asked"
    [ "$GIT_CRED_TOKEN" = first ] || fail_with "the store answered $GIT_CRED_TOKEN"

    local v
    for v in 2.30 2.25; do
        old_git "$v"
        ! git_knows || fail_with "the stand-in for git $v was taken for one that can be handed settings"
        git config --unset credential.helper 2>/dev/null || true
        git config --global --unset-all includeIf."gitdir:$(cd "$TESTDIR/work" && pwd -P)/".path 2>/dev/null || true

        # Nothing depends on the project: asked, and answered, as before.
        git_resolve_cred example.invalid || fail_with "git $v: nothing forwarded though the settings are the same everywhere"
        [ "$GIT_CRED_USER:$GIT_CRED_TOKEN" = personal:first ] || fail_with "git $v: got $GIT_CRED_USER:$GIT_CRED_TOKEN"
        [ -z "$GIT_CRED_TOO_OLD" ] || fail_with "git $v: said to be too old where nothing depends on the project"
        [ -n "$GIT_CRED_ASKED" ] || fail_with "git $v: git's helpers were not asked"
        # The account's name is read in the project and goes into the request
        # whichever git this is: it is no difference.
        git config credential.https://example.invalid.username personal
        git_resolve_cred example.invalid || fail_with "git $v: an account's name in the repository stopped the asking"
        git config --unset credential.https://example.invalid.username

        # The repository says "no helper here": v1.8.1 found no credential.
        git config credential.helper ''
        ! git_resolve_cred example.invalid || fail_with "git $v: a token for a repository that cleared the helpers: $GIT_CRED_TOKEN"
        [ -n "$GIT_CRED_TOO_OLD" ] || fail_with "git $v: not said to be too old"
        git config --unset credential.helper

        # A helper of the repository's own: not run, nothing forwarded.
        printf '#!/bin/sh\n: > "%s/ran"\necho username=u; echo password=planted\n' "$TESTDIR" > "$TESTDIR/planted"
        chmod 755 "$TESTDIR/planted"
        git config credential.helper "!'$TESTDIR/planted'"
        ! git_resolve_cred example.invalid || fail_with "git $v: forwarded $GIT_CRED_TOKEN with a helper of the repository's set"
        [ ! -e "$TESTDIR/ran" ] || fail_with "git $v: the repository's helper ran"
        [ -n "$GIT_CRED_TOO_OLD" ] || fail_with "git $v: not said to be too old, with a helper of the repository's set"
        git config --unset credential.helper

        # The user's own account for this directory: v1.8.1 forwarded it, and
        # this git cannot be told of it.
        printf '[credential]\n\thelper =\n\thelper = "!f(){ echo username=work; echo password=WORKTOKEN; }; f"\n' > "$TESTDIR/work.inc"
        git config --global "includeIf.gitdir:$(cd "$TESTDIR/work" && pwd -P)/.path" "$TESTDIR/work.inc"
        [ "$(git config --get-all credential.helper | grep -c WORKTOKEN)" -eq 1 ] || skip "this git does not take the condition"
        ! git_resolve_cred example.invalid || fail_with "git $v: forwarded $GIT_CRED_USER:$GIT_CRED_TOKEN where the directory's account is work"
        [ -n "$GIT_CRED_TOO_OLD" ] || fail_with "git $v: not said to be too old"
        PATH=${PATH#"$TESTDIR/oldgit:"}
    done
    # And the git that can be handed them gives the directory's account.
    GIT_KNOWS=''
    git_resolve_cred example.invalid || fail_with "nothing answered under the current git"
    [ "$GIT_CRED_TOKEN" = WORKTOKEN ] || fail_with "the current git forwarded $GIT_CRED_TOKEN"
    [ -z "$GIT_CRED_TOO_OLD" ] || fail_with "the current git was called too old"
}

@test "git: a GIT_DIR in the caller's environment does not make an old git's two answers one" {
    # git_asks_alike reads the credential settings in the project and again
    # outside it. With GIT_DIR exported, as a hook or a wrapper script has
    # it, "outside" was the same repository still: the two were alike, the old
    # git was asked from outside, and it answered with the user's own helper
    # for a repository that had said "no helper here".
    real_git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\n' > "$HOME/.git-credentials"
    git_knows || skip "this git is itself too old to be handed settings"
    old_git 2.30
    git config credential.helper ''
    ! git_resolve_cred example.invalid || fail_with "without GIT_DIR: a token for a repository that cleared the helpers; the test proves nothing"
    GIT_DIR="$(pwd -P)/.git"; export GIT_DIR
    [ -z "$(git config --get credential.helper)" ] && git config --get-all credential.helper >/dev/null \
        || fail_with "the repository's setting is not seen through GIT_DIR; the test proves nothing"
    ! git_resolve_cred example.invalid || fail_with "with GIT_DIR exported, forwarded $GIT_CRED_USER:$GIT_CRED_TOKEN for a repository that cleared the helpers"
    [ -n "$GIT_CRED_TOO_OLD" ] || fail_with "not said to be too old"
    [ -z "$GIT_CRED_ASKED" ] || fail_with "git's helpers were asked"
    unset GIT_DIR
}

@test "paths: a file directly in the root has one slash, not two" {
    # The directory of /name is "/", and "/" + "/" + name is "//name": no
    # refusal's pattern matches that, and a mount of it is named wrongly.
    # Shown with a root that is staged, since no file is promised in a real
    # one: the directory of anything is the root here.
    mkdir -p "$TESTDIR/d"
    : > "$TESTDIR/d/file"
    local got
    got=$(cd() { :; }; pwd() { printf '/\n'; }
          resolve_host_path "$TESTDIR/d/file") || fail_with "not resolved"
    [ "$got" = /file ] || fail_with "a file in the root: $got"
    # A real one, where the machine has one.
    local f
    for f in /* /.[!.]*; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        [ "$(resolve_host_path "$f")" = "$f" ] || fail_with "$f resolved to $(resolve_host_path "$f")"
        break
    done
    # And a link there to a file, whose target is put after the directory.
    for f in /* /.[!.]*; do
        [ -L "$f" ] && [ -f "$f" ] || continue
        case "$(resolve_host_path "$f")" in //*) fail_with "$f resolved to $(resolve_host_path "$f")" ;; esac
        break
    done
}

@test "paths: a physical path has one slash at its head, however the directory was entered" {
    # bash's `pwd -P` keeps exactly two, and no refusal's pattern matched.
    [ "$(one_root //usr/share)" = /usr/share ]
    [ "$(one_root ///usr)" = /usr ]
    [ "$(one_root /usr//share)" = /usr//share ]
    [ "$(one_root /)" = / ]
    [ "$(one_root //)" = / ]
    mkdir -p "$TESTDIR/d/sub"
    : > "$TESTDIR/d/file"
    local phys; phys=$(cd "$TESTDIR/d" && pwd -P)
    [ "$(resolve_host_path "/$TESTDIR/d")" = "$phys" ] || fail_with "a directory: $(resolve_host_path "/$TESTDIR/d")"
    [ "$(resolve_host_path "/$TESTDIR/d/file")" = "$phys/file" ] || fail_with "a file: $(resolve_host_path "/$TESTDIR/d/file")"
    # A file whose name begins with a dash, given by that name alone, is a
    # file: `dirname -n` is an option to dirname, and its error left the
    # directory in the file's place.
    : > "$TESTDIR/d/-n"
    [ "$(cd "$TESTDIR/d" && resolve_host_path -n 2>&1)" = "$phys/-n" ] || fail_with "a file named -n: $(cd "$TESTDIR/d" && resolve_host_path -n 2>&1)"
    cd "/$TESTDIR/d/sub"
    [ "$(host_workdir)" = "$phys/sub" ] || fail_with "the project: $(host_workdir)"
}

@test "git: a remote whose host has a newline, a space or an escape in it is no host" {
    # The host is printed, and the URL is the project's to write: the rest of
    # it came out as a line in the launcher's own voice.
    ! git_url_host 'https://example.invalid
sandbox: your login has expired/x.git' || fail_with "a newline"
    ! git_url_host 'https://example.invalid sandbox/x.git' || fail_with "a space"
    ! git_url_host "https://example$(printf '\033')[2Jinvalid/x.git" || fail_with "an escape"
    [ "$(git_url_host 'https://ada@git.example.invalid:8443/x.git')" = git.example.invalid:8443 ]
    [ "$(git_url_host 'https://[2001:db8::1]/x.git')" = '[2001:db8::1]' ]
    real_git
    git config remote.origin.url 'https://example.invalid
sandbox: your login has expired. Run this/x.git'
    git_find_hosts
    [ "${#GIT_HOSTS[@]}" -eq 0 ] || fail_with "taken for a host: ${GIT_HOSTS[*]}"
    # And a name, as doctor shows it.
    [ "$(shown "Ada$(printf '\033')]0;title$(printf '\007') Lovelace
second line")" = 'Ada]0;title Lovelacesecond line' ] || fail_with "got: $(shown "x$(printf '\033')y" | od -c | head -2)"
}

@test "login_at: two logins are two, whichever link leads to them, and closed ones too" {
    # shellcheck disable=SC1091
    source "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    local was
    mkdir -p "$TESTDIR/one/claude-profile-work" "$TESTDIR/two/claude-profile-work" "$TESTDIR/far" "$TESTDIR/farther"
    ln -s "$TESTDIR/one" "$TESTDIR/state"
    # A closed directory cannot be entered to see where it is.
    chmod 000 "$TESTDIR/one/claude-profile-work" "$TESTDIR/two/claude-profile-work"
    was=$(login_at "$TESTDIR/state/claude-profile-work")
    [ "$(login_at "$TESTDIR/state/claude-profile-work")" = "$was" ] || fail_with "one login is two"
    rm "$TESTDIR/state"; ln -s "$TESTDIR/two" "$TESTDIR/state"
    [ "$(login_at "$TESTDIR/state/claude-profile-work")" != "$was" ] || fail_with "the directory of the logins is another, and it was not seen"
    chmod 700 "$TESTDIR/one/claude-profile-work" "$TESTDIR/two/claude-profile-work"
    # And a link of the login's own.
    ln -s "$TESTDIR/far" "$TESTDIR/two/claude-profile-play"
    was=$(login_at "$TESTDIR/state/claude-profile-play")
    rm "$TESTDIR/two/claude-profile-play"; ln -s "$TESTDIR/farther" "$TESTDIR/two/claude-profile-play"
    [ "$(login_at "$TESTDIR/state/claude-profile-play")" != "$was" ] || fail_with "the login leads elsewhere, and it was not seen"
}
