# --- the Apptainer runtime ---------------------------------------------------
# For a machine where Docker is not allowed. A session is the same agent in
# the same image, built for Apptainer by the installer (--runtime apptainer).
# Everything Docker gives a container without being asked is asked for here
# by name, because Apptainer's own defaults are the opposite of a sandbox:
# left alone it hands a container the host's home directory, environment,
# process list and network.
#
#   --containall --no-eval --no-privs --no-mount bind-paths
#       nothing of the host's home, environment, processes or /tmp; a
#       variable's value is never evaluated by a shell; no capability a site
#       grants; none of the binds a site configures
#   --net --network=none
#       no network of its own. The way out is a proxy this launcher runs
#       beside the session, on the host's network, reached over a unix socket
#       bound at /egress; a relay in the session listens on 127.0.0.1:3128
#       for it. The proxy carries CONNECT and nothing else, and refuses
#       loopback and this machine's own addresses.
#   --security seccomp:FILE
#       Docker's default system-call filter, in the form Apptainer reads
#
# Nothing here falls back. A launch that asked for this runtime and cannot
# have it stops and says why. It never starts a session without one of the
# options above, and it never starts a Docker session instead.
#
# Unlike Docker's path this one cannot `exec` the session: the launcher owns
# the proxy, and the proxy must not outlive it.

# The oldest Apptainer a session can be run on: 1.1 ignores
# `--no-mount bind-paths` with a warning and applies binds in the order
# given, and 1.0 has no --no-eval.
APPTAINER_MIN=1.2

# The oldest release whose image this launcher can start a session from. The
# proxy and the relay are in the image and the launcher is not, so this goes
# up whenever how the two are started changes. Nothing older exists: this is
# the first release with an Apptainer image.
SIF_OLDEST=1.8.1

# The options every container gets, a session's and the launcher's own.
APPTAINER_FLAGS=(--containall --no-eval --no-privs --no-mount bind-paths)

host_os() { printf '%s' "${SANDBOX_FAKE_UNAME_S:-$(uname -s)}"; }

# amd64 | arm64, the architectures there is a system-call filter for.
host_arch() {
    case "${SANDBOX_FAKE_UNAME_M:-$(uname -m)}" in
        x86_64|amd64)  printf 'amd64' ;;
        aarch64|arm64) printf 'arm64' ;;
    esac
}

apptainer_state_dir() { printf '%s/apptainer' "$(state_dir)"; }
sif_path() { printf '%s/%s.sif' "$(apptainer_state_dir)" "$AGENT"; }

# What the installer recorded beside the image, as plain key=value.
sidecar_get() {
    local key=$1 file line
    file="$(sif_path).labels"
    [ -r "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in "$key="*) printf '%s' "${line#*=}"; return 0 ;; esac
    done < "$file"
    return 0
}

# The version of the `apptainer` on PATH. Fails when there is none or it does
# not run. This, and never `command -v`, is the test for "Apptainer is here":
# a name on PATH is not a program that works.
apptainer_version() {
    local out
    have apptainer || return 1
    out=$(apptainer --version 2>/dev/null) || return 1
    out=$(printf '%s\n' "$out" | head -1 | sed -n 's/^[^0-9]*\([0-9][0-9.]*\).*/\1/p')
    [ -n "$out" ] || return 1
    printf '%s' "$out"
}

# Only asked when there is no apptainer: an Apptainer install usually has a
# `singularity` too, as a link to itself, so the name alone proves nothing.
singularity_version() {
    local out
    have singularity || return 1
    out=$(singularity --version 2>/dev/null) || return 1
    out=$(printf '%s\n' "$out" | head -1)
    [ -n "$out" ] || return 1
    printf '%s' "$out"
}

path_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null; }

# The launcher as it has to be typed to reach this runtime again. A launch
# that names no runtime uses Docker, so under Apptainer every command printed
# for the user to copy carries the flag, however the runtime was chosen.
launcher_cmd() {
    if [ "${RUNTIME:-docker}" = apptainer ]; then
        printf '%s --sandbox-runtime=apptainer' "$LAUNCHER_NAME"
    else
        printf '%s' "$LAUNCHER_NAME"
    fi
}

# --- pointing at the other runtime, and never switching to it ---------------
# Both are information printed after an error. The launch has already failed
# and still fails: the user chooses the runtime, every time. Both are cheap on
# purpose, a file and a version: nothing is probed on an error path.

# After "Docker cannot be used here". Prints nothing at all where there is no
# Apptainer, so that error is then what it has always been.
apptainer_hint() {
    local v
    [ "$(host_os)" = Linux ] || return 0
    if [ -f "$(sif_path)" ]; then
        lwarn "Apptainer is also set up here: rerun with --sandbox-runtime=apptainer, or"
        lwarn "  \`export SANDBOX_RUNTIME=apptainer\` (it keeps separate logins and memory)."
    elif v=$(apptainer_version); then
        if version_gt "$APPTAINER_MIN" "$v"; then
            lwarn "Apptainer $v is installed on this machine, but the sandbox needs $APPTAINER_MIN or later,"
            lwarn "  so it cannot be used here instead."
            return 0
        fi
        lwarn "Apptainer $v is installed on this machine. To use it instead:"
        lwarn "  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash -s -- --runtime apptainer"
        lwarn "and then start sessions with"
        lwarn "  $LAUNCHER_NAME --sandbox-runtime=apptainer"
        lwarn "or put \`export SANDBOX_RUNTIME=apptainer\` in your shell profile."
        lwarn "It keeps its own logins and memory, separate from Docker's."
    elif v=$(singularity_version); then
        lwarn "SingularityCE is installed on this machine ($v). It is a different program"
        lwarn "  from Apptainer, and the sandbox does not support it, so it cannot be used"
        lwarn "  here instead."
    fi
    return 0
}

# Only the image that is already there is offered. Docker with no image is
# a Docker nobody set up, and the plain installer command is one line away.
apptainer_hint_if_set_up() {
    [ "$(host_os)" = Linux ] || return 0
    [ -f "$(sif_path)" ] || return 0
    apptainer_hint
}

# The same the other way round: Apptainer was asked for and cannot be used,
# and a Docker sandbox is set up here.
docker_hint() {
    have docker || return 0
    docker image inspect "$IMAGE" >/dev/null 2>&1 || return 0
    lwarn "Docker is also set up here: a launch that names no runtime uses it"
    lwarn "  (leave --sandbox-runtime out, and SANDBOX_RUNTIME unset). It keeps separate"
    lwarn "  logins and memory."
}

# --- is the runtime there, and its image -------------------------------------
# Everything that can be told without starting a container. Refuses, or says
# which Apptainer the session will run on.
require_sif() {
    local v sif built profile
    sif=$(sif_path)
    if ! v=$(apptainer_version); then
        if v=$(singularity_version); then
            lwarn "SingularityCE was found here ($v), and it is not supported: it is a different"
            lwarn "  program from Apptainer, and nothing that isolates a session has been checked on it"
        elif have apptainer; then
            lwarn "there is an \`apptainer\` on PATH, but \`apptainer --version\` fails"
        else
            lwarn "apptainer is not installed or not on PATH (on a cluster it may be a module:"
            lwarn "  module load apptainer) — see $REPO_URL"
        fi
        docker_hint
        exit 1
    fi
    if version_gt "$APPTAINER_MIN" "$v"; then
        lwarn "Apptainer $v is too old: the sandbox needs $APPTAINER_MIN or later"
        docker_hint
        exit 1
    fi
    [ -n "$(host_arch)" ] \
        || ldie "the Apptainer runtime is not available on this kind of machine (${SANDBOX_FAKE_UNAME_M:-$(uname -m)})"
    # Never built here: that is minutes at the prompt, and fails where an
    # account cannot build at all. The installer does it, and says why not.
    if [ ! -f "$sif" ]; then
        printf 'sandbox: image %s does not exist.\n' "$sif" >&2
        printf 'sandbox: install it with:\n  curl -fsSL %s/install/%s.sh | bash -s -- --runtime apptainer\n' "$RAW_BASE" "$AGENT" >&2
        docker_hint
        exit 1
    fi
    profile="$(apptainer_state_dir)/seccomp-$(host_arch).json"
    if [ ! -r "$profile" ]; then
        lwarn "the system-call filter a session runs under is missing ($profile),"
        lwarn "  and a session is never started without it. Put it back with:"
        ldie "  $(launcher_cmd) --sandbox-upgrade"
    fi
    built=$(sidecar_get installer_version)
    if [ -n "$built" ] && version_gt "$SIF_OLDEST" "$built"; then
        lwarn "the image was built by installer v$built, and this launcher (v$SANDBOX_VERSION) can no longer"
        lwarn "  start a session from it. Rebuild it with:"
        ldie "  $(launcher_cmd) --sandbox-upgrade"
    fi
    # One launcher serves both runtimes, so upgrading Docker's half leaves
    # this image as an older release built it. It still runs.
    if [ -n "$built" ] && version_gt "$SANDBOX_VERSION" "$built"; then
        lwarn "the Apptainer image was built by an older release (v$built; this launcher is v$SANDBOX_VERSION)."
        lwarn "  It still works. Rebuild it with: $(launcher_cmd) --sandbox-upgrade"
    fi
    # Said at every launch that is not Docker's: which runtime this is, and
    # the one thing about it that is unlike Docker.
    lwarn "Apptainer runtime (apptainer $v): the network is the sandbox's proxy only"
}

# --- logins ------------------------------------------------------------------
# In place of Docker's named volumes, a directory for each login, mode 0700,
# under the state directory. The installer makes the default ones; a
# profile's is made here, at its first launch.

# The directory a login is kept in: Docker's volume name, without the user.
# These are in the user's own home, so there is nobody to tell apart.
config_dir_name() {
    if [ -n "${SANDBOX_PROFILE:-}" ]; then
        printf '%s-profile-%s' "$AGENT" "$SANDBOX_PROFILE"
    else
        printf '%s-config' "$AGENT"
    fi
}

# This user's profiles for this agent, one per line.
apptainer_profile_names() {
    local prefix dir name
    prefix="$(apptainer_state_dir)/$AGENT-profile-"
    for dir in "$prefix"*; do
        [ -d "$dir" ] || continue
        name=${dir#"$prefix"}
        if profile_valid "$name"; then printf '%s\n' "$name"; fi
    done
}

# A directory nobody else can read: a login is a file in one of these.
private_dir() {
    local dir=$1 mode
    if [ ! -d "$dir" ]; then
        mkdir -p "$dir" || ldie "cannot create $dir"
        chmod 700 "$dir" || ldie "cannot make $dir private"
        return 0
    fi
    mode=$(path_mode "$dir")
    if [ "$mode" != 700 ]; then
        chmod 700 "$dir" || ldie "cannot make $dir private"
        lwarn "$dir was open to other users (mode $mode); it is private again"
    fi
}

# Overridden by each launcher: STATE_DIRS and CONFIG_DIR for the login this
# launch uses; what else it keeps beside the logins; the binds a session
# gets; and what has to be done before one.
# shellcheck disable=SC2317
set_state_dirs() { :; }
# shellcheck disable=SC2317
agent_apptainer_logins() { :; }
# shellcheck disable=SC2317
agent_apptainer_binds() { :; }
# shellcheck disable=SC2317
agent_apptainer_prepare() { :; }
# shellcheck disable=SC2317
apptainer_login_status() { :; }
# shellcheck disable=SC2317
agent_apptainer_doctor() { :; }

# Says which login this session uses, every time, and makes a profile that
# is new, out loud: the same words as under Docker, for the same reason.
ensure_login_dirs() {
    local dir new=''
    private_dir "$(apptainer_state_dir)"
    for dir in "${STATE_DIRS[@]}"; do
        if [ ! -d "$dir" ] && [ -n "${SANDBOX_PROFILE:-}" ] && [ "$dir" = "$CONFIG_DIR" ]; then
            new=1
            lwarn "profile $SANDBOX_PROFILE is new: it starts with no login and no settings of its own"
            lwarn "  (not the name you meant? remove it with: $(launcher_cmd) --sandbox-delete-profile $SANDBOX_PROFILE)"
        fi
        private_dir "$dir"
    done
    if [ -n "${SANDBOX_PROFILE:-}" ] && [ -z "$new" ]; then lwarn "profile $SANDBOX_PROFILE"; fi
    agent_apptainer_logins
}

# --- what a session must not be able to reach --------------------------------
# Docker keeps images and volumes where no container can see them. Here they
# are files in the user's home, and a mount that takes them in hands the
# session the image it runs from, the filter it runs under and every login.

# True when $1 is $2 or inside it.
path_within() {
    case "$1" in "$2"|"$2"/*) return 0 ;; esac
    [ "$2" = / ]
}

# Why SRC cannot be mounted under this runtime, or nothing when it can.
apptainer_mount_refusal() {
    local src=$1 state base parent
    # Physical paths on both sides, as SRC is: on macOS /var is /private/var,
    # and anywhere a scratch directory may be reached through a link. The
    # session directory need not exist yet, so it is its parent that is
    # resolved.
    state=$(resolve_host_path "$(apptainer_state_dir)") || state=$(apptainer_state_dir)
    base=$(session_base)
    parent=$(resolve_host_path "${base%/*}") || parent=${base%/*}
    base="${parent%/}/${base##*/}"
    if path_within "$state" "$src"; then
        printf '%s contains %s, where the sandbox keeps its image and every login' "$src" "$state"
    elif path_within "$base" "$src"; then
        printf "%s contains %s, where a session's own files are kept (SANDBOX_SESSION_DIR names another place)" "$src" "$base"
    fi
}

# The project and every --sandbox-ro and --sandbox-rw path, before a session
# or a tmux pane exists. Read-only is refused too: one login's session would
# be able to read the others' credentials.
apptainer_mount_check() {
    local reason i=0
    reason=$(apptainer_mount_refusal "$(host_workdir)")
    [ -z "$reason" ] || ldie "the project directory cannot be mounted: $reason"
    while [ "$i" -lt "${#HOST_BINDS[@]}" ]; do
        reason=$(apptainer_mount_refusal "${HOST_BINDS[$i]}")
        [ -z "$reason" ] || ldie "--sandbox-${HOST_BINDS[$((i + 2))]}: $reason"
        i=$((i + 3))
    done
}

# --- one container -----------------------------------------------------------
# Every `apptainer` this launcher starts goes through here or through the
# proxy's own start below, and gets the same two things done first.

# The environment, down to what Apptainer itself needs. A module system on a
# cluster exports APPTAINER_BIND, APPTAINERENV_* and more, and --containall
# does not keep those out. Un-exported, not unset: an exported variable of the
# caller's that shares a name with one of this script's own would otherwise
# take that variable with it. Never `env -i NAME=value`: that puts every
# value, the git token among them, on a command line.
#
# SANDBOX_FAKE_KEEP_ENV is a test seam: a pattern of names to leave alone, for
# a stand-in apptainer that is steered through its environment.
apptainer_env_scrub() {
    local v keep=${SANDBOX_FAKE_KEEP_ENV:-}
    for v in $(compgen -e); do
        case "$v" in PATH|TERM|HOME|USER|LANG|XDG_RUNTIME_DIR) continue ;; esac
        if [ -n "$keep" ]; then
            # shellcheck disable=SC2254  # a pattern, on purpose
            case "$v" in $keep) continue ;; esac
        fi
        export -n "${v?}" 2>/dev/null || true
    done
    # Shell functions travel in the environment too; a module system's do.
    for v in $(declare -F | sed -n 's/^declare -[a-zA-Z]*x[a-zA-Z]* //p'); do
        export -fn "${v?}" 2>/dev/null || true
    done
}

# What the session is given (SESSION_ENV_*), as Apptainer takes it: one
# APPTAINERENV_NAME each. Not --env, which splits a value at its commas. A
# secret is exported here and nowhere else, in the one process that becomes
# the session's apptainer: it is on no command line, and no other container
# this launcher starts has it.
apptainer_env_export() {
    local i=0
    while [ "$i" -lt "${#SESSION_ENV_NAMES[@]}" ]; do
        export "APPTAINERENV_${SESSION_ENV_NAMES[$i]}=${SESSION_ENV_VALUES[$i]}"
        i=$((i + 1))
    done
}

# Apptainer hands every descriptor it inherits to the container. The lifeline
# is one of them, and a proxy holding its own lifeline never sees it close;
# the session lock is another. So: everything above stderr, whatever it is.
close_inherited_fds() {
    local fd dir=/proc/self/fd
    [ -d "$dir" ] || dir=/dev/fd
    if [ ! -d "$dir" ]; then
        exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-
        return 0
    fi
    for fd in "$dir"/*; do
        fd=${fd##*/}
        case "$fd" in ''|*[!0-9]*|0|1|2) continue ;; esac
        eval "exec $fd>&-"
    done
}

# apptainer_container ARGS...: run `apptainer ARGS` with the scrubbed
# environment, the session's variables as they stand in SESSION_ENV_*, and no
# descriptor of this script's. In the foreground; the status is apptainer's.
# With APT_PIDFILE set, the process ID is left there first.
APT_PIDFILE=''
apptainer_container() {
    (
        apptainer_env_scrub
        apptainer_env_export
        # The ID this subshell has now is the one apptainer will have.
        # shellcheck disable=SC2016  # $PPID is the inner shell's to expand
        [ -z "$APT_PIDFILE" ] || sh -c 'echo "$PPID"' > "$APT_PIDFILE"
        close_inherited_fds
        exec apptainer "$@"
    )
}

# --- the session directory ---------------------------------------------------
# Each launch has a directory of its own for what lasts as long as the
# session: its home and its /tmp (on disk, or /tmp would be a 64 MiB tmpfs),
# the proxy's socket and log, and the lifeline. It is removed when the
# launcher exits. One that was not, because the launcher was killed, is
# removed by a later launch, and "was killed" is not judged by a process ID:
# those are reused, and on a busy machine a sweep that trusts one deletes a
# live session's files. Each launcher holds a lock on a file beside its
# directory for as long as it lives, and only a directory whose lock can be
# taken is swept.
#
# The machine's name is in the name of both. A directory given by
# SANDBOX_SESSION_DIR may be on a filesystem that several nodes of a cluster
# share, and whether a lock taken on one node is seen on another depends on
# how that filesystem is mounted. So a launch only ever sweeps, and only ever
# asks about, sessions of the machine it is on.
APT_LOCK=''         # the lock file; the directory is "$APT_LOCK.d"
APT_SESS=''
APT_RT=''           # where the socket and the lifeline are: normally in APT_SESS
APT_PROXY_PID=''
APT_LIVE=''         # non-empty while the session itself is running
APT_SIF=''
APT_SECCOMP=''      # the filter this session runs under, as a file in APT_SESS

# Where session directories go: SANDBOX_SESSION_DIR when that is set, then
# $TMPDIR, then /tmp. Local disk in each case, because the home in it takes
# cargo's and npm's caches and a home directory on a cluster is often a
# network filesystem.
#
# TMPDIR before /tmp because of what a scheduler does with it: a job gets a
# directory of its own there and loses it when the job ends. A launcher that
# is killed with its job at the time limit cleans nothing up, and on a
# compute node nobody launches from again nothing would ever sweep /tmp.
#
# A TMPDIR that cannot be used is passed over without a word, for /tmp: it
# was not set for this, and it may be stale, or have in its name a comma or a
# colon that Apptainer cannot be given. What SANDBOX_SESSION_DIR names is
# used or refused, never passed over.
session_parent() {
    local dir
    if [ -n "${SANDBOX_SESSION_DIR:-}" ]; then
        printf '%s' "$SANDBOX_SESSION_DIR"
        return 0
    fi
    dir=${TMPDIR:-}
    [ "$dir" = / ] || dir=${dir%/}
    case "$dir" in
        ''|*[:,]*) dir='' ;;
        /*) { [ -d "$dir" ] && [ -w "$dir" ]; } || dir='' ;;
        *) dir='' ;;
    esac
    printf '%s' "${dir:-/tmp}"
}

session_base() {
    printf '%s/agent-sandbox-%s' "$(session_parent)" "$(id -u)"
}

apptainer_remove_session() {
    local lock=$1 token dir
    token=${lock##*/}
    for dir in "$lock.d" "${XDG_RUNTIME_DIR:+${XDG_RUNTIME_DIR%/}/agent-sandbox/$token}" "$(apptainer_state_dir)/run/$token"; do
        [ -n "$dir" ] || continue
        [ -e "$dir" ] || continue
        # Cargo and Go leave directories that their owner cannot write to.
        chmod -R u+rwX "$dir" 2>/dev/null || true
        rm -rf "$dir" 2>/dev/null || true
    done
    rm -f "$lock"
}

# This machine's name, as it may appear in a file name.
session_host() { uname -n 2>/dev/null | tr -c 'A-Za-z0-9._-' '_' | cut -c1-64; }

apptainer_sweep() {
    local base=$1 lock
    have flock || return 0
    for lock in "$base/s.$(session_host)."????????; do
        [ -f "$lock" ] || continue
        (
            exec 7< "$lock" || exit 0
            flock -n 7 || exit 0
            apptainer_remove_session "$lock"
        ) 2>/dev/null
    done
}

apptainer_session_begin() {
    local parent base lock tries=0 arch
    parent=$(session_parent)
    base=$(session_base)
    # --home takes source:destination, and --security a list.
    case "$base" in
        *[:,]*) ldie "a session's files cannot be kept in $base: Apptainer cannot be given a path with a comma or a colon in it (SANDBOX_SESSION_DIR names another place)" ;;
    esac
    { [ -d "$parent" ] && [ -w "$parent" ]; } \
        || ldie "a session's files cannot be kept in $parent: not a writable directory (SANDBOX_SESSION_DIR names another place)"
    if ! mkdir -m 700 "$base" 2>/dev/null; then
        # Somebody else's, at a name anybody could have guessed, is not
        # somewhere to keep a session's home.
        if [ -L "$base" ] || [ ! -d "$base" ] || [ ! -O "$base" ]; then
            ldie "$base exists and is not a directory of yours; remove it, or point SANDBOX_SESSION_DIR at another local directory"
        fi
        chmod 700 "$base" || ldie "cannot make $base private"
    fi
    apptainer_sweep "$base"

    # An interrupt before the session exists ends the launcher, as it should,
    # and bash runs this on the way out.
    trap 'apptainer_cleanup' EXIT

    while :; do
        lock=$(mktemp "$base/s.$(session_host).XXXXXXXX") || ldie "cannot create a session directory in $base"
        exec 8<> "$lock"
        if have flock; then flock -n 8 || lock=''; fi
        # A sweep can take a lock file in the moment between its creation and
        # its locking, and remove it. Then this is a lock on nothing.
        if [ -n "$lock" ] && [ -e "$lock" ]; then break; fi
        tries=$((tries + 1))
        [ "$tries" -lt 5 ] || ldie "cannot create a session directory in $base"
    done
    APT_LOCK=$lock
    APT_SESS="$lock.d"
    if ! { mkdir -m 700 "$APT_SESS" && mkdir "$APT_SESS/work" "$APT_SESS/home"; }; then
        ldie "cannot create the session directory $APT_SESS"
    fi

    # The filter, as a copy the session's lifetime long. Apptainer reads it
    # here on the host, before a container exists, and takes the option as a
    # list: a comma in the path of the state directory would split it.
    arch=$(host_arch)
    APT_SECCOMP="$APT_SESS/seccomp.json"
    cp "$(apptainer_state_dir)/seccomp-$arch.json" "$APT_SECCOMP" \
        || ldie "cannot read the system-call filter in $(apptainer_state_dir); a session is never started without it"
    APT_SIF=$(sif_path)
}

# Also the EXIT trap. A launcher stopped by a signal arrives here with the
# session still running: it is ended, since what follows takes its network
# and its home away.
apptainer_cleanup() {
    local pid i
    trap - EXIT
    # Whatever ended the launcher is often followed by something else that
    # would: a terminal that closes sends SIGTERM and then SIGHUP. The second
    # must not cut this short, or the session's directory is left for the
    # next launch to sweep.
    trap '' HUP TERM INT QUIT
    if [ -n "$APT_LIVE" ] && [ -n "$APT_SESS" ] && [ -r "$APT_SESS/session.pid" ]; then
        pid=$(cat "$APT_SESS/session.pid" 2>/dev/null)
        case "$pid" in
            ''|*[!0-9]*) ;;
            *)  kill "$pid" 2>/dev/null || true
                i=0
                while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done ;;
        esac
    fi
    APT_LIVE=''
    # The proxy reads its lifeline four times a second, and this was the
    # only process that had it open for writing.
    exec 9>&-
    if [ -n "$APT_PROXY_PID" ]; then
        i=0
        while kill -0 "$APT_PROXY_PID" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
        kill "$APT_PROXY_PID" 2>/dev/null || true
        wait "$APT_PROXY_PID" 2>/dev/null || true
        APT_PROXY_PID=''
    fi
    if [ -n "$APT_LOCK" ]; then
        apptainer_remove_session "$APT_LOCK"
        APT_LOCK=''; APT_SESS=''; APT_RT=''
    fi
    exec 8>&-
    # For a caller that goes on: doctor, and the listing of logins.
    trap - HUP TERM INT QUIT
}

# --- binds -------------------------------------------------------------------
# Three entries a bind, as in HOST_BINDS: source, destination, ro or rw.
APT_BINDS=()
APT_MOUNT_ARGS=()
apptainer_bind() { APT_BINDS+=("$1" "$2" "$3"); }

# One bind as Apptainer's --mount takes it. Not --bind, which splits at the
# commas and colons of a path. The value is read as a line of CSV, so each
# field is quoted, and a quote inside one is doubled: no path has to be
# refused for what it is called.
apptainer_mount_arg() {
    local src=$1 dst=$2 q='"' qq='""' out
    src=${src//$q/$qq}
    dst=${dst//$q/$qq}
    out="type=bind,\"source=$src\",\"destination=$dst\""
    [ "$3" != ro ] || out="$out,ro"
    printf '%s' "$out"
}

path_depth() {
    local p=${1%/} rest
    rest=${p//[!\/]/}
    printf '%s' "${#rest}"
}

# APT_BINDS as arguments, into APT_MOUNT_ARGS, shallowest destination first.
# Apptainer orders nested binds itself from 1.2.5; before that it applied
# them as given, and a read-only parent after the project made the project
# read-only.
apptainer_mount_args() {
    local i depth max=0 d
    APT_MOUNT_ARGS=()
    i=0
    while [ "$i" -lt "${#APT_BINDS[@]}" ]; do
        d=$(path_depth "${APT_BINDS[$((i + 1))]}")
        [ "$d" -le "$max" ] || max=$d
        i=$((i + 3))
    done
    depth=0
    while [ "$depth" -le "$max" ]; do
        i=0
        while [ "$i" -lt "${#APT_BINDS[@]}" ]; do
            if [ "$(path_depth "${APT_BINDS[$((i + 1))]}")" -eq "$depth" ]; then
                APT_MOUNT_ARGS+=(--mount "$(apptainer_mount_arg "${APT_BINDS[$i]}" "${APT_BINDS[$((i + 1))]}" "${APT_BINDS[$((i + 2))]}")")
            fi
            i=$((i + 3))
        done
        depth=$((depth + 1))
    done
}

# The session's home is an empty directory of the host's. A bind into it
# lands on a directory that is already there, made here, and does not depend
# on Apptainer making one.
apptainer_mount_points() {
    local home=$1 i=0 dst src
    while [ "$i" -lt "${#APT_BINDS[@]}" ]; do
        src=${APT_BINDS[$i]}; dst=${APT_BINDS[$((i + 1))]}
        case "$dst" in
            /home/agent/*) [ ! -d "$src" ] || mkdir -p "$home/${dst#/home/agent/}" 2>/dev/null || true ;;
        esac
        i=$((i + 3))
    done
}

# --- the proxy ---------------------------------------------------------------
# The session's only way out, started before anything secret is in hand and
# never given it. How it is started is fixed by what is in the image: the
# three options below, and no other. It stops at one it does not know.
#
# Its socket and the lifeline need a filesystem that has unix sockets and
# fifos, which is found by trying: the session directory first, then the
# user's runtime directory, then the state directory. The proxy leaves with
# status 1 when it cannot listen, and that is the signal to try the next.
apptainer_proxy_try() {
    local token cand i rc
    local -a pre opts
    token=${APT_LOCK##*/}
    # In a session of its own where that can be had. Ctrl-C in the terminal
    # goes to every process in the foreground, and is meant for the agent.
    pre=()
    if have setsid; then pre=(setsid); fi
    opts=(--socket /egress/e.sock --lifeline /egress-life)
    [ -z "${SANDBOX_HOST_SERVICES:-}" ] || opts+=(--host-services)

    for cand in "$APT_SESS/rt" "${XDG_RUNTIME_DIR:+${XDG_RUNTIME_DIR%/}/agent-sandbox/$token}" "$(apptainer_state_dir)/run/$token"; do
        [ -n "$cand" ] || continue
        mkdir -p "${cand%/*}" 2>/dev/null || continue
        if ! { mkdir -m 700 "$cand" && mkdir -m 700 "$cand/sock" && mkfifo -m 600 "$cand/life.fifo"; } 2>/dev/null; then
            rm -rf "$cand" 2>/dev/null || true
            continue
        fi
        # Read-write, and before the proxy starts: a fifo opened for writing
        # alone waits for a reader, and the proxy's end waits for a writer.
        exec 9<> "$cand/life.fifo"

        APT_BINDS=()
        # From Apptainer 1.5 `--no-mount bind-paths` takes the resolver's
        # configuration with it, and the proxy is the one container that
        # resolves names.
        [ ! -e /etc/resolv.conf ] || apptainer_bind /etc/resolv.conf /etc/resolv.conf ro
        [ ! -e /etc/hosts ] || apptainer_bind /etc/hosts /etc/hosts ro
        apptainer_bind "$cand/sock" /egress rw
        apptainer_bind "$cand/life.fifo" /egress-life rw
        apptainer_mount_args
        (
            apptainer_env_scrub
            close_inherited_fds
            exec ${pre[@]+"${pre[@]}"} apptainer exec "${APPTAINER_FLAGS[@]}" --security "seccomp:$APT_SESS/seccomp.json" \
                "${APT_MOUNT_ARGS[@]}" "$APT_SIF" \
                node /opt/agent-sandbox/egress-proxy.js "${opts[@]}"
        ) >> "$APT_SESS/proxy.log" 2>&1 < /dev/null &
        APT_PROXY_PID=$!

        i=0
        while [ ! -e "$cand/sock/ready" ] && [ "$i" -lt 300 ] && kill -0 "$APT_PROXY_PID" 2>/dev/null; do
            sleep 0.1; i=$((i + 1))
        done
        if [ -e "$cand/sock/ready" ]; then
            APT_RT=$cand
            return 0
        fi
        rc=timeout
        if kill -0 "$APT_PROXY_PID" 2>/dev/null; then
            kill "$APT_PROXY_PID" 2>/dev/null || true
            wait "$APT_PROXY_PID" 2>/dev/null || true
        else
            wait "$APT_PROXY_PID" 2>/dev/null; rc=$?
        fi
        APT_PROXY_PID=''
        exec 9>&-
        rm -rf "$cand" 2>/dev/null || true
        [ "$rc" = 1 ] || break
    done
    return 1
}

apptainer_proxy_start() {
    if apptainer_proxy_try; then return 0; fi
    lwarn "the session's proxy did not start, and a session is not started without its network:"
    if [ -s "$APT_SESS/proxy.log" ]; then
        grep -v '^[[:space:]]*$' "$APT_SESS/proxy.log" | tail -n 6 | sed 's/^/sandbox:   /' >&2
    else
        lwarn "  no directory could be made for its socket and a fifo beside it (is mkfifo there?)"
    fi
    ldie "  $(launcher_cmd) --sandbox-doctor checks what this machine's Apptainer will do"
}

# The variables a session reaches the proxy by. Node's own fetch ignores the
# first four without NODE_USE_ENV_PROXY. SANDBOX_NETWORK is for the agent: it
# says what shape the network has, so that it does not work that out by
# failing at ping, nslookup and plain http one after another.
apptainer_network_env() {
    local p=http://127.0.0.1:3128
    session_env_add HTTPS_PROXY "$p"
    session_env_add HTTP_PROXY "$p"
    session_env_add https_proxy "$p"
    session_env_add http_proxy "$p"
    session_env_add NO_PROXY 'localhost,127.0.0.1,::1'
    session_env_add no_proxy 'localhost,127.0.0.1,::1'
    session_env_add NODE_USE_ENV_PROXY 1
    session_env_add SANDBOX_NETWORK proxy
}

# The options of a session: the common ones, no network, and the filter.
APT_SESSION_FLAGS=()
apptainer_session_flags() {
    APT_SESSION_FLAGS=("${APPTAINER_FLAGS[@]}" --net --network=none --security "seccomp:$APT_SECCOMP")
}

# apptainer_aux COMMAND...: a container like a session's, with the same
# options and the same way out, the binds in APT_BINDS, and a scratch home of
# its own that is gone afterwards. For what the launcher has to run in the
# image besides the session: asking the agent who is logged in, installing
# Codex, doctor's look at the network.
apptainer_aux() {
    local rc
    rm -rf "$APT_SESS/aux"
    mkdir -p "$APT_SESS/aux/work" "$APT_SESS/aux/home" || return 1
    apptainer_mount_points "$APT_SESS/aux/home"
    apptainer_mount_args
    apptainer_session_flags
    apptainer_container run "${APT_SESSION_FLAGS[@]}" \
        --workdir "$APT_SESS/aux/work" --home "$APT_SESS/aux/home:/home/agent" \
        "${APT_MOUNT_ARGS[@]}" "$APT_SIF" "$@"
    rc=$?
    chmod -R u+rwX "$APT_SESS/aux" 2>/dev/null || true
    rm -rf "$APT_SESS/aux"
    return "$rc"
}

# --- GPU ---------------------------------------------------------------------
# As under Docker: on by default when there is one, named at every launch,
# and whether there is one is a container's answer and not the host's. A
# container is started under the session's own options with the GPU asked
# for, and only a GPU that nvidia-smi lists in it counts.
#
# Apptainer's --nv binds the driver's libraries and nvidia-smi from the host.
# Under WSL2 that is not enough: the GPU is /dev/dxg, which --containall
# leaves out, and the libraries are under /usr/lib/wsl, which Apptainer's
# list does not cover. Native Linux has not been measured (see the README).
APT_GPU_WSL=''

gpu_is_wsl() {
    case "${SANDBOX_FAKE_WSL_GPU:-}" in
        yes) return 0 ;;
        no)  return 1 ;;
    esac
    [ -e /dev/dxg ] && [ -d /usr/lib/wsl ]
}

# The arguments that ask for the GPU, as binds and into GPU_ARGS.
apptainer_gpu_binds() {
    [ -z "$APT_GPU_WSL" ] || { apptainer_bind /dev/dxg /dev/dxg rw; apptainer_bind /usr/lib/wsl /usr/lib/wsl ro; }
}

# apptainer_gpu_probe WITH: lists the GPUs a container sees, into GPU_NAMES.
# WITH is non-empty to ask for the GPU, and empty to see what a container is
# given that did not ask.
apptainer_gpu_probe() {
    local with=$1 out line name
    local -a nv
    GPU_NAMES=''; GPU_PROBE_ERR=''
    session_env_reset
    APT_BINDS=(); nv=()
    if [ -n "$with" ]; then
        nv=(--nv)
        apptainer_gpu_binds
        [ -z "$APT_GPU_WSL" ] || session_env_add LD_LIBRARY_PATH /usr/lib/wsl/lib:/.singularity.d/libs
    fi
    apptainer_mount_args
    apptainer_session_flags
    out=$(apptainer_container exec "${APT_SESSION_FLAGS[@]}" ${nv[@]+"${nv[@]}"} \
        ${APT_MOUNT_ARGS[@]+"${APT_MOUNT_ARGS[@]}"} "$APT_SIF" nvidia-smi -L 2>&1)
    session_env_reset
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            'GPU '[0-9]*': '*)
                name=${line#*: }
                name=${name% (UUID*}
                GPU_NAMES="${GPU_NAMES:+$GPU_NAMES, }$name" ;;
        esac
    done <<EOF
$out
EOF
    [ -z "$GPU_NAMES" ] || return 0
    GPU_PROBE_ERR=$(printf '%s\n' "$out" | grep -v -e '^[[:space:]]*$' -e '^INFO:' | tail -1)
    return 1
}

apptainer_gpu_args() {
    GPU_ARGS=(); APT_GPU_WSL=''
    if [ -n "${SANDBOX_NO_GPU:-}" ]; then
        # A site can have every container given the GPU ("always use nv"),
        # and then leaving it out is not something this launcher can do.
        # Found by looking, in a container that asked for none; and only on a
        # host that shows a driver, since without one there is nothing a site
        # could hand over.
        nvidia_on_host || return 0
        if apptainer_gpu_probe ''; then
            lwarn "$(no_gpu_setting) this Apptainer installation gives every container the GPU"
            lwarn "  (its configuration says \"always use nv\"), so it cannot be left out here."
            ldie "  A session started without that setting will have: $GPU_NAMES"
        fi
        return 0
    fi
    if [ -z "${SANDBOX_GPU:-}" ]; then
        nvidia_on_host || return 0
    fi
    if gpu_is_wsl; then APT_GPU_WSL=1; fi
    if apptainer_gpu_probe 1; then
        lwarn "GPU: $GPU_NAMES (--sandbox-no-gpu to leave it out)"
        GPU_ARGS=(--nv)
    elif [ -n "${SANDBOX_GPU:-}" ]; then
        APT_GPU_WSL=''
        lwarn "--sandbox-gpu: apptainer could not give this session a GPU:"
        ldie "  ${GPU_PROBE_ERR:-no GPU was visible inside the container}"
    else
        APT_GPU_WSL=''
        lwarn "an NVIDIA driver is on this host, but apptainer could not pass a GPU through:"
        lwarn "  ${GPU_PROBE_ERR:-no GPU was visible inside the container}"
        lwarn "  (SANDBOX_NO_GPU=1 to stop checking)"
    fi
}

# --- Apptainer inside an Apptainer session (--sandbox-apptainer) -------------
# The same trade the flag makes under Docker, and one thing fewer to arrange:
# there is no AppArmor profile to choose. The session's filter is swapped for
# the one that allows user namespaces and mounts inside them, and /dev/fuse
# is bound, without which an image cannot be mounted. Whether that is enough
# on this machine is asked of a container that does what Apptainer will do.
APT_NESTED=''

host_has_fuse() {
    case "${SANDBOX_FAKE_DEV_FUSE:-}" in
        yes) return 0 ;;
        no)  return 1 ;;
    esac
    [ -e /dev/fuse ]
}

# The refusals that need no container, before anything is made.
apptainer_nest_precheck() {
    [ -n "${SANDBOX_APPTAINER:-}" ] || return 0
    if [ -z "$(sidecar_get apptainer)" ]; then
        lwarn "--sandbox-apptainer: this image has no Apptainer in it. Add it with:"
        ldie "  $(launcher_cmd) --sandbox-upgrade --with-apptainer"
    fi
    if ! host_has_fuse; then
        lwarn "--sandbox-apptainer: this machine has no /dev/fuse, which Apptainer needs to mount"
        ldie "  an image (as root: modprobe fuse)"
    fi
}

apptainer_nest_probe() {
    local out
    NEST_ERR=''
    session_env_reset
    APT_BINDS=()
    apptainer_bind /dev/fuse /dev/fuse rw
    apptainer_mount_args
    apptainer_session_flags
    if out=$(apptainer_container exec "${APT_SESSION_FLAGS[@]}" "${APT_MOUNT_ARGS[@]}" "$APT_SIF" \
            unshare -Urpfm --mount-proc true 2>&1); then
        return 0
    fi
    NEST_ERR=$(printf '%s\n' "$out" | grep -v -e '^[[:space:]]*$' -e '^INFO:' | tail -1)
    return 1
}

# Swaps the session's filter for the nested one. On failure the filter is
# put back, so that doctor can go on with the session's own.
apptainer_nest_resolve() {
    local nested normal="$APT_SESS/seccomp.json"
    nested="$(apptainer_state_dir)/seccomp-nested-$(host_arch).json"
    NEST_ERR=''
    if ! cp "$nested" "$APT_SESS/seccomp-nested.json" 2>/dev/null; then
        NEST_ERR="cannot read $nested"
        return 1
    fi
    APT_SECCOMP="$APT_SESS/seccomp-nested.json"
    if apptainer_nest_probe; then return 0; fi
    APT_SECCOMP=$normal
    return 1
}

apptainer_nest_args() {
    APT_NESTED=''
    [ -n "${SANDBOX_APPTAINER:-}" ] || return 0
    [ -z "${SANDBOX_APPARMOR_PROFILE:-}" ] \
        || lwarn "SANDBOX_APPARMOR_PROFILE is not used under the Apptainer runtime: there is no profile to choose"
    if ! apptainer_nest_resolve; then
        lwarn "--sandbox-apptainer: apptainer could not start a session that can run Apptainer:"
        lwarn "  ${NEST_ERR:-the probe container failed without saying why}"
        lwarn "  User namespaces may be switched off or restricted on this machine:"
        ldie "    sysctl user.max_user_namespaces kernel.unprivileged_userns_clone kernel.apparmor_restrict_unprivileged_userns"
    fi
    APT_NESTED=1
    lwarn "--sandbox-apptainer: this session can create user namespaces and mount"
    lwarn "  inside them, so Apptainer runs. The session is still the boundary,"
    lwarn "  but more of the host's kernel is reachable from inside it."
}

# --- the session -------------------------------------------------------------
apptainer_session() {
    local src dst rc i
    src=$(host_workdir)
    dst=$(container_workdir)
    apptainer_nest_precheck
    apptainer_session_begin
    apptainer_gpu_args
    apptainer_nest_args
    apptainer_proxy_start
    agent_apptainer_prepare

    # Only now is anything secret collected, and the proxy, which sits on the
    # host's network, is already running without it.
    session_env_reset
    git_session_env
    apptainer_network_env
    [ -z "$APT_GPU_WSL" ] || session_env_add LD_LIBRARY_PATH /usr/lib/wsl/lib:/.singularity.d/libs

    APT_BINDS=()
    apptainer_bind "$src" "$dst" rw
    agent_apptainer_binds
    # Read-only: the session connects to the socket and can do nothing else
    # with the directory it is in.
    apptainer_bind "$APT_RT/sock" /egress ro
    i=0
    while [ "$i" -lt "${#HOST_BINDS[@]}" ]; do
        apptainer_bind "${HOST_BINDS[$i]}" "${HOST_BINDS[$((i + 1))]}" "${HOST_BINDS[$((i + 2))]}"
        i=$((i + 3))
    done
    [ -z "$APT_NESTED" ] || apptainer_bind /dev/fuse /dev/fuse rw
    apptainer_gpu_binds
    apptainer_mount_points "$APT_SESS/home"
    apptainer_mount_args
    apptainer_session_flags

    # Which login this is, for a --sandbox-delete-profile that must not
    # take one away from under a session.
    printf '%s %s' "$AGENT" "${SANDBOX_PROFILE:-default}" > "$APT_SESS/login"
    APT_PIDFILE="$APT_SESS/session.pid"
    APT_LIVE=1
    # From here Ctrl-C belongs to whatever is running in the session. A
    # launcher that died of it would take the proxy away from a session that
    # took the interrupt and carried on. SIGTERM and SIGHUP are left alone on
    # purpose: bash would run a trap for them only once the session had
    # ended, and without one it ends now, through the EXIT trap, which ends
    # the session first.
    trap ':' INT QUIT
    apptainer_container run "${APT_SESSION_FLAGS[@]}" \
        --workdir "$APT_SESS/work" --home "$APT_SESS/home:/home/agent" \
        ${GPU_ARGS[@]+"${GPU_ARGS[@]}"} "${APT_MOUNT_ARGS[@]}" \
        --pwd "$dst" "$APT_SIF" "$AGENT_BIN" "$@"
    rc=$?
    trap - INT QUIT
    APT_LIVE=''
    APT_PIDFILE=''
    session_env_reset
    # Apptainer's own status for a container it could not start. Its reason
    # is on the terminal already; this says where to look further.
    if [ "$rc" -eq 255 ]; then
        lwarn "apptainer ended with status 255. If the session never started, its reason is above, and"
        lwarn "  $(launcher_cmd) --sandbox-doctor checks what this machine's Apptainer will do."
    fi
    apptainer_cleanup
    return "$rc"
}

# --- listing and deleting logins, under Apptainer -----------------------------
apptainer_list_one() {
    local name=$1 dir=$2 status
    printf '  %-14s %s\n' "$name" "$dir"
    if [ ! -d "$dir" ]; then
        printf '                 no directory yet: never used\n'
        return 0
    fi
    # With proxy variables set, Claude Code says so first; that is this
    # launcher's doing and not something about the login.
    status=$(apptainer_login_status "$dir" 2>&1 | tr -d '\r' | grep -v '^Proxy: ')
    case "$status" in
        '') status='could not be determined' ;;
        'Not logged in'*) status='not logged in' ;;
    esac
    printf '%s\n' "$status" | while IFS= read -r line; do
        [ -z "$line" ] || printf '                 %s\n' "$line"
    done
}

apptainer_list_profiles() {
    local name state
    state=$(apptainer_state_dir)
    require_sif
    apptainer_session_begin
    # The agent is asked, as under Docker, and it may want the network to
    # answer. What the proxy says while starting is not part of the list.
    apptainer_proxy_start
    printf '%s logins for %s (Apptainer runtime)\n' "$AGENT_NAME" "$(sandbox_user)"
    apptainer_list_one default "$state/$AGENT-config"
    for name in $(apptainer_profile_names); do
        apptainer_list_one "$name" "$state/$AGENT-profile-$name"
    done
    printf '\nUse one with --sandbox-profile NAME; remove one with --sandbox-delete-profile NAME.\n'
    apptainer_cleanup
}

# Whether a session of this agent is running under PROFILE on this machine.
# Each session leaves its agent and login in its directory, and a session is
# running when its lock cannot be taken. A session on another node of a
# cluster is not looked for: see the note on the session directory.
apptainer_profile_in_use() {
    local profile=$1 lock
    have flock || return 1
    for lock in "$(session_base)/s.$(session_host)."????????; do
        [ -f "$lock" ] || continue
        [ "$(cat "$lock.d/login" 2>/dev/null)" = "$AGENT $profile" ] || continue
        if ! ( exec 7< "$lock" && flock -n 7 ) 2>/dev/null; then return 0; fi
    done
    return 1
}

apptainer_delete_profile() {
    local name=${1:-} yes=${2:-} dir reply
    [ -n "$name" ] || ldie "--sandbox-delete-profile needs a name"
    if [ "$name" = default ]; then
        lwarn "the default login is not a profile, and is not deleted this way"
        ldie "  to remove the sandbox and every login: the installer's --uninstall --purge"
    fi
    profile_valid "$name" || ldie "\"$name\" is not a profile name"
    dir="$(apptainer_state_dir)/$AGENT-profile-$name"
    if [ ! -d "$dir" ]; then
        lwarn "there is no profile called $name"
        ldie "  $(launcher_cmd) --sandbox-list-profiles shows the ones there are"
    fi
    if apptainer_profile_in_use "$name"; then
        ldie "could not delete $dir — a session is still running under that profile"
    fi
    if [ "$yes" != --yes ]; then
        lwarn "this deletes the $AGENT_NAME login \"$name\": its account, and the settings and"
        lwarn "  plugins set up under it (directory $dir)."
        [ -z "${SHARED_DIRS:-}" ] || lwarn "  Project memory and session history are shared by every login, and are kept."
        if [ ! -t 0 ]; then
            ldie "  not deleting without being asked to: add --yes"
        fi
        printf 'sandbox: delete it? [y/N] ' >&2
        read -r reply || reply=''
        case "$reply" in
            y|Y|yes|YES) ;;
            *) lwarn "kept"; return 1 ;;
        esac
    fi
    chmod -R u+rwX "$dir" 2>/dev/null || true
    if rm -rf "$dir"; then
        lwarn "deleted profile $name"
        return 0
    fi
    ldie "could not delete $dir"
}

# --- doctor, under Apptainer ---------------------------------------------------
# What a container says about itself, from inside. One answer a line.
apptainer_probe_script() {
cat <<'PROBE'
echo sandbox-probe
sed -n -e 's/^Seccomp:[[:space:]]*/seccomp=/p' -e 's/^NoNewPrivs:[[:space:]]*/nonewprivs=/p' -e 's/^CapEff:[[:space:]]*/capeff=/p' /proc/self/status
printf 'interfaces='; awk -F: 'NR > 2 { gsub(/ /, "", $1); printf "%s ", $1 }' /proc/net/dev; echo
node -e 'const s = require("net").connect({ host: "1.1.1.1", port: 443, timeout: 3000 }); const say = (r) => { console.log("route=" + r); process.exit(0); }; s.on("connect", () => say("open")); s.on("error", () => say("none")); s.on("timeout", () => say("none"));'
PROBE
}

# A CONNECT through the relay and the proxy, to the agent's own API. The
# proxy has to resolve the name, which is what breaks when it has lost the
# host's resolver configuration.
apptainer_selftest_script() {
cat <<'SELFTEST'
const s = require("net").connect(3128, "127.0.0.1");
let d = "";
const say = (r) => { console.log("proxy=" + r); process.exit(0); };
s.on("connect", () => s.write("CONNECT " + process.argv[1] + ":443 HTTP/1.1\r\n\r\n"));
s.on("data", (x) => { d += x; if (d.includes("\r\n")) say(d.split("\r\n")[0]); });
s.on("error", (e) => say("no answer (" + e.code + ")"));
s.on("close", () => say("no answer"));
setTimeout(() => say("no answer in 20 s"), 20000);
SELFTEST
}

probe_field() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1 | tr -d '\r'; }

# Which of a session's options this Apptainer will not take, found by
# starting a container with each in turn. Only after one with all of them
# has failed.
apptainer_doctor_why() {
    local e
    session_env_reset
    if ! e=$(apptainer_container exec "${APPTAINER_FLAGS[@]}" "$APT_SIF" true 2>&1); then
        printf '  session             NO CONTAINER STARTS on this machine\n'
    elif ! e=$(apptainer_container exec "${APPTAINER_FLAGS[@]}" --net --network=none "$APT_SIF" true 2>&1); then
        printf '  session             REFUSED — this Apptainer will not start a container without a network\n'
        printf '                      (--net --network=none), and a session is never started with one\n'
    elif ! e=$(apptainer_container exec "${APPTAINER_FLAGS[@]}" --net --network=none --security "seccomp:$APT_SECCOMP" "$APT_SIF" true 2>&1); then
        printf '  session             REFUSED — this Apptainer will not apply a system-call filter\n'
        printf '                      (--security seccomp:), and a session is never started without one\n'
    else
        printf '  session             a test container started and did not report\n'
        e=$1
    fi
    printf '%s\n' "$e" | grep -v '^[[:space:]]*$' | tail -n 3 | sed 's/^/                      /'
}

apptainer_doctor() {
    local v state sif built dir mode out field rc=0 names conf libexec kind profile free base host line
    state=$(apptainer_state_dir); sif=$(sif_path)
    printf '  runtime             apptainer\n'

    if have docker && docker image inspect "$IMAGE" >/dev/null 2>&1; then
        printf '  docker runtime      also set up — a launch that names no runtime uses it\n'
    fi

    if ! v=$(apptainer_version); then
        if out=$(singularity_version); then
            printf '  apptainer           NOT INSTALLED — SingularityCE was found (%s), and is not supported\n' "$out"
        else
            printf '  apptainer           NOT INSTALLED\n'
        fi
        return 1
    fi
    out=$(apptainer buildcfg 2>/dev/null)
    libexec=$(probe_field "$out" LIBEXECDIR)
    conf=$(probe_field "$out" APPTAINER_CONF_FILE)
    kind=unprivileged
    [ -z "$libexec" ] || [ ! -e "$libexec/apptainer/bin/starter-suid" ] || kind='setuid starter installed'
    if version_gt "$APPTAINER_MIN" "$v"; then
        printf '  apptainer           %s — TOO OLD, the sandbox needs %s or later\n' "$v" "$APPTAINER_MIN"
        return 1
    fi
    printf '  apptainer           %s (%s)\n' "$v" "$kind"

    # What a module system or a shell profile has exported for Apptainer.
    # None of it reaches a session; it is listed because it is the first
    # thing to rule out when a plain `apptainer` behaves differently.
    names=$(env | sed -n -e 's/^\(APPTAINER[A-Za-z0-9_]*\)=.*/\1/p' -e 's/^\(SINGULARITY[A-Za-z0-9_]*\)=.*/\1/p' | LC_ALL=C sort | tr '\n' ' ')
    [ -z "$names" ] || printf '  environment         set here and kept out of a session: %s\n' "$names"
    if [ -n "$conf" ] && [ -r "$conf" ]; then
        grep -E '^[[:space:]]*(always use nv|bind path)[[:space:]]*=' "$conf" 2>/dev/null | while IFS= read -r line; do
            printf '  site configuration  %s\n' "$(printf '%s' "$line" | sed 's/^[[:space:]]*//')"
        done
    fi

    if [ ! -f "$sif" ]; then
        printf '  image               MISSING (%s)\n' "$sif"
        printf '                      install it with: curl -fsSL %s/install/%s.sh | bash -s -- --runtime apptainer\n' "$RAW_BASE" "$AGENT"
        return 1
    fi
    printf '  image               %s\n' "$sif"
    built=$(sidecar_get installer_version)
    if [ -n "$built" ] && version_gt "$SIF_OLDEST" "$built"; then
        printf '  image built by      installer v%s — TOO OLD for this launcher; rebuild with %s --sandbox-upgrade\n' "$built" "$(launcher_cmd)"
        rc=1
    elif [ -n "$built" ] && version_gt "$SANDBOX_VERSION" "$built"; then
        printf '  image built by      installer v%s — older than this launcher; rebuild with %s --sandbox-upgrade\n' "$built" "$(launcher_cmd)"
    else
        printf '  image built by      installer v%s\n' "${built:-unknown (no record beside the image)}"
    fi
    if [ -n "$(sidecar_get apptainer)" ]; then
        printf '  apptainer in image  yes\n'
    else
        printf '  apptainer in image  no — add it with: %s --sandbox-upgrade --with-apptainer\n' "$(launcher_cmd)"
    fi
    if [ -z "$(host_arch)" ]; then
        printf '  seccomp profile     NONE for this kind of machine\n'
        return 1
    fi
    profile="$state/seccomp-$(host_arch).json"
    if [ ! -r "$profile" ]; then
        printf '  seccomp profile     MISSING (%s) — %s --sandbox-upgrade puts it back\n' "$profile" "$(launcher_cmd)"
        return 1
    fi
    printf '  seccomp profile     %s\n' "$profile"

    agent_apptainer_doctor

    for dir in "${STATE_DIRS[@]}"; do
        if [ ! -d "$dir" ]; then
            if [ -n "${SANDBOX_PROFILE:-}" ] && [ "$dir" = "$CONFIG_DIR" ]; then
                printf '  login directory     %s not created yet — the first launch under this profile does it\n' "$dir"
            else
                printf '  login directory     %s MISSING\n' "$dir"
            fi
            continue
        fi
        mode=$(path_mode "$dir")
        if [ "$mode" = 700 ]; then
            printf '  login directory     %s (private)\n' "$dir"
        else
            printf '  login directory     %s OPEN TO OTHER USERS (mode %s) — the next launch closes it\n' "$dir" "$mode"
            rc=1
        fi
    done
    if [ -n "${SHARED_DIRS:-}" ]; then
        printf '  shared by logins    %s\n' "$SHARED_DIRS"
        printf '                      kept in %s, whichever login is used\n' "${STORE_DIR:-$state/$AGENT-shared}"
    fi
    names=$(apptainer_profile_names | grep -vx -- "${SANDBOX_PROFILE:-default}" | tr '\n' ' ')
    if [ -n "$names" ]; then
        printf '  other profiles      %s(--sandbox-profile NAME)\n' "$names"
        printf '                      --sandbox-list-profiles shows who each is logged in as;\n'
        printf '                      --sandbox-delete-profile NAME removes one\n'
    fi

    base=$(session_base)
    free=$(df -Pk "$(session_parent)" 2>/dev/null | awk 'NR == 2 { printf "%d", $4 / 1048576 }')
    printf "  session files       %s (%s GB free) — a session's home and /tmp, removed when it ends\n" "$base" "${free:-?}"

    # From here on, containers. The same look the installer takes before it
    # sets anything up: is the filter on, is the container without
    # privileges, is it off the network.
    apptainer_session_begin
    session_env_reset
    apptainer_session_flags
    out=$(apptainer_container exec "${APT_SESSION_FLAGS[@]}" "$APT_SIF" sh -c "$(apptainer_probe_script)" 2>&1) || out="failed
$out"
    case "$out" in
        failed*|'') apptainer_doctor_why "$out"; apptainer_cleanup; return 1 ;;
    esac
    case "$out" in
        *sandbox-probe*) ;;
        *) apptainer_doctor_why "$out"; apptainer_cleanup; return 1 ;;
    esac
    field=$(probe_field "$out" seccomp)
    if [ "$field" = 2 ]; then
        printf '  system-call filter  on\n'
    else
        printf '  system-call filter  MISSING (Seccomp: %s, expected 2) — a session here would run unfiltered\n' "${field:-unknown}"; rc=1
    fi
    field=$(probe_field "$out" capeff)
    case "$field" in ''|*[!0]*) field=held ;; *) field='' ;; esac
    if [ -z "$field" ] && [ "$(probe_field "$out" nonewprivs)" = 1 ]; then
        printf '  privileges          none, and none can be gained\n'
    else
        printf '  privileges          NOT DROPPED (NoNewPrivs: %s, CapEff: %s)\n' \
            "$(probe_field "$out" nonewprivs)" "$(probe_field "$out" capeff)"; rc=1
    fi
    field=$(probe_field "$out" interfaces)
    if [ "$field" = 'lo ' ] && [ "$(probe_field "$out" route)" = none ]; then
        printf '  network of its own  none\n'
    else
        printf '  network of its own  PRESENT (interfaces: %s) — a session here would not be confined to the proxy\n' "${field:-unknown}"; rc=1
    fi

    # The proxy, and a name resolved through it.
    host=${AGENT_API_HOST:-github.com}
    if ! apptainer_proxy_try; then
        printf '  proxy               DID NOT START\n'
        grep -v '^[[:space:]]*$' "$APT_SESS/proxy.log" 2>/dev/null | tail -n 3 | sed 's/^/                      /'
        rc=1
    else
        session_env_reset
        apptainer_network_env
        APT_BINDS=()
        apptainer_bind "$APT_RT/sock" /egress ro
        out=$(apptainer_aux node -e "$(apptainer_selftest_script)" "$host" 2>&1)
        session_env_reset
        field=$(probe_field "$out" proxy)
        case "$field" in
            'HTTP/1.1 200'*) printf '  proxy               ok — reached %s through it\n' "$host" ;;
            *)  printf '  proxy               COULD NOT REACH %s (%s)\n' "$host" "${field:-the test did not run}"
                grep -v '^[[:space:]]*$' "$APT_SESS/proxy.log" 2>/dev/null | tail -n 2 | sed 's/^/                      /'
                rc=1 ;;
        esac
    fi
    if [ -n "${SANDBOX_HOST_SERVICES:-}" ]; then
        printf "  host services       allowed for this launch: the session can reach this machine's own addresses\n"
    else
        printf "  host services       refused — this machine's own addresses are out of reach (--sandbox-host-services allows them)\n"
    fi

    # The GPU, whatever the host shows, as under Docker.
    if gpu_is_wsl; then APT_GPU_WSL=1; else APT_GPU_WSL=''; fi
    if apptainer_gpu_probe 1; then
        names=$GPU_NAMES
        if [ -n "${SANDBOX_NO_GPU:-}" ]; then
            if apptainer_gpu_probe ''; then
                printf '  gpu                 %s — CANNOT BE LEFT OUT: this installation gives every container the GPU\n' "$names"
            else
                printf '  gpu                 %s — left out, SANDBOX_NO_GPU is set\n' "$names"
            fi
        elif nvidia_on_host || [ -n "${SANDBOX_GPU:-}" ]; then
            printf '  gpu                 %s — passed through\n' "$names"
        else
            printf '  gpu                 %s — pass it with --sandbox-gpu\n' "$names"
        fi
    elif nvidia_on_host; then
        printf '  gpu                 an NVIDIA driver is on this host, but apptainer cannot pass it\n'
        printf '                      through (%s)\n' "${GPU_PROBE_ERR:-no GPU was visible inside the container}"
    else
        printf '  gpu                 none\n'
    fi
    APT_GPU_WSL=''

    if ! host_has_fuse; then
        printf '  nested containers   UNAVAILABLE — this machine has no /dev/fuse\n'
    elif apptainer_nest_resolve; then
        printf '  nested containers   ok — run Apptainer with --sandbox-apptainer\n'
    else
        printf '  nested containers   UNAVAILABLE (%s)\n' "${NEST_ERR:-the probe failed without saying why}"
        printf '                      are user namespaces switched off or restricted on this machine?\n'
    fi
    apptainer_cleanup
    return "$rc"
}
