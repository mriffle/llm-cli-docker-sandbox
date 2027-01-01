# Shared bats setup: a throwaway HOME, a fake docker on PATH, and assertions.
# Nothing here touches the real machine — every test runs against a temp tree.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

common_setup() {
    TESTDIR=$(mktemp -d "${BATS_TMPDIR:-/tmp}/sandbox-test.XXXXXX")
    export TESTDIR
    export HOME="$TESTDIR/home"
    mkdir -p "$HOME"
    export XDG_DATA_HOME="$HOME/.local/share"
    export XDG_CACHE_HOME="$HOME/.cache"
    # These name a real install wherever HOME is, and the tests purge.
    unset SANDBOX_STATE_DIR BIN_DIR SRC_DIR
    export FAKE_DOCKER_STATE="$TESTDIR/dockerstate"
    export FAKE_DOCKER_LOG="$TESTDIR/docker.log"
    mkdir -p "$FAKE_DOCKER_STATE"
    : > "$FAKE_DOCKER_LOG"
    export PATH="$REPO_ROOT/tests/fixtures/fakebin:$PATH"
    # Whoever runs the suite may have the sandbox installed, and so its
    # launchers on PATH. The installer looks for a launcher that PATH finds
    # ahead of its own and says so: a developer's real one must not be it.
    local _d _kept='' _ifs=$IFS
    IFS=:
    for _d in $PATH; do
        if [ -e "$_d/claude-sandbox" ] || [ -e "$_d/codex-sandbox" ]; then continue; fi
        _kept="${_kept:+$_kept:}$_d"
    done
    IFS=$_ifs
    export PATH="$_kept"
    export SANDBOX_FAKE_USER=testuser
    # Fixed identity so build-args and ownership assertions are deterministic
    # regardless of who runs the suite.
    export SANDBOX_FAKE_UID=4242
    export SANDBOX_FAKE_GID=4343
    export FAKE_DOCKER_NEW_VOL_UID=4242
    export SHELL=/bin/bash
    # Pin platform detection so the suite behaves identically on a CI runner
    # and on the WSL box this was written on.
    export SANDBOX_OS_RELEASE="$REPO_ROOT/tests/fixtures/osrelease/ubuntu"
    export SANDBOX_PROC_VERSION="$REPO_ROOT/tests/fixtures/procversion-linux"
    export NO_COLOR=1
    # Real network calls have no place in a unit or integration test.
    export SANDBOX_NO_UPDATE_CHECK=1
    # Pin the whole git surface. A throwaway HOME is not enough on its own:
    # XDG_CONFIG_HOME, /etc/gitconfig and inherited GIT_* variables all reach
    # around it, and half the launcher tests run with cwd inside this very
    # repository. Left unpinned, a developer's real identity — or, with
    # credential.helper=store, a real token — could be read by the launcher and
    # land in $FAKE_DOCKER_ARGV, which fail_with dumps into the CI log.
    export XDG_CONFIG_HOME="$HOME/.config"
    export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_TERMINAL_PROMPT=0
    unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
    unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
    unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
    # The fake git on PATH answers from these; tests that want an identity or a
    # credential set them explicitly.
    unset FAKE_GIT_NAME FAKE_GIT_EMAIL FAKE_GIT_ORIGIN
    unset FAKE_GIT_CRED_USER FAKE_GIT_CRED_PASS FAKE_GIT_CRED_STORE
    unset FAKE_GH_TOKEN
    # Pin the GPU gate too. The launcher probes the daemon only on a host that
    # shows an NVIDIA driver, so unpinned, the suite would take a different
    # path on a GPU workstation (this repository was written on one) than on
    # a CI runner. Tests that want a GPU set these explicitly.
    export SANDBOX_FAKE_NVIDIA_HOST=no
    # A session at a terminal, which is what most tests are about and none has.
    export SANDBOX_FAKE_TERMINALS='0 1'
    unset SANDBOX_ALLOW_HOME
    unset FAKE_DOCKER_GPUS FAKE_DOCKER_GPU_ERR SANDBOX_GPU SANDBOX_NO_GPU
    # And everything --sandbox-apptainer reads. A developer on Ubuntu may well
    # export SANDBOX_APPARMOR_PROFILE in their shell; the fake daemon has no
    # AppArmor unless a test says so.
    unset SANDBOX_APPTAINER SANDBOX_APPARMOR_PROFILE WITH_APPTAINER
    unset FAKE_DOCKER_APPARMOR FAKE_DOCKER_APPARMOR_LOADED FAKE_DOCKER_USERNS_RESTRICTED
    unset FAKE_DOCKER_NO_FUSE FAKE_DOCKER_USERNS_OFF
    # A developer who lives in a login profile exports this in their shell,
    # and every volume name the suite asserts on would then be a different one.
    unset SANDBOX_PROFILE
    # The Apptainer runtime. The fake apptainer and singularity on PATH are
    # commands that are not there until a test sets FAKE_APPTAINER=1: this
    # suite also runs on machines that have a real Apptainer, and most of it
    # is about machines that have none. A developer on a cluster exports
    # SANDBOX_RUNTIME, and a module system exports the APPTAINER_* ones.
    unset FAKE_APPTAINER FAKE_SINGULARITY SANDBOX_RUNTIME
    unset FAKE_APPTAINER_VERSION FAKE_APPTAINER_NO_BUILD FAKE_APPTAINER_BUILD_RC FAKE_APPTAINER_BUILD_OUT
    unset FAKE_APPTAINER_RUN_ERR FAKE_APPTAINER_NO_NETNS FAKE_APPTAINER_NO_SECCOMP
    unset FAKE_APPTAINER_PROBE_SECCOMP FAKE_APPTAINER_PROBE_CAPS FAKE_APPTAINER_PROBE_PRIVS FAKE_APPTAINER_PROBE_NET
    unset FAKE_APPTAINER_PROBE_SYSFS
    unset FAKE_APPTAINER_SELFTEST_RC FAKE_APPTAINER_ARGV FAKE_APPTAINER_ENV
    unset APPTAINER_BIND APPTAINER_BINDPATH APPTAINER_TMPDIR APPTAINER_CACHEDIR SINGULARITY_BIND
    unset FAKE_APPTAINER_FDS FAKE_APPTAINER_FULLENV FAKE_APPTAINER_CONF FAKE_APPTAINER_LIBEXEC
    unset FAKE_APPTAINER_PROXY_RC FAKE_APPTAINER_PROXY_NO_SOCKET FAKE_APPTAINER_PROXY_PIDFILE
    unset FAKE_APPTAINER_SESSION_RC FAKE_APPTAINER_SESSION_SLEEP FAKE_APPTAINER_SESSION_PIDFILE
    unset FAKE_APPTAINER_SESSION_STUBBORN FAKE_APPTAINER_SESSION_TTY
    unset FAKE_APPTAINER_GPUS FAKE_APPTAINER_ALWAYS_NV FAKE_APPTAINER_NO_USERNS
    unset FAKE_APPTAINER_NPM_SLEEP FAKE_APPTAINER_NPM_PIDFILE FAKE_APPTAINER_RAWENV
    unset FAKE_APPTAINER_NPM_RC FAKE_APPTAINER_CONNECT
    unset SANDBOX_HOST_SERVICES
    export FAKE_APPTAINER_LOG="$TESTDIR/apptainer.log"
    : > "$FAKE_APPTAINER_LOG"
    # A session keeps its files under a directory with a fixed name in /tmp,
    # and tries the user's runtime directory for its socket. Neither is the
    # real one from a test.
    export SANDBOX_SESSION_DIR="$TESTDIR/sessions"
    mkdir -p "$SANDBOX_SESSION_DIR"
    unset XDG_RUNTIME_DIR
    # The launcher starts apptainer with nothing of its own environment but a
    # few names, and the stand-in is steered through its environment: this
    # lets the stand-in's own settings through, and nothing else.
    export SANDBOX_FAKE_KEEP_ENV='FAKE_*'
    # What the launcher reads of this machine for a GPU and for nesting. The
    # machine this was written on is WSL2 with a GPU; a macOS runner has no
    # /dev/fuse.
    export SANDBOX_FAKE_WSL_GPU=no
    export SANDBOX_FAKE_DEV_FUSE=yes
    # And which filesystems it has mounted under /sys.
    export SANDBOX_FAKE_MOUNTINFO="$REPO_ROOT/tests/fixtures/mountinfo"
    # An image is built under a directory with a fixed name in /tmp. Not the
    # real one, from a test.
    export SANDBOX_APPTAINER_TMPDIR="$TESTDIR/buildtmp"
    mkdir -p "$SANDBOX_APPTAINER_TMPDIR"
    # What the installer reads to explain a machine that cannot build: this
    # machine's own settings must not decide what a test sees.
    export SANDBOX_FAKE_UNAME_M=x86_64
    export SANDBOX_FAKE_PROC_SYS="$TESTDIR/proc-sys"
    export SANDBOX_FAKE_APPARMOR_D="$TESTDIR/apparmor.d"
    mkdir -p "$SANDBOX_FAKE_PROC_SYS/user" "$SANDBOX_FAKE_PROC_SYS/kernel" "$SANDBOX_FAKE_APPARMOR_D"
    printf '63000\n' > "$SANDBOX_FAKE_PROC_SYS/user/max_user_namespaces"
}

common_teardown() {
    [ -n "${TESTDIR:-}" ] && rm -rf "$TESTDIR"
    return 0
}

installer() { printf '%s/install/%s.sh' "$REPO_ROOT" "$1"; }

# macOS has shasum, not sha256sum. The product feature-detects this; the tests
# have to as well, or the macOS CI job fails on the harness rather than the code.
file_sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

# Run an installer with the given agent and flags.
run_install() {
    local agent=$1; shift
    run bash "$(installer "$agent")" "$@"
}

# Run a command with no terminal to ask. The installer puts its question to
# /dev/tty, never to its input, so a test that is to see a question go
# unanswered has to take the terminal away: started by somebody at a
# keyboard, the suite would otherwise wait there for an answer. macOS has no
# setsid(1).
no_terminal() {
    if command -v setsid >/dev/null 2>&1; then
        setsid -w "$@"
    else
        perl -MPOSIX -e 'setsid(); exec { $ARGV[0] } @ARGV or exit 127' "$@"
    fi
}

docker_log() { cat "$FAKE_DOCKER_LOG"; }

# The current PATH with one directory removed. Replacing PATH wholesale with a
# guessed list (say /usr/bin:/bin) is how a test ends up without `rm` on a
# system that puts it somewhere else — macOS keeps /bin/rm, not /usr/bin/rm —
# and bats' own cleanup then fails even though every test passed.
path_excluding() {
    printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$1" | paste -sd: -
}

# A PATH holding everything the installers need EXCEPT the tools named.
#
# Simulating "docker is not installed" by trimming PATH to /usr/bin:/bin only
# works on a machine where docker happens to live elsewhere. On any CI runner
# (and on any developer box with Docker Engine) /usr/bin/docker exists, and the
# test silently stops testing what it claims to. Build the PATH explicitly.
#
# The fake apptainer and singularity are on it unless named: each is a command
# that is not there until a test opts in, so `path_without docker` is still a
# machine with no container runtime at all. Name one to have not even the
# file: `path_without docker apptainer singularity`.
path_without() {
    # Assigned in statements of their own: in one, a value is expanded before
    # it is assigned, every call shares one directory, and a second call in
    # the same test finds the tool the first one left there.
    local skip t dir
    skip=" $* "
    dir="$TESTDIR/without-$(printf '%s' "$*" | tr ' ' '-')"
    mkdir -p "$dir"
    for t in docker curl tmux wsl.exe git gh apptainer singularity; do
        case "$skip" in *" $t "*) continue ;; esac
        ln -sf "$REPO_ROOT/tests/fixtures/fakebin/$t" "$dir/$t"
    done
    for t in bash sh env id date tr cut head tail find mkdir rmdir rm cp mv ln chmod \
             stat cat grep sed awk sort uniq wc basename dirname mktemp df cksum \
             sha256sum shasum touch tee pwd sleep timeout uname expr getent xargs pwsh \
             mkfifo readlink setsid flock script cmp; do
        case "$skip" in *" $t "*) continue ;; esac
        command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$dir/$t"
    done
    printf '%s' "$dir"
}

# A PATH on which docker answers nothing, as the client of a daemon that is not
# running does. FAKE_DOCKER_INFO_RC fails `docker info` alone, and the stand-in
# goes on deleting volumes: a test that something was left where it is, because
# docker could not be reached, needs this. With an argument docker answers
# until it is asked something that begins with it, and never again.
stopped_docker() {
    local dir="$TESTDIR/stopped-docker"
    mkdir -p "$dir"
    rm -f "$dir/gone"
    {
        printf '#!/bin/sh\nuntil=%s\n' "'${1:-}'"
        printf 'gone=%s\nreal=%s\n' "'$dir/gone'" "'$REPO_ROOT/tests/fixtures/fakebin/docker'"
        cat <<'SH'
if [ -n "$until" ] && [ ! -e "$gone" ]; then
    case "$*" in "$until"*) : > "$gone" ;; esac
    exec "$real" "$@"
fi
echo 'Cannot connect to the Docker daemon at unix:///var/run/docker.sock.' >&2
exit 1
SH
    } > "$dir/docker"
    chmod +x "$dir/docker"
    printf '%s:%s' "$dir" "$PATH"
}

# A PATH on which docker says that it is there and answers nothing else: a
# daemon that went away between two questions, or a socket that is half shut.
hollow_docker() {
    local dir="$TESTDIR/hollow-docker"
    mkdir -p "$dir"
    printf '#!/bin/sh\n[ "$1" != info ] || exit 0\necho "Cannot connect to the Docker daemon" >&2\nexit 1\n' > "$dir/docker"
    chmod +x "$dir/docker"
    printf '%s:%s' "$dir" "$PATH"
}

apptainer_log() { cat "$FAKE_APPTAINER_LOG"; }

assert_apptainer_ran() {
    grep -qF -- "$1" "$FAKE_APPTAINER_LOG" \
        || { printf -- '--- apptainer log ---\n%s\n' "$(cat "$FAKE_APPTAINER_LOG")" >&2
             fail_with "expected an apptainer call containing: $1"; }
}

refute_apptainer_ran() {
    if grep -qF -- "$1" "$FAKE_APPTAINER_LOG"; then
        printf -- '--- apptainer log ---\n%s\n' "$(cat "$FAKE_APPTAINER_LOG")" >&2
        fail_with "expected NO apptainer call containing: $1"
    fi
    return 0
}

# The fake apptainer was not started at all, for anything.
assert_apptainer_untouched() {
    [ ! -s "$FAKE_APPTAINER_LOG" ] \
        || { printf -- '--- apptainer log ---\n%s\n' "$(cat "$FAKE_APPTAINER_LOG")" >&2
             fail_with "expected apptainer not to be run at all"; }
}

# fake_clone DIR URL — a directory the fake git treats as a clone of URL. With
# no URL it is a repository that has no origin.
fake_clone() {
    mkdir -p "$1/.git"
    [ -z "${2:-}" ] || printf '%s\n' "$2" > "$1/.git/origin"
}

# --- assertions ------------------------------------------------------------

fail_with() {
    printf '%s\n' "$1" >&2
    printf -- '--- output ---\n%s\n--------------\n' "${output:-<none>}" >&2
    return 1
}

assert_success() {
    [ "$status" -eq 0 ] || fail_with "expected success, got exit $status"
}

assert_failure() {
    [ "$status" -ne 0 ] || fail_with "expected failure, got exit 0"
}

assert_status() {
    [ "$status" -eq "$1" ] || fail_with "expected exit $1, got $status"
}

assert_output_contains() {
    case "$output" in
        *"$1"*) return 0 ;;
        *) fail_with "expected output to contain: $1" ;;
    esac
}

refute_output_contains() {
    case "$output" in
        *"$1"*) fail_with "expected output NOT to contain: $1" ;;
        *) return 0 ;;
    esac
}

assert_file_exists() { [ -f "$1" ] || fail_with "expected file to exist: $1"; }
assert_file_missing() { [ ! -e "$1" ] || fail_with "expected file to be gone: $1"; }
assert_executable() { [ -x "$1" ] || fail_with "expected an executable file: $1"; }

assert_file_mode() {
    local want=$1 file=$2 got
    got=$(stat -c '%a' "$file" 2>/dev/null || stat -f '%Lp' "$file")
    [ "$got" = "$want" ] || fail_with "expected mode $want on $file, got $got"
}

assert_file_contains() {
    grep -qF -- "$2" "$1" || fail_with "expected $1 to contain: $2"
}

refute_file_contains() {
    grep -qF -- "$2" "$1" && fail_with "expected $1 NOT to contain: $2"
    return 0
}

assert_docker_ran() {
    grep -qF -- "$1" "$FAKE_DOCKER_LOG" \
        || { printf -- '--- docker log ---\n%s\n' "$(cat "$FAKE_DOCKER_LOG")" >&2
             fail_with "expected a docker call containing: $1"; }
}

refute_docker_ran() {
    if grep -qF -- "$1" "$FAKE_DOCKER_LOG"; then
        printf -- '--- docker log ---\n%s\n' "$(cat "$FAKE_DOCKER_LOG")" >&2
        fail_with "expected NO docker call containing: $1"
    fi
    return 0
}

count_docker_calls() { grep -cF -- "$1" "$FAKE_DOCKER_LOG" || true; }

# assert_session_flag FLAG IMAGE — the session's own `docker run -it` in
# $FAKE_DOCKER_ARGV carries FLAG *before* IMAGE. After the image it would be an
# argument to the agent, not to docker, so a bare grep for it proves nothing.
# Every session run in the file must carry it, and there must be at least one.
assert_session_flag() {
    awk -v flag="$1" -v img="$2" '
        /^--- invocation ---$/ { n = 0; main = 0; seen = 0; next }
        { n++ }
        n == 1 { first = $0 }
        n == 2 && first == "run" && $0 == "-it" { main = 1 }
        main && $0 == flag { seen = 1 }
        main && $0 == img { runs++; if (!seen) bad = 1; main = 0 }
        END { exit !(runs > 0 && !bad) }
    ' "$FAKE_DOCKER_ARGV" \
        || { printf -- '--- argv ---\n%s\n' "$(cat "$FAKE_DOCKER_ARGV")" >&2
             fail_with "expected every session docker run to pass $1 before $2"; }
}

# refute_session_flag FLAG IMAGE — no session `docker run -it` carries FLAG
# before IMAGE, though there must be one. Probes (`docker run --rm ...`) may:
# the GPU probe passes --gpus to ask, and a bare argv grep would see that.
refute_session_flag() {
    awk -v flag="$1" -v img="$2" '
        /^--- invocation ---$/ { n = 0; main = 0; next }
        { n++ }
        n == 1 { first = $0 }
        n == 2 && first == "run" && $0 == "-it" { main = 1 }
        main && $0 == flag { bad = 1 }
        main && $0 == img { runs++; main = 0 }
        END { exit !(runs > 0 && !bad) }
    ' "$FAKE_DOCKER_ARGV" \
        || { printf -- '--- argv ---\n%s\n' "$(cat "$FAKE_DOCKER_ARGV")" >&2
             fail_with "expected a session docker run, and none passing $1 before $2"; }
}

# container_env_has NAME=value — the last docker invocation (the session's own
# `docker run`, which the launcher execs last) hands the container exactly this
# variable. Reads $FAKE_DOCKER_ENV, where the fake docker resolves a bare
# `-e NAME` from its environment just as real docker does.
container_env_has() {
    awk -v want="$1" '
        /^--- invocation ---$/ { n = 0; next }
        { line[++n] = $0 }
        END { for (i = 1; i <= n; i++) if (line[i] == want) exit 0; exit 1 }
    ' "$FAKE_DOCKER_ENV" \
        || { printf -- '--- container env ---\n%s\n' "$(cat "$FAKE_DOCKER_ENV")" >&2
             fail_with "expected the container to receive: $1"; }
}
