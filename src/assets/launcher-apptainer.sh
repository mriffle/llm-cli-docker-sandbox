# --- the Apptainer runtime ---------------------------------------------------
# For a machine where Docker is not allowed. A session is the same agent in
# the same image, built for Apptainer by the installer (--runtime apptainer).
# Everything Docker gives a container without being asked is asked for here
# by name, because Apptainer's own defaults are the opposite of a sandbox:
# left alone it hands a container the host's home directory, environment,
# process list and network.
#
#   --containall --no-eval --no-privs --no-mount bind-paths,hostfs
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
#   /sys, and every filesystem mounted under it, bound over itself read-only
#       as Docker mounts it; Apptainer hands over the host's, writable
#
# And a terminal of its own, made here, where Docker's -it makes one. See "the
# terminal" below.
#
# Nothing here falls back. A launch that asked for this runtime and cannot
# have it stops and says why. It never starts a session without one of the
# options above, and it never starts a Docker session instead.
#
# Unlike Docker's path this one cannot `exec` the session: the launcher owns
# the proxy, and the proxy must not outlive it.

# The oldest release whose image this launcher can start a session from. The
# proxy and the relay are in the image and the launcher is not, so this goes
# up whenever how the two are started changes. Nothing older exists: this is
# the first release with an Apptainer image.
SIF_OLDEST=1.9.0

# APPTAINER_MIN, the oldest Apptainer a session can be run on, and
# APPTAINER_FLAGS, the options every container gets, are the installer's as
# well, and so are the functions that read what it left beside the image
# (sif_path, sidecar_get), that ask which Apptainer is here
# (apptainer_version, singularity_version), and host_arch, path_mode,
# mode_private, apptainer_probe_script and probe_field: all in
# src/lib/shared.sh, which is spliced in at the top of launcher-common.sh.

host_os() { printf '%s' "${SANDBOX_FAKE_UNAME_S:-$(uname -s)}"; }

apptainer_state_dir() { printf '%s/apptainer' "$(state_dir)"; }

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

# --- why a launch cannot go ahead ----------------------------------------------
# Each thing a launch looks at before it starts a session is one function
# here or further down, named *_refusal, that prints what the launch then
# says, in the launcher's voice, or nothing. A launch stops at the first that
# says something. Doctor asks the same functions for its status, and what it
# shows in a row of its own it works out with the same small tests
# (apptainer_too_old, sif_missing and the like).
#
# Three are not asked that way. Doctor fails for a machine without `script`
# or `setsid` wherever it is run (terminal_lacks), where a launch is refused
# only at a terminal (terminal_refusal). Whether nesting works is one probe,
# and doctor and the launch each read what it left (NEST_FILTER, NEST_ERR). And
# that a filesystem gives no locks is found by taking one: both begin a
# session (apptainer_session_begin), and end there with the same words.

# A line of a reason, in the launcher's voice, on the output a *_refusal is
# read from. Never its error stream: whatever a program it runs says there
# (a loader's complaint about the caller's LD_PRELOAD, say) is no reason.
rline() { printf 'sandbox: %s\n' "$*"; }

apptainer_too_old() { version_gt "$APPTAINER_MIN" "$1"; }

# apptainer_refusal VERSION: with the version `apptainer --version` gave, or
# nothing where it gave none.
apptainer_refusal() {
    local v=$1 other
    if [ -z "$v" ]; then
        if other=$(singularity_version); then
            rline "SingularityCE was found here ($other), and it is not supported: it is a different"
            rline "  program from Apptainer, and nothing that isolates a session has been checked on it"
        elif have apptainer; then
            rline "there is an \`apptainer\` on PATH, but \`apptainer --version\` fails"
        else
            rline "apptainer is not installed or not on PATH (on a cluster it may be a module:"
            rline "  module load apptainer) — see $REPO_URL"
        fi
    elif apptainer_too_old "$v"; then
        rline "Apptainer $v is too old: the sandbox needs $APPTAINER_MIN or later"
    fi
}

arch_unsupported() { [ -z "$(host_arch)" ]; }
sif_missing() { [ ! -f "$(sif_path)" ]; }
# The filter a session runs under, as the installer left it.
filter_path() { printf '%s/seccomp-%s.json' "$(apptainer_state_dir)" "$(host_arch)"; }
filter_missing() { [ ! -r "$(filter_path)" ]; }
# The release that built the image: too old for this launcher to start a
# session from, or only older than the launcher, which still works.
sif_built() { sidecar_get installer_version; }
sif_too_old() { local b; b=$(sif_built); [ -n "$b" ] && version_gt "$SIF_OLDEST" "$b"; }
sif_older() { local b; b=$(sif_built); [ -n "$b" ] && version_gt "$SANDBOX_VERSION" "$b"; }

# Everything about the image that can be told without starting a container.
image_refusal() {
    if arch_unsupported; then
        rline "the Apptainer runtime is not available on this kind of machine (${SANDBOX_FAKE_UNAME_M:-$(uname -m)})"
    elif sif_missing; then
        # Never built here: that is minutes at the prompt, and fails where an
        # account cannot build at all. The installer does it, and says why not.
        printf 'sandbox: image %s does not exist.\n' "$(sif_path)"
        printf 'sandbox: install it with:\n  curl -fsSL %s/install/%s.sh | bash -s -- --runtime apptainer\n' "$RAW_BASE" "$AGENT"
    elif filter_missing; then
        rline "the system-call filter a session runs under is missing ($(filter_path)),"
        rline "  and a session is never started without it. Put it back with:"
        rline "  $(launcher_cmd) --sandbox-upgrade"
    elif sif_too_old; then
        rline "the image was built by installer v$(sif_built), and this launcher (v$SANDBOX_VERSION) can no longer"
        rline "  start a session from it. Rebuild it with:"
        rline "  $(launcher_cmd) --sandbox-upgrade"
    fi
}

# Say a refusal and leave. $1 is what a *_refusal printed.
refuse() { printf '%s\n' "$1" >&2; exit 1; }

# --- is the runtime there, and its image -------------------------------------
# Everything that can be told without starting a container. Refuses, or says
# which Apptainer the session will run on.
require_sif() {
    local v reason
    v=$(apptainer_version) || v=''
    reason=$(apptainer_refusal "$v")
    if [ -n "$reason" ]; then
        printf '%s\n' "$reason" >&2
        docker_hint
        exit 1
    fi
    reason=$(image_refusal)
    if [ -n "$reason" ]; then
        printf '%s\n' "$reason" >&2
        # Docker is pointed at where this runtime was never set up; a
        # machine it does not run on, and an image that needs putting
        # right, are said and left at that.
        if ! arch_unsupported && sif_missing; then docker_hint; fi
        exit 1
    fi
    # One launcher serves both runtimes, so upgrading Docker's half leaves
    # this image as an older release built it. It still runs.
    if sif_older; then
        lwarn "the Apptainer image was built by an older release (v$(sif_built); this launcher is v$SANDBOX_VERSION)."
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
    if ! mode_private "$mode"; then
        chmod 700 "$dir" || ldie "cannot make $dir private"
        lwarn "$dir was open to other users (mode $mode); it is private again"
    fi
}

# Overridden by each launcher: STATE_DIRS and CONFIG_DIR for the login this
# launch uses, and in KEPT_DIRS what else it keeps beside the logins; the
# binds a session gets; and what has to be done before one.
STATE_DIRS=()
KEPT_DIRS=()
# shellcheck disable=SC2317
set_state_dirs() { :; }
# shellcheck disable=SC2317
agent_apptainer_logins() { :; }
# shellcheck disable=SC2317
agent_apptainer_logins_refusal() { :; }
# shellcheck disable=SC2317
agent_apptainer_binds() { :; }
# shellcheck disable=SC2317
agent_apptainer_prepare() { :; }
# shellcheck disable=SC2317
apptainer_login_status() { :; }
# shellcheck disable=SC2317
agent_apptainer_doctor() { :; }

# Why the directory $1 can be neither used nor made: a link that leads to no
# directory from here (scratch space that is not mounted, a far end that is
# closed), or something that is no directory. Nothing where it is there, or
# only not there yet.
login_dir_refusal() {
    local dir=$1 far
    if [ -d "$dir" ]; then return 0; fi
    if [ -L "$dir" ]; then
        far=$(link_trail "$(resolve_host_path "${dir%/*}")" "${dir##*/}" | tail -n 1)
        rline "$dir is a link to $far,"
        rline "  and no directory can be reached there from this machine. If it is on storage that"
        rline "  is not mounted, mount it and launch again. Removing the link starts an empty one"
        rline "  in its place, and leaves whatever it leads to where it is"
    elif [ -e "$dir" ]; then
        rline "$dir is not a directory, and has to be one. Move it away and launch again"
    fi
}

# The first of this launch's directories that is so.
login_dirs_refusal() {
    local dir why
    for dir in "${STATE_DIRS[@]}" "${KEPT_DIRS[@]}"; do
        why=$(login_dir_refusal "$dir")
        [ -z "$why" ] || { printf '%s\n' "$why"; return 0; }
    done
}

# Says which login this session uses, every time, and makes a profile that
# is new, out loud: the same words as under Docker, for the same reason.
ensure_login_dirs() {
    local dir new='' reason
    reason=$(login_dirs_refusal)
    [ -z "$reason" ] || refuse "$reason"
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

# The filesystems mounted somewhere below $1, one per line: a bind takes them
# along.
mounts_below() {
    local m
    awk '{ print $5 }' "${SANDBOX_FAKE_MOUNTINFO:-/proc/self/mountinfo}" 2>/dev/null | LC_ALL=C sort -u \
        | while IFS= read -r m; do
            # mountinfo writes a space in a path as \040.
            case "$m" in *\\*) m=$(printf '%b' "$m") ;; esac
            case "$m" in "${1%/}"/?*) printf '%s\n' "$m" ;; esac
        done
}

# True when a bind of $1 shows $2.
path_shows() {
    local m
    if path_within "$2" "$1"; then return 0; fi
    while IFS= read -r m; do
        [ -n "$m" ] || continue
        if path_within "$2" "$m"; then return 0; fi
    done <<EOF
$(mounts_below "$1")
EOF
    return 1
}

# link_trail DIR NAME: where the name NAME in the directory DIR leads, a step
# at a time as the kernel takes it, DIR being a physical path. Two lines for
# every place on the way: `link` and each link that is met after the first,
# by where it is; then `end` and where it all leads, by its physical name.
# Where it cannot be followed to the end from here (a closed directory,
# scratch space that is not mounted, a link to nothing): `end` and the rest
# as the links write it, from the last place that could be reached.
#
# A link on the way is as good as the far end to whoever can write the
# directory it is in: put another in its place, and the bind goes there.
link_trail() {
    local at=$1 todo=$2 c t n=0
    while [ -n "$todo" ]; do
        c=${todo%%/*}
        case "$todo" in */*) todo=${todo#*/} ;; *) todo='' ;; esac
        case "$c" in
            ''|.) continue ;;
            ..) at=${at%/*}; [ -n "$at" ] || at=/; continue ;;
        esac
        if [ -L "${at%/}/$c" ]; then
            [ "$n" -eq 0 ] || printf 'link\n%s\n' "${at%/}/$c"
            n=$((n + 1))
            # More links than a kernel follows lead nowhere.
            [ "$n" -le 40 ] || return 0
            t=$(readlink "${at%/}/$c") || return 0
            case "$t" in /*) at=/ ;; esac
            todo="$t${todo:+/$todo}"
        elif [ -e "${at%/}/$c" ]; then
            at="${at%/}/$c"
        else
            printf 'end\n%s\n' "${at%/}/$c${todo:+/$todo}"
            return 0
        fi
    done
    printf 'end\n%s\n' "$at"
}

# What the state directory's own entries lead to, where one is a link: three
# lines for each place on the way (link_trail), the entry's name first. A
# login kept on scratch space, by a home with a quota, is a link here, and
# the bind of it follows the link.
#
# The entries of the state directory alone, which no session is given. What
# is inside a login is the session's to write, and no bind has its source
# there.
state_far_ends() {
    local state=$1 e kind place
    for e in "$state"/*; do
        [ -L "$e" ] || continue
        while IFS= read -r kind && IFS= read -r place; do
            printf '%s\n%s\n%s\n' "$e" "$kind" "$place"
        done <<EOF
$(link_trail "$state" "${e##*/}")
EOF
    done
}

# Why SRC cannot be mounted under this runtime, or nothing when it can.
apptainer_mount_refusal() {
    local src=$1 state base parent e kind far
    # Physical paths on both sides, as SRC is: on macOS /var is /private/var,
    # and anywhere a scratch directory may be reached through a link. The
    # session directory need not exist yet, so it is its parent that is
    # resolved.
    state=$(resolve_host_path "$(apptainer_state_dir)") || state=$(apptainer_state_dir)
    base=$(session_base)
    parent=$(resolve_host_path "${base%/*}") || parent=${base%/*}
    base="${parent%/}/${base##*/}"
    # Both ways round. From inside the state directory a session is given one
    # login's files whichever login it runs under, or the shared store whole,
    # and from there it can put a link where the next session's bind has its
    # source.
    if path_shows "$src" "$state"; then
        printf '%s contains %s, where the sandbox keeps its image and every login' "$src" "$state"
    elif path_within "$src" "$state"; then
        printf '%s is inside %s, where the sandbox keeps its image and every login' "$src" "$state"
    elif path_shows "$src" "$base"; then
        printf "%s contains %s, where a session's own files are kept (SANDBOX_SESSION_DIR names another place)" "$src" "$base"
    elif path_within "$src" "$base"; then
        printf "%s is inside %s, where sessions' own files are kept (SANDBOX_SESSION_DIR names another place)" "$src" "$base"
    else
        # And the same, both ways round, for what a link in the state
        # directory leads to: that is where the login is, and a session
        # given it could read another login's credentials, or put a link
        # where the next session's bind has its source. A link on the way
        # there is such a place too, for a session that is given the
        # directory it is in.
        while IFS= read -r e && IFS= read -r kind && IFS= read -r far; do
            if [ "$kind" = link ]; then
                # By the directory it is in: asked of the link itself, the
                # answer would be about what it leads to.
                parent=${far%/*}
                if path_shows "$src" "${parent:-/}"; then
                    printf '%s contains %s, a link on the way to where %s leads: the sandbox keeps a login or its image there' "$src" "$far" "$e"
                    return 0
                fi
            elif path_shows "$src" "$far"; then
                printf '%s contains %s, which %s is a link to: the sandbox keeps a login or its image there' "$src" "$far" "$e"
                return 0
            elif path_within "$src" "$far"; then
                printf '%s is inside %s, which %s is a link to: the sandbox keeps a login or its image there' "$src" "$far" "$e"
                return 0
            fi
        done <<EOF
$(state_far_ends "$state")
EOF
    fi
}

# The project and every --sandbox-ro and --sandbox-rw path, before a session
# or a tmux pane exists. Read-only is refused too: one login's session would
# be able to read the others' credentials.
apptainer_mount_check() {
    local reason i=0
    apptainer_session_dir_check
    reason=$(apptainer_mount_refusal "$(host_workdir)")
    [ -z "$reason" ] || ldie "the project directory cannot be mounted: $reason"
    while [ "$i" -lt "${#HOST_BINDS[@]}" ]; do
        reason=$(apptainer_mount_refusal "${HOST_BINDS[$i]}")
        [ -z "$reason" ] || ldie "--sandbox-${HOST_BINDS[$((i + 2))]}: $reason"
        i=$((i + 3))
    done
}

# The same paths, directly before the session is started. The check above was
# made seconds ago, or a minute where Codex was installed meanwhile, and
# Apptainer follows whatever is at a path by then. Another session that is
# running in a directory above one of these can put a link in its place, and
# this session would be given what the link names.
apptainer_mount_recheck() {
    local i=0 src
    if [ -z "${SANDBOX_FAKE_PWD:-}" ]; then
        src=$1
        [ "$(resolve_host_path "$src")" = "$src" ] \
            || ldie "the project directory $src was replaced while the session was starting; not mounting what is there now"
    fi
    while [ "$i" -lt "${#HOST_BINDS[@]}" ]; do
        src=${HOST_BINDS[$i]}
        [ "$(resolve_host_path "$src")" = "$src" ] \
            || ldie "--sandbox-${HOST_BINDS[$((i + 2))]}: $src was replaced while the session was starting; not mounting what is there now"
        i=$((i + 3))
    done
}

# --- one container -----------------------------------------------------------
# Every `apptainer` this launcher starts gets the same two things done first:
# the environment scrubbed, and this script's descriptors closed. Three places
# start one: apptainer_become here, the script a session's terminal runs
# (apptainer_on_pty), and the proxy's own start (apptainer_proxy_try).

# The environment, down to what Apptainer itself needs. A module system on a
# cluster exports APPTAINER_BIND, APPTAINERENV_* and more, and --containall
# does not keep those out. Un-exported, not unset: an exported variable of the
# caller's that shares a name with one of this script's own would otherwise
# take that variable with it. Never `env -i NAME=value`: that puts every
# value, the git token among them, on a command line.
#
# SANDBOX_FAKE_KEEP_ENV is a test seam: a pattern of names to leave alone, for
# a stand-in apptainer that is steered through its environment.
#
# A name that is no shell variable's (APPTAINERENV_a.b) is passed on by bash
# and cannot be un-exported. Apptainer's own script stops at one, and the
# session is left without its proxy settings. `env -u` in front of apptainer
# takes those out: APT_CLEAN is that, or empty. It carries names, no values.
APT_CLEAN=()
apptainer_env_scrub() {
    local v keep=${SANDBOX_FAKE_KEEP_ENV:-}
    APT_CLEAN=()
    while IFS= read -r v; do
        [ -n "$v" ] || continue
        [ "${#APT_CLEAN[@]}" -gt 0 ] || APT_CLEAN=(env)
        APT_CLEAN+=(-u "$v")
    done <<EOF
$(env | LC_ALL=C sed -n -e 's/^\(APPTAINER[^=]*\)=.*/\1/p' -e 's/^\(SINGULARITY[^=]*\)=.*/\1/p' | LC_ALL=C grep '[^A-Za-z0-9_]')
EOF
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
apptainer_container() { ( apptainer_become "$@" ); }

# What the subshell that is to be apptainer does. APT_RUNNER goes in front of
# it: nothing, or setsid.
APT_RUNNER=()
apptainer_become() {
    apptainer_env_scrub
    apptainer_env_export
    # The ID this subshell has now is the one apptainer will have.
    # shellcheck disable=SC2016  # $PPID is the inner shell's to expand
    [ -z "$APT_PIDFILE" ] || sh -c 'echo "$PPID"' > "$APT_PIDFILE"
    close_inherited_fds
    exec ${APT_RUNNER[@]+"${APT_RUNNER[@]}"} ${APT_CLEAN[@]+"${APT_CLEAN[@]}"} apptainer "$@"
}

# --- the terminal --------------------------------------------------------------
# A session never has the user's terminal, only one made for it, or none.
#
# Docker's -it makes a terminal for the container. `apptainer run` leaves the
# session on the user's, in the launcher's own process group, and that is a
# way out whatever the system-call filter says. A signal a process sends to
# its group reaches the launcher, outside: a session can stop it, or end it,
# and the user's shell then comes back with its prompt while a process the
# session has moved into a session of its own (setsid) goes on reading what
# is typed, a password included. The kernel stops a background process that
# reads the terminal only when the terminal is that process's own.
#
# So one of two things, and never a third:
#   apptainer_on_pty   input and output are a terminal: script(1) makes a new
#                      one and passes bytes between the two. The user's is
#                      open in script alone, outside the container
#   apptainer_off_tty  either is redirected: no terminal at all. In a session
#                      of its own, so that /dev/tty names nothing, and with
#                      a pipe of the launcher's own in front of whatever the
#                      caller gave it
#
# That last is for files and pipes as much as for a terminal. Docker's client
# copies bytes between the caller's files and the container; Apptainer hands
# over the descriptor. A process can open its own descriptor again through
# /proc/self/fd, and is then held to the file's mode and not to how it was
# opened: with `< prompt.txt >> run.log` a session can write to the one and
# read and empty the other, and one started from a script that bash is
# reading on its input can add lines to that script, which bash then runs,
# outside. A pipe is no better: the reading end opened again for writing is
# the writing end, and what a session writes there is read by whatever reads
# that pipe next (`cat job.sh | bash`, a here-document). So nothing of the
# caller's is handed over but /dev/null.
# Both tools come with util-linux, as flock does.

have_terminal() { [ -t 0 ] && [ -t 1 ]; }

# Which of the two tools a session at a terminal needs this machine has not:
# "script", "setsid", "script and setsid", or nothing.
terminal_lacks() {
    local l=''
    have script || l=script
    have setsid || l="${l:+$l and }setsid"
    printf '%s' "$l"
}

# setsid wherever the launcher has a terminal: the session's own is script's
# doing, but whatever else runs a login's files (the listing of logins,
# Codex's install) is kept off the user's by setsid alone. Nothing is to be
# kept from where the launcher has no terminal itself.
setsid_refusal() {
    case "$(terminal_lacks)" in *setsid*) ;; *) return 0 ;; esac
    ( : < /dev/tty ) 2>/dev/null || return 0
    rline "\`setsid\` is not installed, and without it an Apptainer session could read what is"
    rline "  typed at this terminal. It is part of util-linux"
}

# Why a session cannot be started from where this launcher is: at a terminal
# without `script`, or with a terminal in reach and no `setsid`. $1 says
# whether the launcher is at a terminal (non-empty), asked by the caller:
# this runs in a command substitution, whose output is a pipe.
terminal_refusal() {
    if [ -n "$1" ]; then
        case "$(terminal_lacks)" in
            script*)
                rline "\`script\` is not installed, and an Apptainer session needs it for a terminal of its"
                rline "  own: on yours it could read what you type after it has ended. It is part of"
                rline "  util-linux (the package is bsdutils on Debian and Ubuntu, util-linux-script on Fedora)"
                return 0 ;;
        esac
    fi
    setsid_refusal
}

# Refused before anything is made, and before a tmux pane is.
apptainer_terminal_check() {
    local reason at=''
    if have_terminal; then at=1; fi
    reason=$(terminal_refusal "$at")
    [ -z "$reason" ] || refuse "$reason"
}

apptainer_setsid_check() {
    local reason
    reason=$(setsid_refusal)
    [ -z "$reason" ] || refuse "$reason"
}

# What script runs on the new terminal, as a file: its -c takes a string, and
# a file needs no second layer of quoting. Job control is on in it, so that
# apptainer has a process group of its own there. A session that stops itself
# (Ctrl-Z, in a program that passes it on) is then noticed and set going
# again: there is no shell on that terminal for the user to type `fg` at.
apptainer_pty_script() {
    local a
    # shellcheck disable=SC2016  # written for the shell that runs the file
    {
        printf '%s\n' 'export -n APT_PTY_SHELL APT_PTY_RUN PWD OLDPWD SHLVL' 'set -m'
        printf 'become() { sh -c '\''echo "$PPID"'\'' > %q; exec' "$APT_PIDFILE"
        for a in ${APT_CLEAN[@]+"${APT_CLEAN[@]}"} apptainer "$@"; do printf ' %q' "$a"; done
        printf '; }\nsession() { ( become ); }\n'
        printf '%s\n' 'session; rc=$?' \
            'while [ -n "$(jobs -s)" ]; do sleep 0.2; fg > /dev/null; rc=$?; done' \
            'exit "$rc"'
    }
}

apptainer_on_pty() {
    (
        apptainer_env_scrub
        apptainer_pty_script "$@" > "$APT_SESS/run" || exit 1
        apptainer_env_export
        export APT_PTY_SHELL="$BASH" APT_PTY_RUN="$APT_SESS/run"
        # shellcheck disable=SC2016  # $PPID is the inner shell's to expand
        sh -c 'echo "$PPID"' > "$APT_SESS/terminal.pid"
        close_inherited_fds
        # shellcheck disable=SC2016  # for the shell script starts
        exec script -qec 'exec "$APT_PTY_SHELL" "$APT_PTY_RUN"' /dev/null
    )
}

# An interrupt still goes to the terminal's foreground, which is this
# launcher and no longer the session: it is passed on to the session's group,
# where it went before. One that has stopped is set going, to receive it.
apptainer_off_run() {
    local pid='' rc hit
    # shellcheck disable=SC2034  # read below, set by the traps
    hit=''
    APT_RUNNER=()
    if have setsid; then APT_RUNNER=(setsid); fi
    trap 'hit=1; [ -z "$pid" ] || { kill -INT -- "-$pid" 2>/dev/null; kill -CONT -- "-$pid" 2>/dev/null; }' INT
    trap 'hit=1; [ -z "$pid" ] || { kill -QUIT -- "-$pid" 2>/dev/null; kill -CONT -- "-$pid" 2>/dev/null; }' QUIT
    # `<&0`, or bash gives a background command /dev/null; and the two
    # signals back, which it has one ignore.
    (
        trap - INT QUIT
        apptainer_become "$@"
    ) <&0 &
    pid=$!
    while :; do
        hit=''
        # Not bash's own line about a job that was killed.
        wait "$pid" 2>/dev/null; rc=$?
        [ -n "$hit" ] || break
    done
    trap - INT QUIT
    APT_RUNNER=()
    return "$rc"
}

# Whether descriptor FD may be given to a session as it is: /dev/null, or one
# that is closed. Not a pipe of the caller's: opened again through
# /proc/self/fd, its reading end is its writing end and the other way round.
fd_passes() {
    [ "/dev/fd/$1" -ef /dev/null ] || [ ! -e "/dev/fd/$1" ]
}

# The far side of a pipe. It outlives an interrupt meant for the session, or
# the session's last words would be lost. Only ever a part of a pipeline or a
# process substitution, which is a shell of its own already: one more would
# hold the lifeline open.
copy_through() { trap '' INT QUIT; exec 6>&- 8>&- 9>&-; exec cat; }

# The same for the session's input, which says who it is first: once the
# session has ended it would wait on the caller's input and take the next of
# it from whatever the caller runs afterwards. $PPID, since $$ in a process
# substitution is the launcher's.
copy_in() {
    trap '' INT QUIT
    exec 6>&- 8>&- 9>&-
    # shellcheck disable=SC2016  # $PPID is the inner shell's to expand
    sh -c 'echo "$PPID"' > "$APT_SESS/input.pid" 2>/dev/null
    exec cat
}

apptainer_off_tty() {
    local rc pid
    # An output that the caller closed (`>&-`) is /dev/null from here on,
    # which is what Apptainer would put there: the plumbing below, which
    # keeps the output where it was while the errors go through a pipe,
    # cannot be set up on a closed one. A closed input, and closed errors,
    # are passed on as they are (fd_passes), and need nothing.
    [ -e /dev/fd/1 ] || exec 1> /dev/null
    if [ -t 0 ]; then apptainer_off_out "$@" < /dev/null
    elif fd_passes 0; then apptainer_off_out "$@"
    else
        rm -f "$APT_SESS/input.pid"
        apptainer_off_out "$@" < <(copy_in)
        rc=$?
        if pid=$(pid_in "$APT_SESS/input.pid"); then kill "$pid" 2>/dev/null || true; fi
        rm -f "$APT_SESS/input.pid"
        return "$rc"
    fi
}

# A part of a pipeline is a shell of its own, and would keep the lifeline and
# the locks open after the launcher had gone: hence the closing in each.
apptainer_off_out() {
    local which=''
    fd_passes 1 || which="out"
    fd_passes 2 || which="$which err"
    # One place for both, as after `> log 2>&1`: one pipe, or what was written
    # to the two would arrive out of order.
    if [ "$which" = 'out err' ] && [ /dev/fd/1 -ef /dev/fd/2 ]; then which=both; fi
    case "$which" in
        '')
            apptainer_off_run "$@"
            return $? ;;
        out)
            apptainer_off_run "$@" 6>&- 8>&- 9>&- | copy_through
            return "${PIPESTATUS[0]}" ;;
        both)
            apptainer_off_run "$@" 2>&1 6>&- 8>&- 9>&- | copy_through
            return "${PIPESTATUS[0]}" ;;
        ' err')
            { apptainer_off_run "$@" 2>&1 >&4 4>&- 6>&- 8>&- 9>&- | copy_through >&2
              return "${PIPESTATUS[0]}"; } 4>&1 ;;
        *)
            { { apptainer_off_run "$@" 2>&1 >&4 4>&- | copy_through >&2
                exit "${PIPESTATUS[0]}"; } 4>&1; } 6>&- 8>&- 9>&- | copy_through
            return "${PIPESTATUS[0]}" ;;
    esac
}

# The process ID in FILE, if there is one.
pid_in() {
    local pid
    pid=$(cat "$1" 2>/dev/null)
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s' "$pid"
}

# wait_gone TENTHS PID...: whether they have all gone by then.
wait_gone() {
    local i=0 max=$1 p left
    shift
    while :; do
        left=''
        for p in "$@"; do if kill -0 "$p" 2>/dev/null; then left=1; fi; done
        [ -n "$left" ] || return 0
        [ "$i" -lt "$max" ] || return 1
        sleep 0.1; i=$((i + 1))
    done
}

# End the container whose apptainer is PID. Asked first, and then not asked: a
# session may ignore SIGTERM, and must not go on, on its own, with the project
# in its hands and nothing left that knows of it. What apptainer started is
# killed by name with it. The container's first process is among that, and
# the kernel ends the rest when that one goes.
apptainer_end() {
    local pid=$1 kids
    kill "$pid" 2>/dev/null || true
    kill -CONT "$pid" 2>/dev/null || true
    if wait_gone 30 "$pid"; then return 0; fi
    kids=$(cat "/proc/$pid/task"/*/children 2>/dev/null)
    # shellcheck disable=SC2086  # one process ID a word
    kill -KILL "$pid" $kids 2>/dev/null || true
    # shellcheck disable=SC2086
    wait_gone 50 "$pid" $kids || lwarn "the session (process $pid) could not be ended"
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
APT_SIF=''
APT_SECCOMP=''      # the filter this session runs under, as a file in APT_SESS

# The descriptors this launcher holds, by number. The numbers are literals
# everywhere, because bash 3.2 cannot take one from a variable.
#   5  the lifeline's reading end, open only while the watcher is started
#   6  the login's lock (locks/NAME): shared for a session, exclusive to
#      delete a profile
#   7  another session's lock while the sweep tries it, in a subshell; and
#      Codex's install lock
#   8  this session's lock
#   9  the lifeline, held open for as long as the launcher lives. The proxy
#      and the watcher end when its last holder has gone
# Nothing that outlives the launcher may hold 6, 8 or 9: a container gets no
# descriptor of this script's (close_inherited_fds), a command substitution
# that lasts closes them first (let_go, which closes 7 as well), and each
# part of a pipeline closes them by hand.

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
# Used or refused, and a relative one is refused: everything that follows (the
# files a session is ended by, the removal at the end) would be relative to
# wherever the launcher happens to be, which is the project. Asked before
# anything is made; session_parent runs in a command substitution, where a
# refusal would end the substitution and not the launch.
#
# Nor may it be inside where the logins are kept, or inside what a login's
# link leads to: a session writes its login's directory, and the files it is
# ended by, the script its terminal runs and its copy of the filter would be
# among what it can write.
#
# And it has to be somewhere a session's files can be kept at all: a path
# Apptainer can be given, in a directory that can be written, and not at a
# name that is already somebody else's.
session_dir_refusal() {
    local state parent base e kind far
    case "${SANDBOX_SESSION_DIR:-/}" in
        /*) ;;
        *)  rline "SANDBOX_SESSION_DIR has to be an absolute path, and is \"$SANDBOX_SESSION_DIR\""
            return 0 ;;
    esac
    state=$(resolve_host_path "$(apptainer_state_dir)") || state=$(apptainer_state_dir)
    parent=$(resolve_host_path "$(session_parent)") || parent=$(session_parent)
    if path_within "$parent" "$state"; then
        rline "a session's own files cannot be kept in $parent: that is inside $state,"
        rline "  where the sandbox keeps its image and every login (SANDBOX_SESSION_DIR names another place)"
        return 0
    fi
    while IFS= read -r e && IFS= read -r kind && IFS= read -r far; do
        if [ "$kind" = end ] && path_within "$parent" "$far"; then
            rline "a session's own files cannot be kept in $parent: that is inside $far,"
            rline "  which $e is a link to (SANDBOX_SESSION_DIR names another place)"
            return 0
        fi
    done <<EOF
$(state_far_ends "$state")
EOF
    parent=$(session_parent)
    base=$(session_base)
    # --home takes source:destination, and --security a list.
    case "$base" in
        *[:,]*) rline "a session's files cannot be kept in $base: Apptainer cannot be given a path with a comma or a colon in it (SANDBOX_SESSION_DIR names another place)"
                return 0 ;;
    esac
    if ! { [ -d "$parent" ] && [ -w "$parent" ]; }; then
        rline "a session's files cannot be kept in $parent: not a writable directory (SANDBOX_SESSION_DIR names another place)"
    elif { [ -e "$base" ] || [ -L "$base" ]; } && ! own_dir "$base"; then
        # Somebody else's, at a name anybody could have guessed, is not
        # somewhere to keep a session's home.
        rline "$base exists and is not a directory of yours; remove it, or point SANDBOX_SESSION_DIR at another local directory"
    fi
}

apptainer_session_dir_check() {
    local reason
    reason=$(session_dir_refusal)
    [ -z "$reason" ] || refuse "$reason"
}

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

# True when the filesystem the directory $1 is on is mounted noexec. A
# session's home and /tmp are directories there, and nothing in them can be
# run: what `npm install -g` and `cargo install` put under the home, a script
# in /tmp. The deepest mount point that the directory is under decides.
path_noexec() {
    local p
    p=$(unset CDPATH; cd -- "$1" 2>/dev/null && pwd -P) || return 1
    awk -v p="$p" '
        {
            m = $5
            gsub(/\\040/, " ", m)
            if ((m == "/" || p == m || index(p, m "/") == 1) && length(m) >= best) { best = length(m); opts = $6 }
        }
        END { exit index("," opts ",", ",noexec,") ? 0 : 1 }' \
        "${SANDBOX_FAKE_MOUNTINFO:-/proc/self/mountinfo}" 2>/dev/null
}

# Said at a launch and by doctor: the session still starts, since the agent
# itself runs from the image, but much of what it does will fail oddly.
session_noexec_note() {
    path_noexec "$1" || return 1
    printf '%s\n' "$1 is on a filesystem mounted noexec: nothing in a session's home or /tmp can be run" \
        "  there (what npm and cargo install under the home, a script in /tmp)." \
        "  SANDBOX_SESSION_DIR names another directory, on a local disk."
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
    # The lock file is how a later launch finds the directory: one that could
    # not be removed keeps it, or nothing would ever try again.
    [ -e "$lock.d" ] || rm -f "$lock"
}

# This machine's name, as it may appear in a file name.
session_host() { uname -n 2>/dev/null | tr -c 'A-Za-z0-9._-' '_' | cut -c1-64; }

apptainer_sweep() {
    local base=$1 lock
    have flock || return 0
    for lock in "$base/s.$(session_host)."????????; do
        [ -f "$lock" ] || continue
        (
            exec 7<> "$lock" || exit 0
            flock -n 7 || exit 0
            apptainer_remove_session "$lock"
        ) 2>/dev/null
    done
}

apptainer_session_begin() {
    local base lock tries=0 arch flock_rc
    apptainer_session_dir_check
    base=$(session_base)
    if ! mkdir -m 700 "$base" 2>/dev/null; then
        # It was there already. Whether it is ours is asked again here, of
        # the name as it is at this moment and in one question (own_dir):
        # between the look above and now, and between two questions, what
        # is at a name in /tmp can be changed by whoever made it.
        own_dir "$base" \
            || ldie "$base exists and is not a directory of yours; remove it, or point SANDBOX_SESSION_DIR at another local directory"
        chmod 700 "$base" || ldie "cannot make $base private"
    fi
    apptainer_sweep "$base"

    # An interrupt before the session exists ends the launcher, as it should,
    # and bash runs this on the way out.
    trap 'apptainer_cleanup' EXIT

    while :; do
        lock=$(mktemp "$base/s.$(session_host).XXXXXXXX") || ldie "cannot create a session directory in $base"
        exec 8<> "$lock"
        if have flock; then
            flock_rc=0
            flock -n 8 2>/dev/null || flock_rc=$?
            # 1 is "somebody else has it": a sweep, in the moment between the
            # file's creation and its locking, and worth another try. Anything
            # else is a filesystem that has no locks to give, as some cluster
            # filesystems are mounted, and trying again changes nothing.
            if [ "$flock_rc" -gt 1 ]; then
                exec 8>&-
                rm -f "$lock"
                lwarn "$base is on a filesystem that gives no file locks (flock ended $flock_rc), and a session's"
                ldie "  files cannot be kept there. SANDBOX_SESSION_DIR names another directory, on a local disk."
            fi
            [ "$flock_rc" -eq 0 ] || lock=''
        fi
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
    apptainer_hosts_file || ldie "cannot write $APT_SESS/hosts"
}

# End whatever still runs of this session: the container, script, which then
# puts the user's terminal back as it was, and a container started besides.
apptainer_end_all() {
    local pid
    [ -n "$APT_SESS" ] || return 0
    # Each file is there only while what it names is running.
    if pid=$(pid_in "$APT_SESS/session.pid"); then
        apptainer_end "$pid"; rm -f "$APT_SESS/session.pid"
    fi
    if pid=$(pid_in "$APT_SESS/terminal.pid"); then
        wait_gone 20 "$pid" || kill -KILL "$pid" 2>/dev/null || true
        rm -f "$APT_SESS/terminal.pid"
    fi
    if pid=$(pid_in "$APT_SESS/aux.pid"); then
        apptainer_end "$pid"; rm -f "$APT_SESS/aux.pid"
    fi
    # What copied the caller's input to the session has nobody to copy to.
    if pid=$(pid_in "$APT_SESS/input.pid"); then
        kill "$pid" 2>/dev/null || true; rm -f "$APT_SESS/input.pid"
    fi
}

# The EXIT trap is not certain to run. SIGKILL has none; and a terminal that
# closes sends SIGHUP twice, once from the kernel and once from the shell in
# it, and bash ends at once on the second. The session does not hear of
# either: it is not on that terminal. So a process of its own waits for the
# launcher to be gone, however it went, and then does what the trap would
# have. It learns of it as the proxy does, from the lifeline, whose reading
# end it is given open: opened later, by a process whose launcher had gone
# already, a fifo would never open at all.
#
# It learns nothing while anybody else has the writing end open, and a command
# substitution is a shell that does: let_go is the first thing in each that
# lasts any time.
let_go() { exec 6>&- 7>&- 8>&- 9>&-; }
APT_WATCH_PID=''
#
# In a process group of its own. A plain background command is in the
# launcher's, and what kills the launcher outright often kills its group:
# `timeout -s KILL`, `kill -9 %1`, a scheduler that ends a job by group. A
# watcher in that group would go with the launcher, and the session, which is
# in a session of its own, would go on with the project in its hands and
# nobody to end it. Job control is switched on for the one command, which is
# how bash gives a background command its own group.
apptainer_watch() {
    exec 5< "$APT_RT/life.fifo" || ldie "cannot open $APT_RT/life.fifo"
    set -m
    (
        trap - EXIT
        trap '' HUP INT QUIT TERM
        exec 6>&- 8>&- 9>&- < /dev/null > /dev/null 2>&1
        read -r _ <&5
        apptainer_end_all
        # And once more. A launcher killed in the act of starting something
        # leaves a shell that has yet to write down its process ID, and that
        # goes on to become a container nobody ends.
        sleep 0.5
        apptainer_end_all
        apptainer_remove_session "$APT_LOCK"
    ) &
    APT_WATCH_PID=$!
    set +m
    disown "$APT_WATCH_PID" 2>/dev/null || true
    exec 5<&-
}

# Also the EXIT trap. A launcher stopped by a signal arrives here with the
# session still running: it is ended, since what follows takes its network
# and its home away.
apptainer_cleanup() {
    local i
    trap - EXIT
    # Whatever ended the launcher is often followed by something else that
    # would: a terminal that closes sends SIGTERM and then SIGHUP. The second
    # must not cut this short, or the session's directory is left for the
    # next launch to sweep.
    trap '' HUP TERM INT QUIT
    apptainer_end_all
    # From here on there is nothing left for it to do.
    if [ -n "$APT_WATCH_PID" ]; then kill -KILL "$APT_WATCH_PID" 2>/dev/null || true; APT_WATCH_PID=''; fi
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
    exec 8>&- 6>&-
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

# Read-only does not reach a filesystem mounted below the path: a bind takes
# it along as it is, writable. Docker makes a read-only bind read-only all the
# way down. So each filesystem below a --sandbox-ro path is bound over itself,
# read-only, as those under /sys are. One that is below the project or a
# --sandbox-rw path given inside the read-only one is that path's, and is
# left as it is. $1 is the project's directory.
#
# What is mounted there after the session has started cannot be helped from
# here: it arrives in the session as it is on the host. An automounter is
# what does that, so one is said.
apptainer_binds_below() {
    local project=$1 i=0 j src dst m s owner auto
    while [ "$i" -lt "${#HOST_BINDS[@]}" ]; do
        src=${HOST_BINDS[$i]}; dst=${HOST_BINDS[$((i + 1))]}
        if [ "${HOST_BINDS[$((i + 2))]}" = ro ]; then
            while IFS= read -r m; do
                [ -n "$m" ] || continue
                [ -n "${SANDBOX_FAKE_MOUNTINFO:-}" ] || [ -e "$m" ] || continue
                # Whose it is: the deepest of the paths that were asked for.
                owner=$src
                case "$m" in "$project"|"${project%/}"/*) [ "${#project}" -le "${#owner}" ] || owner=$project ;; esac
                j=0
                while [ "$j" -lt "${#HOST_BINDS[@]}" ]; do
                    s=${HOST_BINDS[$j]}
                    case "$m" in "$s"|"${s%/}"/*) [ "${#s}" -le "${#owner}" ] || owner=$s ;; esac
                    j=$((j + 3))
                done
                [ "$owner" = "$src" ] || continue
                apptainer_bind "$m" "${dst%/}${m#"${src%/}"}" ro
            done <<EOF
$(mounts_below "$src")
EOF
            auto=$(automounts_at "$src")
            if [ -n "$auto" ]; then
                lwarn "--sandbox-ro: $auto is an automounter's. What it mounts after the session has"
                lwarn "  started is not read-only in the session."
            fi
        fi
        i=$((i + 3))
    done
}

# The first automounter's directory at $1 or below it, if there is one.
automounts_at() {
    local m
    awk '{ for (i = 7; i < NF; i++) if ($i == "-") { if ($(i + 1) == "autofs") print $5; break } }' \
        "${SANDBOX_FAKE_MOUNTINFO:-/proc/self/mountinfo}" 2>/dev/null | LC_ALL=C sort -u \
        | while IFS= read -r m; do
            case "$m" in *\\*) m=$(printf '%b' "$m") ;; esac
            case "$m" in "${1%/}"|"${1%/}"/?*) printf '%s\n' "$m"; break ;; esac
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
            exec ${pre[@]+"${pre[@]}"} ${APT_CLEAN[@]+"${APT_CLEAN[@]}"} apptainer exec "${APPTAINER_FLAGS[@]}" --security "seccomp:$APT_SESS/seccomp.json" \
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
            # The first thing that can outlive this launcher comes next.
            apptainer_watch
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
    apptainer_sys_args
    # Names for the session's own loopback. The image's /etc/hosts is empty,
    # the site's bind of the host's is switched off with the rest, and there
    # is no DNS: without this file `localhost` does not resolve, and a
    # project's own server on 127.0.0.1 is reached by number alone. Docker
    # writes one into every container.
    [ ! -f "$APT_SESS/hosts" ] || APT_SESSION_FLAGS+=(--mount "$(apptainer_mount_arg "$APT_SESS/hosts" /etc/hosts ro)")
}

# The session's /etc/hosts: its loopback, and this machine's name on it, which
# is the session's name too and which some programs look up before anything
# else.
apptainer_hosts_file() {
    local name
    name=$(hostname 2>/dev/null) || name=''
    case "$name" in ''|*[!A-Za-z0-9._-]*) name='' ;; esac
    {
        printf '127.0.0.1 localhost\n'
        printf '::1 localhost ip6-localhost ip6-loopback\n'
        [ -z "$name" ] || [ "$name" = localhost ] || printf '127.0.1.1 %s\n' "$name"
    } > "$APT_SESS/hosts"
}

# /sys as Docker has it: there to be read. Apptainer binds the host's as it
# is, and in it whatever is the user's own is the session's to write. With a
# systemd login that is the control groups their desktop and their other
# sessions run in, and one word in cgroup.kill ends those, from inside a
# container that cannot see a single one of their processes.
#
# Read-only does not reach the filesystems mounted under it, so each is bound
# over itself in turn, parents first. One the user cannot reach is left out:
# the session is the same user.
apptainer_sys_args() {
    local m
    while IFS= read -r m; do
        [ -n "$m" ] || continue
        [ -n "${SANDBOX_FAKE_MOUNTINFO:-}" ] || [ -e "$m" ] || continue
        APT_SESSION_FLAGS+=(--mount "$(apptainer_mount_arg "$m" "$m" ro)")
    done <<EOF
/sys
$(awk '$5 ~ /^\/sys\// { print $5 }' "${SANDBOX_FAKE_MOUNTINFO:-/proc/self/mountinfo}" 2>/dev/null | LC_ALL=C sort -u)
EOF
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
    # No terminal: what runs here is a login's own copy of the agent, which a
    # session may have changed, or a package's install script.
    APT_PIDFILE="$APT_SESS/aux.pid"
    apptainer_off_tty run "${APT_SESSION_FLAGS[@]}" \
        --workdir "$APT_SESS/aux/work" --home "$APT_SESS/aux/home:/home/agent" \
        "${APT_MOUNT_ARGS[@]}" "$APT_SIF" "$@" < /dev/null
    rc=$?
    APT_PIDFILE=''
    rm -f "$APT_SESS/aux.pid"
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

# What the GPU needs bound besides --nv, under WSL2: the device and the
# driver's libraries. --nv itself goes into GPU_ARGS, in apptainer_gpu_args.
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

# apptainer_gpu_look [ALL]: what this launch's settings and this machine make
# of the GPU, into GPU_IS, for the launch to act on and for doctor to show:
#
#   none    there is none, and none was asked for
#   on      it is passed through (GPU_NAMES)
#   offer   there is one, and it is passed only when asked for: the host
#           shows no driver (doctor alone comes to this)
#   off     left out, as SANDBOX_NO_GPU asks
#   forced  SANDBOX_NO_GPU, and this installation gives every container the
#           GPU ("always use nv"): a launch is refused
#   wanted  --sandbox-gpu, and no container was given one: a launch is refused
#   failed  a driver on the host, and Apptainer cannot pass the GPU through
#
# A launch looks only where the host shows a driver or a GPU was asked for by
# name, since each look is a container start. ALL, for doctor, looks whatever
# the host shows.
GPU_IS=none
apptainer_gpu_look() {
    local all=${1:-} names=''
    GPU_IS=none; GPU_NAMES=''; GPU_PROBE_ERR=''; APT_GPU_WSL=''
    if [ -n "${SANDBOX_NO_GPU:-}" ]; then
        if [ -n "$all" ]; then
            # Which GPU it is that is left out, for the report.
            if gpu_is_wsl; then APT_GPU_WSL=1; fi
            if apptainer_gpu_probe 1; then names=$GPU_NAMES; fi
            APT_GPU_WSL=''
            if [ -z "$names" ]; then
                if nvidia_on_host; then GPU_IS=failed; fi
                return 0
            fi
        elif ! nvidia_on_host; then
            # Without a driver on the host there is nothing a site could
            # hand over.
            GPU_IS=off
            return 0
        fi
        # A site can have every container given the GPU, and then leaving it
        # out is not something this launcher can do. Found by looking, in a
        # container that asked for none.
        if apptainer_gpu_probe ''; then GPU_IS=forced; else GPU_IS=off; fi
        [ -z "$names" ] || GPU_NAMES=$names
        return 0
    fi
    if [ -z "$all" ] && [ -z "${SANDBOX_GPU:-}" ] && ! nvidia_on_host; then return 0; fi
    if gpu_is_wsl; then APT_GPU_WSL=1; fi
    if apptainer_gpu_probe 1; then
        if nvidia_on_host || [ -n "${SANDBOX_GPU:-}" ]; then GPU_IS=on; else GPU_IS=offer; fi
        return 0
    fi
    APT_GPU_WSL=''
    if [ -n "${SANDBOX_GPU:-}" ]; then GPU_IS=wanted
    elif nvidia_on_host; then GPU_IS=failed
    fi
}

# What the launch says when the GPU cannot be as it was asked for, by GPU_IS.
gpu_refusal() {
    case "$GPU_IS" in
        forced)
            rline "$(no_gpu_setting) this Apptainer installation gives every container the GPU"
            rline "  (its configuration says \"always use nv\"), so it cannot be left out here."
            rline "  A session started without that setting will have: $GPU_NAMES" ;;
        wanted)
            rline "--sandbox-gpu: apptainer could not give this session a GPU:"
            rline "  ${GPU_PROBE_ERR:-no GPU was visible inside the container}" ;;
    esac
}

apptainer_gpu_args() {
    local reason
    GPU_ARGS=()
    apptainer_gpu_look
    reason=$(gpu_refusal)
    [ -z "$reason" ] || refuse "$reason"
    case "$GPU_IS" in
        on) lwarn "GPU: $GPU_NAMES (--sandbox-no-gpu to leave it out)"
            GPU_ARGS=(--nv) ;;
        failed)
            lwarn "an NVIDIA driver is on this host, but apptainer could not pass a GPU through:"
            lwarn "  ${GPU_PROBE_ERR:-no GPU was visible inside the container}"
            lwarn "  (SANDBOX_NO_GPU=1 to stop checking)" ;;
    esac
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

sif_has_apptainer() { [ -n "$(sidecar_get apptainer)" ]; }

# Why --sandbox-apptainer cannot be had, as far as that can be told without
# a container. Nothing where it was not asked for.
nest_refusal() {
    [ -n "${SANDBOX_APPTAINER:-}" ] || return 0
    if ! sif_has_apptainer; then
        rline "--sandbox-apptainer: this image has no Apptainer in it. Add it with:"
        rline "  $(launcher_cmd) --sandbox-upgrade --with-apptainer"
    elif ! host_has_fuse; then
        rline "--sandbox-apptainer: this machine has no /dev/fuse, which Apptainer needs to mount"
        rline "  an image (as root: modprobe fuse)"
    fi
}

# Before anything is made.
apptainer_nest_precheck() {
    local reason
    reason=$(nest_refusal)
    [ -z "$reason" ] || refuse "$reason"
}

# What the launch says when the probe for nesting has failed
# (apptainer_nest_resolve, which leaves NEST_ERR and NEST_FILTER).
nest_probe_refusal() {
    if [ -n "$NEST_FILTER" ]; then
        rline "--sandbox-apptainer: $NEST_ERR"
        rline "  A session is not started without it. The file is put back by: $(launcher_cmd) --sandbox-upgrade"
    else
        rline "--sandbox-apptainer: apptainer could not start a session that can run Apptainer:"
        rline "  ${NEST_ERR:-the probe container failed without saying why}"
        rline "  User namespaces may be switched off or restricted on this machine:"
        rline "    sysctl user.max_user_namespaces kernel.unprivileged_userns_clone kernel.apparmor_restrict_unprivileged_userns"
    fi
}

# NEST_FILTER is set when what failed is the filter and not the namespace.
apptainer_nest_probe() {
    local out rc=0 under file last
    NEST_ERR=''; NEST_FILTER=''
    session_env_reset
    APT_BINDS=()
    apptainer_bind /dev/fuse /dev/fuse rw
    apptainer_mount_args
    apptainer_session_flags
    # Whether the container is under the nested filter is asked first, in the
    # same container. The launch's own check of the filter is made under the
    # session's ordinary one, before this one is swapped in, and a nested
    # file that says nothing (`{}`) is no filter to Apptainer: the namespace
    # then works too, and the session would have no filter at all.
    out=$(apptainer_container exec "${APT_SESSION_FLAGS[@]}" "${APT_MOUNT_ARGS[@]}" "$APT_SIF" \
            sh -c 'sed -n "s/^Seccomp:[[:space:]]*/seccomp=/p" /proc/self/status; exec unshare -Urpfm --mount-proc true' 2>&1) || rc=$?
    file="$(apptainer_state_dir)/seccomp-nested-$(host_arch).json"
    last=$(printf '%s\n' "$out" | grep -v -e '^[[:space:]]*$' -e '^INFO:' -e '^seccomp=' | tail -1)
    case "$out" in
        *seccomp=*) ;;
        *)  # The container never got to its first command: it was not
            # started. That is not a namespace that was refused, which comes
            # after the answer, and with this filter named the file is the
            # first thing to look at (one that is not JSON, or is empty).
            NEST_FILTER=1
            NEST_ERR="a container could not be started under the filter for nested containers (${last:-apptainer said nothing}); the file is $file"
            return 1 ;;
    esac
    under=$(probe_field "$out" seccomp)
    if [ "$under" != 2 ]; then
        NEST_FILTER=1
        NEST_ERR="a container started with the filter for nested containers is not under it (Seccomp: $under); the file may be damaged: $file"
        return 1
    fi
    [ "$rc" -ne 0 ] || return 0
    NEST_ERR=$last
    return 1
}

# Swaps the session's filter for the nested one. On failure the filter is
# put back, so that doctor can go on with the session's own.
apptainer_nest_resolve() {
    local nested normal="$APT_SESS/seccomp.json"
    nested="$(apptainer_state_dir)/seccomp-nested-$(host_arch).json"
    NEST_ERR=''
    if ! cp "$nested" "$APT_SESS/seccomp-nested.json" 2>/dev/null; then
        NEST_FILTER=1
        NEST_ERR="the filter for nested containers cannot be read: $nested"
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
    apptainer_nest_resolve || refuse "$(nest_probe_refusal)"
    APT_NESTED=1
    lwarn "--sandbox-apptainer: this session can create user namespaces and mount"
    lwarn "  inside them, so Apptainer runs. The session is still the boundary,"
    lwarn "  but more of the host's kernel is reachable from inside it."
}

# --- namespaces of its own -----------------------------------------------------
# --containall asks for a process namespace and an IPC namespace, and a site's
# apptainer.conf can say no to either (`allow pid ns = no` is suggested there
# for clusters whose scheduler follows processes). Apptainer then prints a
# warning and starts the container in the host's: a session would see every
# process the user has on the machine, signal them, the launcher and the proxy
# among them, and nothing that ends a session by ending its first process
# would end the rest. No option overrides it. So it is asked, of a container,
# and at every launch: the configuration is the site's to change at any time.
# It costs one container start, a tenth of a second where it was measured.

# apptainer_ns_shared PIDNS IPCNS: which of a container's two is this
# shell's own ("pid", "ipc", "pid and ipc"), or nothing. One that could not be
# read is no answer, and no answer is not a pass.
apptainer_ns_shared() {
    local own shared=''
    own=$(readlink /proc/self/ns/pid 2>/dev/null) || own=''
    # Nowhere to ask but on Linux, and nowhere else does a session run.
    [ -n "$own" ] || return 0
    if [ -z "$1" ] || [ "$1" = "$own" ]; then shared=pid; fi
    own=$(readlink /proc/self/ns/ipc 2>/dev/null) || own=''
    if [ -z "$2" ] || [ "$2" = "$own" ]; then shared="${shared:+$shared and }ipc"; fi
    printf '%s' "$shared"
}

# What sharing them means for a session, for the launch and for doctor to
# say. With the IPC namespace alone it sees no process of the user's.
ns_shared_means() {
    case "$1" in
        ipc) printf 'share memory segments and message queues with your other programs' ;;
        *)   printf 'see your other processes' ;;
    esac
}

# container_refusal OUT: why a session is not started on what a container
# said of itself (its pidns=, ipcns= and seccomp= lines), or nothing.
#
# The filter is judged with the namespaces because a container is being asked
# anyway. Apptainer takes a file that says nothing (`{}`) for "no filter" and
# starts the container without one; the file is in the user's own directory,
# and a session is never started on the strength of its being there. Only of
# a container that could read what it was asked for: on a site that mounts
# no /proc in one, nothing is answered, and that is a container that could
# not be asked, not a damaged file.
container_refusal() {
    local out=$1 pid ipc sec shared
    pid=$(probe_field "$out" pidns); ipc=$(probe_field "$out" ipcns); sec=$(probe_field "$out" seccomp)
    if [ -n "$pid" ] && [ -n "$ipc" ] && [ "$sec" != 2 ]; then
        rline "a container started with the system-call filter is not under it (Seccomp: $sec)."
        rline "  The filter's file may be damaged: $(filter_path)"
        rline "  A session is not started without it. The file is put back by: $(launcher_cmd) --sandbox-upgrade"
        return 0
    fi
    shared=$(apptainer_ns_shared "$pid" "$ipc")
    [ -n "$shared" ] || return 0
    # No answer, or an empty one: that is not "shared", and is not called so.
    if [ -z "$pid" ] || [ -z "$ipc" ]; then
        rline "a container could not be asked which processes it sees, and a session is not started"
        rline "  on that. What apptainer said:"
        printf '%s\n' "$out" | grep -v -e '^[[:space:]]*$' -e '^pidns=' -e '^ipcns=' | tail -n 3 | sed 's/^/sandbox:   /'
        rline "  $(launcher_cmd) --sandbox-doctor checks what this machine's Apptainer will do"
        return 0
    fi
    rline "this machine's Apptainer does not give a container a namespace of its own ($shared):"
    case "$shared" in
        ipc) rline "  a session would $(ns_shared_means "$shared") here, and" ;;
        *)   rline "  a session would $(ns_shared_means "$shared") here and could signal them, and" ;;
    esac
    rline "  no option changes that. Its configuration decides it (\`allow pid ns\` and"
    rline "  \`allow ipc ns\` in apptainer.conf, which only an administrator can set)."
    rline "  A session is not started without it. $(launcher_cmd) --sandbox-doctor says more"
}

apptainer_ns_check() {
    local out reason
    # shellcheck disable=SC2016  # for the shell in the container to expand
    out=$(let_go; apptainer_container exec "${APPTAINER_FLAGS[@]}" --security "seccomp:$APT_SECCOMP" "$APT_SIF" \
            sh -c 'echo "pidns=$(readlink /proc/self/ns/pid)"; echo "ipcns=$(readlink /proc/self/ns/ipc)"; sed -n "s/^Seccomp:[[:space:]]*/seccomp=/p" /proc/self/status' 2>&1) || true
    reason=$(container_refusal "$out")
    [ -z "$reason" ] || refuse "$reason"
}

# --- the session -------------------------------------------------------------
apptainer_session() {
    local src dst rc i why
    src=$(host_workdir)
    dst=$(container_workdir)
    apptainer_nest_precheck
    apptainer_session_begin
    if why=$(session_noexec_note "$(session_parent)"); then
        printf '%s\n' "$why" | sed 's/^/sandbox: /' >&2
    fi
    apptainer_ns_check
    apptainer_login_hold
    apptainer_gpu_args
    apptainer_nest_args
    apptainer_proxy_start
    agent_apptainer_prepare

    # Only now is anything secret collected, and the proxy, which sits on the
    # host's network, is already running without it.
    session_env_reset
    # Without the lifeline and the locks: git starts the user's own
    # credential helper, and one that leaves a process behind (the cache's
    # daemon does) would hold the lifeline's writing end. The proxy and the
    # watcher then never hear that the launcher has gone, and the login
    # stays "in use" for as long as that process lives.
    git_session_env 6>&- 8>&- 9>&-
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
    apptainer_binds_below "$src"
    [ -z "$APT_NESTED" ] || apptainer_bind /dev/fuse /dev/fuse rw
    apptainer_gpu_binds
    apptainer_mount_points "$APT_SESS/home"
    apptainer_mount_args
    apptainer_session_flags

    APT_PIDFILE="$APT_SESS/session.pid"
    # From here Ctrl-C belongs to whatever is running in the session: a
    # launcher that died of it would take the proxy away from a session that
    # took the interrupt and carried on. bash already waits for its
    # foreground command before it acts on an interrupt, and ignores SIGQUIT;
    # the trap says what is meant without leaning on which bash this is.
    # SIGTERM and SIGHUP have no trap on purpose: bash would run one only
    # once the session had ended, and without one it ends now, through the
    # EXIT trap, which ends the session first.
    trap ':' INT QUIT
    set -- run "${APT_SESSION_FLAGS[@]}" \
        --workdir "$APT_SESS/work" --home "$APT_SESS/home:/home/agent" \
        ${GPU_ARGS[@]+"${GPU_ARGS[@]}"} "${APT_MOUNT_ARGS[@]}" \
        --pwd "$dst" "$APT_SIF" "$AGENT_BIN" "$@"
    apptainer_mount_recheck "$src"
    if have_terminal; then apptainer_on_pty "$@"; else apptainer_off_tty "$@"; fi
    rc=$?
    trap - INT QUIT
    APT_PIDFILE=''
    rm -f "$APT_SESS/session.pid" "$APT_SESS/terminal.pid"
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
    status=$(let_go; apptainer_login_status "$dir" 2>&1 | tr -d '\r' | grep -v '^Proxy: ')
    case "$status" in
        '') status='could not be determined' ;;
        'Not logged in'*) status='not logged in' ;;
    esac
    printf '%s\n' "$status" | while IFS= read -r line; do
        [ -z "$line" ] || printf '                 %s\n' "$(shown "$line")"
    done
}

apptainer_list_profiles() {
    local name state
    state=$(apptainer_state_dir)
    require_sif
    # What answers is each login's own copy of the agent.
    apptainer_setsid_check
    apptainer_session_begin
    apptainer_ns_check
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

# Each session holds a lock on the login it runs under, shared with any other
# session of it, for as long as its launcher lives. The lock is a file beside
# the logins and not among a session's own files: where those are depends on
# TMPDIR, and a shell with another one would look in the wrong place and find
# nobody. Descriptor 6, which no container is given.
#
# Opened for reading and writing, here and in the claim below, though nothing
# is read or written: NFS takes a shared lock only on a file open for reading
# and an exclusive one only on a file open for writing.
apptainer_login_lock() { printf '%s/locks/%s' "$(apptainer_state_dir)" "$1"; }

apptainer_login_hold() {
    local lock rc=0
    have flock || return 0
    lock=$(apptainer_login_lock "$(config_dir_name)")
    private_dir "${lock%/*}"
    exec 6<> "$lock" || ldie "cannot write $lock"
    flock -s -n 6 2>/dev/null || rc=$?
    # 1 is "somebody else has it". Anything else is a filesystem with no
    # locks, and the session goes on without one.
    [ "$rc" -ne 1 ] || ldie "this login is being deleted: $CONFIG_DIR"
    [ -d "$CONFIG_DIR" ] || ldie "this login has just been deleted: $CONFIG_DIR"
}

# 0 and the lock held: nobody is running under this login. 1: somebody is.
# 2: this machine cannot say.
apptainer_login_claim() {
    local lock rc=0
    have flock || return 2
    lock=$(apptainer_login_lock "$1")
    private_dir "${lock%/*}"
    exec 6<> "$lock" || return 2
    flock -n 6 2>/dev/null || rc=$?
    case "$rc" in 0|1) return "$rc" ;; *) return 2 ;; esac
}

apptainer_delete_profile() {
    local name=${1:-} yes=${2:-} dir reply claim=0 led home kept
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
    apptainer_login_claim "$AGENT-profile-$name" || claim=$?
    [ "$claim" -ne 1 ] || ldie "could not delete $dir — a session is still running under that profile"
    [ "$claim" -eq 0 ] || lwarn "whether a session is still running under $name cannot be told here (no file locks)"
    # A login kept elsewhere, by a link here (a home with a quota): the login
    # is what the link leads to. Removing the name alone takes the link, and
    # leaves the account where nothing names it.
    led=''
    if [ -L "$dir" ]; then
        led=$(unset CDPATH; cd -- "$dir" 2>/dev/null && pwd -P) || led=''
        # A link whose far end cannot be entered (a session can close its
        # own login directory): nobody can say where it leads. Removed as a
        # plain directory, the link would go and the login stay.
        [ -n "$led" ] || ldie "could not delete $dir: it is a link, and where it leads cannot be read. The login is still there."
    fi
    if [ "$yes" != --yes ]; then
        lwarn "this deletes the $AGENT_NAME login \"$name\": its account, and the settings and"
        if [ -n "$led" ]; then
            lwarn "  plugins set up under it (directory $dir, a link to $led,"
            lwarn "  which is deleted with it)."
        else
            lwarn "  plugins set up under it (directory $dir)."
        fi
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
    if [ -n "$led" ]; then
        # Not the root, and not anything that the home directory or the
        # directory the logins are kept in is inside: that is no login,
        # whatever the link says.
        home=$(unset CDPATH; cd -- "$HOME" 2>/dev/null && pwd -P) || home=$HOME
        kept=$(unset CDPATH; cd -- "$(apptainer_state_dir)" 2>/dev/null && pwd -P) || kept=$(apptainer_state_dir)
        if path_within "$home" "$led" || path_within "$kept" "$led"; then
            ldie "could not delete $dir: it is a link to $led, which is no login's directory"
        fi
        chmod -R u+rwX "$led" 2>/dev/null || true
        rm -rf "${led:?}" 2>/dev/null || true
        [ ! -e "$led" ] || ldie "could not delete $led, which $dir is a link to — the login is still there"
        rm -f "$dir" 2>/dev/null || true
        [ ! -L "$dir" ] || ldie "could not delete $dir"
        lwarn "deleted profile $name, and $led, which its directory was a link to"
        return 0
    fi
    chmod -R u+rwX "$dir" 2>/dev/null || true
    if rm -rf "$dir"; then
        lwarn "deleted profile $name"
        return 0
    fi
    ldie "could not delete $dir"
}

# --- doctor, under Apptainer ---------------------------------------------------
# What a container says about itself is apptainer_probe_script, read a field
# at a time with probe_field: both in src/lib/shared.sh, since the installer
# asks the same of a trial container.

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
    local v state sif built dir mode out field rc=0 names conf libexec kind profile free base host line why
    state=$(apptainer_state_dir); sif=$(sif_path)
    printf '  runtime             apptainer\n'

    if have docker && docker image inspect "$IMAGE" >/dev/null 2>&1; then
        printf '  docker runtime      also set up — a launch that names no runtime uses it\n'
    fi

    # Each row is what the launch's own question came to (the *_refusal
    # functions), shown with the same tests those are made of.
    v=$(apptainer_version) || v=''
    if [ -z "$v" ]; then
        if out=$(singularity_version); then
            printf '  apptainer           NOT INSTALLED — SingularityCE was found (%s), and is not supported\n' "$out"
        else
            printf '  apptainer           NOT INSTALLED\n'
        fi
    elif apptainer_too_old "$v"; then
        printf '  apptainer           %s — TOO OLD, the sandbox needs %s or later\n' "$v" "$APPTAINER_MIN"
    fi
    [ -z "$(apptainer_refusal "$v")" ] || return 1
    out=$(apptainer buildcfg 2>/dev/null)
    libexec=$(probe_field "$out" LIBEXECDIR)
    conf=$(probe_field "$out" APPTAINER_CONF_FILE)
    kind=unprivileged
    [ -z "$libexec" ] || [ ! -e "$libexec/apptainer/bin/starter-suid" ] || kind='setuid starter installed'
    printf '  apptainer           %s (%s)\n' "$v" "$kind"

    # What a module system or a shell profile has exported for Apptainer.
    # None of it reaches a session; it is listed because it is the first
    # thing to rule out when a plain `apptainer` behaves differently.
    names=$(env | sed -n -e 's/^\(APPTAINER[A-Za-z0-9_]*\)=.*/\1/p' -e 's/^\(SINGULARITY[A-Za-z0-9_]*\)=.*/\1/p' | LC_ALL=C sort | tr '\n' ' ')
    [ -z "$names" ] || printf '  environment         set here and kept out of a session: %s\n' "$names"
    if [ -n "$conf" ] && [ -r "$conf" ]; then
        # What changes a session: the GPU for everybody, the site's binds,
        # and the three settings that take a protection away whatever a
        # container is started with (the last of them is switched off again
        # by an option; the other two cannot be, and are refused below).
        grep -E -e '^[[:space:]]*(always use nv|bind path)[[:space:]]*=' \
                -e '^[[:space:]]*always use rocm[[:space:]]*=[[:space:]]*yes' \
                -e '^[[:space:]]*allow (pid|ipc) ns[[:space:]]*=[[:space:]]*no' \
                -e '^[[:space:]]*mount hostfs[[:space:]]*=[[:space:]]*yes' "$conf" 2>/dev/null | while IFS= read -r line; do
            printf '  site configuration  %s\n' "$(printf '%s' "$line" | sed 's/^[[:space:]]*//')"
        done
    fi

    if sif_missing; then
        printf '  image               MISSING (%s)\n' "$sif"
        printf '                      install it with: curl -fsSL %s/install/%s.sh | bash -s -- --runtime apptainer\n' "$RAW_BASE" "$AGENT"
        return 1
    fi
    printf '  image               %s\n' "$sif"
    built=$(sif_built)
    if sif_too_old; then
        printf '  image built by      installer v%s — TOO OLD for this launcher; rebuild with %s --sandbox-upgrade\n' "$built" "$(launcher_cmd)"
    elif sif_older; then
        printf '  image built by      installer v%s — older than this launcher; rebuild with %s --sandbox-upgrade\n' "$built" "$(launcher_cmd)"
    else
        printf '  image built by      installer v%s\n' "${built:-unknown (no record beside the image)}"
    fi
    if sif_has_apptainer; then
        printf '  apptainer in image  yes\n'
    elif [ -n "${SANDBOX_APPTAINER:-}" ]; then
        # What this launch asks for, and is refused for.
        printf '  apptainer in image  NO, and --sandbox-apptainer needs it — add it with: %s --sandbox-upgrade --with-apptainer\n' "$(launcher_cmd)"
    else
        printf '  apptainer in image  no — add it with: %s --sandbox-upgrade --with-apptainer\n' "$(launcher_cmd)"
    fi
    if arch_unsupported; then
        printf '  seccomp profile     NONE for this kind of machine\n'
        return 1
    fi
    profile=$(filter_path)
    if filter_missing; then
        printf '  seccomp profile     MISSING (%s) — %s --sandbox-upgrade puts it back\n' "$profile" "$(launcher_cmd)"
        return 1
    fi
    printf '  seccomp profile     %s\n' "$profile"
    # Whatever of the image a launch is refused for: an image too old, above.
    [ -z "$(image_refusal)" ] || rc=1

    agent_apptainer_doctor

    for dir in "${STATE_DIRS[@]}"; do
        if [ ! -d "$dir" ]; then
            if [ -n "$(login_dir_refusal "$dir")" ]; then
                printf '  login directory     %s CANNOT BE USED\n' "$dir"
            elif [ -n "${SANDBOX_PROFILE:-}" ] && [ "$dir" = "$CONFIG_DIR" ]; then
                printf '  login directory     %s not created yet — the first launch under this profile does it\n' "$dir"
            else
                printf '  login directory     %s MISSING\n' "$dir"
            fi
            continue
        fi
        mode=$(path_mode "$dir")
        if mode_private "$mode"; then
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
    # What a launch looks at before it binds them, asked of the same functions.
    why=$(login_dirs_refusal)
    [ -n "$why" ] || why=$(agent_apptainer_logins_refusal)
    if [ -n "$why" ]; then
        printf '                      REFUSED, and so is every launch under this login:\n'
        printf '%s\n' "$why" | sed -e 's/^sandbox: //' -e 's/^/                      /'
        rc=1
    fi
    names=$(apptainer_profile_names | grep -vx -- "${SANDBOX_PROFILE:-default}" | tr '\n' ' ')
    if [ -n "$names" ]; then
        printf '  other profiles      %s(--sandbox-profile NAME)\n' "$names"
        printf '                      --sandbox-list-profiles shows who each is logged in as;\n'
        printf '                      --sandbox-delete-profile NAME removes one\n'
    fi

    base=$(session_base)
    why=$(session_dir_refusal)
    if [ -n "$why" ]; then
        # No session can be started, and nothing of what follows can be asked.
        printf '  session files       REFUSED, and so is every launch:\n'
        printf '%s\n' "$why" | sed -e 's/^sandbox: //' -e 's/^/                      /'
        return 1
    fi
    free=$(df -Pk "$(session_parent)" 2>/dev/null | awk 'NR == 2 { printf "%d", $4 / 1048576 }')
    printf "  session files       %s (%s GB free) — a session's home and /tmp, removed when it ends\n" "$base" "${free:-?}"
    if why=$(session_noexec_note "$(session_parent)"); then
        printf '%s\n' "$why" | sed 's/^/                      /'
    fi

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
    # The filter and the namespaces: what a launch asks of a container at
    # every start, of this container's answers. The two rows that follow
    # show them; whether they fail the report is the launch's own verdict.
    [ -z "$(container_refusal "$out")" ] || rc=1
    field=$(probe_field "$out" seccomp)
    if [ "$field" = 2 ]; then
        printf '  system-call filter  on\n'
    else
        printf '  system-call filter  MISSING (Seccomp: %s, expected 2) — a session here would run unfiltered\n' "${field:-unknown}"
    fi
    field=$(probe_field "$out" capeff)
    case "$field" in ''|*[!0]*) field=held ;; *) field='' ;; esac
    if [ -z "$field" ] && [ "$(probe_field "$out" nonewprivs)" = 1 ]; then
        printf '  privileges          none, and none can be gained\n'
    else
        printf '  privileges          NOT DROPPED (NoNewPrivs: %s, CapEff: %s)\n' \
            "$(probe_field "$out" nonewprivs)" "$(probe_field "$out" capeff)"; rc=1
    fi
    field=$(apptainer_ns_shared "$(probe_field "$out" pidns)" "$(probe_field "$out" ipcns)")
    if [ -z "$field" ]; then
        printf '  processes           its own: a session sees none of yours\n'
    elif [ -z "$(probe_field "$out" pidns)" ] || [ -z "$(probe_field "$out" ipcns)" ]; then
        printf '  processes           COULD NOT BE ASKED — the container did not say which it sees, and a session is not started on that\n'
    else
        case "$field" in
            ipc) printf "  processes           SHARED WITH THIS MACHINE (%s) — a session here would %s\n" "$field" "$(ns_shared_means "$field")" ;;
            *)   printf "  processes           SHARED WITH THIS MACHINE (%s) — a session here would %s, and could signal them\n" "$field" "$(ns_shared_means "$field")" ;;
        esac
    fi
    # By what connects and what is routed, not by which devices are listed:
    # an idle tunnel device (sit0, tunl0) is in every new network namespace
    # of a machine that has the module loaded, and leads nowhere.
    field=$(probe_field "$out" interfaces)
    if [ "$(probe_field "$out" route)" = none ] && [ "$(probe_field "$out" v4routes)" = 0 ] \
        && [ "$(probe_field "$out" v6routes)" = 0 ]; then
        if [ "$field" = 'lo ' ]; then
            printf '  network of its own  none\n'
        else
            printf '  network of its own  none (it has %s, with no route: idle devices the kernel puts in every namespace)\n' "$(printf '%s' "$field" | sed 's/ $//')"
        fi
    else
        printf '  network of its own  PRESENT (interfaces: %s) — a session here would not be confined to the proxy\n' "${field:-unknown}"; rc=1
    fi

    field=$(probe_field "$out" sysfs)
    if [ "$field" = read-only ]; then
        printf "  the host's /sys     read-only\n"
    else
        printf "  the host's /sys     WRITABLE (%s) — a session here could end your other processes\n" "${field:-unknown}"; rc=1
    fi
    if [ -z "$(terminal_lacks)" ]; then
        printf '  terminal            one of its own\n'
    else
        printf '  terminal            script or setsid is NOT INSTALLED (util-linux) — a session cannot start on a terminal\n'; rc=1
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
        out=$(let_go; apptainer_aux node -e "$(apptainer_selftest_script)" "$host" 2>&1)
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

    # The GPU, whatever the host shows, as under Docker: by the launch's own
    # reading of it, taken further where the host shows no driver.
    apptainer_gpu_look all
    [ -z "$(gpu_refusal)" ] || rc=1
    case "$GPU_IS" in
        forced) printf '  gpu                 %s — CANNOT BE LEFT OUT: this installation gives every container the GPU\n' "$GPU_NAMES" ;;
        off)    printf '  gpu                 %s — left out, SANDBOX_NO_GPU is set\n' "$GPU_NAMES" ;;
        on)     printf '  gpu                 %s — passed through\n' "$GPU_NAMES" ;;
        offer)  printf '  gpu                 %s — pass it with --sandbox-gpu\n' "$GPU_NAMES" ;;
        failed) printf '  gpu                 an NVIDIA driver is on this host, but apptainer cannot pass it\n'
                printf '                      through (%s)\n' "${GPU_PROBE_ERR:-no GPU was visible inside the container}" ;;
        wanted) # Asked for by name, and not there: what a launch is refused for.
                if nvidia_on_host; then
                    printf '  gpu                 an NVIDIA driver is on this host, but apptainer cannot pass it\n'
                    printf '                      through (%s)\n' "${GPU_PROBE_ERR:-no GPU was visible inside the container}"
                else
                    printf '  gpu                 NONE, and --sandbox-gpu asks for one (%s)\n' "${GPU_PROBE_ERR:-no GPU was visible inside the container}"
                fi ;;
        *)      printf '  gpu                 none\n' ;;
    esac
    APT_GPU_WSL=''

    # Nesting. What a launch that asks for it is refused for fails the
    # report (nest_refusal, and the probe when it is asked for); a filter
    # for it that is damaged does whether it is asked for or not.
    [ -z "$(nest_refusal)" ] || rc=1
    if ! host_has_fuse; then
        printf '  nested containers   UNAVAILABLE — this machine has no /dev/fuse\n'
    elif apptainer_nest_resolve; then
        printf '  nested containers   ok — run Apptainer with --sandbox-apptainer\n'
    else
        printf '  nested containers   UNAVAILABLE (%s)\n' "${NEST_ERR:-the probe failed without saying why}"
        [ -n "$NEST_FILTER" ] || printf '                      are user namespaces switched off or restricted on this machine?\n'
        if [ -n "$NEST_FILTER" ] || [ -n "${SANDBOX_APPTAINER:-}" ]; then rc=1; fi
    fi
    apptainer_cleanup
    return "$rc"
}
