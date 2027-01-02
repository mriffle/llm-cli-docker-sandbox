# --- what the installer and the launcher both need --------------------------
# Rules that have to be the same on both sides, written once. An installer
# and a launcher are each a single piped file and cannot source a sibling, so
# tools/build.sh splices this file into both: into src/lib/common.sh for the
# installers, and into src/assets/launcher-common.sh for the launchers.
#
# Definitions only. Nothing here runs when it is read, so the rule that a
# download cut short does nothing holds wherever the file is spliced in.
# Each side supplies what these call and do not define: `have`, AGENT, and
# its own apptainer_state_dir.

# --- versions --------------------------------------------------------------
# version_gt A B -> true when A is strictly newer than B. Numeric per part,
# tolerant of "1.2" vs "1.2.0" and of a leading "v".
version_gt() {
    local a=${1#v} b=${2#v} i a_i b_i
    [ -n "$a" ] || return 1
    [ -n "$b" ] || return 0
    a=$(printf '%s' "$a" | tr -c '0-9.' ' '); a=${a%% *}
    b=$(printf '%s' "$b" | tr -c '0-9.' ' '); b=${b%% *}
    i=1
    while [ "$i" -le 4 ]; do
        a_i=$(printf '%s' "$a" | cut -d. -f"$i"); a_i=${a_i:-0}
        b_i=$(printf '%s' "$b" | cut -d. -f"$i"); b_i=${b_i:-0}
        case "$a_i" in ''|*[!0-9]*) a_i=0 ;; esac
        case "$b_i" in ''|*[!0-9]*) b_i=0 ;; esac
        [ "$a_i" -gt "$b_i" ] && return 0
        [ "$a_i" -lt "$b_i" ] && return 1
        i=$((i + 1))
    done
    return 1
}

# --- login profiles --------------------------------------------------------
# Whether NAME is a profile's name: lowercase letters, digits and _, not
# beginning with _, at most 32 characters. The characters are spelled out,
# not written as a-z: in some locales a range in a case pattern also matches
# capitals. No dash is allowed, because a volume's name is parsed back apart
# at its dashes.
profile_valid() {
    case "$1" in
        ''|_*|*[!abcdefghijklmnopqrstuvwxyz0123456789_]*) return 1 ;;
    esac
    [ "${#1}" -le 32 ]
}

# --- the Apptainer runtime -------------------------------------------------
# The oldest Apptainer a session can be run on: 1.1 ignores
# `--no-mount bind-paths` with a warning and applies binds in the order
# given, and 1.0 has no --no-eval.
# shellcheck disable=SC2034  # read where this file is spliced in
APPTAINER_MIN=1.2

# The options every container gets: a session's, the launcher's own and the
# installer's. Apptainer's defaults are the opposite of a sandbox: without
# these the host's home directory, environment and site binds all come in.
# hostfs with it: a site whose configuration says `mount hostfs = yes` has
# every filesystem of the host mounted into a container at its own path,
# --containall or not, and Apptainer says nothing of it.
# shellcheck disable=SC2034  # read where this file is spliced in
APPTAINER_FLAGS=(--containall --no-eval --no-privs --no-mount 'bind-paths,hostfs')

# amd64 | arm64, the architectures there is a system-call filter for. Nothing
# for any other.
host_arch() {
    case "${SANDBOX_FAKE_UNAME_M:-$(uname -m)}" in
        x86_64|amd64)  printf 'amd64' ;;
        aarch64|arm64) printf 'arm64' ;;
    esac
}

sif_path() { printf '%s/%s.sif' "$(apptainer_state_dir)" "$AGENT"; }

# What the installer recorded beside the image, as plain key=value. Read
# without apptainer: `apptainer inspect` would start one for a question a
# file answers.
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
    out=$(printf '%s\n' "$out" | head -1)
    # By what it says it is, not by its name: an `apptainer` that is a link
    # to SingularityCE answers "singularity-ce version ...". A bare number
    # names nothing else.
    case "$out" in apptainer*|Apptainer*|[0-9]*) ;; *) return 1 ;; esac
    out=$(printf '%s\n' "$out" | sed -n 's/^[^0-9]*\([0-9][0-9.]*\).*/\1/p')
    [ -n "$out" ] || return 1
    printf '%s' "$out"
}

# What a `singularity` command says it is. Only asked when there is no
# apptainer: an Apptainer install usually has a `singularity` too, as a link
# to itself, so the name alone proves nothing.
singularity_version() {
    local out=''
    if have singularity; then out=$(singularity --version 2>/dev/null | head -1) || out=''; fi
    # Or under Apptainer's name.
    if [ -z "$out" ] && have apptainer; then
        out=$(apptainer --version 2>/dev/null | head -1) || out=''
        case "$out" in singularity*|Singularity*) ;; *) out='' ;; esac
    fi
    [ -n "$out" ] || return 1
    printf '%s' "$out"
}

path_mode() { stat -L -c '%a' "$1" 2>/dev/null || stat -L -f '%Lp' "$1" 2>/dev/null; }

# Whether a mode is a private directory's: everything for its owner, nothing
# for anybody else. A bit in front of those three says nothing about who can
# get in: a directory made under a project space has the set-group-ID bit
# (2700), and chmod leaves it there. The mode is read through a link
# (path_mode), since a link's own is 777 whatever it leads to.
mode_private() { case "$1" in 700|[0-7]700) return 0 ;; *) return 1 ;; esac; }

# True when $1 is a directory of this user's own, and not a link to one.
#
# One question of the file system, for the name itself and not for what it
# leads to. Asked as three (`-L`, `-d`, `-O`), with a name in /tmp that
# anybody could have made first, another user's directory could be a link to
# one of ours by the third: on a machine whose kernel follows such a link
# (fs.protected_symlinks=0), a session's own files, the script its terminal
# runs among them, would then be kept wherever that user points the link
# next. A directory that is ours cannot be taken away or renamed by anybody
# else where the directory it is in has the sticky bit, as /tmp has.
#
# In the C locale: GNU stat writes the kind of file in the user's language.
own_dir() {
    local got
    got=$(LC_ALL=C stat -c '%u %F' "$1" 2>/dev/null) || got=$(LC_ALL=C stat -f '%u %HT' "$1" 2>/dev/null) || return 1
    case "$got" in
        "$(id -u) directory"|"$(id -u) Directory") return 0 ;;
    esac
    return 1
}

# What a container says about itself, from inside. One answer a line. The
# installer asks it of a trial container and the launcher's doctor of a
# session's; `sysfs=` is read by doctor alone.
apptainer_probe_script() {
cat <<'PROBE'
echo sandbox-probe
sed -n -e 's/^Seccomp:[[:space:]]*/seccomp=/p' -e 's/^NoNewPrivs:[[:space:]]*/nonewprivs=/p' -e 's/^CapEff:[[:space:]]*/capeff=/p' /proc/self/status
printf 'interfaces='; awk -F: 'NR > 2 { gsub(/ /, "", $1); printf "%s ", $1 }' /proc/net/dev; echo
printf 'v4routes=%s\n' "$(awk 'NR > 1' /proc/net/route 2>/dev/null | wc -l | tr -d ' ')"
printf 'v6routes=%s\n' "$(awk '$NF != "lo"' /proc/net/ipv6_route 2>/dev/null | wc -l | tr -d ' ')"
printf 'pidns=%s\n' "$(readlink /proc/self/ns/pid 2>/dev/null)"
printf 'ipcns=%s\n' "$(readlink /proc/self/ns/ipc 2>/dev/null)"
printf 'sysfs='; awk '$5 == "/sys" || $5 ~ /^\/sys\// { o[$5] = $6 } END { for (m in o) if (o[m] ~ /^rw(,|$)/) print m }' /proc/self/mountinfo | { n=read-only; while read -r m; do [ ! -e "$m" ] || n="$m"; done; echo "$n"; }
node -e 'const s = require("net").connect({ host: "1.1.1.1", port: 443, timeout: 3000 }); const say = (r) => { console.log("route=" + r); process.exit(0); }; s.on("connect", () => say("open")); s.on("error", () => say("none")); s.on("timeout", () => say("none"));'
PROBE
}

# One answer out of what a container said about itself.
probe_field() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1 | tr -d '\r'; }

# True when $1 is $2 or inside it: by name, or because a directory above $1 is
# the same directory as $2 under another name. A home directory that is mounted
# in two places, as a cluster's often is, has two names and neither is a link.
# The root is asked for by what it is, since it has more names than `/`:
# `pwd -P` keeps two leading slashes, and after `cd //` answers `//`.
path_within() {
    local p=$1
    case "$1" in "$2"|"$2"/*) return 0 ;; esac
    [ ! "$2" -ef / ] || return 0
    [ -d "$2" ] || return 1
    while [ -n "$p" ]; do
        [ ! "$p" -ef "$2" ] || return 0
        case "$p" in */*) p=${p%/*} ;; *) p='' ;; esac
    done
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
# directory it is in: put another in its place, and a session's bind goes
# there. And whoever deletes that directory cuts the way.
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

# kept_beside STATE DIR NAME: what of the state directory STATE, other than the
# login NAME, is kept in DIR or has DIR in it; 1 when nothing is. A login may be
# a link to scratch space, and another a link into the same place: whoever
# deletes the one there deletes the other. By link_trail, which enters
# nothing: a session can close its own login's directory.
kept_beside() {
    local state=$1 dir=$2 home e far
    home=$(unset CDPATH; cd -- "$state" 2>/dev/null && pwd -P) || home=$state
    for e in "$state"/*; do
        [ "${e##*/}" != "$3" ] || continue
        [ -d "$e" ] || [ -L "$e" ] || continue
        far=$(link_trail "$home" "${e##*/}" | tail -n 1)
        [ -n "$far" ] || continue
        if path_within "$far" "$dir" || path_within "$dir" "$far"; then
            printf '%s' "$e"
            return 0
        fi
    done
    return 1
}

# Where PATH leads when it is a link to a directory: that directory, by its
# physical name. Nothing when it is no link, and nothing for a link that cannot be
# followed from here: to a directory its owner has closed (a session can do that
# to its own login, `chmod 000`), to scratch space that is not mounted on this
# machine. `rm -rf` of that one removes the link alone, and whatever login it led
# to is still there.
led_to() {
    [ -L "$1" ] || return 0
    ( unset CDPATH; cd -- "$1" 2>/dev/null && pwd -P ) || true
}

# True for a directory that the home directory is, or is in: the root, the
# home, anything above it. And the same for the directory the logins are kept
# in, which need not be in the home. A link of a login's name that leads to
# one of those is no login, and is never emptied.
no_login_dir() {
    local d p
    for d in "$HOME" "$(apptainer_state_dir)"; do
        p=$(unset CDPATH; cd -- "$d" 2>/dev/null && pwd -P) || p=$d
        # Not by a pattern: path_within knows the root, and a directory that
        # has two names.
        ! path_within "$p" "$1" || return 0
    done
    return 1
}

# remove_through PATH LED: take a directory of the sandbox's own away, and with
# it what it leads to when it is a link, which is LED, led_to's answer. A login
# kept on scratch space, by a home with a quota, is a link in the state
# directory: `rm -rf` of the name removes the link alone, and the credentials stay
# at the far end with nothing left that names them. 0 when nothing of it is left.
# A link that cannot be followed is left alone, and so is one to the root or to
# something the home directory is in, which is no login.
remove_through() {
    local path=$1 target=$2
    if [ -L "$path" ]; then
        [ -n "$target" ] && ! no_login_dir "$target" || return 1
        # Files a session made read-only must not stop this.
        chmod -R u+rwX "$target" 2>/dev/null || true
        rm -rf "${target:?}" || true
        [ ! -e "$target" ] || return 1
        rm -f "$path" || true
    else
        chmod -R u+rwX "$path" 2>/dev/null || true
        rm -rf "${path:?}" || true
    fi
    [ ! -e "$path" ] && [ ! -L "$path" ]
}

# True when what `docker info` printed, $1, is of a rootless Docker: it has a line
# of its own for that under "Security Options". There the user is root in a
# container, and the user ID that the image is built with, the user's own, is
# somebody else's: a session can write to none of the user's files. Measured on
# 29.10.
docker_rootless() {
    case "$1" in *rootless*) ;; *) return 1 ;; esac
    printf '%s\n' "$1" | grep -qx '[[:space:]]*rootless[[:space:]]*'
}

# Into BASE_ARGS, the options that build an image on exactly the published images
# that its label names, `node:24-slim@sha256:...` and so on, whatever those names
# stand for by now, here or at the registry. None for an image with no such label.
# shellcheck disable=SC2317  # the installers and Codex's launcher call it
base_args() {
    local b
    BASE_ARGS=()
    for b in $1; do BASE_ARGS+=(--build-context "${b%@*}=docker-image://$b"); done
}

# How many whole days ago $1 was, in seconds since 1970. Nothing for what is no
# such number, and for a time that has yet to come.
days_since() {
    local now
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    now=$(date +%s)
    [ "$now" -ge "$1" ] || return 0
    printf '%s' $(((now - $1) / 86400))
}

# When the system in an image was last fetched, in words, given those days.
# An image from before v1.11.0 does not say.
age_text() {
    case "$1" in
        '') printf 'of unknown age' ;;
        0)  printf 'fetched today' ;;
        1)  printf 'fetched yesterday' ;;
        *)  printf 'fetched %s days ago' "$1" ;;
    esac
}
