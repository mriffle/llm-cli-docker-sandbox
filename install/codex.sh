#!/usr/bin/env bash
#
#  THIS FILE IS GENERATED — do not edit it directly.
#  Source: src/, assembled by tools/build.sh. Edit there and rebuild.
#  Version 1.11.0
#
#
# Codex CLI sandbox installer.
#
#   curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh | bash
#
# Creates ~/codex-sandbox/{Dockerfile,config.toml}, ~/.local/bin/codex-sandbox,
# a per-user image, and the named volume that holds your login. Re-run to upgrade.
set -euo pipefail

INSTALLER_VERSION="1.11.0"
RAW_BASE="https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main"
REPO_URL="https://github.com/mriffle/llm-cli-docker-sandbox"

AGENT=codex
AGENT_NAME="Codex CLI"
LAUNCHER_NAME=codex-sandbox
IMAGE_BASENAME=codex-sandbox
SRC_DIR_DEFAULT="$HOME/codex-sandbox"
VOLUME_BASENAMES="codex-config"
# Codex logins share nothing, so there is no directory beside them.
STORE_BASENAMES=""
# What is run from a new Apptainer image before it replaces the old one. Not
# Codex: under Apptainer the launcher keeps that outside the image.
SIF_SELFTEST="node --version"

# ---------------------------------------------------------------------------
# common.sh — shared helpers for the sandbox installers.
#
# Targets bash 3.2 (macOS still ships it): no associative arrays, no ${v,,},
# no mapfile, no `local -n`. Every external tool with GNU/BSD divergence
# (sha256sum, stat, sed -i, readlink -f) is feature-detected, never assumed.
#
# Test seams: SANDBOX_OS_RELEASE, SANDBOX_PROC_VERSION, SANDBOX_FAKE_UNAME_S,
# SANDBOX_FAKE_UNAME_M, SANDBOX_FAKE_UID, SANDBOX_FAKE_GID let the suite drive
# platform detection without pretending to be another machine;
# SANDBOX_FAKE_PROC_SYS and SANDBOX_FAKE_APPARMOR_D stand in for /proc/sys and
# /etc/apparmor.d where a machine that cannot build an image is explained.
# ---------------------------------------------------------------------------

# ---- output ---------------------------------------------------------------

C_RESET=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_DIM=''; C_BOLD=''
setup_colors() {
    if [ -t 2 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != "dumb" ]; then
        C_RESET=$'\033[0m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
        C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'; C_DIM=$'\033[2m'
        C_BOLD=$'\033[1m'
    fi
}

# All diagnostics go to stderr so `... | bash` keeps stdout clean for piping.
say()  { [ -n "${QUIET:-}" ] || printf '%s\n' "$*" >&2; }
step() { [ -n "${QUIET:-}" ] || printf '%s==>%s %s\n' "$C_BLUE$C_BOLD" "$C_RESET" "$*" >&2; }
ok()   { [ -n "${QUIET:-}" ] || printf '  %s%s%s\n' "$C_GREEN" "$*" "$C_RESET" >&2; }
info() { [ -n "${QUIET:-}" ] || printf '  %s\n' "$*" >&2; }
warn() { printf '%swarning:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
# What follows a warning's first line. Not `say`: --quiet keeps warnings.
warn_more() { printf '%s\n' "$*" >&2; }
oops() { printf '%serror:%s %s\n' "$C_RED$C_BOLD" "$C_RESET" "$*" >&2; }
blank() { [ -n "${QUIET:-}" ] || printf '\n' >&2; }

die() { oops "$*"; exit 1; }

# Numbered remediation list. Callers pass one instruction per argument; a
# lone "" emits a blank separator line.
remedy() {
    local n=0 line
    blank
    printf '%sHow to fix:%s\n' "$C_BOLD" "$C_RESET" >&2
    for line in "$@"; do
        if [ -z "$line" ]; then
            printf '\n' >&2
        else
            n=$((n + 1))
            printf '  %s%d.%s %s\n' "$C_BOLD" "$n" "$C_RESET" "$line" >&2
        fi
    done
    blank
}

have() { command -v "$1" >/dev/null 2>&1; }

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
# physical name. Nothing when it is no link.
led_to() {
    [ -L "$1" ] || return 0
    ( unset CDPATH; cd -- "$1" 2>/dev/null && pwd -P ) || true
}

# True for a link that cannot be followed to a directory from here, so that
# nobody can say where it leads: to a directory its owner has closed (a
# session can do that to its own login, `chmod 000`), to one below a
# directory that is closed, to scratch space that is not mounted on this
# machine, or to what is no directory. `rm -rf` of the name removes the link
# alone, and whatever login it led to is still there.
link_unread() {
    [ -L "$1" ] && [ -z "$(led_to "$1")" ]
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

# Take a directory of the sandbox's own away, and with it what it leads to
# when it is a link. A login kept on scratch space, by a home with a quota, is
# a link in the state directory: `rm -rf` of the name removes the link alone,
# and the credentials stay at the far end with nothing left that names them.
# 0 when nothing of it is left. A link to the root or to something the home
# directory is in is no login, and is left alone.
# remove_through PATH LED: LED is what the caller's led_to said, and its checks
# were made of: where PATH leads elsewhere by now, nothing is deleted. Where the
# user was asked first, the caller looks again at the whole of it before this.
remove_through() {
    local path=$1 target
    ! link_unread "$path" || return 1
    target=$(led_to "$path")
    [ "$target" = "$2" ] || return 1
    if [ -n "$target" ]; then
        ! no_login_dir "$target" || return 1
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

# ---- identity -------------------------------------------------------------

host_uid() { printf '%s' "${SANDBOX_FAKE_UID:-$(id -u)}"; }
# Deliberately separate from host_uid: the root check must look at who is
# really running the script, not at the UID we are building an image for.
effective_uid() { printf '%s' "${SANDBOX_FAKE_EUID:-$(id -u)}"; }
host_gid() { printf '%s' "${SANDBOX_FAKE_GID:-$(id -g)}"; }

# $USER is not guaranteed to be exported (cron, some CI shells, `su -c`).
sandbox_user() {
    if [ -n "${SANDBOX_FAKE_USER:-}" ]; then printf '%s' "$SANDBOX_FAKE_USER"
    elif [ -n "${USER:-}" ]; then printf '%s' "$USER"
    else id -un
    fi
}

# ---- hashing --------------------------------------------------------------

sha256_file() {
    [ -f "$1" ] || { printf 'missing'; return 0; }
    if have sha256sum; then sha256sum "$1" | cut -d' ' -f1
    elif have shasum;    then shasum -a 256 "$1" | cut -d' ' -f1
    elif have openssl;   then openssl dgst -sha256 "$1" | awk '{print $NF}'
    else printf 'nohash'
    fi
}

sha256_stdin() {
    if have sha256sum; then sha256sum | cut -d' ' -f1
    elif have shasum;    then shasum -a 256 | cut -d' ' -f1
    elif have openssl;   then openssl dgst -sha256 | awk '{print $NF}'
    else cat >/dev/null; printf 'nohash'
    fi
}

sha256_string() { printf '%s' "$1" | sha256_stdin; }

# The hash an embedded asset will have *once written*: `$(cat <<EOF)` strips
# trailing newlines and atomic_write puts exactly one back, so comparing the
# raw string against the file on disk would never match.
asset_sha() { printf '%s\n' "$1" | sha256_stdin; }

# ---- filesystem -----------------------------------------------------------

# Write stdin to $1 with mode $2, atomically: a half-written launcher or
# Dockerfile is worse than none at all.
atomic_write() {
    local dest=$1 mode=$2 dir tmp
    dir=$(dirname "$dest")
    [ -d "$dir" ] || mkdir -p "$dir" || die "cannot create directory: $dir"
    [ -w "$dir" ] || die "directory is not writable: $dir"
    tmp=$(mktemp "$dest.tmp.XXXXXX") || die "cannot create a temp file in $dir"
    cat > "$tmp" || { rm -f "$tmp"; die "failed writing $dest"; }
    chmod "$mode" "$tmp" || { rm -f "$tmp"; die "failed to chmod $dest"; }
    mv -f "$tmp" "$dest" || { rm -f "$tmp"; die "failed to install $dest"; }
}

# Timestamp for backup filenames. Not locale-dependent.
timestamp() { date -u '+%Y%m%d-%H%M%S'; }

backup_file() {
    local f=$1 bak
    bak="$f.bak.$(timestamp)"
    cp -p "$f" "$bak" 2>/dev/null || cp "$f" "$bak" || die "could not back up $f"
    printf '%s' "$bak"
}

# Free space in whole GB at (or above) a path. Portable across GNU/BSD df.
free_space_gb() {
    local target=$1
    while [ ! -d "$target" ] && [ "$target" != "/" ]; do target=$(dirname "$target"); done
    df -Pk "$target" 2>/dev/null | awk 'NR==2 { printf "%d", $4 / 1024 / 1024 }'
}

# ---- platform detection ---------------------------------------------------

uname_s() { printf '%s' "${SANDBOX_FAKE_UNAME_S:-$(uname -s)}"; }

os_kind() {
    case "$(uname_s)" in
        Linux)  printf 'linux' ;;
        Darwin) printf 'darwin' ;;
        *)      printf 'unknown' ;;
    esac
}

is_wsl() {
    local pv="${SANDBOX_PROC_VERSION:-/proc/version}"
    [ -r "$pv" ] && grep -qi 'microsoft' "$pv" 2>/dev/null
}

# One field out of os-release, unquoted. Deliberately does not source the
# file — a stray command in there is not our problem to execute.
os_release_field() {
    local key=$1 file="${SANDBOX_OS_RELEASE:-/etc/os-release}" val
    [ -r "$file" ] || return 1
    val=$(grep -E "^${key}=" "$file" 2>/dev/null | head -1 | cut -d= -f2-) || return 1
    [ -n "$val" ] || return 1
    val=${val%\"}; val=${val#\"}
    val=${val%\'}; val=${val#\'}
    printf '%s' "$val"
}

# debian | fedora | arch | suse | alpine | unknown  (ID, then ID_LIKE)
distro_family() {
    local id like
    id=$(os_release_field ID 2>/dev/null || printf '')
    like=$(os_release_field ID_LIKE 2>/dev/null || printf '')
    case " $id $like " in
        *" debian "*|*" ubuntu "*)         printf 'debian' ;;
        *" fedora "*|*" rhel "*|*" centos "*) printf 'fedora' ;;
        *" arch "*)                        printf 'arch' ;;
        *" suse "*|*" opensuse "*)         printf 'suse' ;;
        *" alpine "*)                      printf 'alpine' ;;
        *)                                 printf 'unknown' ;;
    esac
}

# ---- interaction ----------------------------------------------------------

# Stdin is the script itself under `curl | bash`, so prompts must read from
# the terminal explicitly or not at all.
confirm() {
    local prompt=$1 reply
    [ -z "${ASSUME_YES:-}" ] || return 0
    if [ ! -r /dev/tty ]; then
        oops "$prompt"
        info "Not running interactively — re-run with --yes to confirm."
        return 1
    fi
    printf '%s [y/N] ' "$prompt" >&2
    read -r reply < /dev/tty || return 1
    case "$reply" in [yY]|[yY][eE][sS]) return 0 ;; *) return 1 ;; esac
}

# ---- docker: presence, reachability, and honest diagnostics ---------------

docker_missing_help() {
    local family
    oops "Docker is not installed (no \`docker\` on PATH)."
    if is_wsl; then
        say ''
        say "You are inside WSL. Docker must either be exposed from Docker Desktop"
        say "or installed as Docker Engine inside this distro."
        remedy \
            "Docker Desktop route: install Docker Desktop for Windows, then enable" \
            "   Settings -> Resources -> WSL integration for this distro." \
            "" \
            "Docker Engine route (no Docker Desktop, no licensing question):" \
            "   curl -fsSL https://get.docker.com | sh" \
            "   sudo usermod -aG docker \"\$USER\" && newgrp docker" \
            "" \
            "See WINDOWS.md (Route A) in $REPO_URL"
        return
    fi
    if [ "$(os_kind)" = "darwin" ]; then
        remedy \
            "Install Docker Desktop:  brew install --cask docker    (then launch it)" \
            "Or a lighter alternative:  brew install colima docker && colima start" \
            "Or OrbStack:  brew install --cask orbstack" \
            "Then re-run this installer."
        return
    fi
    family=$(distro_family)
    case "$family" in
        debian)
            remedy \
                "sudo apt-get update && sudo apt-get install -y docker.io" \
                "   (or follow https://docs.docker.com/engine/install/ubuntu/ for the official repo)" \
                "sudo systemctl enable --now docker" \
                "sudo usermod -aG docker \"\$USER\"" \
                "Log out and back in (or run: newgrp docker), then re-run this installer." ;;
        fedora)
            remedy \
                "sudo dnf install -y docker  (or follow https://docs.docker.com/engine/install/fedora/)" \
                "sudo systemctl enable --now docker" \
                "sudo usermod -aG docker \"\$USER\"" \
                "Log out and back in (or run: newgrp docker), then re-run this installer." ;;
        arch)
            remedy \
                "sudo pacman -S --needed docker" \
                "sudo systemctl enable --now docker" \
                "sudo usermod -aG docker \"\$USER\"" \
                "Log out and back in (or run: newgrp docker), then re-run this installer." ;;
        suse)
            remedy \
                "sudo zypper install -y docker" \
                "sudo systemctl enable --now docker" \
                "sudo usermod -aG docker \"\$USER\"" \
                "Log out and back in (or run: newgrp docker), then re-run this installer." ;;
        *)
            remedy \
                "Install Docker Engine: https://docs.docker.com/engine/install/" \
                "   or, for a quick generic install:  curl -fsSL https://get.docker.com | sh" \
                "sudo systemctl enable --now docker" \
                "sudo usermod -aG docker \"\$USER\"" \
                "Log out and back in (or run: newgrp docker), then re-run this installer." ;;
    esac
    say "Note: membership in the \`docker\` group on a rootful daemon is root-equivalent."
}

# Whether Docker takes this account's name as the end of an image's name, which
# goes on from a dash: what Get-ImageUser asks in PowerShell. There a name that
# it does not take is changed into one that it does; here the installer stops
# and says so. Where it did not, the build failed, with advice about the network.
docker_takes_user() {
    printf 'x-%s\n' "$(sandbox_user)" | LC_ALL=C grep -qxE '[a-z0-9]+((\.|__?|-+)[a-z0-9]+)*'
}

# Said and not refused: an install is no harm, and the daemon may be another
# one by the time a session is started.
docker_rootless_note() {
    docker_rootless "$1" || return 0
    warn "this is a rootless Docker: a session will be able to read your project and not to change it"
    warn_more "  Inside its containers your user ID belongs to somebody else. Use an ordinary"
    warn_more "  Docker, or Apptainer, which needs no root either: --runtime apptainer"
}

# `docker info` failed. Say *why* rather than dumping the raw error.
docker_unreachable_help() {
    local out=$1
    case "$out" in
        *"could not be found in this WSL"*|*"not be found in this WSL 2 distro"*)
            oops "Docker Desktop is installed on Windows but not exposed to this WSL distro."
            remedy \
                "Open Docker Desktop -> Settings -> Resources -> WSL integration" \
                "Enable integration for this distro, then Apply & Restart" \
                "Re-open this terminal and re-run the installer"
            return ;;
        *"permission denied"*|*"Permission denied"*)
            oops "Docker is installed but this user cannot talk to the daemon."
            remedy \
                "sudo usermod -aG docker \"\$USER\"" \
                "Apply it to the current shell:  newgrp docker" \
                "   (or log out and back in, which is more reliable)" \
                "Verify with:  docker info" \
                "Re-run this installer"
            return ;;
        *"Cannot connect to the Docker daemon"*|*"daemon is not running"*|*"Is the docker daemon running"*)
            oops "Docker is installed but the daemon is not running."
            if [ "$(os_kind)" = "darwin" ]; then
                remedy "Start Docker Desktop (or: colima start), wait for it to report ready" \
                       "Verify with:  docker info" "Re-run this installer"
            else
                remedy "sudo systemctl start docker    (and: sudo systemctl enable docker)" \
                       "Verify with:  docker info" "Re-run this installer"
            fi
            return ;;
    esac
    oops "Docker is installed but \`docker info\` failed."
    say ''
    say "$C_DIM$(printf '%s' "$out" | tail -n 6)$C_RESET"
    remedy "Fix the error above, verify with:  docker info" "Re-run this installer"
}

# 0 = usable, 2 = missing, 3 = unreachable. Never exits: callers decide.
docker_check() {
    local out
    if ! have docker; then docker_missing_help; return 2; fi
    if out=$(docker info 2>&1); then docker_rootless_note "$out"; return 0; fi
    docker_unreachable_help "$out"
    return 3
}

image_exists() { docker image inspect "$1" >/dev/null 2>&1; }

image_label() {
    docker image inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null || printf ''
}

volume_exists() { docker volume inspect "$1" >/dev/null 2>&1; }

ensure_volume() {
    volume_exists "$1" && return 0
    docker volume create "$1" >/dev/null || die "could not create docker volume: $1"
    ok "created volume $1"
}

# The login profiles the launcher's --sandbox-profile has created for this
# user and agent, as volume names, one per line. The launcher names them
# <agent>-profile-<name>-<user>, and a profile name is what profile_valid
# takes (src/lib/shared.sh: the launcher's own rule). A name with a dash in it is
# another user's volume (for bob, claude-profile-a-work-bob is profile "a" of
# the user work-bob), and is left alone.
profile_volumes() { docker volume ls -q 2>/dev/null | profile_volumes_among; }

# The same, out of the names on the input.
profile_volumes_among() {
    local prefix suffix vol name
    prefix="$AGENT-profile-"
    suffix="-$(sandbox_user)"
    while IFS= read -r vol; do
        case "$vol" in "$prefix"*"$suffix") ;; *) continue ;; esac
        name=${vol#"$prefix"}
        name=${name%"$suffix"}
        profile_valid "$name" || continue
        printf '%s\n' "$vol"
    done
}

# UID owning a volume's contents, via a throwaway root container. Empty when
# it cannot be determined (no helper image, daemon hiccup) — callers treat
# "unknown" as "leave it alone".
volume_owner_uid() {
    local vol=$1 helper=$2
    docker run --rm --user 0:0 -v "$vol:/v" "$helper" \
        sh -c 'stat -c %u /v 2>/dev/null || stat -f %u /v 2>/dev/null' 2>/dev/null | tr -d '\r\n '
}

# The repo's most-reported failure: volumes owned by a UID the image's agent
# user does not have. Non-destructive, preserves the auth tokens inside.
repair_volume_owner() {
    local vol=$1 helper=$2 want owner
    want=$(host_uid)
    owner=$(volume_owner_uid "$vol" "$helper")
    [ -n "$owner" ] || return 0
    [ "$owner" != "$want" ] || return 0
    warn "volume $vol is owned by UID $owner but this user is UID $want — repairing"
    if docker run --rm --user 0:0 -v "$vol:/v" "$helper" \
         chown -R "$want:$(host_gid)" /v >/dev/null 2>&1; then
        ok "chowned $vol to $want:$(host_gid) (auth preserved)"
    else
        warn "could not chown $vol; see the troubleshooting section in MANUAL.md"
    fi
}

# ---- manifest -------------------------------------------------------------
# Flat key=value. Parsed without eval and without jq: the installer must not
# acquire a dependency the launchers were careful to avoid.

manifest_dir() { printf '%s' "${SANDBOX_STATE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/agent-sandbox}"; }
manifest_path() { printf '%s/%s.manifest' "$(manifest_dir)" "$AGENT"; }

manifest_get() {
    local key=$1 file line
    file=$(manifest_path)
    [ -r "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "$key="*) printf '%s' "${line#*=}"; return 0 ;;
        esac
    done < "$file"
    return 1
}

manifest_get_or() { manifest_get "$1" 2>/dev/null || printf '%s' "$2"; }

is_installed() { [ -r "$(manifest_path)" ]; }

# The runtimes this agent has been set up for here, by request: "docker",
# "apptainer" or "docker apptainer". It is a record, and never a reason to
# set anything up. A manifest with no such line is a Docker install: every
# manifest written before there was a second runtime is one.
manifest_runtimes() {
    is_installed || return 0
    manifest_get_or runtimes docker
}

manifest_has_runtime() {
    case " $(manifest_runtimes) " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

# One manifest serves both runtimes, and a run sets up only the one it was
# asked for. So each runtime's lines are written by a run that sets that
# runtime up, and carried over unchanged by a run that does not: a plain
# upgrade must not forget that there is an Apptainer image, or what it was
# built from.
#
# `manifest_write docker` is the first half of --runtime all: Docker's lines
# as this run made them, and Apptainer's as they were before it.
manifest_write() {
    local file dir runtimes apptainer_too=''
    local dockerfile dockerfile_sha image_uid with_apptainer def def_sha sif_dir nested
    dir=$(manifest_dir); file=$(manifest_path)
    mkdir -p "$dir" || die "cannot create state directory: $dir"
    if wants_apptainer && [ "${1:-}" != docker ]; then apptainer_too=1; fi

    runtimes=''
    if wants_docker || manifest_has_runtime docker; then runtimes=docker; fi
    if [ -n "$apptainer_too" ] || manifest_has_runtime apptainer; then runtimes="${runtimes:+$runtimes }apptainer"; fi

    if wants_docker; then
        dockerfile=$SRC_DIR/Dockerfile
        dockerfile_sha=$(sha256_file "$SRC_DIR/Dockerfile")
        image_uid=$(host_uid)
        with_apptainer=${WITH_APPTAINER:-}
    else
        dockerfile=$(manifest_get_or dockerfile '')
        dockerfile_sha=$(manifest_get_or dockerfile_sha '')
        image_uid=$(manifest_get_or image_uid '')
        with_apptainer=$(manifest_get_or apptainer '')
    fi
    if [ -n "$apptainer_too" ]; then
        def=$(def_path)
        def_sha=$(sha256_file "$def")
        sif_dir=$(apptainer_state_dir)
        nested=${SIF_NESTED:-}
    else
        def=$(manifest_get_or def '')
        def_sha=$(manifest_get_or def_sha '')
        sif_dir=$(manifest_get_or sif_dir '')
        nested=$(manifest_get_or apptainer_nested '')
    fi

    atomic_write "$file" 644 <<EOF
schema=1
agent=$AGENT
installer_version=$INSTALLER_VERSION
installed_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
src_dir=$SRC_DIR
dockerfile=$dockerfile
dockerfile_sha=$dockerfile_sha
launcher=$BIN_DIR/$LAUNCHER_NAME
launcher_sha=$(sha256_file "$BIN_DIR/$LAUNCHER_NAME")
bin_dir=$BIN_DIR
image=$IMAGE
image_uid=$image_uid
rc_file=${RC_FILE_EDITED:-}
extra_sha=${EXTRA_SHA:-}
apptainer=$with_apptainer
runtimes=$runtimes
def=$def
def_sha=$def_sha
sif_dir=$sif_dir
apptainer_nested=$nested
EOF
}

# ---- PATH -----------------------------------------------------------------

path_has_dir() {
    case ":$PATH:" in *":$1:"*) return 0 ;; *) return 1 ;; esac
}

# The file an *interactive* shell reads. bash also has login shells, which read
# something else entirely — see login_rc_file.
rc_file_for_shell() {
    local shell_name
    shell_name=$(basename "${SHELL:-/bin/bash}")
    case "$shell_name" in
        zsh)  printf '%s/.zshrc' "$HOME" ;;
        bash) printf '%s/.bashrc' "$HOME" ;;
        *)    printf '%s/.profile' "$HOME" ;;
    esac
}

# A bash *login* shell — every new Terminal window on macOS, every ssh session
# into a shared box — reads the first of these that exists and never touches
# ~/.bashrc unless that file sources it. Writing only to ~/.bashrc there is how
# "new terminals get it automatically" turns into a promise the installer does
# not keep. Prints nothing when the interactive rc already covers the case.
login_rc_file() {
    local f
    [ "$(basename "${SHELL:-/bin/bash}")" = bash ] || return 0
    for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        [ -f "$f" ] || continue
        # Sources ~/.bashrc (as Debian's stock ~/.profile does)? Then the block
        # already written there is read, and a second copy would be noise.
        # It has to be an actual `.` or `source` command: a bare mention —
        # "# does not source .bashrc" — must not count, and comments are
        # stripped before looking. Both spellings and the `[ -f ~/.bashrc ] &&
        # . ~/.bashrc` one-liner are covered.
        if sed 's/#.*//' "$f" 2>/dev/null \
           | grep -Eq '(^|[[:space:]]|;|&|\|)(\.|source)[[:space:]]+[^[:space:];]*\.bashrc'; then
            return 0
        fi
        printf '%s' "$f"
        return 0
    done
    # None of the three exists, so a login shell would read no rc file at all.
    # ~/.profile is the portable one to create.
    printf '%s/.profile' "$HOME"
}

PATH_MARKER='# added by the agent-sandbox installer'

# Self-guarding, so the same line is harmless in two rc files at once and does
# not stack a second copy on the one Debian's stock ~/.profile already adds
# once ~/.local/bin exists.
path_block_line() {
    # shellcheck disable=SC2016  # $PATH and $HOME must reach the rc file unexpanded
    printf 'case ":$PATH:" in *":%s:"*) ;; *) export PATH="%s:$PATH" ;; esac\n' "$1" "$1"
}

append_path_block() {
    local rc=$1 dir=$2 literal=$3
    if [ -f "$rc" ] && grep -qF "$PATH_MARKER" "$rc" 2>/dev/null; then
        info "PATH entry already present in $rc"
        return 0
    fi
    { printf '\n%s\n' "$PATH_MARKER"
      path_block_line "$literal"
    } >> "$rc" || die "could not append to $rc"
    ok "added $dir to PATH in $rc"
}

# Idempotent: guarded by a marker per file, and the line it writes re-checks
# $PATH at shell start, so nothing stacks however many times this runs.
#
# PATH_NEEDS_RELOAD is set whenever the directory is missing from the PATH of
# the shell running the installer — not merely when an rc file was edited this
# time round. Those differ: installing the second agent finds the marker
# already present and edits nothing, and the launcher is still not runnable in
# this shell.
ensure_on_path() {
    local dir=$1 rc login_rc literal
    case "$dir" in
        "$HOME/"*) literal="\$HOME/${dir#"$HOME"/}" ;;
        *)         literal=$dir ;;
    esac

    if path_has_dir "$dir"; then
        info "$dir is already on PATH"
        return 0
    fi

    # shellcheck disable=SC2034  # both are read by print_path_step / emit_shell_eval
    PATH_NEEDS_RELOAD=1
    PATH_EXPORT_LINE="export PATH=\"$literal:\$PATH\""

    if [ -n "${NO_PATH_EDIT:-}" ]; then
        warn "$dir is not on PATH and --no-path-edit was given; add it yourself"
        return 0
    fi

    rc=$(rc_file_for_shell)
    append_path_block "$rc" "$dir" "$literal"
    RC_FILE_EDITED=$rc

    login_rc=$(login_rc_file)
    if [ -n "$login_rc" ] && [ "$login_rc" != "$rc" ]; then
        append_path_block "$login_rc" "$dir" "$literal"
        RC_FILE_EDITED="$rc and $login_rc"
    fi
}

# The launcher that a typed name runs, when it is another file than the one
# this installer keeps: prints its path, or fails. An older launcher in a
# directory earlier on PATH (from an install with --prefix, upgraded since
# into the default directory) is what the user goes on running, whatever is
# installed here. By the file and not by its name: a link to the launcher from
# a directory earlier on PATH is the launcher.
shadowing_launcher() {
    local found
    found=$(command -v "$LAUNCHER_NAME" 2>/dev/null) || return 1
    case "$found" in /*) ;; *) return 1 ;; esac
    [ -e "$BIN_DIR/$LAUNCHER_NAME" ] || return 1
    [ ! "$found" -ef "$BIN_DIR/$LAUNCHER_NAME" ] || return 1
    printf '%s' "$found"
}

shadowing_launcher_warn() {
    local other
    other=$(shadowing_launcher) || return 0
    blank
    # Every line of it, with --quiet too: the first alone names a file, and
    # says neither what is wrong with it nor what to do.
    warn "\`$LAUNCHER_NAME\` typed in this shell runs $other,"
    warn_more "  which is not the launcher this installer keeps up to date ($BIN_DIR/$LAUNCHER_NAME)."
    warn_more "  It comes first on your PATH. Remove it, or keep the launcher there instead:"
    warn_more "       re-run this installer with --prefix $(dirname "$other")"
}

# Step 0 of every agent's next-steps block: printed whenever the launcher is
# not runnable by name in the shell that ran the installer. An `export` rather
# than `source <rc>` — it is surgical, it is correct under --no-path-edit and
# for a shell whose rc file we did not touch, and it cannot re-run a whole rc
# for a one-line effect.
print_path_step() {
    [ -n "${PATH_NEEDS_RELOAD:-}" ] || return 0
    say "  0. Make $LAUNCHER_NAME runnable in this terminal:"
    say "       $PATH_EXPORT_LINE"
    if [ -n "${RC_FILE_EDITED:-}" ]; then
        say "     New terminals pick it up from $RC_FILE_EDITED."
    fi
    say ""
}

# The one thing stdout is for. Every diagnostic goes to stderr, so a caller can
# capture this script and apply what it says to its own shell:
#
#   eval "$(curl -fsSL .../install/claude.sh | bash)"
#
# and have the launcher runnable immediately, with no second step. A terminal
# gets the human-readable instruction from print_path_step instead, so the
# plain `| bash` form never prints a stray line of shell at anybody.
emit_shell_eval() {
    [ -n "${PATH_EXPORT_LINE:-}" ] || return 0
    if [ -t 1 ]; then return 0; fi
    printf '%s\n' "$PATH_EXPORT_LINE"
}

# ---- argument parsing -----------------------------------------------------

usage() {
    cat >&2 <<USAGE
${C_BOLD}$AGENT_NAME sandbox installer${C_RESET} (v$INSTALLER_VERSION)

Installs a Docker sandbox for running $AGENT_NAME in full-autonomy mode, where
the only host path the agent can see is the directory you launch it from.

${C_BOLD}Usage${C_RESET}
  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash
  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash -s -- [options]

${C_BOLD}Options${C_RESET}
  --check          Report what is installed and whether it is current; change nothing
  --force          Reinstall/rebuild even when everything looks current
                   (the image from freshly fetched packages)
  --uninstall      Remove the launcher, Dockerfile and image (volumes/auth survive)
  --purge          With --uninstall, also delete the named volumes (destroys auth)
                   (after an --uninstall that kept them, too)
  --prefix DIR     Directory for the launcher script (default: \$HOME/.local/bin)
  --src-dir DIR    Directory for the Dockerfile (default: $SRC_DIR_DEFAULT)
  --no-build       Install files but skip the docker build
  --runtime NAME   Which container runtime to set up: docker (the default),
                   apptainer, or all. Apptainer is for a Linux machine where
                   Docker is not allowed; sessions there are started with
                   --sandbox-runtime=apptainer
  --with-apptainer     Put Apptainer in the image, for --sandbox-apptainer
                       (about 200 MB; remembered on later runs)
  --without-apptainer  Take it back out
  --no-path-edit   Never touch your shell rc file
  --yes            Assume yes for confirmations (non-interactive use)
  --quiet          Only warnings and errors
  --allow-root     Permit running as root (not recommended)
  --version        Print the installer version and exit
  --help           This message

Re-running the install command is the upgrade path: it rewrites only what
changed and rebuilds the image only when the Dockerfile changed.
It also fetches the system in the image again when that is over 30 days old.
It goes where the install went: --prefix and --src-dir are remembered, and
are given again only to change them.

With --runtime apptainer or all, read the above for Apptainer's files as well:
--src-dir also holds the definition file the image is built from, and an
upgrade rebuilds that image when the definition file changed; --no-build also
skips that image, and with it the check of what this machine's Apptainer does;
--uninstall also removes the definition file and the Apptainer image, and
--purge also deletes the login directories. --uninstall takes no --runtime: it
removes the sandbox under every runtime it was set up for.
USAGE
}

MODE=install
# Set here, and by a flag or by this script afterwards: never taken from the
# caller's environment. `RUNTIME` is a name other tools export, and one left
# over from them would choose a runtime nobody named, which is the one thing
# the installer never does. The other two are this script's own notes on a
# build in progress: the directory it wipes when it ends, and the file it
# removes.
RUNTIME=''
SANDBOX_BUILD_DIR=''
SIF_NEW=''
BUILD_BINDS=()
APPTAINER_FOUND=''
# A directory named on the command line, from the root. The next run reads
# it back from the manifest: recorded as typed, `--prefix bin` would be a
# `bin` under whatever directory that run is started in.
from_here() {
    case "$1" in
        /*|'') printf '%s' "$1" ;;
        *)     printf '%s/%s' "$(pwd -P 2>/dev/null || printf '%s' "$PWD")" "$1" ;;
    esac
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --check)        MODE=check ;;
            --uninstall)    MODE=uninstall ;;
            --purge)        PURGE=1 ;;
            --force)        FORCE=1 ;;
            --no-build)     NO_BUILD=1 ;;
            --no-path-edit) NO_PATH_EDIT=1 ;;
            --yes|-y)       ASSUME_YES=1 ;;
            --quiet|-q)     QUIET=1 ;;
            --allow-root)   ALLOW_ROOT=1 ;;
            --with-apptainer)    WITH_APPTAINER=1 ;;
            --without-apptainer) WITH_APPTAINER=0 ;;
            --version|-V)   MODE=version ;;
            --help|-h)      MODE=help ;;
            --prefix)       shift; [ $# -gt 0 ] || die "--prefix needs a directory"; BIN_DIR=$(from_here "$1"); BIN_DIR_GONE=''; BIN_DIR_REL=''; BIN_DIR_SHUT='' ;;
            --prefix=*)     BIN_DIR=$(from_here "${1#*=}"); BIN_DIR_GONE=''; BIN_DIR_REL=''; BIN_DIR_SHUT='' ;;
            --src-dir)      shift; [ $# -gt 0 ] || die "--src-dir needs a directory"; SRC_DIR=$(from_here "$1"); SRC_DIR_GONE=''; SRC_DIR_REL=''; SRC_DIR_SHUT='' ;;
            --src-dir=*)    SRC_DIR=${1#*=}; SRC_DIR=$(from_here "$SRC_DIR"); SRC_DIR_GONE=''; SRC_DIR_REL=''; SRC_DIR_SHUT='' ;;
            # An empty name is a mistake (an unset variable, say), and must
            # not pass for "no runtime named".
            --runtime)      shift; [ -n "${1:-}" ] || die "--runtime needs docker, apptainer or all"; RUNTIME=$1 ;;
            --runtime=*)    RUNTIME=${1#*=}; [ -n "$RUNTIME" ] || die "--runtime needs docker, apptainer or all" ;;
            -*)             oops "unknown option: $1"; say "Try --help."; exit 64 ;;
            *)              oops "unexpected argument: $1"; say "Try --help."; exit 64 ;;
        esac
        shift
    done
    case "${RUNTIME:-}" in
        ''|docker|apptainer|all) ;;
        *)  oops "unknown runtime: $RUNTIME"
            say "--runtime takes docker, apptainer or all."
            exit 64 ;;
    esac
}

# ---- preflight ------------------------------------------------------------

preflight() {
    local kind rc arc space

    kind=$(os_kind)
    if [ "$kind" = "unknown" ]; then
        oops "Unsupported platform: $(uname_s)"
        remedy \
            "This installer supports Linux and macOS." \
            "On Windows, use the PowerShell installer instead:" \
            "   irm $RAW_BASE/install/$AGENT.ps1 | iex" \
            "Or install WSL2 and run this script inside it (see WINDOWS.md)."
        exit 78
    fi

    if [ "$(effective_uid)" = "0" ] && [ -z "${ALLOW_ROOT:-}" ]; then
        oops "Refusing to run as root."
        remedy \
            "This installs into your home directory and builds a per-user image;" \
            "   running it as root would put the launcher in root's PATH and build" \
            "   an image whose agent user is UID 0." \
            "Re-run as your normal user." \
            "If you really mean it, pass --allow-root."
        exit 77
    fi

    if wants_docker && ! docker_takes_user; then
        oops "Docker cannot use your account name, \"$(sandbox_user)\", in the name of an image."
        warn_more "  The image is named after your account, and Docker takes only lowercase letters and"
        warn_more "  digits there, with a dot, a dash or an underscore between them."
        if [ "$(os_kind)" = linux ]; then
            remedy "Use Apptainer, which has no such rule: add --runtime apptainer" \
                "Or tell us that you met this: $REPO_URL/issues"
        else
            remedy "Tell us that you met this: $REPO_URL/issues"
        fi
        exit 1
    fi

    # The runtime in force, and only that one: with no --runtime that is
    # Docker, checked exactly as it always was. When it cannot be used, that
    # is an error, and the installer never turns to the other runtime. If the
    # other one is on this machine it says so, and stops all the same.
    #
    # `docker_check; rc=$?` would never be reached under `set -e`: the
    # non-zero return aborts the script before the assignment.
    rc=0; arc=0
    if wants_docker; then
        if docker_check; then rc=0; else rc=$?; fi
    fi
    if wants_apptainer; then
        if apptainer_check; then arc=0; else arc=$?; fi
    fi
    if [ "$rc" -ne 0 ]; then
        # Under `all`, an Apptainer that just failed its own check is not
        # something to point at.
        if [ "$arc" -eq 0 ]; then apptainer_hint; fi
        exit $((rc + 8))
    fi
    if [ "$arc" -ne 0 ]; then
        docker_hint
        exit $((arc + 8))
    fi

    if ! have curl && ! have wget; then
        warn "neither curl nor wget found — update checks will be skipped"
    fi

    space=$(free_space_gb "${HOME:-/}")
    if [ -n "$space" ] && [ "$space" -lt 3 ] 2>/dev/null; then
        warn "only ${space}GB free on $HOME — the image needs roughly 2GB"
    fi

    # Last, because it starts containers: what this machine's Apptainer can
    # really do. Still before anything is installed.
    if wants_apptainer; then apptainer_preflight; fi
}

# ---- file installation ----------------------------------------------------

# Writes $3 to $1 with mode $2, but never silently destroys local edits:
# a file whose hash differs from what the manifest recorded is backed up
# first. Sets FILE_ACTION to unchanged|created|updated|replaced.
install_asset() {
    local dest=$1 mode=$2 content=$3 recorded_key=$4
    local cur new recorded bak
    new=$(asset_sha "$content")

    if [ -f "$dest" ]; then
        cur=$(sha256_file "$dest")
        if [ "$cur" = "$new" ] && [ -z "${FORCE:-}" ]; then
            FILE_ACTION=unchanged
            info "$(basename "$dest") is already current"
            return 0
        fi
        recorded=$(manifest_get_or "$recorded_key" '')
        if [ -n "$recorded" ] && [ "$recorded" != "$cur" ]; then
            bak=$(backup_file "$dest")
            warn "$dest was modified locally — your version is saved as $(basename "$bak")"
            FILE_ACTION=replaced
        else
            FILE_ACTION=updated
        fi
    else
        FILE_ACTION=created
    fi

    printf '%s\n' "$content" | atomic_write "$dest" "$mode"
    case "$FILE_ACTION" in
        created) ok "wrote $dest" ;;
        *)       ok "updated $dest" ;;
    esac
}

# ---- image build ----------------------------------------------------------

BUILD_EXTRA_ARGS=()

LABEL_SHA='sandbox.dockerfile_sha'
LABEL_UID='sandbox.agent_uid'
LABEL_VER='sandbox.installer_version'
LABEL_APPTAINER='sandbox.apptainer'
# When the base image was last asked for, in seconds since 1970. Not docker's
# own date of the image: a build that replays its cache makes a new image out of
# old layers.
LABEL_BASE='sandbox.base_fetched'

# The system in an image is as old as its base, which docker fetches once and
# then keeps. An update fetches it again when it is older than this.
BASE_MAX_DAYS=30
base_is_old() {
    local days
    days=$(days_since "$1")
    [ -z "$days" ] || [ "$days" -gt "$BASE_MAX_DAYS" ]
}

# What is said when a build that was for a newer system alone has failed: there
# is an image, and it is as good as it was.
refresh_failed() {
    warn "could not fetch a newer system for the image; the one you have is kept, and works as before"
    warn_more "  The next update tries again. (build log: $1)"
}

# Apptainer is an opt-in part of the image (--with-apptainer). Re-running the
# installer is the upgrade path and is normally done with no flags at all, so
# the choice has to outlive the run that made it: a flag wins, and without one
# the manifest's record of the last install does. Leaves WITH_APPTAINER as 1
# or empty.
resolve_apptainer() {
    case "${WITH_APPTAINER-}" in
        1) ;;
        0) WITH_APPTAINER='' ;;
        *) WITH_APPTAINER=$(manifest_get_or apptainer '') ;;
    esac
    [ "$WITH_APPTAINER" = 1 ] || WITH_APPTAINER=''
}

image_is_current() {
    local want_sha=$1
    image_exists "$IMAGE" || return 1
    [ "$(image_label "$IMAGE" "$LABEL_SHA")" = "$want_sha" ] || return 1
    [ "$(image_label "$IMAGE" "$LABEL_UID")" = "$(host_uid)" ] || return 1
    [ "$(image_label "$IMAGE" "$LABEL_APPTAINER")" = "${WITH_APPTAINER:-}" ] || return 1
    return 0
}

image_id() { docker image inspect -f '{{.Id}}' "$1" 2>/dev/null || printf ''; }

# The image that the one just built took the name of, $1, is of no use to
# anybody, and is well over a gigabyte. Not one that has another name, which
# somebody gave it, nor one that a session is running from: docker refuses that.
drop_replaced_image() {
    if [ -z "$1" ] || [ "$1" = "$(image_id "$IMAGE")" ]; then return 0; fi
    [ "$(docker image inspect -f '{{len .RepoTags}}' "$1" 2>/dev/null)" = 0 ] || return 0
    docker image rm "$1" >/dev/null 2>&1 || true
}

build_image() {
    local want_sha reason log rc base fetch only_age='' old_id
    fetch=()
    want_sha=$(sha256_file "$SRC_DIR/Dockerfile")

    if [ -n "${NO_BUILD:-}" ]; then
        warn "--no-build given; skipping docker build"
        return 0
    fi

    base=$(image_label "$IMAGE" "$LABEL_BASE")
    if image_is_current "$want_sha" && [ -z "${FORCE:-}" ] && [ -z "${FORCE_BUILD:-}" ]; then
        if ! base_is_old "$base"; then
            info "image $IMAGE is up to date"
            return 0
        fi
        only_age=1
    fi

    if ! image_exists "$IMAGE"; then
        reason="building $IMAGE for the first time"
    elif [ -n "${FORCE_BUILD:-}" ]; then
        reason="rebuilding $IMAGE: ${FORCE_BUILD_REASON:-the pinned agent version changed}"
    elif [ "$(image_label "$IMAGE" "$LABEL_UID")" != "$(host_uid)" ]; then
        reason="rebuilding $IMAGE: its agent UID ($(image_label "$IMAGE" "$LABEL_UID")) does not match yours ($(host_uid))"
    elif [ -n "${WITH_APPTAINER:-}" ] && [ -z "$(image_label "$IMAGE" "$LABEL_APPTAINER")" ]; then
        reason="rebuilding $IMAGE: adding Apptainer"
    elif [ -z "${WITH_APPTAINER:-}" ] && [ -n "$(image_label "$IMAGE" "$LABEL_APPTAINER")" ]; then
        reason="rebuilding $IMAGE: removing Apptainer"
    elif [ "$(image_label "$IMAGE" "$LABEL_SHA")" != "$want_sha" ]; then
        reason="rebuilding $IMAGE: the Dockerfile changed"
    elif [ -n "$only_age" ]; then
        reason="rebuilding $IMAGE for a newer system (the one in it: $(age_text "$(days_since "$base")"))"
    else
        reason="rebuilding $IMAGE (--force)"
    fi
    step "$reason — this can take a few minutes"

    # A newer base makes docker build every step on it again, and with the same
    # one there is nothing newer to be had.
    if [ -n "${FORCE:-}" ]; then fetch=(--pull --no-cache)
    elif base_is_old "$base"; then fetch=(--pull)
    fi
    [ "${#fetch[@]}" -eq 0 ] || base=$(date +%s)
    old_id=$(image_id "$IMAGE")

    log=$(mktemp "${TMPDIR:-/tmp}/sandbox-build.XXXXXX")
    local args
    args=(
        ${fetch[@]+"${fetch[@]}"}
        --build-arg "UID=$(host_uid)"
        --build-arg "GID=$(host_gid)"
        --label "$LABEL_SHA=$want_sha"
        --label "$LABEL_UID=$(host_uid)"
        --label "$LABEL_VER=$INSTALLER_VERSION"
        --label "$LABEL_BASE=$base"
    )
    if [ -n "${WITH_APPTAINER:-}" ]; then
        args+=(--build-arg "WITH_APPTAINER=1" --label "$LABEL_APPTAINER=1")
    fi
    # Agent hooks (Codex pins its npm version) append here.
    if [ "${#BUILD_EXTRA_ARGS[@]}" -gt 0 ]; then args+=("${BUILD_EXTRA_ARGS[@]}"); fi
    args+=(-t "$IMAGE" "$SRC_DIR")

    set +e
    if [ -n "${QUIET:-}" ]; then
        docker build "${args[@]}" >"$log" 2>&1; rc=$?
    else
        docker build "${args[@]}" 2>&1 | tee "$log" >&2; rc=${PIPESTATUS[0]}
    fi
    set -e

    if [ "$rc" -ne 0 ] && [ -n "$only_age" ]; then
        refresh_failed "$log"
        return 0
    fi
    if [ "$rc" -ne 0 ]; then
        oops "docker build failed (exit $rc)"
        say ''
        say "$C_DIM--- last 20 lines of the build log ---$C_RESET"
        tail -n 20 "$log" >&2
        say "$C_DIM(full log: $log)$C_RESET"
        remedy \
            "Read the error above — it is usually a transient network failure" \
            "   while fetching packages, or a full disk." \
            "Re-run the installer to try again." \
            "If it persists, open an issue at $REPO_URL/issues with that log."
        exit 1
    fi
    rm -f "$log"
    ok "built $IMAGE"
    drop_replaced_image "$old_id"
}

# ---- volumes --------------------------------------------------------------

# Small root-capable image for chown/stat work inside volumes. Prefer the
# sandbox image we just built (already local, no extra pull); fall back to
# alpine only if it is missing.
helper_image() {
    if image_exists "$IMAGE"; then printf '%s' "$IMAGE"
    else printf 'alpine'
    fi
}

setup_volumes() {
    local helper vol
    helper=$(helper_image)
    for vol in $VOLUME_BASENAMES; do
        ensure_volume "$vol-$(sandbox_user)"
    done
    if [ -n "${NO_BUILD:-}" ] && ! image_exists "$IMAGE"; then
        info "skipping volume ownership check (no image to inspect with)"
        return 0
    fi
    for vol in $VOLUME_BASENAMES; do
        repair_volume_owner "$vol-$(sandbox_user)" "$helper"
    done
    # The launcher creates a profile's volume, but a UID that has changed
    # since strands those logins exactly as it strands the default one.
    for vol in $(profile_volumes); do
        repair_volume_owner "$vol" "$helper"
    done
}

# ---- network --------------------------------------------------------------

download() {
    if have curl; then curl -fsSL --max-time "${2:-10}" "$1" 2>/dev/null
    elif have wget; then wget -qO- --timeout="${2:-10}" "$1" 2>/dev/null
    else return 1
    fi
}

latest_version() { download "$RAW_BASE/VERSION" 5 | head -1 | tr -d ' \r\n'; }

# ---- runtimes -------------------------------------------------------------

# Which runtime this run is for. With no --runtime it is Docker, on every
# machine: the installer never picks Apptainer by itself.
wants_docker()    { case "${RUNTIME:-docker}" in docker|all) return 0 ;; *) return 1 ;; esac; }
wants_apptainer() { case "${RUNTIME:-docker}" in apptainer|all) return 0 ;; *) return 1 ;; esac; }

# ---- apptainer: presence, and what this machine's Apptainer can do --------

# APPTAINER_MIN (the oldest Apptainer a session can be run on),
# apptainer_version and singularity_version (the cheap test for "Apptainer
# is here": the command, and what it says it is) and host_arch are the
# launcher's as well, and are in src/lib/shared.sh.

# The machine's own name for what it is, for a message. host_arch is what
# the sandbox makes of it.
uname_m() { printf '%s' "${SANDBOX_FAKE_UNAME_M:-$(uname -m)}"; }

# After "Docker cannot be used": say that Apptainer is on this machine, and
# how to use it. Information, not a fallback: the caller exits with Docker's
# status all the same, and nothing is set up. A cheap test on purpose (the
# command, and its version): no container is started on an error path. With
# no Apptainer here it prints nothing at all, so the error is what it always
# was.
apptainer_hint() {
    local v
    [ "$(os_kind)" = linux ] || return 0
    if v=$(apptainer_version); then
        say ''
        if version_gt "$APPTAINER_MIN" "$v"; then
            say "Apptainer $v is installed on this machine, but the sandbox needs $APPTAINER_MIN or later,"
            say "so it cannot be used here instead."
            return 0
        fi
        say "Apptainer $v is installed on this machine. To use it instead:"
        say "  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash -s -- --runtime apptainer"
        say "and then start sessions with"
        say "  $LAUNCHER_NAME --sandbox-runtime=apptainer"
        say "or put \`export SANDBOX_RUNTIME=apptainer\` in your shell profile."
        say "It keeps its own logins and memory, separate from Docker's."
    elif v=$(singularity_version); then
        say ''
        say "SingularityCE is installed on this machine ($v). It is a different program"
        say "from Apptainer, and the sandbox does not support it, so it cannot be used"
        say "here instead."
    fi
    return 0
}

# The same the other way round: Apptainer was asked for and cannot be used,
# and Docker can.
docker_hint() {
    if wants_docker; then
        # --runtime all, and Docker has already passed its check.
        say ''
        say "Docker is usable on this machine: --runtime docker, or no --runtime at all,"
        say "sets it up without Apptainer."
        return 0
    fi
    have docker || return 0
    docker info >/dev/null 2>&1 || return 0
    say ''
    say "Docker is available on this machine, and the installer uses it when no"
    say "runtime is named:"
    say "  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash"
    return 0
}

# What can be told without starting a container. 0 = go on to the real test,
# 2 = not installed, 3 = installed and not usable. Never exits: callers decide.
apptainer_check() {
    local v
    if [ "$(os_kind)" != linux ]; then
        oops "The Apptainer runtime needs Linux."
        say ''
        say "Apptainer does not run on macOS. Leave --runtime out to set the sandbox up"
        say "with Docker here."
        return 2
    fi
    if ! v=$(apptainer_version); then
        # Asked first: SingularityCE may be here under either name.
        if v=$(singularity_version); then
            oops "SingularityCE was found here ($v), and it is not supported."
            say ''
            say "SingularityCE is a different program from Apptainer. The sandbox depends on"
            say "how Apptainer isolates a session, and none of that has been checked on it."
            remedy \
                "On a cluster, Apptainer may be a module:  module load apptainer" \
                "Otherwise ask an administrator to install Apptainer $APPTAINER_MIN or later:" \
                "   https://apptainer.org/docs/admin/latest/installation.html" \
                "Then re-run this installer with --runtime apptainer."
            return 2
        fi
        if ! have apptainer; then
            oops "Apptainer is not installed (no \`apptainer\` on PATH)."
            remedy \
                "On a cluster, it may be a module:  module load apptainer" \
                "Otherwise ask an administrator to install Apptainer $APPTAINER_MIN or later:" \
                "   https://apptainer.org/docs/admin/latest/installation.html" \
                "Then re-run this installer with --runtime apptainer."
            return 2
        fi
        oops "There is an \`apptainer\` on PATH, but \`apptainer --version\` fails."
        remedy "Check the installation with:  apptainer --version" \
               "Then re-run this installer with --runtime apptainer."
        return 3
    fi
    if version_gt "$APPTAINER_MIN" "$v"; then
        oops "Apptainer $v is too old: the sandbox needs $APPTAINER_MIN or later."
        say ''
        say "Older versions ignore one of the options a session is isolated with, and"
        say "apply its mounts in an order that can leave the project read-only."
        remedy \
            "On a cluster, a newer one may be a module:  module avail apptainer" \
            "Otherwise ask an administrator for Apptainer $APPTAINER_MIN or later." \
            "Then re-run this installer with --runtime apptainer."
        return 3
    fi
    if [ -z "$(host_arch)" ]; then
        oops "The Apptainer runtime is not available on this kind of machine ($(uname_m))."
        say ''
        say "A session's system-call filter exists for x86_64 and for arm64 only, and a"
        say "session is never started without it."
        return 3
    fi
    APPTAINER_FOUND=$v
    return 0
}

# Run apptainer with nothing of the caller's own APPTAINER* or SINGULARITY*
# environment. A module system on a cluster exports a bind list, a cache
# directory and more, and --containall does not keep those out.
apptainer_clean() {
    (
        # shellcheck disable=SC2046  # one name a word; they are variable names
        unset $(env | sed -n -e 's/^\(APPTAINER[A-Za-z0-9_]*\)=.*/\1/p' -e 's/^\(SINGULARITY[A-Za-z0-9_]*\)=.*/\1/p') _sandbox_no_such_variable
        if [ -n "${SANDBOX_BUILD_DIR:-}" ]; then
            APPTAINER_TMPDIR="$SANDBOX_BUILD_DIR/tmp"
            APPTAINER_CACHEDIR=$(apptainer_cache_dir)
            export APPTAINER_TMPDIR APPTAINER_CACHEDIR
        fi
        exec apptainer "$@"
    )
}

# The options every container gets, a session's and the installer's own,
# are APPTAINER_FLAGS, in src/lib/shared.sh.

# ---- apptainer: where things are kept -------------------------------------

# Everything the Apptainer runtime keeps: the images, the seccomp profiles
# and, in place of Docker's named volumes, a directory for each login.
apptainer_state_dir() { printf '%s/apptainer' "$(manifest_dir)"; }
apptainer_cache_dir() { printf '%s/agent-sandbox/apptainer' "${XDG_CACHE_HOME:-$HOME/.cache}"; }
def_path() { printf '%s/%s.def' "$SRC_DIR" "$AGENT"; }

# Where the image is (sif_path) and what it was built from, kept beside it
# as plain key=value (sidecar_get), are in src/lib/shared.sh.

sif_is_current() {
    [ -f "$(sif_path)" ] && [ "$(sidecar_get def_sha)" = "$1" ]
}

# The image that is there is what this release would build, whichever release
# built it. The launcher goes by this line: without it, it would call every
# image that a release left alone one of an older release.
sif_good_for_this() {
    local labels
    [ "$(sidecar_get installer_version)" != "$INSTALLER_VERSION" ] || return 0
    [ "$(sidecar_get good_for)" != "$INSTALLER_VERSION" ] || return 0
    labels=$(grep -v '^good_for=' "$(sif_path).labels" 2>/dev/null) || return 0
    printf '%s\ngood_for=%s\n' "$labels" "$INSTALLER_VERSION" | atomic_write "$(sif_path).labels" 644
}

# Apptainer inside the image, for --sandbox-apptainer under this runtime. The
# same rule as for the Docker image, and remembered apart from it: a flag
# wins, and without one the last install's choice for this runtime does.
resolve_nested() {
    case "${WITH_APPTAINER-}" in
        1) SIF_NESTED=1 ;;
        0) SIF_NESTED='' ;;
        *) SIF_NESTED=$(manifest_get_or apptainer_nested '') ;;
    esac
    [ "$SIF_NESTED" = 1 ] || SIF_NESTED=''
}

# The definition file as this install will write it. A definition file takes
# no build argument, so the optional Apptainer step is turned on by rewriting
# the one line that says it is off.
def_content() {
    local text
    if [ -z "${SIF_NESTED:-}" ]; then
        printf '%s' "$ASSET_DEF"
        return 0
    fi
    # With sed, and not ${ASSET_DEF/old/new}: bash 3.2 takes most of a minute
    # over a pattern substitution in a text this size.
    text=$(printf '%s\n' "$ASSET_DEF" | sed 's/^    export WITH_APPTAINER=""$/    export WITH_APPTAINER="1"/')
    [ "$text" != "$ASSET_DEF" ] || die "the definition file has no WITH_APPTAINER line to turn on (this installer is broken)"
    printf '%s' "$text"
}

# The image a definition file starts from, for the trial build: the download
# that makes is then one the real build needs anyway.
def_base_image() { printf '%s\n' "$ASSET_DEF" | sed -n 's/^From: //p' | head -1; }

# A directory nobody else can read. A login is a file in one of these, and
# unlike a Docker volume, which is root's, this is in the user's own home.
private_dir() {
    local dir=$1 mode
    if [ ! -d "$dir" ]; then
        mkdir -p "$dir" || die "cannot create $dir"
        chmod 700 "$dir" || die "cannot make $dir private"
        ok "created $dir"
        return 0
    fi
    mode=$(path_mode "$dir")
    if ! mode_private "$mode"; then
        chmod 700 "$dir" || die "cannot make $dir private"
        warn "$dir was open to other users (mode $mode); it is private again"
    fi
}

# The login profiles the launcher's --sandbox-profile has created under this
# runtime, as directory names, one per line. The same naming rule as
# profile_volumes, without the user: these are in the user's own home.
profile_dirs() {
    local state prefix dir name
    state=$(apptainer_state_dir)
    prefix="$AGENT-profile-"
    for dir in "$state/$prefix"*; do
        [ -d "$dir" ] || continue
        name=${dir##*/}
        name=${name#"$prefix"}
        profile_valid "$name" || continue
        printf '%s\n' "$prefix$name"
    done
}

__asset_ASSET_SECCOMP_AMD64() {
cat <<'__SANDBOX_ASSET_EOF__'
{
 "defaultAction": "SCMP_ACT_ERRNO",
 "architectures": [
  "SCMP_ARCH_X86_64",
  "SCMP_ARCH_X86",
  "SCMP_ARCH_X32"
 ],
 "syscalls": [
  {"names": [
    "accept", "accept4", "access", "adjtimex", "alarm", "bind", "brk", "cachestat", "capget",
    "capset", "chdir", "chmod", "chown", "chown32", "clock_adjtime", "clock_adjtime64",
    "clock_getres", "clock_getres_time64", "clock_gettime", "clock_gettime64",
    "clock_nanosleep", "clock_nanosleep_time64", "close", "close_range", "connect",
    "copy_file_range", "creat", "dup", "dup2", "dup3", "epoll_create", "epoll_create1",
    "epoll_ctl", "epoll_ctl_old", "epoll_pwait", "epoll_pwait2", "epoll_wait", "epoll_wait_old",
    "eventfd", "eventfd2", "execve", "execveat", "exit", "exit_group", "faccessat",
    "faccessat2", "fadvise64", "fadvise64_64", "fallocate", "fanotify_mark", "fchdir", "fchmod",
    "fchmodat", "fchmodat2", "fchown", "fchown32", "fchownat", "fcntl", "fcntl64", "fdatasync",
    "fgetxattr", "flistxattr", "flock", "fork", "fremovexattr", "fsetxattr", "fstat", "fstat64",
    "fstatat64", "fstatfs", "fstatfs64", "fsync", "ftruncate", "ftruncate64", "futex",
    "futex_requeue", "futex_time64", "futex_wait", "futex_waitv", "futex_wake", "futimesat",
    "getcpu", "getcwd", "getdents", "getdents64", "getegid", "getegid32", "geteuid",
    "geteuid32", "getgid", "getgid32", "getgroups", "getgroups32", "getitimer", "getpeername",
    "getpgid", "getpgrp", "getpid", "getppid", "getpriority", "getrandom", "getresgid",
    "getresgid32", "getresuid", "getresuid32", "getrlimit", "get_robust_list", "getrusage",
    "getsid", "getsockname", "getsockopt", "get_thread_area", "gettid", "gettimeofday",
    "getuid", "getuid32", "getxattr", "getxattrat", "inotify_add_watch", "inotify_init",
    "inotify_init1", "inotify_rm_watch", "io_cancel", "io_destroy", "io_getevents",
    "io_pgetevents", "io_pgetevents_time64", "ioprio_get", "ioprio_set", "io_setup",
    "io_submit", "ipc", "kill", "landlock_add_rule", "landlock_create_ruleset",
    "landlock_restrict_self", "lchown", "lchown32", "lgetxattr", "link", "linkat", "listen",
    "listmount", "listxattr", "listxattrat", "llistxattr", "_llseek", "lremovexattr", "lseek",
    "lsetxattr", "lstat", "lstat64", "madvise", "map_shadow_stack", "membarrier",
    "memfd_create", "memfd_secret", "mincore", "mkdir", "mkdirat", "mknod", "mknodat", "mlock",
    "mlock2", "mlockall", "mmap", "mmap2", "mprotect", "mq_getsetattr", "mq_notify", "mq_open",
    "mq_timedreceive", "mq_timedreceive_time64", "mq_timedsend", "mq_timedsend_time64",
    "mq_unlink", "mremap", "mseal", "msgctl", "msgget", "msgrcv", "msgsnd", "msync", "munlock",
    "munlockall", "munmap", "name_to_handle_at", "nanosleep", "newfstatat", "_newselect",
    "open", "openat", "openat2", "pause", "pidfd_open", "pidfd_send_signal", "pipe", "pipe2",
    "pkey_alloc", "pkey_free", "pkey_mprotect", "poll", "ppoll", "ppoll_time64", "prctl",
    "pread64", "preadv", "preadv2", "prlimit64", "process_mrelease", "pselect6",
    "pselect6_time64", "pwrite64", "pwritev", "pwritev2", "read", "readahead", "readlink",
    "readlinkat", "readv", "recv", "recvfrom", "recvmmsg", "recvmmsg_time64", "recvmsg",
    "remap_file_pages", "removexattr", "removexattrat", "rename", "renameat", "renameat2",
    "restart_syscall", "riscv_hwprobe", "rmdir", "rseq", "rt_sigaction", "rt_sigpending",
    "rt_sigprocmask", "rt_sigqueueinfo", "rt_sigreturn", "rt_sigsuspend", "rt_sigtimedwait",
    "rt_sigtimedwait_time64", "rt_tgsigqueueinfo", "sched_getaffinity", "sched_getattr",
    "sched_getparam", "sched_get_priority_max", "sched_get_priority_min", "sched_getscheduler",
    "sched_rr_get_interval", "sched_rr_get_interval_time64", "sched_setaffinity",
    "sched_setattr", "sched_setparam", "sched_setscheduler", "sched_yield", "select", "semctl",
    "semget", "semop", "semtimedop", "semtimedop_time64", "send", "sendfile", "sendfile64",
    "sendmmsg", "sendmsg", "sendto", "setfsgid", "setfsgid32", "setfsuid", "setfsuid32",
    "setgid", "setgid32", "setgroups", "setgroups32", "setitimer", "setpgid", "setpriority",
    "setregid", "setregid32", "setresgid", "setresgid32", "setresuid", "setresuid32",
    "setreuid", "setreuid32", "setrlimit", "set_robust_list", "setsid", "setsockopt",
    "set_thread_area", "set_tid_address", "setuid", "setuid32", "setxattr", "setxattrat",
    "shmat", "shmctl", "shmdt", "shmget", "shutdown", "sigaltstack", "signalfd", "signalfd4",
    "sigprocmask", "sigreturn", "socketcall", "socketpair", "splice", "stat", "stat64",
    "statfs", "statfs64", "statmount", "statx", "symlink", "symlinkat", "sync",
    "sync_file_range", "syncfs", "sysinfo", "tee", "tgkill", "time", "timer_create",
    "timer_delete", "timer_getoverrun", "timer_gettime", "timer_gettime64", "timer_settime",
    "timer_settime64", "timerfd_create", "timerfd_gettime", "timerfd_gettime64",
    "timerfd_settime", "timerfd_settime64", "times", "tkill", "truncate", "truncate64",
    "ugetrlimit", "umask", "uname", "unlink", "unlinkat", "uretprobe", "utime", "utimensat",
    "utimensat_time64", "utimes", "vfork", "vmsplice", "wait4", "waitid", "waitpid", "write",
    "writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "process_vm_readv", "process_vm_writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 3, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 7, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 9, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 10, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 13, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 14, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 15, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 17, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 22, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 24, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 26, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 27, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 28, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 29, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 30, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 31, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 32, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 33, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 35, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 36, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 39, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 41, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 42, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 43, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 44, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 45, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 0, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131072, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131080, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 4294967295, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "arch_prctl"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "modify_ldt"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "clone"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 2114060288, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1, "valueTwo": 1, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32, "valueTwo": 32, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 64, "valueTwo": 64, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 128, "valueTwo": 128, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 256, "valueTwo": 256, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 512, "valueTwo": 512, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1024, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2048, "valueTwo": 2048, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4096, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8192, "valueTwo": 8192, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16384, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32768, "valueTwo": 32768, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 65536, "valueTwo": 65536, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 131072, "valueTwo": 131072, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 262144, "valueTwo": 262144, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 524288, "valueTwo": 524288, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1048576, "valueTwo": 1048576, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2097152, "valueTwo": 2097152, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4194304, "valueTwo": 4194304, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8388608, "valueTwo": 8388608, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16777216, "valueTwo": 16777216, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 33554432, "valueTwo": 33554432, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 67108864, "valueTwo": 67108864, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 134217728, "valueTwo": 134217728, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 268435456, "valueTwo": 268435456, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 536870912, "valueTwo": 536870912, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1073741824, "valueTwo": 1073741824, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2147483648, "valueTwo": 2147483648, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 4, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 6, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 8, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 10, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 14, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "clone3"
   ],
   "action": "SCMP_ACT_TRACE"},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551614, "valueTwo": 22, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551608, "valueTwo": 24, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551584, "valueTwo": 32, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551552, "valueTwo": 64, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551488, "valueTwo": 128, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551360, "valueTwo": 256, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551104, "valueTwo": 512, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709550592, "valueTwo": 1024, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709549568, "valueTwo": 2048, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709547520, "valueTwo": 4096, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709543424, "valueTwo": 8192, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551104, "valueTwo": 16384, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16897, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16898, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16899, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16900, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16901, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16902, "op": "SCMP_CMP_GT"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}, {"index": 3, "value": 128, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16896, "op": "SCMP_CMP_EQ"}, {"index": 3, "value": 128, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16902, "op": "SCMP_CMP_EQ"}, {"index": 3, "value": 128, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "seccomp"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]}
 ]
}
__SANDBOX_ASSET_EOF__
}
ASSET_SECCOMP_AMD64=$(__asset_ASSET_SECCOMP_AMD64)
__asset_ASSET_SECCOMP_ARM64() {
cat <<'__SANDBOX_ASSET_EOF__'
{
 "defaultAction": "SCMP_ACT_ERRNO",
 "architectures": [
  "SCMP_ARCH_AARCH64",
  "SCMP_ARCH_ARM"
 ],
 "syscalls": [
  {"names": [
    "accept", "accept4", "access", "adjtimex", "alarm", "bind", "brk", "cachestat", "capget",
    "capset", "chdir", "chmod", "chown", "chown32", "clock_adjtime", "clock_adjtime64",
    "clock_getres", "clock_getres_time64", "clock_gettime", "clock_gettime64",
    "clock_nanosleep", "clock_nanosleep_time64", "close", "close_range", "connect",
    "copy_file_range", "creat", "dup", "dup2", "dup3", "epoll_create", "epoll_create1",
    "epoll_ctl", "epoll_ctl_old", "epoll_pwait", "epoll_pwait2", "epoll_wait", "epoll_wait_old",
    "eventfd", "eventfd2", "execve", "execveat", "exit", "exit_group", "faccessat",
    "faccessat2", "fadvise64", "fadvise64_64", "fallocate", "fanotify_mark", "fchdir", "fchmod",
    "fchmodat", "fchmodat2", "fchown", "fchown32", "fchownat", "fcntl", "fcntl64", "fdatasync",
    "fgetxattr", "flistxattr", "flock", "fork", "fremovexattr", "fsetxattr", "fstat", "fstat64",
    "fstatat64", "fstatfs", "fstatfs64", "fsync", "ftruncate", "ftruncate64", "futex",
    "futex_requeue", "futex_time64", "futex_wait", "futex_waitv", "futex_wake", "futimesat",
    "getcpu", "getcwd", "getdents", "getdents64", "getegid", "getegid32", "geteuid",
    "geteuid32", "getgid", "getgid32", "getgroups", "getgroups32", "getitimer", "getpeername",
    "getpgid", "getpgrp", "getpid", "getppid", "getpriority", "getrandom", "getresgid",
    "getresgid32", "getresuid", "getresuid32", "getrlimit", "get_robust_list", "getrusage",
    "getsid", "getsockname", "getsockopt", "get_thread_area", "gettid", "gettimeofday",
    "getuid", "getuid32", "getxattr", "getxattrat", "inotify_add_watch", "inotify_init",
    "inotify_init1", "inotify_rm_watch", "io_cancel", "io_destroy", "io_getevents",
    "io_pgetevents", "io_pgetevents_time64", "ioprio_get", "ioprio_set", "io_setup",
    "io_submit", "ipc", "kill", "landlock_add_rule", "landlock_create_ruleset",
    "landlock_restrict_self", "lchown", "lchown32", "lgetxattr", "link", "linkat", "listen",
    "listmount", "listxattr", "listxattrat", "llistxattr", "_llseek", "lremovexattr", "lseek",
    "lsetxattr", "lstat", "lstat64", "madvise", "map_shadow_stack", "membarrier",
    "memfd_create", "memfd_secret", "mincore", "mkdir", "mkdirat", "mknod", "mknodat", "mlock",
    "mlock2", "mlockall", "mmap", "mmap2", "mprotect", "mq_getsetattr", "mq_notify", "mq_open",
    "mq_timedreceive", "mq_timedreceive_time64", "mq_timedsend", "mq_timedsend_time64",
    "mq_unlink", "mremap", "mseal", "msgctl", "msgget", "msgrcv", "msgsnd", "msync", "munlock",
    "munlockall", "munmap", "name_to_handle_at", "nanosleep", "newfstatat", "_newselect",
    "open", "openat", "openat2", "pause", "pidfd_open", "pidfd_send_signal", "pipe", "pipe2",
    "pkey_alloc", "pkey_free", "pkey_mprotect", "poll", "ppoll", "ppoll_time64", "prctl",
    "pread64", "preadv", "preadv2", "prlimit64", "process_mrelease", "pselect6",
    "pselect6_time64", "pwrite64", "pwritev", "pwritev2", "read", "readahead", "readlink",
    "readlinkat", "readv", "recv", "recvfrom", "recvmmsg", "recvmmsg_time64", "recvmsg",
    "remap_file_pages", "removexattr", "removexattrat", "rename", "renameat", "renameat2",
    "restart_syscall", "riscv_hwprobe", "rmdir", "rseq", "rt_sigaction", "rt_sigpending",
    "rt_sigprocmask", "rt_sigqueueinfo", "rt_sigreturn", "rt_sigsuspend", "rt_sigtimedwait",
    "rt_sigtimedwait_time64", "rt_tgsigqueueinfo", "sched_getaffinity", "sched_getattr",
    "sched_getparam", "sched_get_priority_max", "sched_get_priority_min", "sched_getscheduler",
    "sched_rr_get_interval", "sched_rr_get_interval_time64", "sched_setaffinity",
    "sched_setattr", "sched_setparam", "sched_setscheduler", "sched_yield", "select", "semctl",
    "semget", "semop", "semtimedop", "semtimedop_time64", "send", "sendfile", "sendfile64",
    "sendmmsg", "sendmsg", "sendto", "setfsgid", "setfsgid32", "setfsuid", "setfsuid32",
    "setgid", "setgid32", "setgroups", "setgroups32", "setitimer", "setpgid", "setpriority",
    "setregid", "setregid32", "setresgid", "setresgid32", "setresuid", "setresuid32",
    "setreuid", "setreuid32", "setrlimit", "set_robust_list", "setsid", "setsockopt",
    "set_thread_area", "set_tid_address", "setuid", "setuid32", "setxattr", "setxattrat",
    "shmat", "shmctl", "shmdt", "shmget", "shutdown", "sigaltstack", "signalfd", "signalfd4",
    "sigprocmask", "sigreturn", "socketcall", "socketpair", "splice", "stat", "stat64",
    "statfs", "statfs64", "statmount", "statx", "symlink", "symlinkat", "sync",
    "sync_file_range", "syncfs", "sysinfo", "tee", "tgkill", "time", "timer_create",
    "timer_delete", "timer_getoverrun", "timer_gettime", "timer_gettime64", "timer_settime",
    "timer_settime64", "timerfd_create", "timerfd_gettime", "timerfd_gettime64",
    "timerfd_settime", "timerfd_settime64", "times", "tkill", "truncate", "truncate64",
    "ugetrlimit", "umask", "uname", "unlink", "unlinkat", "uretprobe", "utime", "utimensat",
    "utimensat_time64", "utimes", "vfork", "vmsplice", "wait4", "waitid", "waitpid", "write",
    "writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "process_vm_readv", "process_vm_writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 3, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 7, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 9, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 10, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 13, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 14, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 15, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 17, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 22, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 24, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 26, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 27, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 28, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 29, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 30, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 31, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 32, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 33, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 35, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 36, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 39, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 41, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 42, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 43, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 44, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 45, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 0, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131072, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131080, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 4294967295, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "arm_fadvise64_64", "arm_sync_file_range", "sync_file_range2", "breakpoint", "cacheflush",
    "set_tls"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "clone"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 2114060288, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1, "valueTwo": 1, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32, "valueTwo": 32, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 64, "valueTwo": 64, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 128, "valueTwo": 128, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 256, "valueTwo": 256, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 512, "valueTwo": 512, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1024, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2048, "valueTwo": 2048, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4096, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8192, "valueTwo": 8192, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16384, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32768, "valueTwo": 32768, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 65536, "valueTwo": 65536, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 131072, "valueTwo": 131072, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 262144, "valueTwo": 262144, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 524288, "valueTwo": 524288, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1048576, "valueTwo": 1048576, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2097152, "valueTwo": 2097152, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4194304, "valueTwo": 4194304, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8388608, "valueTwo": 8388608, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16777216, "valueTwo": 16777216, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 33554432, "valueTwo": 33554432, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 67108864, "valueTwo": 67108864, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 134217728, "valueTwo": 134217728, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 268435456, "valueTwo": 268435456, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 536870912, "valueTwo": 536870912, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1073741824, "valueTwo": 1073741824, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2147483648, "valueTwo": 2147483648, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 4, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 6, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 8, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 10, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 14, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "clone3"
   ],
   "action": "SCMP_ACT_TRACE"},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551614, "valueTwo": 22, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551608, "valueTwo": 24, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551584, "valueTwo": 32, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551552, "valueTwo": 64, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551488, "valueTwo": 128, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551360, "valueTwo": 256, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551104, "valueTwo": 512, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709550592, "valueTwo": 1024, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709549568, "valueTwo": 2048, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709547520, "valueTwo": 4096, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709543424, "valueTwo": 8192, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18446744073709551104, "valueTwo": 16384, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16897, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16898, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16899, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16900, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16901, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16902, "op": "SCMP_CMP_GT"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}, {"index": 3, "value": 128, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16896, "op": "SCMP_CMP_EQ"}, {"index": 3, "value": 128, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16902, "op": "SCMP_CMP_EQ"}, {"index": 3, "value": 128, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "seccomp"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]}
 ]
}
__SANDBOX_ASSET_EOF__
}
ASSET_SECCOMP_ARM64=$(__asset_ASSET_SECCOMP_ARM64)
__asset_ASSET_SECCOMP_NESTED_AMD64() {
cat <<'__SANDBOX_ASSET_EOF__'
{
 "defaultAction": "SCMP_ACT_ERRNO",
 "architectures": [
  "SCMP_ARCH_X86_64",
  "SCMP_ARCH_X86",
  "SCMP_ARCH_X32"
 ],
 "syscalls": [
  {"names": [
    "accept", "accept4", "access", "adjtimex", "alarm", "bind", "brk", "cachestat", "capget",
    "capset", "chdir", "chmod", "chown", "chown32", "clock_adjtime", "clock_adjtime64",
    "clock_getres", "clock_getres_time64", "clock_gettime", "clock_gettime64",
    "clock_nanosleep", "clock_nanosleep_time64", "close", "close_range", "connect",
    "copy_file_range", "creat", "dup", "dup2", "dup3", "epoll_create", "epoll_create1",
    "epoll_ctl", "epoll_ctl_old", "epoll_pwait", "epoll_pwait2", "epoll_wait", "epoll_wait_old",
    "eventfd", "eventfd2", "execve", "execveat", "exit", "exit_group", "faccessat",
    "faccessat2", "fadvise64", "fadvise64_64", "fallocate", "fanotify_mark", "fchdir", "fchmod",
    "fchmodat", "fchmodat2", "fchown", "fchown32", "fchownat", "fcntl", "fcntl64", "fdatasync",
    "fgetxattr", "flistxattr", "flock", "fork", "fremovexattr", "fsetxattr", "fstat", "fstat64",
    "fstatat64", "fstatfs", "fstatfs64", "fsync", "ftruncate", "ftruncate64", "futex",
    "futex_requeue", "futex_time64", "futex_wait", "futex_waitv", "futex_wake", "futimesat",
    "getcpu", "getcwd", "getdents", "getdents64", "getegid", "getegid32", "geteuid",
    "geteuid32", "getgid", "getgid32", "getgroups", "getgroups32", "getitimer", "getpeername",
    "getpgid", "getpgrp", "getpid", "getppid", "getpriority", "getrandom", "getresgid",
    "getresgid32", "getresuid", "getresuid32", "getrlimit", "get_robust_list", "getrusage",
    "getsid", "getsockname", "getsockopt", "get_thread_area", "gettid", "gettimeofday",
    "getuid", "getuid32", "getxattr", "getxattrat", "inotify_add_watch", "inotify_init",
    "inotify_init1", "inotify_rm_watch", "io_cancel", "io_destroy", "io_getevents",
    "io_pgetevents", "io_pgetevents_time64", "ioprio_get", "ioprio_set", "io_setup",
    "io_submit", "ipc", "kill", "landlock_add_rule", "landlock_create_ruleset",
    "landlock_restrict_self", "lchown", "lchown32", "lgetxattr", "link", "linkat", "listen",
    "listmount", "listxattr", "listxattrat", "llistxattr", "_llseek", "lremovexattr", "lseek",
    "lsetxattr", "lstat", "lstat64", "madvise", "map_shadow_stack", "membarrier",
    "memfd_create", "memfd_secret", "mincore", "mkdir", "mkdirat", "mknod", "mknodat", "mlock",
    "mlock2", "mlockall", "mmap", "mmap2", "mprotect", "mq_getsetattr", "mq_notify", "mq_open",
    "mq_timedreceive", "mq_timedreceive_time64", "mq_timedsend", "mq_timedsend_time64",
    "mq_unlink", "mremap", "mseal", "msgctl", "msgget", "msgrcv", "msgsnd", "msync", "munlock",
    "munlockall", "munmap", "name_to_handle_at", "nanosleep", "newfstatat", "_newselect",
    "open", "openat", "openat2", "pause", "pidfd_open", "pidfd_send_signal", "pipe", "pipe2",
    "pkey_alloc", "pkey_free", "pkey_mprotect", "poll", "ppoll", "ppoll_time64", "prctl",
    "pread64", "preadv", "preadv2", "prlimit64", "process_mrelease", "pselect6",
    "pselect6_time64", "pwrite64", "pwritev", "pwritev2", "read", "readahead", "readlink",
    "readlinkat", "readv", "recv", "recvfrom", "recvmmsg", "recvmmsg_time64", "recvmsg",
    "remap_file_pages", "removexattr", "removexattrat", "rename", "renameat", "renameat2",
    "restart_syscall", "riscv_hwprobe", "rmdir", "rseq", "rt_sigaction", "rt_sigpending",
    "rt_sigprocmask", "rt_sigqueueinfo", "rt_sigreturn", "rt_sigsuspend", "rt_sigtimedwait",
    "rt_sigtimedwait_time64", "rt_tgsigqueueinfo", "sched_getaffinity", "sched_getattr",
    "sched_getparam", "sched_get_priority_max", "sched_get_priority_min", "sched_getscheduler",
    "sched_rr_get_interval", "sched_rr_get_interval_time64", "sched_setaffinity",
    "sched_setattr", "sched_setparam", "sched_setscheduler", "sched_yield", "seccomp", "select",
    "semctl", "semget", "semop", "semtimedop", "semtimedop_time64", "send", "sendfile",
    "sendfile64", "sendmmsg", "sendmsg", "sendto", "setfsgid", "setfsgid32", "setfsuid",
    "setfsuid32", "setgid", "setgid32", "setgroups", "setgroups32", "setitimer", "setpgid",
    "setpriority", "setregid", "setregid32", "setresgid", "setresgid32", "setresuid",
    "setresuid32", "setreuid", "setreuid32", "setrlimit", "set_robust_list", "setsid",
    "setsockopt", "set_thread_area", "set_tid_address", "setuid", "setuid32", "setxattr",
    "setxattrat", "shmat", "shmctl", "shmdt", "shmget", "shutdown", "sigaltstack", "signalfd",
    "signalfd4", "sigprocmask", "sigreturn", "socketcall", "socketpair", "splice", "stat",
    "stat64", "statfs", "statfs64", "statmount", "statx", "symlink", "symlinkat", "sync",
    "sync_file_range", "syncfs", "sysinfo", "tee", "tgkill", "time", "timer_create",
    "timer_delete", "timer_getoverrun", "timer_gettime", "timer_gettime64", "timer_settime",
    "timer_settime64", "timerfd_create", "timerfd_gettime", "timerfd_gettime64",
    "timerfd_settime", "timerfd_settime64", "times", "tkill", "truncate", "truncate64",
    "ugetrlimit", "umask", "uname", "unlink", "unlinkat", "uretprobe", "utime", "utimensat",
    "utimensat_time64", "utimes", "vfork", "vmsplice", "wait4", "waitid", "waitpid", "write",
    "writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "process_vm_readv", "process_vm_writev", "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 3, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 7, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 9, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 10, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 13, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 14, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 15, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 17, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 22, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 24, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 26, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 27, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 28, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 29, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 30, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 31, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 32, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 33, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 35, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 36, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 39, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 41, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 42, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 43, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 44, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 45, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 0, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131072, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131080, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 4294967295, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "arch_prctl"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "modify_ldt"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "chroot", "clone", "clone3", "fsconfig", "fsmount", "fsopen", "fspick", "mount",
    "mount_setattr", "move_mount", "open_tree", "pivot_root", "setdomainname", "sethostname",
    "setns", "umount", "umount2", "unshare"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1, "valueTwo": 1, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32, "valueTwo": 32, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 64, "valueTwo": 64, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 128, "valueTwo": 128, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 256, "valueTwo": 256, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 512, "valueTwo": 512, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1024, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2048, "valueTwo": 2048, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4096, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8192, "valueTwo": 8192, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16384, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32768, "valueTwo": 32768, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 65536, "valueTwo": 65536, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 131072, "valueTwo": 131072, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 262144, "valueTwo": 262144, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 524288, "valueTwo": 524288, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1048576, "valueTwo": 1048576, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2097152, "valueTwo": 2097152, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4194304, "valueTwo": 4194304, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8388608, "valueTwo": 8388608, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16777216, "valueTwo": 16777216, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 33554432, "valueTwo": 33554432, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 67108864, "valueTwo": 67108864, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 134217728, "valueTwo": 134217728, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 268435456, "valueTwo": 268435456, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 536870912, "valueTwo": 536870912, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1073741824, "valueTwo": 1073741824, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2147483648, "valueTwo": 2147483648, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 4, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 6, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 8, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 10, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 14, "op": "SCMP_CMP_MASKED_EQ"}]}
 ]
}
__SANDBOX_ASSET_EOF__
}
ASSET_SECCOMP_NESTED_AMD64=$(__asset_ASSET_SECCOMP_NESTED_AMD64)
__asset_ASSET_SECCOMP_NESTED_ARM64() {
cat <<'__SANDBOX_ASSET_EOF__'
{
 "defaultAction": "SCMP_ACT_ERRNO",
 "architectures": [
  "SCMP_ARCH_AARCH64",
  "SCMP_ARCH_ARM"
 ],
 "syscalls": [
  {"names": [
    "accept", "accept4", "access", "adjtimex", "alarm", "bind", "brk", "cachestat", "capget",
    "capset", "chdir", "chmod", "chown", "chown32", "clock_adjtime", "clock_adjtime64",
    "clock_getres", "clock_getres_time64", "clock_gettime", "clock_gettime64",
    "clock_nanosleep", "clock_nanosleep_time64", "close", "close_range", "connect",
    "copy_file_range", "creat", "dup", "dup2", "dup3", "epoll_create", "epoll_create1",
    "epoll_ctl", "epoll_ctl_old", "epoll_pwait", "epoll_pwait2", "epoll_wait", "epoll_wait_old",
    "eventfd", "eventfd2", "execve", "execveat", "exit", "exit_group", "faccessat",
    "faccessat2", "fadvise64", "fadvise64_64", "fallocate", "fanotify_mark", "fchdir", "fchmod",
    "fchmodat", "fchmodat2", "fchown", "fchown32", "fchownat", "fcntl", "fcntl64", "fdatasync",
    "fgetxattr", "flistxattr", "flock", "fork", "fremovexattr", "fsetxattr", "fstat", "fstat64",
    "fstatat64", "fstatfs", "fstatfs64", "fsync", "ftruncate", "ftruncate64", "futex",
    "futex_requeue", "futex_time64", "futex_wait", "futex_waitv", "futex_wake", "futimesat",
    "getcpu", "getcwd", "getdents", "getdents64", "getegid", "getegid32", "geteuid",
    "geteuid32", "getgid", "getgid32", "getgroups", "getgroups32", "getitimer", "getpeername",
    "getpgid", "getpgrp", "getpid", "getppid", "getpriority", "getrandom", "getresgid",
    "getresgid32", "getresuid", "getresuid32", "getrlimit", "get_robust_list", "getrusage",
    "getsid", "getsockname", "getsockopt", "get_thread_area", "gettid", "gettimeofday",
    "getuid", "getuid32", "getxattr", "getxattrat", "inotify_add_watch", "inotify_init",
    "inotify_init1", "inotify_rm_watch", "io_cancel", "io_destroy", "io_getevents",
    "io_pgetevents", "io_pgetevents_time64", "ioprio_get", "ioprio_set", "io_setup",
    "io_submit", "ipc", "kill", "landlock_add_rule", "landlock_create_ruleset",
    "landlock_restrict_self", "lchown", "lchown32", "lgetxattr", "link", "linkat", "listen",
    "listmount", "listxattr", "listxattrat", "llistxattr", "_llseek", "lremovexattr", "lseek",
    "lsetxattr", "lstat", "lstat64", "madvise", "map_shadow_stack", "membarrier",
    "memfd_create", "memfd_secret", "mincore", "mkdir", "mkdirat", "mknod", "mknodat", "mlock",
    "mlock2", "mlockall", "mmap", "mmap2", "mprotect", "mq_getsetattr", "mq_notify", "mq_open",
    "mq_timedreceive", "mq_timedreceive_time64", "mq_timedsend", "mq_timedsend_time64",
    "mq_unlink", "mremap", "mseal", "msgctl", "msgget", "msgrcv", "msgsnd", "msync", "munlock",
    "munlockall", "munmap", "name_to_handle_at", "nanosleep", "newfstatat", "_newselect",
    "open", "openat", "openat2", "pause", "pidfd_open", "pidfd_send_signal", "pipe", "pipe2",
    "pkey_alloc", "pkey_free", "pkey_mprotect", "poll", "ppoll", "ppoll_time64", "prctl",
    "pread64", "preadv", "preadv2", "prlimit64", "process_mrelease", "pselect6",
    "pselect6_time64", "pwrite64", "pwritev", "pwritev2", "read", "readahead", "readlink",
    "readlinkat", "readv", "recv", "recvfrom", "recvmmsg", "recvmmsg_time64", "recvmsg",
    "remap_file_pages", "removexattr", "removexattrat", "rename", "renameat", "renameat2",
    "restart_syscall", "riscv_hwprobe", "rmdir", "rseq", "rt_sigaction", "rt_sigpending",
    "rt_sigprocmask", "rt_sigqueueinfo", "rt_sigreturn", "rt_sigsuspend", "rt_sigtimedwait",
    "rt_sigtimedwait_time64", "rt_tgsigqueueinfo", "sched_getaffinity", "sched_getattr",
    "sched_getparam", "sched_get_priority_max", "sched_get_priority_min", "sched_getscheduler",
    "sched_rr_get_interval", "sched_rr_get_interval_time64", "sched_setaffinity",
    "sched_setattr", "sched_setparam", "sched_setscheduler", "sched_yield", "seccomp", "select",
    "semctl", "semget", "semop", "semtimedop", "semtimedop_time64", "send", "sendfile",
    "sendfile64", "sendmmsg", "sendmsg", "sendto", "setfsgid", "setfsgid32", "setfsuid",
    "setfsuid32", "setgid", "setgid32", "setgroups", "setgroups32", "setitimer", "setpgid",
    "setpriority", "setregid", "setregid32", "setresgid", "setresgid32", "setresuid",
    "setresuid32", "setreuid", "setreuid32", "setrlimit", "set_robust_list", "setsid",
    "setsockopt", "set_thread_area", "set_tid_address", "setuid", "setuid32", "setxattr",
    "setxattrat", "shmat", "shmctl", "shmdt", "shmget", "shutdown", "sigaltstack", "signalfd",
    "signalfd4", "sigprocmask", "sigreturn", "socketcall", "socketpair", "splice", "stat",
    "stat64", "statfs", "statfs64", "statmount", "statx", "symlink", "symlinkat", "sync",
    "sync_file_range", "syncfs", "sysinfo", "tee", "tgkill", "time", "timer_create",
    "timer_delete", "timer_getoverrun", "timer_gettime", "timer_gettime64", "timer_settime",
    "timer_settime64", "timerfd_create", "timerfd_gettime", "timerfd_gettime64",
    "timerfd_settime", "timerfd_settime64", "times", "tkill", "truncate", "truncate64",
    "ugetrlimit", "umask", "uname", "unlink", "unlinkat", "uretprobe", "utime", "utimensat",
    "utimensat_time64", "utimes", "vfork", "vmsplice", "wait4", "waitid", "waitpid", "write",
    "writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "process_vm_readv", "process_vm_writev", "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 3, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 7, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 9, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 10, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 13, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 14, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 15, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 17, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 22, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 24, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 26, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 27, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 28, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 29, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 30, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 31, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 32, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 33, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 35, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 36, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 39, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 41, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 42, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 43, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 44, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 45, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 0, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131072, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131080, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 4294967295, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "arm_fadvise64_64", "arm_sync_file_range", "sync_file_range2", "breakpoint", "cacheflush",
    "set_tls"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "chroot", "clone", "clone3", "fsconfig", "fsmount", "fsopen", "fspick", "mount",
    "mount_setattr", "move_mount", "open_tree", "pivot_root", "setdomainname", "sethostname",
    "setns", "umount", "umount2", "unshare"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1, "valueTwo": 1, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32, "valueTwo": 32, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 64, "valueTwo": 64, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 128, "valueTwo": 128, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 256, "valueTwo": 256, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 512, "valueTwo": 512, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1024, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2048, "valueTwo": 2048, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4096, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8192, "valueTwo": 8192, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16384, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 32768, "valueTwo": 32768, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 65536, "valueTwo": 65536, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 131072, "valueTwo": 131072, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 262144, "valueTwo": 262144, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 524288, "valueTwo": 524288, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1048576, "valueTwo": 1048576, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2097152, "valueTwo": 2097152, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 4194304, "valueTwo": 4194304, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 8388608, "valueTwo": 8388608, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 16777216, "valueTwo": 16777216, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 33554432, "valueTwo": 33554432, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 67108864, "valueTwo": 67108864, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 134217728, "valueTwo": 134217728, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 268435456, "valueTwo": 268435456, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 536870912, "valueTwo": 536870912, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 1073741824, "valueTwo": 1073741824, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 2147483648, "valueTwo": 2147483648, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 4, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 6, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 8, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 10, "op": "SCMP_CMP_MASKED_EQ"}]},
  {"names": [
    "ioctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 1, "value": 14, "valueTwo": 14, "op": "SCMP_CMP_MASKED_EQ"}]}
 ]
}
__SANDBOX_ASSET_EOF__
}
ASSET_SECCOMP_NESTED_ARM64=$(__asset_ASSET_SECCOMP_NESTED_ARM64)

# A session's system-call filter: Docker's default profile, in the form
# Apptainer reads (tools/gen-seccomp.sh). $1 is amd64 or arm64; $2 is
# `session`, or `nested` for the one --sandbox-apptainer swaps in.
seccomp_asset() {
    case "$1-$2" in
        amd64-session) printf '%s\n' "$ASSET_SECCOMP_AMD64" ;;
        arm64-session) printf '%s\n' "$ASSET_SECCOMP_ARM64" ;;
        amd64-nested)  printf '%s\n' "$ASSET_SECCOMP_NESTED_AMD64" ;;
        arm64-nested)  printf '%s\n' "$ASSET_SECCOMP_NESTED_ARM64" ;;
        *) die "no seccomp profile for $1 ($2)" ;;
    esac
}

seccomp_path() {
    case "$2" in
        nested) printf '%s/seccomp-nested-%s.json' "$(apptainer_state_dir)" "$1" ;;
        *)      printf '%s/seccomp-%s.json' "$(apptainer_state_dir)" "$1" ;;
    esac
}

# Apptainer reads the profile from a file on the host, before the container
# exists, so it cannot be in the image. It is written here, and whenever it
# is not the one this installer carries.
install_seccomp() {
    local arch=$1 kind file want
    for kind in session nested; do
        file=$(seccomp_path "$arch" "$kind")
        want=$(seccomp_asset "$arch" "$kind" | sha256_stdin)
        [ "$(sha256_file "$file")" != "$want" ] || continue
        seccomp_asset "$arch" "$kind" | atomic_write "$file" 644
        ok "wrote $file"
    done
}

# ---- apptainer: a place to build ------------------------------------------

# One directory per user and agent, with a name that can be predicted: it is
# the lock that keeps two installs from building at once, it is where
# Apptainer unpacks the image it is making, and after a build that was
# killed it is the one place to look for what was left behind.
#
# In /tmp unless SANDBOX_APPTAINER_TMPDIR says otherwise, and never in the
# home directory: a build under fakeroot fails on NFS, Lustre and GPFS.
build_dir_path() {
    printf '%s/agent-sandbox-build-%s-%s' "${SANDBOX_APPTAINER_TMPDIR:-/tmp}" "$(id -u)" "$AGENT"
}

build_dir_wipe() {
    local dir=$1
    chmod -R u+rwX "$dir" 2>/dev/null || true
    rm -rf "$dir" 2>/dev/null || true
    [ -e "$dir" ] || return 0
    warn "could not remove $dir"
    info "A build that was cut short leaves files there that belong to your"
    info "subordinate user IDs, which only a container can delete:"
    info "  apptainer exec --fakeroot --bind '$dir:/leftover' docker://busybox rm -rf /leftover/tmp"
    info "  rm -rf '$dir'"
    return 1
}

build_begin() {
    local base dir pid space
    [ -z "${SANDBOX_BUILD_DIR:-}" ] || return 0
    base=${SANDBOX_APPTAINER_TMPDIR:-/tmp}
    dir=$(build_dir_path)
    { [ -d "$base" ] && [ -w "$base" ]; } || die "cannot build in $base: not a writable directory (SANDBOX_APPTAINER_TMPDIR names another)"
    # --bind, which gives the build's steps a /tmp of their own below, splits
    # its value at a colon and a comma. Said before anything is made: the
    # directory is the lock, and one refused after it was made would be left
    # behind with nobody holding it.
    case "$dir" in
        *[,:]*) die "cannot build in $dir: Apptainer cannot be given a path with a comma or a colon in it (SANDBOX_APPTAINER_TMPDIR names another local directory)" ;;
    esac
    if ! mkdir -m 700 "$dir" 2>/dev/null; then
        # Somebody else's file at a name anybody could have guessed is not
        # something to build in. Asked in one question (own_dir): between
        # two, the answer can be changed.
        own_dir "$dir" \
            || die "$dir exists and is not a directory of yours; remove it, or point SANDBOX_APPTAINER_TMPDIR at another local directory"
        pid=$(cat "$dir/pid" 2>/dev/null || printf '')
        case "$pid" in ''|*[!0-9]*) pid='' ;; esac
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            oops "Another install of the $AGENT_NAME sandbox is building an image (process $pid)."
            say "Wait for it, or if that is wrong remove $dir and run this again."
            exit 1
        fi
        info "clearing what an earlier build left in $dir"
        build_dir_wipe "$dir" || exit 1
        mkdir -m 700 "$dir" || die "cannot create $dir"
    fi
    printf '%s\n' "$$" > "$dir/pid"
    mkdir "$dir/tmp" || die "cannot create $dir/tmp"
    # What the build's own steps have as /tmp and /var/tmp. Under Docker a
    # RUN step's /tmp is the build container's. `apptainer build` gives %post
    # the host's, and the steps download to fixed names there and run them
    # (/tmp/rustup-init.sh, /tmp/claude-install.sh): on a machine others
    # share, two builds collide on those names, anybody can stop every build
    # by making them first, and where the kernel does not protect a file in
    # a sticky directory, whoever made one can change what is run as the
    # user who is building.
    mkdir "$dir/post" "$dir/post/tmp" "$dir/post/var-tmp" || die "cannot create $dir/post"
    BUILD_BINDS=(--bind "$dir/post/tmp:/tmp" --bind "$dir/post/var-tmp:/var/tmp")
    SANDBOX_BUILD_DIR=$dir
    trap 'build_end' EXIT

    space=$(free_space_gb "$base")
    if [ -n "$space" ] && [ "$space" -lt 4 ] 2>/dev/null; then
        warn "only ${space}GB free in $base — an image is unpacked there while it is built, about 3GB (SANDBOX_APPTAINER_TMPDIR names another local directory)"
    fi
}

# Also the EXIT trap, so that a build that fails or is interrupted gives the
# lock back and takes its half-made image with it.
build_end() {
    [ -n "${SANDBOX_BUILD_DIR:-}" ] || return 0
    [ -z "${SIF_NEW:-}" ] || rm -f "$SIF_NEW"
    SIF_NEW=''
    build_dir_wipe "$SANDBOX_BUILD_DIR" || true
    SANDBOX_BUILD_DIR=''
    trap - EXIT
}

# ---- apptainer: can this machine build, and are the protections on? -------

proc_sys() { cat "${SANDBOX_FAKE_PROC_SYS:-/proc/sys}/$1" 2>/dev/null || printf ''; }

# Read the machine, to explain a failure that has already happened. Never to
# predict one: only a real attempt says whether something works here. Prints
# the cause and what would change it, and succeeds, when it finds one.
explain_userns() {
    local f profile=''
    if [ "$(proc_sys user/max_user_namespaces)" = 0 ]; then
        say ''
        say "Unprivileged user namespaces are turned off on this machine"
        say "(user.max_user_namespaces is 0). Apptainer builds an image inside one."
        remedy \
            "Ask an administrator to allow them:  sysctl -w user.max_user_namespaces=15000" \
            "Then re-run this installer with --runtime apptainer."
        return 0
    fi
    if [ "$(proc_sys kernel/unprivileged_userns_clone)" = 0 ]; then
        say ''
        say "Unprivileged user namespaces are turned off on this machine"
        say "(kernel.unprivileged_userns_clone is 0). Apptainer builds an image inside one."
        remedy \
            "Ask an administrator to allow them:  sysctl -w kernel.unprivileged_userns_clone=1" \
            "Then re-run this installer with --runtime apptainer."
        return 0
    fi
    if [ "$(proc_sys kernel/apparmor_restrict_unprivileged_userns)" = 1 ]; then
        for f in "${SANDBOX_FAKE_APPARMOR_D:-/etc/apparmor.d}"/*[Aa]pptainer*; do
            [ ! -e "$f" ] || profile=1
        done
        if [ -z "$profile" ]; then
            say ''
            say "This system lets a program create a user namespace only if an AppArmor"
            say "profile allows it (kernel.apparmor_restrict_unprivileged_userns is 1), and"
            say "there is no profile for Apptainer in /etc/apparmor.d. Apptainer builds and"
            say "runs its containers inside one. Ubuntu's own \`apptainer\` package, on"
            say "Ubuntu 23.10 and later, is installed without that profile."
            remedy \
                "Install Apptainer from the Apptainer project's own packages, which include" \
                "   the profile, where they are available for your release:" \
                "   https://apptainer.org/docs/admin/latest/installation.html" \
                "Or ask an administrator to load an AppArmor profile that allows Apptainer" \
                "   to create user namespaces." \
                "Then re-run this installer with --runtime apptainer."
            return 0
        fi
    fi
    return 1
}

# The last lines of what apptainer itself said, for a failure nothing here
# can explain better.
apptainer_said() {
    say ''
    say "$C_DIM--- what apptainer said ---$C_RESET"
    printf '%s\n' "$1" | grep -v '^[[:space:]]*$' | tail -n "${2:-8}" >&2
}

# Leave, having set up nothing: installed, and not usable.
apptainer_refuse() {
    docker_hint
    exit 11
}

# A two-line definition, built with the command the real build will use.
# Whether a machine can build an image is decided by building one.
trial_build() {
    local out=$1 def="$SANDBOX_BUILD_DIR/trial.def"
    {
        printf '# sandbox trial build: can this account build an image here?\n'
        printf 'Bootstrap: docker\nFrom: %s\n\n%%post\n    true\n' "$(def_base_image)"
    } > "$def"
    apptainer_clean build --fakeroot --ignore-fakeroot-command "${BUILD_BINDS[@]}" "$out" "$def" > "$SANDBOX_BUILD_DIR/trial.log" 2>&1
}

# What a container says about itself (apptainer_probe_script), and one
# answer out of it (probe_field), are in src/lib/shared.sh.

# A container could not be started under a session's options, or did not
# report. Find which option this Apptainer will not take, by starting one
# with each in turn, and say so. Only ever reached on a failure.
explain_no_container() {
    local sif=$1 profile=$2 said=$3 e
    if ! e=$(apptainer_clean exec "${APPTAINER_FLAGS[@]}" "$sif" true 2>&1); then
        if [ "$sif" = "$(sif_path)" ]; then
            # The image that is installed was the one asked, since its record
            # says it is current. Whether it is the file or the machine that
            # no longer works, this cannot tell: a build of a new one can.
            oops "No container starts from the image that is installed here: $sif"
            # Not through `say`, which --quiet shuts: the way out is the
            # message. And not --force, which also puts every file back as
            # it shipped, Codex's settings among them.
            warn_more ''
            warn_more "This machine is checked with that image, since it is the one sessions"
            warn_more "would run, and Apptainer could not start a container from it. If the"
            warn_more "file is damaged, remove it and run this again: a new one is built, and"
            warn_more "the machine is checked with that. If it is the machine, that run says"
            warn_more "what is wrong with it."
            warn_more "  rm $sif"
            warn_more "  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash -s -- --runtime apptainer"
            apptainer_said "$e"
            apptainer_refuse
        fi
        oops "Apptainer is installed but cannot start a container on this machine."
        explain_userns || apptainer_said "$e"
    elif ! e=$(apptainer_clean exec "${APPTAINER_FLAGS[@]}" --net --network=none "$sif" true 2>&1); then
        oops "This machine's Apptainer will not start a container without a network."
        say ''
        say "A sandbox session is started with --net --network=none: it has no network"
        say "of its own, and reaches the internet through a proxy that refuses this"
        say "machine's own addresses. Without that option it would share the host's"
        say "network, so a session is never started without it."
        apptainer_said "$e"
    elif ! e=$(apptainer_clean exec "${APPTAINER_FLAGS[@]}" --net --network=none --security "seccomp:$profile" "$sif" true 2>&1); then
        oops "This machine's Apptainer will not apply a system-call filter."
        say ''
        say "A sandbox session is started with --security seccomp:, which keeps it from"
        say "creating namespaces and mounting filesystems, as Docker's default filter"
        say "does. Apptainer has to be built with seccomp support for that, and a"
        say "session is never started without it."
        apptainer_said "$e"
    else
        oops "A test container started on this machine but did not report back."
        apptainer_said "$said"
    fi
    apptainer_refuse
}

# The worst outcome for a sandbox is a session that runs with a protection
# quietly missing. So before anything is installed, a container is started
# under a session's own options and asked, from inside: is the system-call
# filter on, is it without privileges, is it off the network? A machine that
# fails one is refused, by what it does and not by what kind it is.
protections_check() {
    local sif=$1 profile=$2 out v own
    if ! out=$(apptainer_clean exec "${APPTAINER_FLAGS[@]}" --net --network=none \
                --security "seccomp:$profile" "$sif" sh -c "$(apptainer_probe_script)" 2>&1); then
        explain_no_container "$sif" "$profile" "$out"
    fi
    case "$out" in *sandbox-probe*) ;; *) explain_no_container "$sif" "$profile" "$out" ;; esac

    v=$(probe_field "$out" seccomp)
    if [ "$v" != 2 ]; then
        oops "A container on this machine runs without the system-call filter (Seccomp: ${v:-unknown}, expected 2)."
        say ''
        say "Apptainer accepted the filter and the container is not under it. The filter"
        say "is what keeps a session from creating namespaces and mounting filesystems."
        protections_refuse
    fi
    v=$(probe_field "$out" nonewprivs)
    if [ "$v" != 1 ]; then
        oops "A container on this machine can gain privileges (NoNewPrivs: ${v:-unknown}, expected 1)."
        say ''
        say "A session must not be able to become another user through a setuid program."
        protections_refuse
    fi
    v=$(probe_field "$out" capeff)
    case "$v" in
        ''|*[!0]*)
            oops "A container on this machine holds capabilities (CapEff: ${v:-unknown}, expected none)."
            say ''
            say "A session is meant to run with no privileges beyond your own user's."
            protections_refuse ;;
    esac
    # A process namespace and an IPC namespace of its own. --containall asks
    # for both, and a site's apptainer.conf can say no to either: Apptainer
    # then warns and starts the container in the host's. One that could not
    # be read is no answer, and no answer is not a pass.
    own=$(readlink /proc/self/ns/pid 2>/dev/null) || own=''
    if [ -n "$own" ]; then
        v=$(probe_field "$out" pidns)
        if [ -z "$v" ] || [ "$v" = "$own" ]; then
            oops "A container on this machine is not given a process namespace of its own."
            say ''
            say "A session would see every process you have on this machine and could signal"
            say "them. Apptainer was asked for one, and this installation does not give it:"
            say "its configuration decides that (\`allow pid ns = no\` in apptainer.conf, which"
            say "only an administrator can change), and no option overrides it."
            protections_refuse
        fi
        own=$(readlink /proc/self/ns/ipc 2>/dev/null) || own=''
        v=$(probe_field "$out" ipcns)
        if [ -z "$v" ] || [ "$v" = "$own" ]; then
            oops "A container on this machine is not given an IPC namespace of its own."
            say ''
            say "A session would share memory segments and message queues with your other"
            say "programs on this machine. Apptainer was asked for one, and this installation"
            say "does not give it: its configuration decides that (\`allow ipc ns = no\` in"
            say "apptainer.conf, which only an administrator can change)."
            protections_refuse
        fi
    fi
    # Off the network: nothing connects, and there is no route but loopback's.
    # Not "no interface but lo": where a tunnel module is loaded (sit, ipip,
    # ip_gre, ip6_tunnel), the kernel puts its idle device into every new
    # network namespace, down and with no address, and a machine refused for
    # that leaves its user nothing to do about it. A count that is
    # missing from the answer is no answer, and no answer is not a pass. (A
    # route list the container could not read counts as empty: it is the
    # connection that was tried, above all, that says there is no way out.)
    v=$(probe_field "$out" interfaces)
    if [ "$(probe_field "$out" route)" != none ] || [ "$(probe_field "$out" v4routes)" != 0 ] \
        || [ "$(probe_field "$out" v6routes)" != 0 ]; then
        oops "A container on this machine has a network of its own although it was started without one (interfaces: ${v:-unknown})."
        say ''
        say "A session is meant to reach the internet only through the sandbox's proxy,"
        say "which refuses this machine's own addresses."
        protections_refuse
    fi
}

protections_refuse() {
    say ''
    say "The sandbox is not set up on a machine where it cannot keep that promise."
    say "Nothing was installed."
    apptainer_refuse
}

# The real test of "Apptainer is usable here", after the cheap one. It needs
# an image to start a container from: the one already installed when that is
# current, and otherwise a trial image, which is also the answer to "can this
# account build one". Everything it makes is in the build directory.
apptainer_preflight() {
    local profile sif why
    if [ -n "${NO_BUILD:-}" ]; then return 0; fi
    step "Checking what Apptainer ${APPTAINER_FOUND:-} can do on this machine"
    build_begin
    profile="$SANDBOX_BUILD_DIR/seccomp.json"
    seccomp_asset "$(host_arch)" session > "$profile"

    sif=$(sif_path)
    if [ -n "${FORCE:-}" ] || ! sif_is_current "$(asset_sha "$DEF_TEXT")"; then
        sif="$SANDBOX_BUILD_DIR/trial.sif"
        if ! trial_build "$sif"; then
            # Why, where the machine says why. Where it does not, nothing is
            # guessed: the trial build is also the first fetch of the base
            # image, and a registry that cannot be reached fails here just as
            # an account that cannot build does.
            # (The x keeps the blank line the explanation ends with.)
            if why=$(explain_userns 2>&1 && printf x); then
                oops "Apptainer is installed, but this account cannot build an image with it."
                printf '%s' "${why%x}" >&2
            else
                oops "Apptainer is installed, but a trial build of an image failed here."
                say ''
                say "A trial build of a two-line image failed. Images are built on the machine"
                say "that runs them, so the sandbox cannot be set up here until one builds."
                say "The build fetches its base image first and unpacks it under"
                say "${SANDBOX_APPTAINER_TMPDIR:-/tmp} (SANDBOX_APPTAINER_TMPDIR names another local"
                say "directory): what apptainer said below tells which of those it was."
                apptainer_said "$(cat "$SANDBOX_BUILD_DIR/trial.log" 2>/dev/null)" 10
            fi
            apptainer_refuse
        fi
        ok "this account can build an image"
    fi
    protections_check "$sif" "$profile"
    # Not a refusal: a launch whose output is redirected does without it.
    if ! have script; then
        warn "\`script\` is not installed (util-linux; the package is bsdutils on Debian and Ubuntu, util-linux-script on Fedora) — a session under Apptainer cannot be started at a terminal without it"
    fi
    ok "a container gets the system-call filter, no privileges and no network of its own"
}

# ---- apptainer: the image, and where logins are kept ----------------------

# The same for an Apptainer image, of which there is half a new one.
sif_refresh_failed() {
    rm -f "$SIF_NEW"; SIF_NEW=''
    refresh_failed "$1"
}

apptainer_build_image() {
    local sif def want reason log rc out only_age=''
    sif=$(sif_path); def=$(def_path)
    want=$(sha256_file "$def")

    if [ -n "${NO_BUILD:-}" ]; then
        warn "--no-build given; skipping apptainer build"
        return 0
    fi
    if [ -z "${FORCE:-}" ] && sif_is_current "$want"; then
        sif_good_for_this
        if ! base_is_old "$(sidecar_get base_fetched)"; then
            info "image $sif is up to date"
            return 0
        fi
        only_age=1
    fi

    if [ ! -f "$sif" ]; then
        reason="building $sif for the first time"
    elif [ -n "${SIF_NESTED:-}" ] && [ -z "$(sidecar_get apptainer)" ]; then
        reason="rebuilding $sif: adding Apptainer"
    elif [ -z "${SIF_NESTED:-}" ] && [ -n "$(sidecar_get apptainer)" ]; then
        reason="rebuilding $sif: removing Apptainer"
    elif [ "$(sidecar_get def_sha)" != "$want" ]; then
        reason="rebuilding $sif: the definition file changed"
    elif [ -n "$only_age" ]; then
        reason="rebuilding $sif for a newer system (the one in it: $(age_text "$(days_since "$(sidecar_get base_fetched)")"))"
    else
        reason="rebuilding $sif (--force)"
    fi
    step "$reason — this can take a few minutes"

    build_begin
    # Into a file of its own, and moved into place when it has been seen to
    # work: a session that is running has the old image mounted.
    rm -f "$sif".new.*
    SIF_NEW="$sif.new.$$"
    log=$(mktemp "${TMPDIR:-/tmp}/sandbox-build.XXXXXX")

    set +e
    if [ -n "${QUIET:-}" ]; then
        apptainer_clean build --fakeroot --ignore-fakeroot-command "${BUILD_BINDS[@]}" "$SIF_NEW" "$def" >"$log" 2>&1; rc=$?
    else
        apptainer_clean build --fakeroot --ignore-fakeroot-command "${BUILD_BINDS[@]}" "$SIF_NEW" "$def" 2>&1 | tee "$log" >&2; rc=${PIPESTATUS[0]}
    fi
    set -e

    if [ "$rc" -ne 0 ] && [ -n "$only_age" ]; then
        sif_refresh_failed "$log"
        return 0
    fi
    if [ "$rc" -ne 0 ]; then
        oops "apptainer build failed (exit $rc)"
        say ''
        say "$C_DIM--- last 20 lines of the build log ---$C_RESET"
        tail -n 20 "$log" >&2
        say "$C_DIM(full log: $log)$C_RESET"
        remedy \
            "Read the error above — it is usually a transient network failure" \
            "   while fetching packages, or a full disk." \
            "Re-run the installer to try again." \
            "If it persists, open an issue at $REPO_URL/issues with that log."
        exit 1
    fi

    # A build's exit status has been seen to be 0 for an image with nothing
    # in it. Run something from the image before it replaces a good one.
    # shellcheck disable=SC2086  # a command and its argument
    if ! out=$(apptainer_clean exec "${APPTAINER_FLAGS[@]}" "$SIF_NEW" $SIF_SELFTEST 2>&1); then
        if [ -n "$only_age" ]; then sif_refresh_failed "$log"; return 0; fi
        oops "The image was built, but \`$SIF_SELFTEST\` does not run from it."
        apptainer_said "$out"
        say "$C_DIM(full build log: $log)$C_RESET"
        say "The image that was already installed, if there was one, is untouched."
        exit 1
    fi
    if [ -n "${SIF_NESTED:-}" ] && ! out=$(apptainer_clean exec "${APPTAINER_FLAGS[@]}" "$SIF_NEW" apptainer --version 2>&1); then
        if [ -n "$only_age" ]; then sif_refresh_failed "$log"; return 0; fi
        oops "The image was built with --with-apptainer, but Apptainer does not run from it."
        apptainer_said "$out"
        say "$C_DIM(full build log: $log)$C_RESET"
        exit 1
    fi

    chmod 644 "$SIF_NEW" || die "cannot set the mode of $SIF_NEW"
    mv -f "$SIF_NEW" "$sif" || die "cannot install $sif"
    SIF_NEW=''
    atomic_write "$sif.labels" 644 <<EOF
def_sha=$want
installer_version=$INSTALLER_VERSION
apptainer=${SIF_NESTED:-}
built_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
base_fetched=$(date +%s)
EOF
    rm -f "$log"
    ok "built $sif"
}

apptainer_setup() {
    local state name
    state=$(apptainer_state_dir)
    private_dir "$state"
    for name in $VOLUME_BASENAMES $STORE_BASENAMES; do private_dir "$state/$name"; done
    # The launcher makes a profile's directory; the mode is checked here too.
    for name in $(profile_dirs); do private_dir "$state/$name"; done
    install_seccomp "$(host_arch)"
    apptainer_build_image
    build_end
    agent_apptainer_post_build
}

# A run for Apptainer alone leaves Docker's half as it found it: a run sets
# up only the runtime it was asked for. It still says "upgrading from" and
# "is at", which is true of the launcher and the manifest and not of Docker's
# Dockerfile and image. So where there is a Docker half, and what was last
# installed of it is not this release's, that is said, with the command that
# upgrades it. By the manifest's own record of the Dockerfile it wrote: one
# the user has edited since is still this release's.
docker_half_note() {
    wants_docker && return 0
    manifest_has_runtime docker || return 0
    [ "$(manifest_get_or dockerfile_sha '')" != "$(asset_sha "$ASSET_DOCKERFILE")" ] || return 0
    say "  Docker's half of it was not touched: its Dockerfile and image are an earlier release's."
    say "  To bring that up to v$INSTALLER_VERSION too:  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash"
}

# The same the other way round. A run that names no runtime is for Docker,
# also on an install that was Apptainer's alone: Docker is then set up from
# nothing and the run closes as an upgrade. This says that Docker is new
# here, and that the Apptainer image was not touched when it is an earlier
# release's. HAD_DOCKER and HAD_APPTAINER are what the manifest named before
# this run.
apptainer_half_note() {
    local def want
    wants_docker || return 0
    ! wants_apptainer || return 0
    [ -n "${HAD_APPTAINER:-}" ] || return 0
    if [ -z "${HAD_DOCKER:-}" ]; then
        say "  Docker is set up here now as well: an install that names no runtime is for Docker."
        say "  It has logins of its own. What was set up for Apptainer is as it was."
    fi
    # By what Apptainer's own half was built with, which the manifest
    # carries over: --with-apptainer on this run is Docker's.
    def=$(manifest_get_or def_sha '')
    want=$(SIF_NESTED=$(manifest_get_or apptainer_nested ''); [ "$SIF_NESTED" = 1 ] || SIF_NESTED=''; asset_sha "$(def_content)")
    [ "$def" != "$want" ] || return 0
    say "  Apptainer's half of it was not touched: its definition file and image are an earlier release's."
    say "  To bring that up to v$INSTALLER_VERSION too:  curl -fsSL $RAW_BASE/install/$AGENT.sh | bash -s -- --runtime apptainer"
}

# The launcher as the next steps print it. A launch that names no runtime
# uses Docker, so where this run set up Apptainer alone the commands carry the
# runtime: printed bare they would be Docker's, and fail on the machine they
# are printed for.
launch_cmd() {
    if wants_docker; then printf '%s' "$LAUNCHER_NAME"
    else printf '%s --sandbox-runtime=apptainer' "$LAUNCHER_NAME"
    fi
}

# A launch that names no runtime uses Docker, so whoever has just set up
# Apptainer is told how to ask for it. Nothing is written into an rc file.
print_apptainer_use() {
    say ""
    say "${C_BOLD}Under Apptainer${C_RESET}"
    say "  A session uses Docker unless it is told otherwise. To start one under Apptainer:"
    say "       $LAUNCHER_NAME --sandbox-runtime=apptainer"
    say "  or put this in your shell profile, once, and leave the flag out from then on:"
    say "       export SANDBOX_RUNTIME=apptainer"
    say "  It keeps its own logins and memory, separate from Docker's."
}

# ---- modes ----------------------------------------------------------------

do_install() {
    # Worked out once, and in a statement of its own: a failure inside a
    # command substitution that is an argument goes unnoticed, and what
    # would be written is an empty definition file.
    if wants_apptainer; then DEF_TEXT=$(def_content); fi

    preflight

    step "Installing the $AGENT_NAME sandbox (v$INSTALLER_VERSION)"
    HAD_DOCKER=''; HAD_APPTAINER=''
    if is_installed; then
        local prev
        WAS_INSTALLED=1
        if manifest_has_runtime docker; then HAD_DOCKER=1; fi
        if manifest_has_runtime apptainer; then HAD_APPTAINER=1; fi
        prev=$(manifest_get_or installer_version 'unknown')
        if [ "$prev" = "$INSTALLER_VERSION" ]; then
            info "already at v$INSTALLER_VERSION — checking that everything matches"
        else
            info "upgrading from v$prev to v$INSTALLER_VERSION"
        fi
    fi

    # Each runtime's own source file, and nothing of the other's: a run sets
    # up the runtime it was asked for and leaves the other as it found it.
    mkdir -p "$SRC_DIR" || die "cannot create $SRC_DIR"
    if wants_docker; then
        install_asset "$SRC_DIR/Dockerfile" 644 "$ASSET_DOCKERFILE" dockerfile_sha
    fi
    if wants_apptainer; then
        install_asset "$(def_path)" 644 "$DEF_TEXT" def_sha
    fi

    mkdir -p "$BIN_DIR" || die "cannot create $BIN_DIR"
    install_asset "$BIN_DIR/$LAUNCHER_NAME" 755 "$ASSET_LAUNCHER" launcher_sha

    ensure_on_path "$BIN_DIR"

    agent_install_files
    if wants_docker; then
        agent_pre_build
        build_image
        setup_volumes
        agent_post_build
        # Written down now when Apptainer's half is still to come. That half
        # can fail (the image is built here), and what Docker has by then is
        # an install: without a manifest --check would call it "not
        # installed" and --uninstall would find nothing to remove.
        if wants_apptainer; then manifest_write docker; fi
    fi
    if wants_apptainer; then
        apptainer_setup
    fi

    manifest_write
    blank
    step "Done."
    # First-run instructions are for a first run; an upgrade already has a
    # logged-in user who does not need to be told how to log in.
    if [ -n "${WAS_INSTALLED:-}" ]; then
        say "  $AGENT_NAME sandbox is at v$INSTALLER_VERSION."
        if wants_docker; then
            say "  $LAUNCHER_NAME --sandbox-doctor    to confirm image, volumes and versions"
        else
            say "  $(launch_cmd) --sandbox-doctor    to confirm the image, the logins and versions"
        fi
        docker_half_note
        apptainer_half_note
        blank
        print_path_step
    else
        print_next_steps
    fi
    if wants_apptainer; then print_apptainer_use; fi
    shadowing_launcher_warn
    emit_shell_eval
}

# The command that brings one runtime up to date: the plain one for Docker,
# and the same with the runtime named for Apptainer, because a run that names
# none never touches an Apptainer image.
print_install_command() {
    case "$1" in
        apptainer) printf '  curl -fsSL %s/install/%s.sh | bash -s -- --runtime apptainer\n' "$RAW_BASE" "$AGENT" ;;
        *)         printf '  curl -fsSL %s/install/%s.sh | bash\n' "$RAW_BASE" "$AGENT" ;;
    esac
}

do_check() {
    local rc=0 want_sha cur_sha latest
    # What is out of date, by whose command would put it right: Docker's, or
    # Apptainer's. Something both share (the launcher) goes to whichever this
    # install has.
    local stale_docker='' stale_apptainer='' has_docker='' has_apptainer='' shared=docker shadowed=''

    printf '%s%s sandbox — status%s\n' "$C_BOLD" "$AGENT_NAME" "$C_RESET"
    printf '  installer version   %s\n' "$INSTALLER_VERSION"

    if ! is_installed; then
        printf '  state               %snot installed%s\n' "$C_YELLOW" "$C_RESET"
        printf '\nInstall with:\n'
        if wants_apptainer && ! wants_docker; then print_install_command apptainer
        else print_install_command docker; fi
        return 1
    fi
    printf '  installed version   %s\n' "$(manifest_get_or installer_version unknown)"
    printf '  installed at        %s\n' "$(manifest_get_or installed_at unknown)"

    if manifest_has_runtime docker; then has_docker=1; fi
    if manifest_has_runtime apptainer; then has_apptainer=1; fi
    [ -n "$has_docker" ] || shared=apptainer

    if [ -z "$has_docker" ]; then
        # Set up for Apptainer alone: there is no Dockerfile to report on.
        # Docker is reported all the same when it was named, as Apptainer is
        # below.
        case "${RUNTIME:-}" in
            docker|all)
                printf '  Docker runtime      %snot set up%s\n' "$C_YELLOW" "$C_RESET"; rc=1 ;;
        esac
    elif [ -f "$SRC_DIR/Dockerfile" ]; then
        cur_sha=$(sha256_file "$SRC_DIR/Dockerfile")
        want_sha=$(asset_sha "$ASSET_DOCKERFILE")
        if [ "$cur_sha" = "$want_sha" ]; then
            printf '  Dockerfile          %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$SRC_DIR/Dockerfile"
        elif [ "$cur_sha" = "$(manifest_get_or dockerfile_sha '')" ]; then
            printf '  Dockerfile          %sstale%s — re-run the installer to upgrade\n' "$C_YELLOW" "$C_RESET"; rc=1
        else
            printf '  Dockerfile          %slocally modified%s (%s)\n' "$C_YELLOW" "$C_RESET" "$SRC_DIR/Dockerfile"; rc=1
        fi
    else
        printf '  Dockerfile          %smissing%s\n' "$C_RED" "$C_RESET"; rc=1
    fi

    # Everything reported so far is Docker's alone.
    if [ "$rc" -ne 0 ]; then stale_docker=1; fi

    if [ -x "$BIN_DIR/$LAUNCHER_NAME" ]; then
        if [ "$(sha256_file "$BIN_DIR/$LAUNCHER_NAME")" = "$(asset_sha "$ASSET_LAUNCHER")" ]; then
            printf '  launcher            %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$BIN_DIR/$LAUNCHER_NAME"
        else
            printf '  launcher            %sout of date%s (%s)\n' "$C_YELLOW" "$C_RESET" "$BIN_DIR/$LAUNCHER_NAME"; rc=1
            if [ "$shared" = docker ]; then stale_docker=1; else stale_apptainer=1; fi
        fi
    else
        printf '  launcher            %smissing%s\n' "$C_RED" "$C_RESET"; rc=1
        if [ "$shared" = docker ]; then stale_docker=1; else stale_apptainer=1; fi
    fi

    if path_has_dir "$BIN_DIR"; then
        printf '  PATH                %sok%s\n' "$C_GREEN" "$C_RESET"
    else
        printf '  PATH                %s%s is not on PATH%s\n' "$C_YELLOW" "$BIN_DIR" "$C_RESET"; rc=1
        if [ "$shared" = docker ]; then stale_docker=1; else stale_apptainer=1; fi
    fi
    # Not something a re-run puts right, so it does not go with the rest.
    if shadowed=$(shadowing_launcher); then
        printf '  runs when typed     %s%s%s — another file, which comes first on PATH\n' "$C_RED" "$shadowed" "$C_RESET"
        printf '                      and is not the launcher above. Remove it, or re-run the installer\n'
        printf '                      with --prefix %s to keep the launcher there\n' "$(dirname "$shadowed")"
    fi

    if [ -n "$has_docker" ]; then
        if docker_check_report; then :; else rc=1; stale_docker=1; fi
        # An install that is Docker's alone stops here when Docker cannot be
        # asked, as it always has. One that has Apptainer too goes on to that.
        if [ -n "$DOCKER_CHECK_BLIND" ] && [ -z "$has_apptainer" ]; then return 1; fi
    fi

    if [ -n "$has_apptainer" ]; then
        if apptainer_check_report; then :; else rc=1; stale_apptainer=1; fi
    elif wants_apptainer; then
        printf '  Apptainer runtime   %snot set up%s\n' "$C_YELLOW" "$C_RESET"; rc=1
        stale_apptainer=1
    fi

    agent_check_extra

    latest=$(latest_version || printf '')
    if [ -n "$latest" ]; then
        if version_gt "$latest" "$INSTALLER_VERSION"; then
            printf '  upstream            %sv%s available%s\n' "$C_YELLOW" "$latest" "$C_RESET"; rc=1
            if [ "$shared" = docker ]; then stale_docker=1; else stale_apptainer=1; fi
        else
            printf '  upstream            %slatest%s\n' "$C_GREEN" "$C_RESET"
        fi
    fi

    if [ "$rc" -ne 0 ]; then
        printf '\nRe-run the installer to bring everything up to date:\n'
        if [ -n "$stale_docker" ] || [ -z "$stale_apptainer" ]; then print_install_command docker; fi
        if [ -n "$stale_apptainer" ]; then print_install_command apptainer; fi
    fi
    [ -z "$shadowed" ] || rc=1
    return $rc
}

# The age of an image's system, as --check has it. Not a fault, and no part of
# its answer: an update sees to it.
check_age() {
    printf '  image system        %s' "$(age_text "$(days_since "$1")")"
    if base_is_old "$1"; then printf ' (an update fetches it again)'; fi
    printf '\n'
}

# The Docker half of --check: the daemon, the image, the volumes. Returns
# non-zero when something is not as it should be, and sets DOCKER_CHECK_BLIND
# when Docker could not be asked at all.
docker_check_report() {
    local rc=0 vol owner helper
    DOCKER_CHECK_BLIND=''
    if ! have docker; then
        printf '  docker              %snot installed%s\n' "$C_RED" "$C_RESET"
        DOCKER_CHECK_BLIND=1
        return 1
    elif ! docker info >/dev/null 2>&1; then
        printf '  docker              %sinstalled but unreachable%s\n' "$C_RED" "$C_RESET"
        DOCKER_CHECK_BLIND=1
        return 1
    fi
    printf '  docker              %sok%s\n' "$C_GREEN" "$C_RESET"

    if image_exists "$IMAGE"; then
        if image_is_current "$(sha256_file "$SRC_DIR/Dockerfile")"; then
            printf '  image               %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$IMAGE"
        else
            printf '  image               %sneeds rebuild%s (%s)\n' "$C_YELLOW" "$C_RESET" "$IMAGE"; rc=1
        fi
        check_age "$(image_label "$IMAGE" "$LABEL_BASE")"
        printf '  image agent UID     %s (you are %s)\n' "$(image_label "$IMAGE" "$LABEL_UID")" "$(host_uid)"
        if [ -n "$(image_label "$IMAGE" "$LABEL_APPTAINER")" ]; then
            printf '  Apptainer           in the image\n'
        else
            printf '  Apptainer           not in the image (--with-apptainer adds it)\n'
        fi
    else
        printf '  image               %smissing%s (%s)\n' "$C_RED" "$C_RESET" "$IMAGE"; rc=1
    fi

    helper=$(helper_image)
    for vol in $VOLUME_BASENAMES; do
        vol="$vol-$(sandbox_user)"
        if volume_exists "$vol"; then
            owner=$(volume_owner_uid "$vol" "$helper")
            if [ -n "$owner" ] && [ "$owner" != "$(host_uid)" ]; then
                printf '  volume %-13s %sowned by UID %s, expected %s%s\n' "$vol" "$C_YELLOW" "$owner" "$(host_uid)" "$C_RESET"; rc=1
            else
                printf '  volume %-13s %spresent%s\n' "$vol" "$C_GREEN" "$C_RESET"
            fi
        else
            printf '  volume %-13s %smissing%s\n' "$vol" "$C_YELLOW" "$C_RESET"; rc=1
        fi
    done

    for vol in $(profile_volumes); do
        printf '  login profile       %s\n' "$vol"
    done
    return $rc
}

# Whether anybody but the owner may write to a file or directory.
others_can_write() {
    local mode group other
    mode=$(path_mode "$1")
    [ "${#mode}" -ge 3 ] || return 1
    group=${mode: -2:1}; other=${mode: -1}
    [ $((group & 2)) -ne 0 ] || [ $((other & 2)) -ne 0 ]
}

# The Apptainer half of --check. It reads files and asks apptainer its
# version; it starts no container and builds nothing.
apptainer_check_report() {
    local rc=0 state sif def cur want v arch kind file name mode
    state=$(apptainer_state_dir); sif=$(sif_path)
    def=$(manifest_get_or def '')
    if [ -z "$def" ] || [ ! -f "$def" ]; then def=$(def_path); fi

    if [ -f "$def" ]; then
        cur=$(sha256_file "$def")
        want=$(asset_sha "$(def_content)")
        if [ "$cur" = "$want" ]; then
            printf '  definition file     %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$def"
        elif [ "$cur" = "$(manifest_get_or def_sha '')" ]; then
            printf '  definition file     %sstale%s — re-run the installer with --runtime apptainer to upgrade\n' "$C_YELLOW" "$C_RESET"; rc=1
        else
            printf '  definition file     %slocally modified%s (%s)\n' "$C_YELLOW" "$C_RESET" "$def"; rc=1
        fi
    else
        printf '  definition file     %smissing%s\n' "$C_RED" "$C_RESET"; rc=1
    fi

    if v=$(apptainer_version); then
        if version_gt "$APPTAINER_MIN" "$v"; then
            printf '  apptainer           %s%s, and the sandbox needs %s or later%s\n' "$C_RED" "$v" "$APPTAINER_MIN" "$C_RESET"; rc=1
        else
            printf '  apptainer           %s%s%s\n' "$C_GREEN" "$v" "$C_RESET"
        fi
    else
        printf '  apptainer           %snot installed%s\n' "$C_RED" "$C_RESET"; rc=1
    fi

    if [ -f "$sif" ]; then
        if others_can_write "$sif"; then
            printf '  image               %sother users can write to it%s (%s)\n' "$C_RED" "$C_RESET" "$sif"; rc=1
        elif sif_is_current "$(sha256_file "$def")"; then
            printf '  image               %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$sif"
        else
            printf '  image               %sneeds rebuild%s (%s)\n' "$C_YELLOW" "$C_RESET" "$sif"; rc=1
        fi
        check_age "$(sidecar_get base_fetched)"
        if [ -n "$(sidecar_get apptainer)" ]; then
            printf '  Apptainer inside    in the image\n'
        else
            printf '  Apptainer inside    not in the image (--runtime apptainer --with-apptainer adds it)\n'
        fi
    else
        printf '  image               %smissing%s (%s)\n' "$C_RED" "$C_RESET" "$sif"; rc=1
    fi

    arch=$(host_arch)
    if [ -z "$arch" ]; then
        printf '  seccomp profile     %snone for this kind of machine (%s)%s\n' "$C_RED" "$(uname_m)" "$C_RESET"; rc=1
    else
        for kind in session nested; do
            file=$(seccomp_path "$arch" "$kind")
            if [ "$(sha256_file "$file")" = "$(seccomp_asset "$arch" "$kind" | sha256_stdin)" ]; then
                printf '  seccomp profile     %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$file"
            elif [ -f "$file" ]; then
                printf '  seccomp profile     %sout of date%s (%s)\n' "$C_YELLOW" "$C_RESET" "$file"; rc=1
            else
                printf '  seccomp profile     %smissing%s (%s)\n' "$C_RED" "$C_RESET" "$file"; rc=1
            fi
        done
    fi

    # A login is a file in one of these. Nobody else may read them, and
    # nobody else may write where the image is.
    for name in '' $VOLUME_BASENAMES $STORE_BASENAMES $(profile_dirs); do
        file="$state${name:+/$name}"
        if [ ! -d "$file" ]; then
            printf '  directory           %smissing%s (%s)\n' "$C_YELLOW" "$C_RESET" "$file"; rc=1
            continue
        fi
        mode=$(path_mode "$file")
        if mode_private "$mode"; then
            printf '  directory           %sprivate%s (%s)\n' "$C_GREEN" "$C_RESET" "$file"
        else
            printf '  directory           %sopen to other users, mode %s%s (%s)\n' "$C_RED" "$mode" "$C_RESET" "$file"; rc=1
        fi
    done
    for name in $(profile_dirs); do
        printf '  login profile       %s\n' "$name"
    done
    return $rc
}

# Whether a session is running under the login NAME (a directory's name). The
# launcher holds a lock on a file of that name for as long as a session lasts.
# Where that cannot be told, the answer is no: there is no lock, or no flock.
apptainer_login_in_use() {
    local lock rc=0
    lock="$(apptainer_state_dir)/locks/$1"
    { have flock && [ -f "$lock" ]; } || return 1
    ( flock -n 6 2>/dev/null ) 6<> "$lock" || rc=$?
    [ "$rc" -eq 1 ]
}

# Whether anything of this agent's Apptainer install is on disk: its
# definition file, its image, or what a build left half made.
apptainer_files_here() {
    local sif f
    sif=$(sif_path)
    [ ! -f "$(def_path)" ] || return 0
    [ ! -f "$sif" ] || return 0
    for f in "$sif".new.* "$sif.labels"; do [ ! -e "$f" ] || return 0; done
    return 1
}

# What --uninstall removes of the Apptainer runtime: the image and what it
# was built from. The directories that hold logins stay, as Docker's volumes
# do, unless --purge.
apptainer_uninstall() {
    local state sif def f other=''
    state=$(apptainer_state_dir); sif=$(sif_path)
    # Where the manifest says, while that is a file; else where this run
    # keeps its files, as the Dockerfile is looked for: after a home
    # directory has moved the manifest names the old one.
    def=$(manifest_get_or def '')
    if [ -z "$def" ] || [ ! -f "$def" ]; then def=$(def_path); fi
    if [ -f "$def" ]; then
        if rm -f "$def" 2>/dev/null; then ok "removed $def"; else warn "could not remove $def"; fi
    fi
    if [ -f "$sif" ]; then
        if rm -f "$sif" 2>/dev/null; then ok "removed image $sif"; else warn "could not remove image $sif"; fi
    fi
    rm -f "$sif.labels" "$sif".new.*
    # The profiles serve both agents: they go with the last image.
    for f in "$state"/*.sif; do [ ! -e "$f" ] || other=1; done
    if [ -z "$other" ]; then rm -f "$state"/seccomp-*.json; fi
    # Where a session's socket goes when its own directory cannot hold one.
    # Empty unless a launcher was killed there.
    rmdir "$state/run" 2>/dev/null || true
    # What says that a login is in use: a file for each, with nothing in it.
    # Not that of a session still running, which --purge is about to look for.
    for f in "$state/locks/$AGENT"-*; do
        [ -f "$f" ] || continue
        apptainer_login_in_use "${f##*/}" || rm -f "$f"
    done
    rmdir "$state/locks" 2>/dev/null || true
    rmdir "$state" 2>/dev/null || true
}

# What a purge is about to delete: names of volumes, and of directories under
# apptainer_state_dir. PURGE_SHOWN is what purge_look said of the directories
# when the user was shown them.
PURGE_VOLS=''
PURGE_DIRS=''
PURGE_SHOWN=''

# This user's volumes that are there, the login profiles' included, by their
# names alone. 0 when Docker said which there are, 2 when there is no docker
# here, 3 when it did not answer (docker_check's numbers).
#
# One question of Docker, whose answer is the list. Asked first whether it is
# there and then for the list, a Docker that went away in between had no
# volumes.
purge_find_vols() {
    local all vol nl='
'
    PURGE_VOLS=''
    have docker || return 2
    all=$(docker volume ls -q 2>/dev/null) || return 3
    for vol in $VOLUME_BASENAMES; do
        vol="$vol-$(sandbox_user)"
        case "$nl$all$nl" in *"$nl$vol$nl"*) PURGE_VOLS="$PURGE_VOLS $vol" ;; esac
    done
    for vol in $(printf '%s\n' "$all" | profile_volumes_among); do PURGE_VOLS="$PURGE_VOLS $vol"; done
}

# Under Apptainer a login is a directory. Names only, not paths: a home
# directory may have a space in it.
purge_find_dirs() {
    local dir state
    state=$(apptainer_state_dir)
    PURGE_DIRS=''
    for dir in $VOLUME_BASENAMES $STORE_BASENAMES $(profile_dirs); do
        # A link too, wherever it leads: one that cannot be followed is
        # no directory to `-d`, and must not be passed over without a word.
        if [ -d "$state/$dir" ] || [ -L "$state/$dir" ]; then PURGE_DIRS="$PURGE_DIRS $dir"; fi
    done
    # And a profile whose link cannot be followed, which the list of
    # profiles, going by directories, does not have.
    for dir in "$state/$AGENT-profile-"*; do
        [ -L "$dir" ] || continue
        [ ! -d "$dir" ] || continue
        dir=${dir##*/}
        case "$dir" in *[!abcdefghijklmnopqrstuvwxyz0123456789_-]*) continue ;; esac
        PURGE_DIRS="$PURGE_DIRS $dir"
    done
}

# The two lists, as they are shown before the question. Not through `say`,
# which --quiet shuts: the question would be asked without the list, and what
# a link leads to deleted without ever having been named.
purge_show_vols() {
    local vol
    for vol in $PURGE_VOLS; do warn_more "    $vol"; done
}

purge_show_dirs() {
    local line first=1
    PURGE_SHOWN=$(purge_look)
    while IFS= read -r line; do
        [ -n "$first" ] || warn_more "$line"
        first=''
    done <<EOF
$PURGE_SHOWN
EOF
}

# What is to be deleted, in the words of the list: a line for each, with where it
# leads and whether it is left.
purge_list_dirs() {
    local dir state led other
    state=$(apptainer_state_dir)
    for dir in $PURGE_DIRS; do
        led=$(led_to "$state/$dir")
        other=''
        [ -z "$led" ] || other=$(kept_beside "$state" "$led" "$dir") || other=''
        if link_unread "$state/$dir"; then
            printf '    %s, a link that cannot be followed from here, which is left as it is\n' "$state/$dir"
        elif [ -n "$led" ] && no_login_dir "$led"; then
            printf '    %s, a link to %s, which is no login and is left as it is\n' "$state/$dir" "$led"
        elif [ -n "$other" ]; then
            printf '    %s, a link to %s, which is left as it is: %s is kept in the same place\n' "$state/$dir" "$led" "$other"
        elif [ -n "$led" ]; then
            printf '    %s, a link to %s, which is deleted with it\n' "$state/$dir" "$led"
        else
            printf '    %s\n' "$state/$dir"
        fi
    done
}

# A line with the directory that all of it is in, which may be reached by a link,
# and then the list.
purge_look() {
    printf '%s\n' "$(unset CDPATH; cd -- "$(apptainer_state_dir)" 2>/dev/null && pwd -P)"
    purge_list_dirs
}

# Delete what the two lists name. Only after the question.
purge_delete() {
    local vol all dir state busy led other nl='
'
    state=$(apptainer_state_dir)
    for vol in $PURGE_VOLS; do
        if docker volume rm "$vol" >/dev/null 2>&1; then
            ok "removed volume $vol"
            continue
        fi
        # Not removed, or not there to begin with: the install's own two are
        # named without having been looked for. Docker's list says which, and
        # one that does not come is a Docker that went away in between. A
        # login is not passed over because one question of it went wrong.
        if ! all=$(docker volume ls -q 2>/dev/null); then
            warn "could not remove volume $vol: Docker does not answer any more"
            continue
        fi
        case "$nl$all$nl" in *"$nl$vol$nl"*) warn "could not remove volume $vol" ;; esac
    done
    # Looked at again, whole, and nothing is deleted unless it is what the user
    # said yes to: while a question waits, a link can be put elsewhere, and what
    # is deleted or left goes by where each of them leads.
    # Where no directory was shown there is none to look at: a Docker user has
    # no use for a word about them.
    [ -z "$PURGE_DIRS" ] || purge_find_dirs
    if [ -n "$PURGE_SHOWN" ] && [ "$(purge_look)" != "$PURGE_SHOWN" ]; then
        warn "left every directory as it is: what is there is not what you were shown. Run this again"
        return 0
    fi
    # A login that a session is running under stays, as a volume does
    # that a container has mounted; and with it what every session of
    # this agent uses.
    busy=''
    for dir in $PURGE_DIRS; do
        if apptainer_login_in_use "$dir"; then busy="$busy $dir"; fi
    done
    [ -z "$busy" ] || busy="$busy $AGENT-local $STORE_BASENAMES"
    for dir in $PURGE_DIRS; do
        case " $busy " in *" $dir "*)
            warn "could not remove $state/$dir — a session is still running"
            continue ;;
        esac
        if link_unread "$state/$dir"; then
            warn "left $state/$dir as it is: it is a link that cannot be followed from here — what it leads to is still there"
            continue
        fi
        led=$(led_to "$state/$dir")
        if [ -n "$led" ] && ! no_login_dir "$led" && other=$(kept_beside "$state" "$led" "$dir"); then
            warn "left $state/$dir as it is: $other is kept in the same place, $led"
            continue
        fi
        if remove_through "$state/$dir" "$led"; then
            if [ -n "$led" ]; then ok "removed $state/$dir, and $led, which it was a link to"
            else ok "removed $state/$dir"; fi
        elif [ -n "$led" ]; then
            warn "could not remove $led, which $state/$dir is a link to — it is still there"
        else
            warn "could not remove $state/$dir"
        fi
    done
    # With no install on record nothing but logins is this purge's.
    if is_installed && { manifest_has_runtime apptainer || [ -n "$PURGE_DIRS" ]; }; then apptainer_cache_drop; fi
    rmdir "$state" 2>/dev/null || true
}

# What the image builds downloaded, kept so that a rebuild does not fetch the
# base image again. Not where logins are kept in it or it in one: it is the
# state directory itself when XDG_CACHE_HOME and XDG_DATA_HOME are one place.
apptainer_cache_drop() {
    local dir
    dir=$(apptainer_cache_dir)
    if no_login_dir "$dir" || kept_beside "$(apptainer_state_dir)" "$dir" '' >/dev/null; then
        warn "left the download cache, $dir/cache: logins are kept in the same place"
        return 0
    fi
    rm -rf "${dir:?}"
}

# A purge that cannot reach the Docker the logins are in. $1 is
# purge_find_vols' answer. Said before anything is removed: a purge that takes the install away
# and leaves the credentials reads as one that worked.
purge_no_docker() {
    local out
    oops "--purge cannot reach Docker, and your $AGENT_NAME login is in Docker's volumes."
    if [ "$1" -eq 2 ]; then
        warn_more "There is no \`docker\` on PATH."
    else
        out=$(docker volume ls -q 2>&1 >/dev/null | tail -n 3) || true
        [ -z "$out" ] || warn_more "$out"
    fi
    warn_more "Nothing was removed."
    remedy \
        "Start Docker, and check with:  docker info" \
        "Run the same command again" \
        "If Docker is gone from this machine for good: --uninstall without --purge removes the rest"
    exit $(($1 + 8))
}

# --uninstall --purge where no install is recorded: after an --uninstall that
# kept the logins, say. They are found by their names, which are this user's
# alone, and nothing but logins is touched: with no record, whose a launcher
# or an image is cannot be told.
purge_unrecorded() {
    local docker_rc=0
    say "$AGENT_NAME sandbox is not installed (no manifest at $(manifest_path))."
    purge_find_vols || docker_rc=$?
    purge_find_dirs

    if [ -n "$PURGE_VOLS" ]; then
        warn "--purge will delete these volumes, your $AGENT_NAME login included:"
        purge_show_vols
        if is_wsl; then
            warn_more "  (Windows can share this Docker: a sandbox there, under the same user name, uses them too)"
        fi
    fi
    if [ -n "$PURGE_DIRS" ]; then
        warn "--purge will delete these directories, your $AGENT_NAME login under Apptainer included:"
        purge_show_dirs
    fi
    if [ -n "$PURGE_VOLS$PURGE_DIRS" ]; then
        if confirm "Delete them?"; then purge_delete; else say "Nothing was deleted."; fi
    elif [ "$docker_rc" -ne 3 ]; then
        say "No login was found. Nothing to do."
    fi

    # What could not be looked at is said, or "nothing to do" would be a guess.
    case "$docker_rc" in
        2)  say "There is no \`docker\` on PATH, so no login was looked for in Docker's volumes." ;;
        3)  oops "Docker does not answer, so no login was looked for in its volumes."
            warn_more "Start Docker and run the same command again."
            exit $((docker_rc + 8)) ;;
    esac
}

do_uninstall() {
    local vol launcher dockerfile docker_left docker_rc found

    # --uninstall removes the sandbox under every runtime it was set up for.
    # Someone who names one expects only that one to go, and with --purge
    # the difference is the other runtime's logins. So a runtime named here
    # is refused, before anything is touched.
    if [ -n "${RUNTIME:-}" ]; then
        oops "--uninstall takes no --runtime."
        say "It removes the $AGENT_NAME sandbox under every runtime it was set up for here,"
        say "Docker's and Apptainer's alike. Run it again without --runtime to do that."
        say "Nothing was removed."
        exit 64
    fi

    if ! is_installed; then
        if [ -n "${PURGE:-}" ]; then purge_unrecorded; return 0; fi
        say "$AGENT_NAME sandbox is not installed (no manifest at $(manifest_path))."
        say "Nothing to do."
        return 0
    fi

    # Found before anything is removed, so that a purge which cannot be done
    # is refused while the install is whole.
    if [ -n "${PURGE:-}" ]; then
        docker_rc=0
        purge_find_vols || docker_rc=$?
        if manifest_has_runtime docker; then
            [ "$docker_rc" -eq 0 ] || purge_no_docker "$docker_rc"
        fi
    fi

    step "Removing the $AGENT_NAME sandbox"

    launcher=$(manifest_abs_or launcher "$BIN_DIR/$LAUNCHER_NAME")
    if [ -f "$launcher" ]; then
        if rm -f "$launcher" 2>/dev/null; then ok "removed $launcher"; else warn "could not remove $launcher"; fi
    fi
    # And the one where an install goes now, when the manifest names a place
    # that is gone or shut: the launcher of a home directory that has moved.
    # Only the installer's own, by its header: the manifest does not name
    # this one, and a program of that name somebody keeps there is theirs.
    if [ -n "${BIN_DIR_GONE:-}${BIN_DIR_SHUT:-}" ] && [ -f "$BIN_DIR/$LAUNCHER_NAME" ] \
        && grep -q '^# Installed by the agent-sandbox installer' "$BIN_DIR/$LAUNCHER_NAME" 2>/dev/null; then
        rm -f "$BIN_DIR/$LAUNCHER_NAME" && ok "removed $BIN_DIR/$LAUNCHER_NAME"
    fi

    dockerfile=$(manifest_abs_or dockerfile "$SRC_DIR/Dockerfile")
    if [ -f "$dockerfile" ]; then
        if rm -f "$dockerfile" 2>/dev/null; then ok "removed $dockerfile"; else warn "could not remove $dockerfile"; fi
    fi
    # Docker's Dockerfile where the manifest does not name it: a plain run on
    # an install that was Apptainer's alone writes it before it builds, and a
    # build that fails leaves the manifest as it was. Only the installer's
    # own, by its header: a Dockerfile somebody keeps there is theirs.
    docker_left=''
    if [ -f "$SRC_DIR/Dockerfile" ] && grep -q '^# Managed by the agent-sandbox installer' "$SRC_DIR/Dockerfile" 2>/dev/null; then
        rm -f "$SRC_DIR/Dockerfile" && ok "removed $SRC_DIR/Dockerfile"
        docker_left=1
    fi
    # Apptainer's files, where there are any, whatever the manifest says of
    # the runtime: a `--runtime all` whose Apptainer build failed has written
    # the definition file and the filters, and its manifest names Docker
    # alone.
    if manifest_has_runtime apptainer || apptainer_files_here; then apptainer_uninstall; fi
    agent_uninstall_extra
    if rmdir "$SRC_DIR" 2>/dev/null; then ok "removed $SRC_DIR"; fi

    if { manifest_has_runtime docker || [ -n "$docker_left" ]; } && have docker && docker info >/dev/null 2>&1 && image_exists "$IMAGE"; then
        if docker image rm "$IMAGE" >/dev/null 2>&1; then
            ok "removed image $IMAGE"
        else
            warn "could not remove image $IMAGE (a container may still be using it)"
        fi
    fi

    if [ -n "${PURGE:-}" ]; then
        blank
        # Every login goes, the --sandbox-profile ones included: a credential
        # left behind in a volume nothing lists any more is the worst outcome.
        #
        # Under both runtimes, whichever the manifest names: the other one's
        # logins are still there when it was uninstalled without --purge and
        # this one set up afterwards.
        if manifest_has_runtime docker; then
            # The install's own two are named whether they are there or not,
            # and first.
            found=$PURGE_VOLS; PURGE_VOLS=''
            for vol in $VOLUME_BASENAMES; do PURGE_VOLS="$PURGE_VOLS $vol-$(sandbox_user)"; done
            for vol in $found; do
                case " $PURGE_VOLS " in *" $vol "*) ;; *) PURGE_VOLS="$PURGE_VOLS $vol" ;; esac
            done
            warn "--purge will delete these volumes, including your $AGENT_NAME login:"
            purge_show_vols
        else
            # Docker is not set up here now. Only what is there is named.
            if [ -n "$PURGE_VOLS" ]; then
                warn "--purge will delete these volumes too, left by an earlier install under Docker, your $AGENT_NAME login there included:"
                purge_show_vols
            elif [ "$docker_rc" -eq 3 ]; then
                warn "Docker does not answer, so a login that an earlier install left in its volumes was not looked for"
            fi
        fi
        purge_find_dirs
        if [ -n "$PURGE_DIRS" ]; then
            if manifest_has_runtime apptainer; then
                warn "--purge will delete these directories, including your $AGENT_NAME login under Apptainer:"
            else
                warn "--purge will delete these directories too, left by an earlier install under Apptainer, your $AGENT_NAME login there included:"
            fi
            purge_show_dirs
        fi
        if confirm "Delete them?"; then
            purge_delete
        elif manifest_has_runtime docker; then
            say "Volumes kept."
        else
            say "Directories kept."
        fi
    elif manifest_has_runtime docker; then
        info "volumes kept (your login survives); pass --purge to delete them"
        if manifest_has_runtime apptainer; then
            info "login directories under $(apptainer_state_dir) kept too"
        fi
    else
        info "login directories kept (your login survives); pass --purge to delete them"
    fi

    rm -f "$(manifest_path)" && ok "removed $(manifest_path)"
    if [ -n "$(manifest_get_or rc_file '')" ]; then
        blank
        info "The PATH line this installer added to $(manifest_get_or rc_file '') was left alone; remove it by hand if you want."
    fi
}

# remembered_dir VAR KEY DEFAULT: where an install that is already here put
# KEY (bin_dir, src_dir), into VAR. --prefix and --src-dir are given once, at
# the first install, and the upgrade is the plain install command, so it has
# to go where the install went. In order: what the caller names, by flag
# (parse_args, afterwards) or by variable, made absolute as a flag's value
# is; then the manifest's directory; then DEFAULT.
#
# The manifest's only while it is a directory, and one this account can
# write. v1.8.1 wrote both paths into every manifest, a default install's
# too, so after a home directory has moved (a cluster's homes migrated, an
# account renamed) they name a place that is gone, or the old home, kept
# read-only for a while: DEFAULT is used, VAR_GONE or VAR_SHUT is set, and
# gone_dirs_note says so.
remembered_dir() {
    local var=$1 key=$2 def=$3 v
    v=${!var:-}
    if [ -n "$v" ]; then
        v=$(from_here "$v")
    else
        v=$(manifest_get_or "$key" '')
        # A name that does not begin at the root says nothing from here:
        # v1.8.1 recorded --prefix and --src-dir as they were typed, and
        # `src` would be whatever `src` is under the directory this run is
        # started in, somebody's own. VAR_REL is set, and DEFAULT is used.
        case "$v" in
            ''|/*) ;;
            *) printf -v "${var}_REL" '%s' "$v"; v='' ;;
        esac
        if [ -n "$v" ] && [ ! -d "$v" ]; then
            # The default itself, removed by hand, is where this run goes
            # anyway: nothing to say.
            [ "$v" = "$def" ] || printf -v "${var}_GONE" '%s' "$v"
            v=''
        elif [ -n "$v" ] && [ "$v" != "$def" ] && [ ! -w "$v" ]; then
            printf -v "${var}_SHUT" '%s' "$v"
            v=''
        fi
        [ -n "$v" ] || v=$def
    fi
    printf -v "$var" '%s' "$v"
}

# Said once, by an install, a --check and an --uninstall: a line each.
gone_dirs_note() {
    [ -z "${BIN_DIR_GONE:-}" ] \
        || warn "the directory the last install put the launcher in is gone ($BIN_DIR_GONE); using $BIN_DIR"
    [ -z "${SRC_DIR_GONE:-}" ] \
        || warn "the directory the last install kept its files in is gone ($SRC_DIR_GONE); using $SRC_DIR"
    [ -z "${BIN_DIR_SHUT:-}" ] \
        || warn "the directory the last install put the launcher in cannot be written to now ($BIN_DIR_SHUT); using $BIN_DIR"
    [ -z "${SRC_DIR_SHUT:-}" ] \
        || warn "the directory the last install kept its files in cannot be written to now ($SRC_DIR_SHUT); using $SRC_DIR"
    [ -z "${BIN_DIR_REL:-}" ] \
        || warn "the last install recorded where it put the launcher by a relative name ($BIN_DIR_REL), which names no place from here; using $BIN_DIR. What is in the old place is left there."
    [ -z "${SRC_DIR_REL:-}" ] \
        || warn "the last install recorded where it kept its files by a relative name ($SRC_DIR_REL), which names no place from here; using $SRC_DIR. What is in the old place is left there."
    return 0
}

# The path the manifest has under KEY, for `--uninstall` to remove: DEFAULT
# where the manifest has no such key, and nothing where what it has is not a
# path that begins at the root. A relative one is from v1.8.1 (above):
# removing it would remove whatever has that name under the directory
# `--uninstall` was started in, and the default place is not where that
# install put anything either. A key with nothing after it is nothing, as it
# always was: an install that is Apptainer's alone has `dockerfile=`.
manifest_abs_or() {
    local v
    v=$(manifest_get_or "$1" "$2")
    case "$v" in
        /*) printf '%s' "$v" ;;
    esac
}

main() {
    setup_colors
    # A flag wins, below; then the caller's own variable, as it always did;
    # then what the manifest remembers; then the default.
    BIN_DIR_GONE=''; SRC_DIR_GONE=''; BIN_DIR_REL=''; SRC_DIR_REL=''
    BIN_DIR_SHUT=''; SRC_DIR_SHUT=''
    remembered_dir BIN_DIR bin_dir "$HOME/.local/bin"
    remembered_dir SRC_DIR src_dir "$SRC_DIR_DEFAULT"
    parse_args "$@"
    IMAGE="$IMAGE_BASENAME-$(sandbox_user)"
    resolve_nested
    resolve_apptainer
    case "$MODE" in
        help)      usage ;;
        version)   printf '%s\n' "$INSTALLER_VERSION" ;;
        check)     gone_dirs_note; do_check ;;
        uninstall) gone_dirs_note; do_uninstall ;;
        install)   gone_dirs_note; do_install ;;
    esac
}

# ---- agent hooks (default no-ops; agents override after the include) ------

# Each is a no-op unless the agent section below replaces it.
# agent_install_files runs for every runtime, before any image is built;
# agent_pre_build and agent_post_build are Docker's, around `docker build`;
# agent_apptainer_post_build follows an Apptainer image.
# shellcheck disable=SC2317
agent_install_files()  { :; }
# shellcheck disable=SC2317
agent_apptainer_post_build() { :; }
# shellcheck disable=SC2317
agent_pre_build()      { :; }
# shellcheck disable=SC2317
agent_post_build()     { :; }
# shellcheck disable=SC2317
agent_check_extra()    { :; }
# shellcheck disable=SC2317
agent_uninstall_extra() { :; }

# For files the user is *expected* to edit (Codex's config.toml): create it
# once, then never touch it again unless --force, which keeps what was there
# beside the new one.
install_asset_if_absent() {
    local dest=$1 mode=$2 content=$3 bak
    if [ -f "$dest" ] && [ -z "${FORCE:-}" ]; then
        info "keeping your $(basename "$dest")"
        FILE_ACTION=kept
        return 0
    fi
    if [ -f "$dest" ] && [ "$(sha256_file "$dest")" != "$(asset_sha "$content")" ]; then
        bak=$(backup_file "$dest")
        warn "$dest was modified locally — your version is saved as $(basename "$bak")"
    fi
    printf '%s\n' "$content" | atomic_write "$dest" "$mode"
    FILE_ACTION=created
    ok "wrote $dest"
}

__asset_ASSET_DOCKERFILE() {
cat <<'__SANDBOX_ASSET_EOF__'
# Codex CLI sandbox. Same philosophy as claude-sandbox.
# NOTE: Codex has no auto-updater — version is baked at build time.
# The launcher rebuilds when a new version ships.
#
# Managed by the agent-sandbox installer. Re-running the
# installer rewrites this file; local edits are backed up first.

FROM node:24-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl ca-certificates \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    jq ripgrep procps \
    && rm -rf /var/lib/apt/lists/*

# Docker CLI for --sandbox-docker; see the Claude Dockerfile note. Inert until
# that flag mounts the socket.
# @docker-only: there is a Docker socket to hand to a session only under Docker.
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/

ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo
# Downloaded to a file rather than piped into sh: a failed `curl | sh` exits 0
# because sh simply reads empty input, so a transient network blip silently
# installs nothing and only surfaces two commands later as a confusing
# "chmod: cannot access /usr/local/rustup". With && the download failure is fatal.
RUN curl -fsSL --retry 3 --retry-connrefused https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
    && rm -f /tmp/rustup-init.sh \
    && chmod -R a+rX ${RUSTUP_HOME} ${CARGO_HOME}

# UID/GID must match the host user (see the Claude Dockerfile note, including
# why an already-taken UID is renamed rather than treated as an error)
# @docker-only: a Docker image is built for one user's UID; an Apptainer session runs as whoever starts it.
ARG UID=1001
ARG GID=1001
RUN set -eux; \
    if getent group "${GID}" >/dev/null; then \
        old_group="$(getent group "${GID}" | cut -d: -f1)"; \
        [ "$old_group" = agent ] || groupmod -n agent "$old_group"; \
    else \
        groupadd -g "${GID}" agent; \
    fi; \
    if getent passwd "${UID}" >/dev/null; then \
        old_user="$(getent passwd "${UID}" | cut -d: -f1)"; \
        [ "$old_user" = agent ] || usermod -l agent "$old_user"; \
        usermod -g "${GID}" -s /bin/bash agent; \
        old_home="$(getent passwd agent | cut -d: -f6)"; \
        [ "$old_home" = /home/agent ] || usermod -d /home/agent -m agent; \
    else \
        useradd -m -s /bin/bash -u "${UID}" -g "${GID}" agent; \
    fi

# Apptainer, for --sandbox-apptainer, when the installer is run with
# --with-apptainer; see the Claude Dockerfile note, including why the agent's
# subuid and subgid ranges are removed.
ARG WITH_APPTAINER=
ARG APPTAINER_VERSION=1.6.0
RUN if [ -n "${WITH_APPTAINER}" ]; then set -eux; \
        arch="$(dpkg --print-architecture)"; \
        curl -fsSL --retry 3 --retry-connrefused -o /tmp/apptainer.deb \
            "https://github.com/apptainer/apptainer/releases/download/v${APPTAINER_VERSION}/apptainer_${APPTAINER_VERSION}_${arch}.deb"; \
        apt-get update; \
        apt-get install -y --no-install-recommends /tmp/apptainer.deb; \
        rm -rf /tmp/apptainer.deb /var/lib/apt/lists/*; \
        : > /etc/subuid; : > /etc/subgid; \
    fi

# GitHub CLI; see the Claude Dockerfile note. Above Codex, so that a Codex
# release does not fetch it again.
RUN mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL --retry 3 --retry-connrefused https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update --error-on=any && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*
ENV GH_TELEMETRY=false GH_NO_UPDATE_NOTIFIER=1

# Codex autonomy, for every login. The container is the security boundary, so
# Codex's own OS-level sandbox is off and approvals are disabled. Codex reads
# this as a layer below ~/.codex/config.toml, so the config volume can still
# override it. It is here, and not only in that volume, because a volume
# nobody seeded would otherwise run Codex with approvals on and a sandbox it
# cannot set up in this container, and every --sandbox-profile login starts
# as one.
RUN mkdir -p /etc/codex \
    && printf '%s\n' 'approval_policy = "never"' 'sandbox_mode = "danger-full-access"' \
        > /etc/codex/config.toml

ENV CARGO_HOME=/home/agent/.cargo

# Writable (ephemeral) prefix, so the agent can `npm install -g` a tool; see
# the Claude Dockerfile note. Codex itself is not installed there.
ENV NPM_CONFIG_PREFIX=/home/agent/.npm-global

# The directories that back named volumes, made by the agent so that each
# volume is agent-owned at its first mount, and the default working directory.
# That one is only for a container run by hand: the launchers override it with
# `docker run -w`, mounting the project at the same path it has on the host so
# that each project keeps its own agent memory and session history.
# @docker-only: Docker gives a new volume the owner of the image directory it is mounted on; Apptainer binds directories of the host.
USER agent
RUN mkdir -p /home/agent/.codex /home/agent/.cargo
WORKDIR /workspace
USER root

# Codex, under /opt/agent-sandbox with the rest of what the sandbox itself
# runs, and not in the agent's npm prefix. Keep this the last step that does
# any work, and CODEX_VERSION declared here and no earlier: the launcher
# rebuilds the image for every Codex release, and a build argument makes every
# RUN after its ARG line run again. Declared at the top of the file, as it was
# until v1.8.1, each release reinstalled the toolchains as well.
# @docker-only: under Apptainer the launcher installs Codex into a directory of the host and binds it here, so that a Codex release does not mean building an image.
ARG CODEX_VERSION=latest
RUN HOME=/root npm install -g --prefix /opt/agent-sandbox/codex @openai/codex@${CODEX_VERSION} \
    && rm -rf /root/.npm

USER agent
# The agent's own prefix first: a `npm install -g` in a session wins, as it
# did when Codex shared that prefix.
ENV PATH=/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH
__SANDBOX_ASSET_EOF__
}
ASSET_DOCKERFILE=$(__asset_ASSET_DOCKERFILE)
__asset_ASSET_LAUNCHER() {
cat <<'__SANDBOX_ASSET_EOF__'
#!/usr/bin/env bash
# codex-sandbox — run Codex CLI sandboxed in the current directory.
#
# Installed by the agent-sandbox installer (v1.11.0):
#   curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh | bash
# Edits here are backed up, not preserved, when you upgrade.
#
# Autonomy comes from Codex's configuration inside the container
# (approval_policy = "never", sandbox_mode = "danger-full-access"),
# not from a command-line flag: /etc/codex/config.toml in the image sets it
# for every login, and ~/.codex/config.toml in the config volume overrides it.
set -uo pipefail

AGENT=codex
AGENT_BIN=codex
AGENT_NAME="Codex CLI"
IMAGE_BASENAME=codex-sandbox
LAUNCHER_NAME=codex-sandbox
# What --sandbox-doctor reaches through the proxy, under the Apptainer runtime.
AGENT_API_HOST=api.openai.com

# --- shared launcher machinery (generated; see https://github.com/mriffle/llm-cli-docker-sandbox) ----------------
SANDBOX_VERSION="1.11.0"
RAW_BASE="https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main"
REPO_URL="https://github.com/mriffle/llm-cli-docker-sandbox"

have() { command -v "$1" >/dev/null 2>&1; }
ldie() { printf 'sandbox: %s\n' "$*" >&2; exit 1; }
lwarn() { printf 'sandbox: %s\n' "$*" >&2; }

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
# physical name. Nothing when it is no link.
led_to() {
    [ -L "$1" ] || return 0
    ( unset CDPATH; cd -- "$1" 2>/dev/null && pwd -P ) || true
}

# True for a link that cannot be followed to a directory from here, so that
# nobody can say where it leads: to a directory its owner has closed (a
# session can do that to its own login, `chmod 000`), to one below a
# directory that is closed, to scratch space that is not mounted on this
# machine, or to what is no directory. `rm -rf` of the name removes the link
# alone, and whatever login it led to is still there.
link_unread() {
    [ -L "$1" ] && [ -z "$(led_to "$1")" ]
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

# Take a directory of the sandbox's own away, and with it what it leads to
# when it is a link. A login kept on scratch space, by a home with a quota, is
# a link in the state directory: `rm -rf` of the name removes the link alone,
# and the credentials stay at the far end with nothing left that names them.
# 0 when nothing of it is left. A link to the root or to something the home
# directory is in is no login, and is left alone.
# remove_through PATH LED: LED is what the caller's led_to said, and its checks
# were made of: where PATH leads elsewhere by now, nothing is deleted. Where the
# user was asked first, the caller looks again at the whole of it before this.
remove_through() {
    local path=$1 target
    ! link_unread "$path" || return 1
    target=$(led_to "$path")
    [ "$target" = "$2" ] || return 1
    if [ -n "$target" ]; then
        ! no_login_dir "$target" || return 1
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

sandbox_user() {
    if [ -n "${SANDBOX_FAKE_USER:-}" ]; then printf '%s' "$SANDBOX_FAKE_USER"
    elif [ -n "${USER:-}" ]; then printf '%s' "$USER"
    else id -un
    fi
}

# --- login profiles --------------------------------------------------------
# A profile is a second login for the same host user: its own config volume
# and nothing else. Both agents keep a login, and everything recorded under
# it, in one directory (CLAUDE_CONFIG_DIR, CODEX_HOME), and that directory is
# the config volume, so a different volume is a different account. Nothing
# is shared or copied between profiles. What a profile may be called is
# profile_valid, in src/lib/shared.sh: the installer goes by the same rule
# when it lists the profiles there are.

# The default login keeps the name it has always had. A profile gets a prefix
# of its own rather than a suffix on that name: user names go into these
# unchanged and may contain dashes, so claude-config-bob-work could be bob's
# profile "work" or the default login of a user called bob-work.
config_volume_name() {
    if [ -n "${SANDBOX_PROFILE:-}" ]; then
        printf '%s-profile-%s-%s' "$AGENT" "$SANDBOX_PROFILE" "$(sandbox_user)"
    else
        printf '%s-config-%s' "$AGENT" "$(sandbox_user)"
    fi
}

# This user's profiles for this agent, one per line. A name that does not
# validate is somebody else's volume: for bob, claude-profile-a-work-bob
# reads as "a-work", which no profile can be called, and it is in fact
# profile "a" of the user work-bob.
profile_names() {
    local prefix suffix vol name
    prefix="$AGENT-profile-"
    suffix="-$(sandbox_user)"
    docker volume ls -q 2>/dev/null | while IFS= read -r vol; do
        case "$vol" in "$prefix"*"$suffix") ;; *) continue ;; esac
        name=${vol#"$prefix"}
        name=${name%"$suffix"}
        if profile_valid "$name"; then printf '%s\n' "$name"; fi
    done
}

# Whether docker can mount one directory of a volume (`--mount ...,
# volume-subpath=DIR`), which arrived with Docker Engine 26, API 1.45. The
# client's figure is the one to read: it is the version the client and the
# daemon have agreed to speak, so it is too low when either of them is too old.
DOCKER_SUBPATH_API=1.45
docker_api_version() {
    docker version -f '{{.Client.APIVersion}}' 2>/dev/null | tr -d ' \r\n'
}
docker_has_subpath() {
    local api
    api=$(docker_api_version)
    [ -n "$api" ] || return 1
    ! version_gt "$DOCKER_SUBPATH_API" "$api"
}

# What an agent's launcher needs done before a session runs under a profile.
# Called before the profile's own volume is created, so that a launch it
# refuses leaves nothing behind. Overridden by claude-sandbox.
# shellcheck disable=SC2317
agent_profile_prepare() { :; }

# Says which login this session uses, every time: the mistake to guard against
# is a work repository opened under the personal account. A profile whose
# volume does not exist yet is created here, out loud, so that a mistyped name
# is noticed and not just met with a login prompt. Docker fills the empty
# volume from the image at its first mount, which is what makes it the agent
# user's.
ensure_profile_volume() {
    [ -n "${SANDBOX_PROFILE:-}" ] || return 0
    agent_profile_prepare
    if docker volume inspect "$CONFIG_VOL" >/dev/null 2>&1; then
        lwarn "profile $SANDBOX_PROFILE"
        return 0
    fi
    lwarn "profile $SANDBOX_PROFILE is new: it starts with no login and no settings of its own"
    lwarn "  (not the name you meant? remove it with: $LAUNCHER_NAME --sandbox-delete-profile $SANDBOX_PROFILE)"
    docker volume create "$CONFIG_VOL" >/dev/null \
        || ldie "could not create the docker volume $CONFIG_VOL"
}

cache_dir() { printf '%s' "${XDG_CACHE_HOME:-$HOME/.cache}/agent-sandbox"; }
state_dir() { printf '%s' "${SANDBOX_STATE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/agent-sandbox}"; }

# Absolute path to this launcher, so tmux can re-invoke it from any cwd.
launcher_self() {
    case "$0" in
        /*) printf '%s' "$0" ;;
        */*) printf '%s' "$(cd "$(dirname "$0")" && pwd)/$(basename "$0")" ;;
        *) command -v "$0" 2>/dev/null || printf '%s' "$0" ;;
    esac
}

# At most one network call per day, 2s ceiling, silent when offline, and the
# timestamp is written *before* the request so a flaky network cannot turn
# every launch into a stalled one.
update_check() {
    [ -z "${SANDBOX_NO_UPDATE_CHECK:-}" ] || return 0
    have curl || return 0
    local cache latest
    cache="$(cache_dir)/$AGENT.lastcheck"
    mkdir -p "$(cache_dir)" 2>/dev/null || return 0
    if [ -f "$cache" ] && [ -n "$(find "$cache" -mmin -1440 2>/dev/null)" ]; then
        return 0
    fi
    : > "$cache" 2>/dev/null || true
    latest=$(curl -fsSL --max-time 2 "$RAW_BASE/VERSION" 2>/dev/null | head -1 | tr -d ' \r\n')
    [ -n "$latest" ] || return 0
    if version_gt "$latest" "$SANDBOX_VERSION"; then
        lwarn "v$latest of the sandbox is available (you have v$SANDBOX_VERSION)"
        lwarn "upgrade with: $(launcher_cmd) --sandbox-upgrade   (or SANDBOX_NO_UPDATE_CHECK=1 to silence)"
    fi
}

# Listing the logins needs the image, to ask the agent who each one is, but
# must not create the profile it was started under; hence two functions.
ensure_docker_and_image() {
    require_image
    ensure_profile_volume
}

# Each way Docker can be missing ends the launch. What is said after the
# error changes nothing about it: that Apptainer is on this machine, where it
# is. The launch never turns to it.
require_image() {
    if ! have docker; then
        lwarn "docker is not installed or not on PATH — see $REPO_URL"
        apptainer_hint
        exit 1
    fi
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then return 0; fi
    if ! docker info >/dev/null 2>&1; then
        lwarn "cannot reach the docker daemon (is it running, and are you in the docker group?)"
        apptainer_hint
        exit 1
    fi
    printf 'sandbox: image %s does not exist.\n' "$IMAGE" >&2
    printf 'sandbox: install it with:\n  curl -fsSL %s/install/%s.sh | bash\n' "$RAW_BASE" "$AGENT" >&2
    apptainer_hint_if_set_up
    exit 1
}

# Docker demands [a-zA-Z0-9][a-zA-Z0-9_.-]* — project directories do not.
# Note the printf: piping `basename` into tr would turn its trailing newline
# into another separator and leave every name with a stray dash.
project_slug() {   # [DIRECTORY], the one the launch is made in if none is given
    local base=${1:-$PWD}
    base=${base##*/}
    [ -n "$base" ] || base=root
    printf '%s' "$base" | tr -c 'a-zA-Z0-9_.-' '-'
}

container_name() {
    printf '%s-%s-%s%s-%s' "$AGENT" "$(sandbox_user)" "$(project_slug)" \
        "${SANDBOX_PROFILE:+-$SANDBOX_PROFILE}" "$(date +%s)"
}

short_hash() {
    if have sha256sum; then printf '%s' "$1" | sha256sum | cut -c1-6
    elif have shasum; then printf '%s' "$1" | shasum -a 256 | cut -c1-6
    else printf '%s' "$1" | cksum | cut -d' ' -f1 | cut -c1-6
    fi
}

# --- where the project lives inside the container --------------------------
# Both agents key their per-project state on the *working directory string*:
# Claude Code stores session transcripts and memory under
# ~/.claude/projects/<cwd-slugified>/, records per-project approvals and trust
# under that path in .claude.json, and Codex writes the cwd into every rollout
# for `codex resume`. Mount every project at a fixed /workspace and all of them
# are one project to the agent — one shared memory store, one mixed resume
# list, approvals leaking between repositories. Mirroring the host path keeps
# each project distinct, and has the side benefit that paths the agent prints
# are paths that resolve on the host.

# Physical, not bash's logical $PWD. Reaching one project through a symlink
# must not look like a second project, or it acquires a second memory store.
host_workdir() {
    local p
    if [ -n "${SANDBOX_FAKE_PWD:-}" ]; then printf '%s' "$SANDBOX_FAKE_PWD"; return; fi
    p=$(pwd -P 2>/dev/null) || p=$PWD
    one_root "$p"
}

# A physical path with one slash at its head. POSIX leaves a path that begins
# with exactly two to the implementation, and bash keeps them: after
# `cd //usr`, `pwd -P` says //usr. No refusal's pattern matches that
# spelling: "/$HOME" would be mounted writable where $HOME is refused, and
# //usr/share would be a second identity for the project at /usr/share.
# Every path that is judged or mounted comes through here.
one_root() {
    local p=$1
    while :; do
        case "$p" in //*) p=${p#/} ;; *) break ;; esac
    done
    printf '%s' "$p"
}

# The host path, unless mirroring it would land the mount *on* the container's
# own filesystem instead of in a fresh directory. Mounting under a system
# directory (/opt/proj, /tmp/proj, macOS's /var/folders/x/proj) is fine —
# docker just creates it — so only these exact paths fall back:
#   /, /home and the bare top-level directories, which the image needs,
#   /home/agent, which is the agent's own home: a host user actually named
#   `agent` would otherwise expose their entire home directory to a session
#   that is supposed to see nothing but the project, and
#   /opt/agent-sandbox and everything in it, where the image keeps what the
#   sandbox itself runs: the entrypoint, and the agent where it is baked in.
# The fallback warns. A silent one would rebuild the collision invisibly.
# True for a path that must not be mounted over inside the container: not
# absolute, one of the reserved directories above, the agent's own home, or
# the sandbox's own directory. Shared by the project mount and by --sandbox-ro.
reserved_container_path() {
    case "$1" in
        /home/agent|/home/agent/*) return 0 ;;
        /opt/agent-sandbox|/opt/agent-sandbox/*) return 0 ;;
        /|/bin|/boot|/dev|/etc|/home|/lib|/lib32|/lib64|/media|/mnt|/opt) return 0 ;;
        /proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var) return 0 ;;
        /*) ;;
        *) return 0 ;;
    esac
    apptainer_own_path "$1"
}

# The paths Apptainer itself, and the sandbox under it, use inside a session:
# where the proxy's socket is bound, and what Apptainer puts in every image.
# Reserved under the Apptainer runtime only. In a Docker container they mean
# nothing, and a project that happens to live at one of them on the host has
# always been mirrored there.
apptainer_own_path() {
    [ "${RUNTIME:-docker}" = apptainer ] || return 1
    case "$1" in
        /egress|/egress/*|/.singularity.d|/.singularity.d/*) return 0 ;;
        /singularity|/singularity/*|/environment|/environment/*) return 0 ;;
    esac
    return 1
}

# Why SANDBOX_WORKDIR cannot be used, or nothing when it can. It is not held
# to the list above: any value is used as given, and /home/agent/proj, /srv
# and /mnt all work. The exception is a value that would mount the project
# over the sandbox's own directory, because that session could not start: the
# image's entrypoint would be under the mount. /opt is its parent, and hides
# it just the same.
#
# It is judged as the path it names: /opt/ and /opt//agent-sandbox are /opt
# and /opt/agent-sandbox to docker and to Apptainer, and passed as they were
# written.
workdir_refusal() {
    local w=${SANDBOX_WORKDIR:-}
    while :; do
        case "$w" in
            *//*) w="${w%%//*}/${w#*//}" ;;
            ?*/)  w=${w%/} ;;
            *)    break ;;
        esac
    done
    case "$w" in
        /opt|/opt/agent-sandbox|/opt/agent-sandbox/*)
            printf 'SANDBOX_WORKDIR=%s would mount the project over /opt/agent-sandbox, where the image keeps what the sandbox itself runs' "$SANDBOX_WORKDIR"
            return ;;
    esac
    if [ -n "$w" ] && apptainer_own_path "$w"; then
        printf 'SANDBOX_WORKDIR=%s would mount the project over a path that Apptainer and the sandbox use inside a session' "$SANDBOX_WORKDIR"
    fi
}

# Why a session may not start in this directory, or nothing when it may. The
# agent gets the whole directory it is started in, writable: started in the
# home directory, or above it, that is the ssh keys, every login and every
# project, which is all that the sandbox is there to keep from it. It is an easy
# mistake, since a new terminal opens there.
home_refusal() {
    local home src what
    # 1 and nothing else: a protection is not to go because somebody wrote 0.
    [ "${SANDBOX_ALLOW_HOME:-}" != 1 ] || return 0
    home=$(resolve_host_path "${HOME:-}") || return 0
    src=$(host_workdir)
    path_within "$home" "$src" || return 0
    # Under Apptainer that is refused already where the logins are kept in the
    # home directory, as they mostly are, and nothing overrides it.
    if [ "$RUNTIME" = apptainer ] && [ -n "$(apptainer_mount_refusal "$src")" ]; then return 0; fi
    what="contains your home directory"
    [ "$src" != "$home" ] || what="is your home directory"
    printf '%s %s, and the agent would get everything in it, ssh keys and logins included. Start in a project instead (SANDBOX_ALLOW_HOME=1 overrides this)' "$src" "$what"
}

container_workdir() {
    local p
    if [ -n "${SANDBOX_WORKDIR:-}" ]; then printf '%s' "$SANDBOX_WORKDIR"; return; fi
    p=$(host_workdir)
    if reserved_container_path "$p"; then p=''; fi
    if [ -z "$p" ]; then
        lwarn "cannot mirror $(host_workdir) inside the container; using /workspace"
        lwarn "(the agent's memory and session history there are shared with other such projects)"
        p=/workspace
    fi
    printf '%s' "$p"
}

# --- what a session is given -------------------------------------------------
# The environment a session gets and the extra host paths it sees are worked
# out once, here, in a form that belongs to no container runtime. Whatever
# starts the container turns them into its own arguments (docker_env_args and
# docker_bind_args, for Docker), and nothing above that point knows which
# arguments those are.
#
# The environment is one list, in the order the session is to receive it.
# Three arrays, index for index, because bash 3.2 has nothing better: the
# name, the value, and whether the value is a secret. A secret must never
# reach a command line, and how to keep it off one is the runtime's business.
SESSION_ENV_NAMES=()
SESSION_ENV_VALUES=()
SESSION_ENV_SECRET=()

session_env_reset() { SESSION_ENV_NAMES=(); SESSION_ENV_VALUES=(); SESSION_ENV_SECRET=(); }
session_env_add() {
    SESSION_ENV_NAMES+=("$1"); SESSION_ENV_VALUES+=("$2"); SESSION_ENV_SECRET+=(0)
}
session_secret_add() {
    SESSION_ENV_NAMES+=("$1"); SESSION_ENV_VALUES+=("$2"); SESSION_ENV_SECRET+=(1)
}

# Docker's form of the list above, into DOCKER_ENV_ARGS.
#
# A secret goes by name only: docker copies a bare `-e NAME` from its own
# environment, so the value is exported here and the argument carries the
# name. `-e NAME=value` would put a token in the docker CLI's argv, which
# stays attached all session, and any user on the host can read argv with `ps`
# (/proc/PID/cmdline is 0444; /proc/PID/environ is readable only by its owner).
DOCKER_ENV_ARGS=()
docker_env_args() {
    local i=0
    DOCKER_ENV_ARGS=()
    while [ "$i" -lt "${#SESSION_ENV_NAMES[@]}" ]; do
        if [ "${SESSION_ENV_SECRET[$i]}" = 1 ]; then
            export "${SESSION_ENV_NAMES[$i]}=${SESSION_ENV_VALUES[$i]}"
            DOCKER_ENV_ARGS+=(-e "${SESSION_ENV_NAMES[$i]}")
        else
            DOCKER_ENV_ARGS+=(-e "${SESSION_ENV_NAMES[$i]}=${SESSION_ENV_VALUES[$i]}")
        fi
        i=$((i + 1))
    done
}

# --- git -------------------------------------------------------------------
# Identity always, a credential only on request. Both travel as environment;
# no new host path is ever mounted.
#
# GIT_CONFIG_COUNT/KEY/VALUE is real git config, so `git config --get
# user.email` reads back correctly inside the container. GIT_AUTHOR_* would set
# the commit but leave the config empty, and hooks read the config.
#
# Every probe here is best-effort. No git on the host, no identity configured,
# a directory that is not a repository — each must leave the launch untouched.
GIT_ENV_COUNT=0

# The helper git runs in the container for one host. $1 is the suffix of the
# pair of variables that host's credential travels in: empty for the first
# host, _2, _3 and so on for any others.
#
# Single quotes are deliberate: those variables expand in the container's
# shell, from the environment passed alongside — not here, and not at build
# time.
git_cred_helper() {
    # shellcheck disable=SC2016  # the $VARs belong to the container, not this shell
    printf '!f(){ test "$1" = get && printf "username=%%s\\npassword=%%s\\n" "$SANDBOX_GIT_USER%s" "$SANDBOX_GIT_TOKEN%s"; }; f' "$1" "$1"
}

git_env_add() {
    session_env_add "GIT_CONFIG_KEY_$GIT_ENV_COUNT" "$1"
    session_env_add "GIT_CONFIG_VALUE_$GIT_ENV_COUNT" "$2"
    GIT_ENV_COUNT=$((GIT_ENV_COUNT + 1))
}

# `git config --get` exits 1 for an unset key. That is the normal case, not a
# failure worth reporting.
git_config_get() { git config --get "$1" 2>/dev/null || printf ''; }

# A remote URL's host, and only for https — an ssh or scp-style remote never
# consults a credential helper, so there is nothing useful to forward.
git_url_host() {
    local url=$1
    case "$url" in
        https://*|http://*) ;;
        *) return 1 ;;
    esac
    url=${url#*://}
    url=${url%%/*}
    url=${url#*@}
    [ -n "$url" ] || return 1
    # The URL is the project's to write, and its host is printed: with a
    # newline in it, the rest would be a line in this launcher's own voice.
    # No host has a control character or a space in it.
    case "$url" in *[[:cntrl:][:space:]]*) return 1 ;; esac
    printf '%s' "$url"
}

# The account a remote's URL names (https://work@host/...), or nothing. git
# asks its helpers for that account, and so must the launcher: asked for the
# host alone, a store answers with whichever account it has first, and a
# session is handed another account's token. Decoded as git decodes it (an
# address for a name is written me%40example.com), and without a password
# that follows it. The URL is the project's to write, and the name goes into
# the request on a line of its own: one with a control character in it is no
# name.
git_url_user() {
    local url=$1 u
    case "$url" in
        https://*|http://*) ;;
        *) return 0 ;;
    esac
    url=${url#*://}
    url=${url%%/*}
    case "$url" in *@*) ;; *) return 0 ;; esac
    u=${url%%@*}
    u=${u%%:*}
    # A % that does not begin two hexadecimal digits is no escape, and what
    # it would decode to is nobody's name. Nor is one with a zero byte in it,
    # which the shell would drop in silence, leaving another name.
    case "$u" in *%|*%?|*%[!0-9A-Fa-f]*|*%?[!0-9A-Fa-f]*|*%00*) return 0 ;; esac
    u=${u//\\/\\\\}
    # With a letter after it, which is taken off again: $( ) drops a line
    # break at the end, and `work%0A` would be the name `work`.
    u=$(printf '%bx' "${u//%/\\x}" 2>/dev/null) || return 0
    u=${u%x}
    case "$u" in ''|*[[:cntrl:]]*) return 0 ;; esac
    printf '%s' "$u"
}

# A value out of the project's git config, as it is shown on a terminal:
# without its control characters. What the session is given is the value whole.
shown() { printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177'; }

# `git credential fill` for HOST, from outside every repository.
#
# git runs what credential.helper and core.askPass name, and takes them from
# the repository it is started in as readily as from the user's own files. The
# project's .git/config is the session's to write: asked from the project, git
# runs a command that a session has left there, on the host, as the user. So
# it is asked from the root directory, where the project's settings do not
# reach.
#
# The user's own can depend on the project all the same (includeIf "gitdir:"
# picks an account by directory), so those are read here and handed over: every
# credential setting that is not the repository's, in the order git had them,
# after the empty value that clears the list. Through the environment, since a
# helper may be written with a password in it. A git too old for either half
# (2.26, 2.31) cannot be handed anything, and is asked only where there is
# nothing to hand over: see git_asks_alike.
#
# One setting is taken from the repository too: credential.<url>.username. It
# is how somebody with two accounts on one host says which of them a project
# belongs to, and it runs nothing. Left out, the helper answers with the other
# account's token and nobody is told. It is asked for by the host's URL, as
# git itself looks it up, and goes into the request. The other way of saying
# it is in the remote's own URL (git_url_user), which git reads first: so
# does this, for the origin of the directory the launch is made in.
#
# And one more, which is not a helper but the lack of one: a helper setting
# with an empty value. That is how a repository says "no credential helper
# here", by clearing the list before it, and it runs nothing either. Left out,
# a repository that says so is given the token of the user's own helper, where
# v1.8.1 forwarded none. It is handed over under its own key and in its own
# place, and git does the matching of a URL in the key.
git_host_fill() {
    local host=$1 scope entry n user='' url
    url=$(git config --get remote.origin.url 2>/dev/null) || url=''
    if [ -n "$url" ] && [ "$(git_url_host "$url")" = "$host" ]; then user=$(git_url_user "$url"); fi
    [ -n "$user" ] || user=$(git config --get-urlmatch credential.username "https://$host" 2>/dev/null) || user=''
    case "$user" in *'
'*) user='' ;; esac
    (
        n=${GIT_CONFIG_COUNT:-0}
        case "$n" in ''|*[!0-9]*) n=0 ;; esac
        export "GIT_CONFIG_KEY_$n=credential.helper" "GIT_CONFIG_VALUE_$n="
        n=$((n + 1))
        while IFS= read -r -d '' scope && IFS= read -r -d '' entry; do
            # A setting with no value at all has no newline either, and would
            # be handed over with its name for a value. No test can show this
            # line at work: git itself stops at such a setting in the
            # credential section ("missing value"), from the user's own file
            # and wherever it is asked, so there is no answer either way.
            case "$entry" in *'
'*) ;; *) continue ;; esac
            case "$scope" in
                system|global|command) ;;
                local|worktree)
                    case "${entry%%
*}" in credential.helper|credential.*.helper) ;; *) continue ;; esac
                    [ -z "${entry#*
}" ] || continue ;;
                *) continue ;;
            esac
            export "GIT_CONFIG_KEY_$n=${entry%%
*}" "GIT_CONFIG_VALUE_$n=${entry#*
}"
            GIT_CONFIG_COUNT=$((n + 1))
            export GIT_CONFIG_COUNT
            n=$((n + 1))
        done < <(git config --show-scope -z --get-regexp '^credential\.' 2>/dev/null)
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
        cd / || exit 1
        printf 'protocol=https\nhost=%s\n%s\n' "$host" "${user:+username=$user
}" | GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null
    )
}

# Whether this git can be handed settings in its environment (from 2.31) and
# say whose a setting is (from 2.26), which is what git_host_fill is made of.
# One question answers both: a setting that exists only in the environment,
# asked for with its scope. Asked from outside every repository, since it is
# about git and not about the project. Found once a launch.
GIT_KNOWS=''
git_knows() {
    if [ -z "$GIT_KNOWS" ]; then
        GIT_KNOWS=no
        if [ "$( unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
                 cd / 2>/dev/null || exit 1
                 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=sandbox.probe GIT_CONFIG_VALUE_0=yes \
                     git config --show-scope --get sandbox.probe 2>/dev/null | tr '\t' ' ' )" = 'command yes' ]; then
            GIT_KNOWS=yes
        fi
    fi
    [ "$GIT_KNOWS" = yes ]
}

# The credential settings git has where it stands, as one text. Not the
# account's names: those are read in the project and put into the request
# whichever git this is.
git_cred_settings() {
    local entry out=''
    while IFS= read -r -d '' entry; do
        case "${entry%%
*}" in credential.username|credential.*.username) continue ;; esac
        out="$out$entry
--
"
    done < <(git config -z --get-regexp '^credential\.' 2>/dev/null)
    printf '%s' "$out"
}

# For a git that cannot be handed anything: whether it has the same credential
# settings outside the project as in it. Then asking from outside is asking
# the same question, and nothing is lost. Where they differ, something is: a
# setting of the user's own that depends on the directory (includeIf), or one
# the repository makes, a helper to be passed over or the empty one that says
# "none here". Such a git cannot be told either, and asked from outside it
# answers with the user's unconditional helper: another account's token than
# v1.8.1 forwarded, or a token where v1.8.1 found none, and nothing said.
# Ubuntu 20.04 has git 2.25. So there nothing is forwarded, and that is said.
git_asks_alike() {
    local here there
    here=$(git_cred_settings)
    there=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd / 2>/dev/null || exit 0; git_cred_settings)
    [ "$here" = "$there" ]
}

git_version() { git --version 2>/dev/null | sed -n 's/^[^0-9]*\([0-9][0-9.]*\).*/\1/p' | head -1; }

# The credential settings of the repository git is started in that
# git_host_fill passed over and that git would have used for HOST, into
# GIT_REPO_PASSED: a helper of its own, for every host or under a URL that
# names this one, and any other setting but the two that are honoured (the
# account's name, and an empty helper). Each as credential.<variable>, once,
# the helper first. Whoever set one on purpose has to be told, or all they see
# is that no credential is stored, or another account's token than before:
# the user's own helper may read such a setting for itself (Git Credential
# Manager does), and asked from outside the repository it no longer finds it.
# Reading the settings runs nothing. A git that cannot say whose a setting is
# (before 2.26) says nothing here.
GIT_REPO_PASSED=()
git_repo_passed() {
    local host=$1 scope entry key var seen helper=''
    GIT_REPO_PASSED=()
    while IFS= read -r -d '' scope && IFS= read -r -d '' entry; do
        case "$scope" in local|worktree) ;; *) continue ;; esac
        key=${entry%%
*}
        # Under a URL: only one that names this host.
        case "$key" in
            credential.*.*) case "$key" in credential.*"$host"*.*) ;; *) continue ;; esac ;;
        esac
        var=${key##*.}
        case "$var" in
            username) continue ;;
            helper)
                # An empty value clears the list, and is no helper.
                case "$entry" in *'
'?*) helper=1 ;; esac
                continue ;;
        esac
        for seen in ${GIT_REPO_PASSED[@]+"${GIT_REPO_PASSED[@]}"}; do
            [ "$seen" != "credential.$var" ] || continue 2
        done
        GIT_REPO_PASSED+=("credential.$var")
    done < <(git config --show-scope -z --get-regexp '^credential\.' 2>/dev/null)
    [ -z "$helper" ] || GIT_REPO_PASSED=(credential.helper ${GIT_REPO_PASSED[@]+"${GIT_REPO_PASSED[@]}"})
    [ "${#GIT_REPO_PASSED[@]}" -gt 0 ]
}

# "a", "a and b", "a, b and c".
names_joined() {
    local out='' i=1 w
    for w in "$@"; do
        if [ "$i" -eq 1 ]; then out=$w
        elif [ "$i" -eq "$#" ]; then out="$out and $w"
        else out="$out, $w"
        fi
        i=$((i + 1))
    done
    printf '%s' "$out"
}

# Said only when git's helpers were asked (GIT_CRED_ASKED): a token from the
# environment or from gh comes before any helper, the repository's included,
# and always did.
git_repo_note() {
    [ -n "$GIT_CRED_ASKED" ] || return 0
    git_repo_passed "$1" || return 0
    if [ "${#GIT_REPO_PASSED[@]}" -eq 1 ]; then
        lwarn "--sandbox-git: the ${GIT_REPO_PASSED[0]} this repository sets is not used for $1,"
        lwarn "  because a session can change it. Set it in your global git config instead."
    else
        lwarn "--sandbox-git: the $(names_joined "${GIT_REPO_PASSED[@]}") this repository sets are not used for $1,"
        lwarn "  because a session can change them. Set them in your global git config instead."
    fi
}

# The hosts a credential could be forwarded for, into GIT_HOSTS.
#
# A repository answers for itself: its origin's host, or nothing when that is
# not https. A directory with no origin at all is taken to be an umbrella over
# several clones, and the hosts come from the repositories directly below it.
# Without that, --sandbox-git forwards nothing from such a directory, and the
# agent can push from none of the repositories it has been handed.
#
# One level, and only when there is no origin here: a repository's own remote
# is never widened by whatever happens to be checked out underneath it.
# GIT_HOSTS_BELOW says which case it was, so the caller can name what it found.
GIT_HOSTS=()
GIT_HOSTS_BELOW=''
git_find_hosts() {
    local url d h seen
    GIT_HOSTS=()
    GIT_HOSTS_BELOW=''

    url=$(git config --get remote.origin.url 2>/dev/null) || url=''
    if [ -n "$url" ]; then
        h=$(git_url_host "$url") || return 0
        GIT_HOSTS=("$h")
        return 0
    fi

    GIT_HOSTS_BELOW=1
    for d in ./*/; do
        # A .git entry first, so git is never asked about a plain directory —
        # there it would answer for whatever repository encloses this one.
        [ -e "$d.git" ] || continue
        url=$(git -C "$d" config --get remote.origin.url 2>/dev/null) || continue
        h=$(git_url_host "$url") || continue
        # ${arr[@]+...}: expanding an empty array under `set -u` is fatal on
        # bash 3.2.
        for seen in ${GIT_HOSTS[@]+"${GIT_HOSTS[@]}"}; do
            [ "$seen" != "$h" ] || continue 2
        done
        GIT_HOSTS+=("$h")
    done
}

GIT_CRED_USER=''
GIT_CRED_TOKEN=''
GIT_CRED_ASKED=''
GIT_CRED_TOO_OLD=''     # git was not asked: it is too old for this project
git_resolve_cred() {
    local host=$1 line out
    GIT_CRED_USER=''; GIT_CRED_TOKEN=''; GIT_CRED_ASKED=''; GIT_CRED_TOO_OLD=''

    if [ "$host" = github.com ] && [ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ]; then
        GIT_CRED_USER=x-access-token
        GIT_CRED_TOKEN=${GH_TOKEN:-${GITHUB_TOKEN:-}}
        return 0
    fi

    if have gh; then
        out=$(gh auth token --hostname "$host" 2>/dev/null | head -1 | tr -d ' \r\n')
        if [ -n "$out" ]; then
            GIT_CRED_USER=x-access-token
            GIT_CRED_TOKEN=$out
            return 0
        fi
    fi

    # The host's own credential store answers here — keychain, GCM, libsecret or
    # a plain file — so the container never learns which backend is in use.
    # GIT_TERMINAL_PROMPT=0 is load-bearing: without it git prompts on /dev/tty
    # and the launch hangs instead of quietly declining.
    if ! git_knows && ! git_asks_alike; then
        GIT_CRED_TOO_OLD=1
        return 1
    fi
    GIT_CRED_ASKED=1
    out=$(git_host_fill "$host")
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            username=*) GIT_CRED_USER=${line#*=} ;;
            password=*) GIT_CRED_TOKEN=${line#*=} ;;
        esac
    done <<EOF
$out
EOF
    [ -n "$GIT_CRED_TOKEN" ]
}

# The git part of the session's environment, appended to the list above.
git_session_env() {
    local name email host sfx n=0
    GIT_ENV_COUNT=0
    [ -z "${SANDBOX_NO_GIT:-}" ] || return 0
    have git || return 0

    name=$(git_config_get user.name)
    email=$(git_config_get user.email)
    [ -z "$name" ]  || git_env_add user.name "$name"
    [ -z "$email" ] || git_env_add user.email "$email"

    if [ -n "${SANDBOX_GIT:-}" ]; then
        git_find_hosts
        if [ "${#GIT_HOSTS[@]}" -eq 0 ]; then
            if [ -n "$GIT_HOSTS_BELOW" ]; then
                lwarn "--sandbox-git: no https remote here or in a repository directly below; nothing to forward"
            else
                lwarn "--sandbox-git: no https remote here; nothing to forward"
            fi
        else
            for host in "${GIT_HOSTS[@]}"; do
                if ! git_resolve_cred "$host"; then
                    if [ -n "$GIT_CRED_TOO_OLD" ]; then
                        lwarn "--sandbox-git: nothing is forwarded for $host. This git ($(git_version)) is too old to be asked"
                        lwarn "  for a credential without running what the repository's own configuration says,"
                        lwarn "  and the credential settings it has in this project are not the ones it has"
                        lwarn "  outside it. git 2.31 or later is needed for --sandbox-git here."
                        continue
                    fi
                    lwarn "--sandbox-git: no credential stored for $host; pushing will fail"
                    git_repo_note "$host"
                    continue
                fi
                # The first credential keeps the plain names; each further
                # host gets a numbered pair of its own, so its helper can
                # only ever hand out its own token.
                n=$((n + 1))
                sfx=''
                [ "$n" -eq 1 ] || sfx="_$n"
                # As secrets: the value is the runtime's to deliver, and
                # never on a command line (see docker_env_args).
                session_secret_add "SANDBOX_GIT_USER$sfx" "$GIT_CRED_USER"
                session_secret_add "SANDBOX_GIT_TOKEN$sfx" "$GIT_CRED_TOKEN"
                # And once more under the name gh reads. gh asks no git
                # helper: without this the agent could push and gh would say
                # that nobody is logged in. For github.com alone. Another host
                # may be GitHub Enterprise or no GitHub at all, and what gh
                # needs for one (GH_HOST) breaks it in a github.com clone.
                [ "$host" != github.com ] || session_secret_add GH_TOKEN "$GIT_CRED_TOKEN"
                git_env_add "credential.https://$host.helper" "$(git_cred_helper "$sfx")"
                # Found rather than asked for, so said out loud: which hosts
                # get a credential is no longer readable off one remote.
                [ -z "$GIT_HOSTS_BELOW" ] \
                    || lwarn "--sandbox-git: forwarding a credential for $host, the remote of a repository below this directory"
                # The credential is the user's own helper's answer, which may
                # be another account's than the repository's helper gave.
                git_repo_note "$host"
            done
        fi
    fi

    [ "$GIT_ENV_COUNT" -eq 0 ] || session_env_add GIT_CONFIG_COUNT "$GIT_ENV_COUNT"
}

# --- docker-out-of-docker --------------------------------------------------
# --sandbox-docker bind-mounts the host's Docker socket, so the agent can build
# images and run containers. What it starts are *siblings* on the host daemon,
# not children: their -v paths are resolved by that daemon, in host terms. That
# works here only because the project is mounted at its own host path — inside
# the container `-v "$PWD:/app"` names the same directory the daemon does. A
# path that is not under the project mount is a path the daemon does not have,
# and it silently gets an empty directory rather than an error.
#
# The flag hands over no privilege the user lacked: reaching the daemon at all
# means being able to run docker without sudo, which on a rootful daemon is
# already root-equivalent. What changes is who wields it — an autonomous,
# prompt-injectable session. Hence opt-in per launch, and a warning every time.
DOCKER_ARGS=()

# The installer version that first shipped a docker CLI inside the image.
DOCKER_CLI_SINCE=1.2.0

# The endpoint the host's own CLI would use: honours DOCKER_HOST and the active
# context, and needs no jq.
docker_endpoint() {
    local ep
    ep=$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null \
        | head -1 | tr -d ' \r\n')
    [ -n "$ep" ] || ep=${DOCKER_HOST:-}
    [ -n "$ep" ] || ep='unix:///var/run/docker.sock'
    printf '%s' "$ep"
}

# Only a unix socket can be handed through. tcp://, ssh:// and npipe:// have no
# file to mount, and mounting a path that does not exist would give the
# container an empty directory where it expects a daemon.
docker_socket_path() {
    local ep
    ep=$(docker_endpoint)
    case "$ep" in
        unix://*) printf '%s' "${ep#unix://}" ;;
        *) return 1 ;;
    esac
}

# The group the socket carries *once mounted* — the only number that matters,
# and not the one the host sees: Docker Desktop re-owns the socket inside its
# VM, so a host-side stat there answers about a different file. Ask the daemon.
#
# Deliberately no host-side fallback. It would be consulted exactly when the
# probe failed, and it is wrong precisely on the platforms where that is most
# likely — a confidently wrong GID buys a "permission denied" with nothing to
# point at. Empty means "unknown", and the caller says so out loud.
docker_socket_gid() {
    local sock=$1 gid
    # One line on purpose: `stat -c` is GNU-only, and both the portability
    # guard's exemption and the reader need to see that it runs in a container
    # (always Linux) rather than on a possibly-BSD host.
    gid=$(docker run --rm -v "$sock:/var/run/docker.sock" "$IMAGE" stat -c %g /var/run/docker.sock 2>/dev/null | head -1 | tr -d ' \r\n')
    case "$gid" in ''|*[!0-9]*) gid='' ;; esac
    printf '%s' "$gid"
}

docker_sock_args() {
    local sock gid built
    DOCKER_ARGS=()
    [ -n "${SANDBOX_DOCKER:-}" ] || return 0

    if ! sock=$(docker_socket_path); then
        ldie "--sandbox-docker: $(docker_endpoint) is not a unix socket, so there is nothing to mount"
    fi
    # Refuse rather than mount a path that is not there: docker would helpfully
    # create it on the host as a *directory* and mount that, so the agent would
    # find a directory where it expects a socket, and the host would be left
    # with a stray one.
    if [ ! -e "$sock" ]; then
        ldie "--sandbox-docker: the daemon's endpoint names $sock, which does not exist"
    fi

    # An image built before the CLI was bundled would take the socket and have
    # nothing to use it with. The installer's version label is local and free
    # to read, so this costs nothing and replaces a baffling "docker: command
    # not found" inside an autonomous session with a sentence at launch.
    built=$(docker image inspect -f '{{index .Config.Labels "sandbox.installer_version"}}' "$IMAGE" 2>/dev/null | tr -d ' \r\n')
    if [ -n "$built" ] && version_gt "$DOCKER_CLI_SINCE" "$built"; then
        lwarn "--sandbox-docker: this image was built by installer v$built, which"
        lwarn "  predates the bundled docker CLI — re-run the installer, or the"
        lwarn "  agent will find no docker command inside"
    fi

    lwarn "--sandbox-docker: this session can reach the host Docker daemon."
    lwarn "  The agent can start containers that mount any host path — your home"
    lwarn "  directory included — so the container is no longer a boundary."

    DOCKER_ARGS=(-v "$sock:/var/run/docker.sock")
    # A numeric GID needs no matching entry in the image's /etc/group, and
    # supplementary groups are applied before capabilities drop, so this works
    # alongside --cap-drop=ALL and --security-opt=no-new-privileges.
    gid=$(docker_socket_gid "$sock")
    if [ -n "$gid" ]; then
        DOCKER_ARGS+=(--group-add "$gid")
    else
        lwarn "--sandbox-docker: could not determine the socket's group; if docker"
        lwarn "  commands inside fail with 'permission denied', that is why"
    fi
}

# --- GPU -------------------------------------------------------------------
# An NVIDIA GPU is passed through by default whenever docker can hand one
# over. `--gpus all` has the NVIDIA Container Toolkit (or Docker Desktop's
# equivalent under WSL2) inject the device nodes, libcuda and nvidia-smi as the
# container starts. The image carries no CUDA of its own and needs none:
# PyTorch, JAX and the rest ship their CUDA runtime in their wheels and need
# only the driver's libcuda, which is what gets injected. It works under
# --cap-drop=ALL and no-new-privileges, as the non-root agent user; the toolkit
# does its work in a hook on the host, before the container's process exists.
#
# Unlike the docker socket this keeps the boundary: the agent gains a device,
# not a way out. What it does widen is the kernel surface the session can
# reach (the NVIDIA driver's), and the agent can take GPU time and memory that
# other work on the host wanted. Hence on by default, named at every launch,
# and --sandbox-no-gpu / SANDBOX_NO_GPU=1 to leave it out.
#
# Whether it works is asked of the daemon, never inferred from the host, for
# the reason the socket's group is: the daemon may be Docker Desktop's VM, a
# remote machine, or a local engine without the toolkit, and only it knows.
# The host is consulted for one thing only: whether asking is worth a container
# start. Without that gate every launch on every machine would pay for a probe
# that cannot succeed. --sandbox-gpu skips the gate (for a remote daemon with a
# GPU the client host shows no sign of) and makes a missing GPU fatal rather
# than quiet.
GPU_ARGS=()
GPU_NAMES=''        # set by gpu_probe: "NVIDIA GeForce RTX 4090, ..."
GPU_PROBE_ERR=''    # set by gpu_probe: docker's own complaint when it fails

# A sign of an NVIDIA driver on this host: Linux's control node, WSL2's
# passthrough of the Windows driver, or the driver's own tool. The suite pins
# SANDBOX_FAKE_NVIDIA_HOST, or it would depend on the machine running it.
nvidia_on_host() {
    case "${SANDBOX_FAKE_NVIDIA_HOST:-}" in
        yes) return 0 ;;
        no)  return 1 ;;
    esac
    [ -e /dev/nvidiactl ] || [ -e /usr/lib/wsl/lib/libcuda.so.1 ] || have nvidia-smi
}

# Ask the daemon for every GPU, under the session's own hardening so that the
# answer is the one the session would get, and list what reached the
# container. nvidia-smi is not in the image: the toolkit injects it alongside
# libcuda, so its presence is part of the answer.
gpu_probe() {
    local out line name
    GPU_NAMES=''; GPU_PROBE_ERR=''
    out=$(docker run --rm --gpus all --cap-drop=ALL --security-opt=no-new-privileges \
        "$IMAGE" nvidia-smi -L 2>&1)
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            # "GPU 0: NVIDIA GeForce RTX 4090 (UUID: GPU-...)"
            'GPU '[0-9]*': '*)
                name=${line#*: }
                name=${name% (UUID*}
                GPU_NAMES="${GPU_NAMES:+$GPU_NAMES, }$name" ;;
        esac
    done <<EOF
$out
EOF
    [ -z "$GPU_NAMES" ] || return 0
    # The last line that says something. Docker ends a refusal with a "Run
    # 'docker run --help'" footer; before that comes the reason, and when the
    # toolkit's hook fails, its own error is the line that names the problem.
    GPU_PROBE_ERR=$(printf '%s\n' "$out" | grep -v -e '^[[:space:]]*$' -e "^Run 'docker run --help'" | tail -1)
    return 1
}

gpu_args() {
    GPU_ARGS=()
    [ -z "${SANDBOX_NO_GPU:-}" ] || return 0
    if [ -z "${SANDBOX_GPU:-}" ]; then
        nvidia_on_host || return 0
    fi
    if gpu_probe; then
        lwarn "GPU: $GPU_NAMES (--sandbox-no-gpu to leave it out)"
        GPU_ARGS=(--gpus all)
    elif [ -n "${SANDBOX_GPU:-}" ]; then
        lwarn "--sandbox-gpu: docker could not give this session a GPU:"
        lwarn "  ${GPU_PROBE_ERR:-no GPU was visible inside the container}"
        ldie "  is the NVIDIA Container Toolkit installed, and docker configured to use it?"
    else
        # Every launch, like the socket warning: a GPU that silently is not
        # there is a slow, confusing afternoon for whoever expected it.
        lwarn "an NVIDIA driver is on this host, but docker could not pass a GPU through:"
        lwarn "  ${GPU_PROBE_ERR:-no GPU was visible inside the container}"
        lwarn "  install the NVIDIA Container Toolkit to use it, or SANDBOX_NO_GPU=1 to stop checking"
    fi
}

# --- Apptainer (nested containers) -----------------------------------------
# --sandbox-apptainer lets the agent run Apptainer inside the session. Without
# a setuid helper — which no-new-privileges rules out, and should — Apptainer
# works by creating a user namespace and mounting inside it, and a stock
# container is denied that four times over:
#
#   seccomp   Docker's default profile allows unshare, mount, setns and the
#             namespace flags of clone only with CAP_SYS_ADMIN, which
#             --cap-drop=ALL removes. The flag swaps in that same profile with
#             those calls allowed (see seccomp_profile), not `unconfined`:
#             bpf, perf_event_open, keyctl and the rest stay blocked.
#   /dev/fuse Unprivileged Apptainer mounts a SIF through squashfuse.
#   /proc     Docker hides parts of /proc and /sys from a container by
#             mounting over them. The kernel then refuses a fresh /proc to a
#             nested PID namespace, since that would be a way around the
#             hiding — so `apptainer exec --pid` and --containall fail, and
#             Nextflow passes --pid by default. `systempaths=unconfined` drops
#             the masks. For an unprivileged process that is information
#             (/proc/interrupts, the names in /proc/keys), not control: what
#             they covered that matters is root-only by its file mode.
#   AppArmor  Where the daemon enforces it, docker-default denies mount. And
#             Ubuntu 23.10 and later strip the capabilities from a user
#             namespace made by an unconfined process, so `apparmor=unconfined`
#             is not enough there either: it takes a named profile that says
#             `userns,`. Only root can load one, so the launcher never tries;
#             it prints the two commands and stops.
#
# --cap-drop=ALL and no-new-privileges stay exactly as they are. The container
# is still the boundary: what the agent gains is root *inside a nested user
# namespace*, which maps to nothing outside it. What that does widen is the
# kernel surface reachable from the session — the reason Ubuntu restricts it —
# hence opt-in per launch, and said out loud every time.
#
# Which of this the daemon needs is asked of the daemon, like the socket's
# group and the GPU: whether it enforces AppArmor comes from `docker info`, and
# whether a profile is loaded from a probe container that either starts under
# it or does not. Reading the kernel's profile list needs root, and would
# answer for this host rather than for the daemon's.
NEST_ARGS=()
NEST_ERR=''         # set by nest_probe: the last line of what went wrong
NEST_WHY=''         # set by nest_resolve: fuse | apparmor | apparmor-custom | other
NEST_APPARMOR=''    # set by nest_resolve: the AppArmor profile the session will use

# The profile the setup instructions create. SANDBOX_APPARMOR_PROFILE names
# another, for a host whose administrator loads them under their own names.
APPARMOR_PROFILE_DEFAULT=sandbox-userns

# Docker's default profile (moby docker-v29.10.2) with the namespace and mount
# calls allowed without CAP_SYS_ADMIN. Generated by tools/gen-seccomp.sh; the
# last rule in the list is the whole difference.
seccomp_profile() {
    cat <<'SECCOMP_JSON'
{
 "defaultAction": "SCMP_ACT_ERRNO",
 "defaultErrnoRet": 1,
 "archMap": [
  {"architecture": "SCMP_ARCH_X86_64", "subArchitectures": ["SCMP_ARCH_X86", "SCMP_ARCH_X32"]},
  {"architecture": "SCMP_ARCH_AARCH64", "subArchitectures": ["SCMP_ARCH_ARM"]},
  {"architecture": "SCMP_ARCH_MIPS64", "subArchitectures": ["SCMP_ARCH_MIPS", "SCMP_ARCH_MIPS64N32"]},
  {"architecture": "SCMP_ARCH_MIPS64N32", "subArchitectures": ["SCMP_ARCH_MIPS", "SCMP_ARCH_MIPS64"]},
  {"architecture": "SCMP_ARCH_MIPSEL64", "subArchitectures": ["SCMP_ARCH_MIPSEL", "SCMP_ARCH_MIPSEL64N32"]},
  {"architecture": "SCMP_ARCH_MIPSEL64N32", "subArchitectures": ["SCMP_ARCH_MIPSEL", "SCMP_ARCH_MIPSEL64"]},
  {"architecture": "SCMP_ARCH_S390X", "subArchitectures": ["SCMP_ARCH_S390"]},
  {"architecture": "SCMP_ARCH_RISCV64", "subArchitectures": null},
  {"architecture": "SCMP_ARCH_LOONGARCH64", "subArchitectures": null}
 ],
 "syscalls": [
  {"names": [
    "accept", "accept4", "access", "adjtimex", "alarm", "bind", "brk", "cachestat", "capget",
    "capset", "chdir", "chmod", "chown", "chown32", "clock_adjtime", "clock_adjtime64",
    "clock_getres", "clock_getres_time64", "clock_gettime", "clock_gettime64",
    "clock_nanosleep", "clock_nanosleep_time64", "close", "close_range", "connect",
    "copy_file_range", "creat", "dup", "dup2", "dup3", "epoll_create", "epoll_create1",
    "epoll_ctl", "epoll_ctl_old", "epoll_pwait", "epoll_pwait2", "epoll_wait", "epoll_wait_old",
    "eventfd", "eventfd2", "execve", "execveat", "exit", "exit_group", "faccessat",
    "faccessat2", "fadvise64", "fadvise64_64", "fallocate", "fanotify_mark", "fchdir", "fchmod",
    "fchmodat", "fchmodat2", "fchown", "fchown32", "fchownat", "fcntl", "fcntl64", "fdatasync",
    "fgetxattr", "flistxattr", "flock", "fork", "fremovexattr", "fsetxattr", "fstat", "fstat64",
    "fstatat64", "fstatfs", "fstatfs64", "fsync", "ftruncate", "ftruncate64", "futex",
    "futex_requeue", "futex_time64", "futex_wait", "futex_waitv", "futex_wake", "futimesat",
    "getcpu", "getcwd", "getdents", "getdents64", "getegid", "getegid32", "geteuid",
    "geteuid32", "getgid", "getgid32", "getgroups", "getgroups32", "getitimer", "getpeername",
    "getpgid", "getpgrp", "getpid", "getppid", "getpriority", "getrandom", "getresgid",
    "getresgid32", "getresuid", "getresuid32", "getrlimit", "get_robust_list", "getrusage",
    "getsid", "getsockname", "getsockopt", "get_thread_area", "gettid", "gettimeofday",
    "getuid", "getuid32", "getxattr", "getxattrat", "inotify_add_watch", "inotify_init",
    "inotify_init1", "inotify_rm_watch", "io_cancel", "ioctl", "io_destroy", "io_getevents",
    "io_pgetevents", "io_pgetevents_time64", "ioprio_get", "ioprio_set", "io_setup",
    "io_submit", "ipc", "kill", "landlock_add_rule", "landlock_create_ruleset",
    "landlock_restrict_self", "lchown", "lchown32", "lgetxattr", "link", "linkat", "listen",
    "listmount", "listxattr", "listxattrat", "llistxattr", "_llseek", "lremovexattr", "lseek",
    "lsetxattr", "lstat", "lstat64", "madvise", "map_shadow_stack", "membarrier",
    "memfd_create", "memfd_secret", "mincore", "mkdir", "mkdirat", "mknod", "mknodat", "mlock",
    "mlock2", "mlockall", "mmap", "mmap2", "mprotect", "mq_getsetattr", "mq_notify", "mq_open",
    "mq_timedreceive", "mq_timedreceive_time64", "mq_timedsend", "mq_timedsend_time64",
    "mq_unlink", "mremap", "mseal", "msgctl", "msgget", "msgrcv", "msgsnd", "msync", "munlock",
    "munlockall", "munmap", "name_to_handle_at", "nanosleep", "newfstatat", "_newselect",
    "open", "openat", "openat2", "pause", "pidfd_open", "pidfd_send_signal", "pipe", "pipe2",
    "pkey_alloc", "pkey_free", "pkey_mprotect", "poll", "ppoll", "ppoll_time64", "prctl",
    "pread64", "preadv", "preadv2", "prlimit64", "process_mrelease", "pselect6",
    "pselect6_time64", "pwrite64", "pwritev", "pwritev2", "read", "readahead", "readlink",
    "readlinkat", "readv", "recv", "recvfrom", "recvmmsg", "recvmmsg_time64", "recvmsg",
    "remap_file_pages", "removexattr", "removexattrat", "rename", "renameat", "renameat2",
    "restart_syscall", "riscv_hwprobe", "rmdir", "rseq", "rt_sigaction", "rt_sigpending",
    "rt_sigprocmask", "rt_sigqueueinfo", "rt_sigreturn", "rt_sigsuspend", "rt_sigtimedwait",
    "rt_sigtimedwait_time64", "rt_tgsigqueueinfo", "sched_getaffinity", "sched_getattr",
    "sched_getparam", "sched_get_priority_max", "sched_get_priority_min", "sched_getscheduler",
    "sched_rr_get_interval", "sched_rr_get_interval_time64", "sched_setaffinity",
    "sched_setattr", "sched_setparam", "sched_setscheduler", "sched_yield", "seccomp", "select",
    "semctl", "semget", "semop", "semtimedop", "semtimedop_time64", "send", "sendfile",
    "sendfile64", "sendmmsg", "sendmsg", "sendto", "setfsgid", "setfsgid32", "setfsuid",
    "setfsuid32", "setgid", "setgid32", "setgroups", "setgroups32", "setitimer", "setpgid",
    "setpriority", "setregid", "setregid32", "setresgid", "setresgid32", "setresuid",
    "setresuid32", "setreuid", "setreuid32", "setrlimit", "set_robust_list", "setsid",
    "setsockopt", "set_thread_area", "set_tid_address", "setuid", "setuid32", "setxattr",
    "setxattrat", "shmat", "shmctl", "shmdt", "shmget", "shutdown", "sigaltstack", "signalfd",
    "signalfd4", "sigprocmask", "sigreturn", "socketcall", "socketpair", "splice", "stat",
    "stat64", "statfs", "statfs64", "statmount", "statx", "symlink", "symlinkat", "sync",
    "sync_file_range", "syncfs", "sysinfo", "tee", "tgkill", "time", "timer_create",
    "timer_delete", "timer_getoverrun", "timer_gettime", "timer_gettime64", "timer_settime",
    "timer_settime64", "timerfd_create", "timerfd_gettime", "timerfd_gettime64",
    "timerfd_settime", "timerfd_settime64", "times", "tkill", "truncate", "truncate64",
    "ugetrlimit", "umask", "uname", "unlink", "unlinkat", "uretprobe", "utime", "utimensat",
    "utimensat_time64", "utimes", "vfork", "vmsplice", "wait4", "waitid", "waitpid", "write",
    "writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "process_vm_readv", "process_vm_writev", "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"minKernel": "4.8"}},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 3, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 7, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 9, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 10, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 13, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 14, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 15, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 17, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 22, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 24, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 26, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 27, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 28, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 29, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 30, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 31, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 32, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 33, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 35, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 36, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 39, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 41, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 42, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 43, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 44, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 45, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 0, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131072, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131080, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 4294967295, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "sync_file_range2", "swapcontext"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["ppc64le"]}},
  {"names": [
    "arm_fadvise64_64", "arm_sync_file_range", "sync_file_range2", "breakpoint", "cacheflush",
    "set_tls"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["arm", "arm64"]}},
  {"names": [
    "arch_prctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["amd64", "x32"]}},
  {"names": [
    "modify_ldt"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["amd64", "x32", "x86"]}},
  {"names": [
    "s390_pci_mmio_read", "s390_pci_mmio_write", "s390_runtime_instr"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["s390", "s390x"]}},
  {"names": [
    "riscv_flush_icache"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["riscv64"]}},
  {"names": [
    "open_by_handle_at"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_DAC_READ_SEARCH"]}},
  {"names": [
    "bpf", "clone", "clone3", "fanotify_init", "fsconfig", "fsmount", "fsopen", "fspick",
    "lookup_dcookie", "lsm_get_self_attr", "lsm_list_modules", "lsm_set_self_attr", "mount",
    "mount_setattr", "move_mount", "open_tree", "perf_event_open", "quotactl", "quotactl_fd",
    "setdomainname", "sethostname", "setns", "syslog", "umount", "umount2", "unshare"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_ADMIN"]}},
  {"names": [
    "reboot"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_BOOT"]}},
  {"names": [
    "chroot"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_CHROOT"]}},
  {"names": [
    "delete_module", "init_module", "finit_module"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_MODULE"]}},
  {"names": [
    "acct"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_PACCT"]}},
  {"names": [
    "kcmp", "pidfd_getfd", "process_madvise", "process_vm_readv", "process_vm_writev", "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_PTRACE"]}},
  {"names": [
    "iopl", "ioperm"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_RAWIO"]}},
  {"names": [
    "settimeofday", "stime", "clock_settime", "clock_settime64"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_TIME"]}},
  {"names": [
    "vhangup"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_TTY_CONFIG"]}},
  {"names": [
    "get_mempolicy", "mbind", "set_mempolicy", "set_mempolicy_home_node"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_NICE"]}},
  {"names": [
    "syslog"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYSLOG"]}},
  {"names": [
    "bpf"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_BPF"]}},
  {"names": [
    "perf_event_open"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_PERFMON"]}},
  {"names": [
    "chroot", "clone", "clone3", "fsconfig", "fsmount", "fsopen", "fspick", "mount",
    "mount_setattr", "move_mount", "open_tree", "pivot_root", "setdomainname", "sethostname",
    "setns", "umount", "umount2", "unshare"
   ],
   "action": "SCMP_ACT_ALLOW"}
 ]
}
SECCOMP_JSON
}

# Named for the version, so two launchers of different versions (claude and
# codex, upgraded apart) never rewrite each other's file mid-launch.
seccomp_profile_path() {
    printf '%s/seccomp-nested-%s.json' "$(cache_dir)" "$SANDBOX_VERSION"
}

# The docker CLI reads the file and sends its contents, so it has to be on
# this machine, not the daemon's. Rewritten every time: it is a cache, and a
# stale or truncated one would be a baffling failure for the price of 14 kB.
write_seccomp_profile() {
    local file tmp
    file=$(seccomp_profile_path)
    mkdir -p "$(cache_dir)" 2>/dev/null || return 1
    tmp=$(mktemp "$file.XXXXXX" 2>/dev/null) || return 1
    if seccomp_profile > "$tmp" && mv -f "$tmp" "$file"; then return 0; fi
    rm -f "$tmp"
    return 1
}

daemon_has_apparmor() {
    case "$(docker info --format '{{.SecurityOptions}}' 2>/dev/null)" in
        *name=apparmor*) return 0 ;;
    esac
    return 1
}

# Start a container with the given options plus the session's own hardening,
# and do in it what Apptainer does: a user namespace mapped to root, and
# inside it a mount namespace and a PID namespace with a /proc of its own.
# Covers every way this can fail at once — the seccomp file, a missing
# /dev/fuse, an AppArmor profile that is not loaded or does not allow user
# namespaces, a host with them switched off, and a /proc the kernel will not
# mount. The last is why the probe goes as far as a PID namespace: one that
# stops at the user namespace passes on a host where --pid then fails.
nest_probe() {
    local out
    NEST_ERR=''
    if out=$(docker run --rm "$@" --cap-drop=ALL --security-opt=no-new-privileges \
        "$IMAGE" unshare -Urpfm --mount-proc true 2>&1); then
        return 0
    fi
    NEST_ERR=$(printf '%s\n' "$out" | grep -v -e '^[[:space:]]*$' -e "^Run 'docker run --help'" | tail -1)
    return 1
}

# Works out the options a session needs, into NEST_ARGS. On failure NEST_ERR
# holds docker's reason and NEST_WHY what kind of problem it is. Shared by the
# launch (which refuses) and by doctor (which reports).
nest_resolve() {
    local seccomp profile
    NEST_ARGS=(); NEST_ERR=''; NEST_WHY=''; NEST_APPARMOR=''
    seccomp=$(seccomp_profile_path)
    if ! write_seccomp_profile; then
        NEST_ERR="could not write $seccomp"; NEST_WHY=other
        return 1
    fi
    NEST_ARGS=("--security-opt=seccomp=$seccomp" --security-opt=systempaths=unconfined --device=/dev/fuse)

    if ! daemon_has_apparmor; then
        if nest_probe "${NEST_ARGS[@]}"; then return 0; fi
        case "$NEST_ERR" in */dev/fuse*) NEST_WHY=fuse ;; *) NEST_WHY=other ;; esac
        return 1
    fi

    profile=${SANDBOX_APPARMOR_PROFILE:-$APPARMOR_PROFILE_DEFAULT}
    if nest_probe "${NEST_ARGS[@]}" "--security-opt=apparmor=$profile"; then
        NEST_APPARMOR=$profile
        NEST_ARGS+=("--security-opt=apparmor=$profile")
        return 0
    fi
    case "$NEST_ERR" in */dev/fuse*) NEST_WHY=fuse; return 1 ;; esac
    # A profile asked for by name is the answer or it is not: falling back to
    # something else would run the session under confinement nobody chose.
    if [ -n "${SANDBOX_APPARMOR_PROFILE:-}" ]; then NEST_WHY=apparmor-custom; return 1; fi
    # Without Ubuntu's restriction (Debian, Ubuntu before 23.10) no profile is
    # needed at all, only to step out of docker-default. Tried second so that
    # the host that does need the profile pays for one probe, not two.
    if nest_probe "${NEST_ARGS[@]}" --security-opt=apparmor=unconfined; then
        NEST_APPARMOR=unconfined
        NEST_ARGS+=(--security-opt=apparmor=unconfined)
        return 0
    fi
    case "$NEST_ERR" in */dev/fuse*) NEST_WHY=fuse ;; *) NEST_WHY=apparmor ;; esac
    return 1
}

# What to do about NEST_WHY, for the launch. The profile is printed ready to
# paste, outside the `sandbox:` prefix, because it is meant to be pasted.
nest_help() {
    case "$NEST_WHY" in
        fuse)
            lwarn "  The docker daemon's host has no /dev/fuse, which Apptainer needs to mount"
            lwarn "  an image. On that host:  sudo modprobe fuse" ;;
        apparmor-custom)
            lwarn "  SANDBOX_APPARMOR_PROFILE names \"$SANDBOX_APPARMOR_PROFILE\". Is it loaded on the docker"
            lwarn "  daemon's host (sudo aa-status), and does it allow user namespaces?" ;;
        apparmor)
            lwarn "  AppArmor on the docker daemon's host does not let a container create user"
            lwarn "  namespaces (Ubuntu 23.10 and later). Allow it for the sandbox by loading"
            lwarn "  this profile there, once, as root. It survives reboots:"
            cat >&2 <<APPARMOR_SETUP

sudo tee /etc/apparmor.d/$APPARMOR_PROFILE_DEFAULT >/dev/null <<'EOF'
abi <abi/4.0>,
include <tunables/global>

profile $APPARMOR_PROFILE_DEFAULT flags=(unconfined) {
  userns,
}
EOF
sudo apparmor_parser -r /etc/apparmor.d/$APPARMOR_PROFILE_DEFAULT

APPARMOR_SETUP
            lwarn "  Then start the session again." ;;
        *)
            lwarn "  User namespaces may be switched off on the docker daemon's host. There:"
            lwarn "    sysctl user.max_user_namespaces kernel.unprivileged_userns_clone" ;;
    esac
}

# Whether the image carries Apptainer: a label the installer sets when it is
# run with --with-apptainer. Local and free to read.
image_has_apptainer() {
    [ -n "$(docker image inspect -f '{{index .Config.Labels "sandbox.apptainer"}}' "$IMAGE" 2>/dev/null | tr -d ' \r\n')" ]
}

nest_args() {
    NEST_ARGS=()
    [ -n "${SANDBOX_APPTAINER:-}" ] || return 0
    if ! nest_resolve; then
        lwarn "--sandbox-apptainer: docker could not start a session that can run Apptainer:"
        lwarn "  ${NEST_ERR:-the probe container failed without saying why}"
        nest_help
        exit 1
    fi
    # The session would start and have nothing to run. Not fatal: Apptainer
    # can also be unpacked into the project, and the flag is what it needs.
    if ! image_has_apptainer; then
        lwarn "--sandbox-apptainer: this image has no Apptainer in it. Add it with:"
        lwarn "  $LAUNCHER_NAME --sandbox-upgrade --with-apptainer"
    fi
    lwarn "--sandbox-apptainer: this session can create user namespaces and mount"
    lwarn "  inside them, so Apptainer runs. The container is still the boundary,"
    lwarn "  but more of the host's kernel is reachable from inside it."
}

# --- extra host mounts -----------------------------------------------------
# --sandbox-ro PATH bind-mounts a host directory or file into the session
# read-only, and --sandbox-rw PATH read-write, at the same path it has on the
# host — for the same reasons the project is mirrored: absolute symlinks inside
# the data resolve, paths the agent prints resolve on the host, and a sibling
# container started through --sandbox-docker can name the same path. Mounts
# nest freely: docker applies the deeper mount on top of the shallower one,
# whatever order they are given in, so the project stays writable under a
# read-only parent and a read-only path pins part of a writable one.
#
# Read-only is not confidentiality. Egress is open, so anything mounted can be
# read and shipped by a prompt-injected session. That is why the home
# directory and its ancestors are refused outright rather than warned about:
# they hold ~/.ssh and friends by construction. Mount data, not homes.
#
# Read-write is worse in one particular way: the host *runs* some of what is
# under home. A writable ~/.bashrc, ~/.local/bin, ~/.config/autostart,
# ~/Library/LaunchAgents or AppData's Startup folder lets the agent plant code
# that runs outside the sandbox at your next login, so --sandbox-rw also
# refuses every hidden entry directly in home, ~/Library and ~/AppData.
RO_PATHS=()           # --sandbox-ro paths as given on the command line, in order
RW_PATHS=()           # --sandbox-rw paths, likewise
HOST_MOUNT_FLAGS=()   # --sandbox-ro=PATH / --sandbox-rw=PATH, resolved, re-emitted into a tmux session
HOST_BINDS=()         # the mounts themselves, three entries each: source,
                      # destination, ro or rw. Both built by host_mount_args;
                      # docker_bind_args turns this one into docker's -v.

# The physical path, like host_workdir, so one directory reached two ways is
# one mount. Files are allowed: a single CSV is a fair thing to share. Fails
# for a path that is not there or cannot be entered.
#
# Physical to its last name: a file's own links are followed, not only its
# directory's. Otherwise a link to a file is judged by where the link is and
# mounted as what it points at, since docker and Apptainer both follow one:
# `notes.txt` in the project, a link to a file under ~/.ssh, or a link to
# ~/.bashrc that gets past the refusal ~/.bashrc itself meets. The project is
# the session's to write, so the link may be its doing. There is no
# `readlink -f` on BSD: one link at a time, each from its own directory, and
# no more than a kernel would follow. A link to nothing is a path that is not
# there (`-e` follows).
resolve_host_path() {
    local p=$1 dir target n=0
    while :; do
        if [ -d "$p" ]; then
            dir=$(unset CDPATH; cd -- "$p" 2>/dev/null && pwd -P) || return 1
            one_root "$dir"
            return 0
        fi
        [ -e "$p" ] || return 1
        dir=$(unset CDPATH; cd -- "$(dirname -- "$p")" 2>/dev/null && pwd -P) || return 1
        dir=$(one_root "$dir")
        p="${dir%/}/$(basename -- "$p")"
        if [ ! -L "$p" ]; then
            printf '%s' "$p"
            return 0
        fi
        n=$((n + 1))
        [ "$n" -le 40 ] || return 1
        target=$(readlink "$p") || return 1
        case "$target" in
            /*) p=$target ;;
            *)  p="${dir%/}/$target" ;;
        esac
    done
}

# The reason a resolved path cannot be mounted in MODE (ro or rw), or nothing
# when it can. Shared by the launch (which refuses) and by doctor (which
# reports).
host_mount_check() {
    local mode=$1 src=$2 home proj
    # Physical, like src: on macOS $HOME under /var/folders (as in CI) is really
    # /private/var/folders, and a symlinked home on any host would otherwise
    # slip past the comparison.
    home=$(resolve_host_path "${HOME:-}") || home=''
    proj=$(host_workdir)
    if reserved_container_path "$src"; then
        printf '%s is a system path inside the container' "$src"; return
    fi
    if [ -n "$home" ]; then
        case "$home" in
            "$src"|"$src"/*)
                if [ "$mode" = ro ]; then
                    printf '%s contains your home directory, and read-only is not confidentiality' "$src"
                else
                    printf '%s contains your home directory, which holds what your host runs at login' "$src"
                fi
                return ;;
        esac
        if [ "$mode" = rw ]; then
            case "$src" in
                "$home"/.*|"$home"/Library|"$home"/Library/*|"$home"/AppData|"$home"/AppData/*)
                    printf '%s is where your host keeps what it runs at login; writable, it escapes the sandbox' "$src"
                    return ;;
            esac
        fi
    fi
    # host_workdir, not container_workdir: SANDBOX_WORKDIR moves the project's
    # mount point, not the directory that is mounted writable. A directory
    # *containing* the project is allowed — docker applies the deeper mount on
    # top — but host_mount_note makes sure it is said out loud.
    if [ "$proj" = "$src" ]; then
        printf '%s is the project, which is already mounted writable' "$src"
    fi
}

# What deserves attention about a path that will be mounted, or nothing. Shared
# by the launch (which warns) and by doctor (which reports). A parent of the
# project hands the agent every sibling of it — and, read-only, leaves a
# writable hole where the project is — so it is never mounted quietly.
host_mount_note() {
    local mode=$1 src=$2 proj dst
    proj=$(host_workdir)
    case "$proj" in
        "$src"/*) ;;
        *) return 0 ;;
    esac
    if [ "$mode" = rw ]; then
        printf 'contains the project'; return
    fi
    # Never the /workspace fallback, whose warning would print again: that
    # happens only for a reserved project path, and every ancestor of one is
    # reserved too, so host_mount_check has refused it before this is asked.
    dst=$(container_workdir)
    if [ "$dst" = "$proj" ]; then
        printf 'contains the project, which stays writable'
    else
        # SANDBOX_WORKDIR: the project's own path now shows through read-only.
        printf 'contains the project, which is writable only at %s' "$dst"
    fi
}

# "mode:path" lines: every path host_mount_look has taken so far, in both
# modes, which is how it knows one that is given twice.
HOST_MOUNT_SEEN=''

# host_mount_look MODE GIVEN: one path given to --sandbox-ro or --sandbox-rw,
# as a launch takes it and as doctor reports it. Into HM_SRC, the path it
# resolves to, and HM_IS:
#
#   ok       it is mounted in MODE
#   missing  it is not there, or cannot be entered: refused, since docker
#            would make the path on the host as root's directory and mount that
#   refused  it may not be mounted in MODE, for HM_WHY (host_mount_check)
#   both     it is given to the other flag as well: refused, and not settled
#            by whichever comes last
#   again    it was given to this flag already, and is mounted once
HM_SRC=''; HM_IS=ok; HM_WHY=''
host_mount_look() {
    local mode=$1 given=$2 other=ro nl='
'
    [ "$mode" != ro ] || other=rw
    HM_SRC=''; HM_IS=ok; HM_WHY=''
    if ! HM_SRC=$(resolve_host_path "$given"); then HM_IS=missing; return 0; fi
    HM_WHY=$(host_mount_check "$mode" "$HM_SRC")
    if [ -n "$HM_WHY" ]; then HM_IS=refused; return 0; fi
    case "$HOST_MOUNT_SEEN" in
        *"$nl$mode:$HM_SRC$nl"*) HM_IS=again; return 0 ;;
        *"$nl$other:$HM_SRC$nl"*) HM_IS=both; return 0 ;;
    esac
    HOST_MOUNT_SEEN="$HOST_MOUNT_SEEN$nl$mode:$HM_SRC$nl"
}

# Appends MODE's mounts for the paths that follow.
add_host_mounts() {
    local mode=$1 given src note other label
    shift
    if [ "$mode" = ro ]; then other=rw; label=read-only; else other=ro; label=read-write; fi
    for given in "$@"; do
        host_mount_look "$mode" "$given"
        src=$HM_SRC
        case "$HM_IS" in
            missing) ldie "--sandbox-$mode: $given does not exist (or cannot be entered)" ;;
            refused) ldie "--sandbox-$mode: $HM_WHY" ;;
            both)    ldie "--sandbox-$mode: $src is also given to --sandbox-$other; pick one" ;;
            again)   continue ;;
        esac
        lwarn "$label: $src"
        note=$(host_mount_note "$mode" "$src")
        if [ -n "$note" ]; then
            lwarn "  warning: $src $note;"
            if [ "$mode" = ro ]; then
                lwarn "  everything else under it, other projects included, is readable by the agent"
            else
                lwarn "  everything under it, other projects included, is writable by the agent"
            fi
        fi
        HOST_BINDS+=("$src" "$src" "$mode")
        HOST_MOUNT_FLAGS+=("--sandbox-$mode=$src")
    done
}

host_mount_args() {
    HOST_BINDS=()
    HOST_MOUNT_FLAGS=()
    HOST_MOUNT_SEEN=''
    add_host_mounts ro ${RO_PATHS[@]+"${RO_PATHS[@]}"}
    add_host_mounts rw ${RW_PATHS[@]+"${RW_PATHS[@]}"}
}

# Docker's form of HOST_BINDS, into DOCKER_BIND_ARGS: -v source:destination,
# with :ro for a read-only one.
DOCKER_BIND_ARGS=()
docker_bind_args() {
    local i=0 src dst mode
    DOCKER_BIND_ARGS=()
    while [ "$i" -lt "${#HOST_BINDS[@]}" ]; do
        src=${HOST_BINDS[$i]}
        dst=${HOST_BINDS[$((i + 1))]}
        mode=${HOST_BINDS[$((i + 2))]}
        if [ "$mode" = ro ]; then
            DOCKER_BIND_ARGS+=(-v "$src:$dst:ro")
        else
            DOCKER_BIND_ARGS+=(-v "$src:$dst")
        fi
        i=$((i + 3))
    done
}

# What docker is told about the session's terminal and its input. With a
# terminal on both sides, both. Otherwise no terminal: docker refuses `-t` when
# the input is a pipe or a file, which is every script and every cron job, and
# a terminal in front of a file writes a carriage return at each line's end.
# With only the output redirected, the input is still the caller's terminal,
# and is not handed over: an agent given a pipe waits for it to end, which a
# keyboard does not. An Apptainer session is treated alike (apptainer_off_tty).
docker_tty_args() {
    DOCKER_TTY_ARGS=()
    if terminal_at 0; then
        if terminal_at 1; then DOCKER_TTY_ARGS=(-it); fi
    else
        DOCKER_TTY_ARGS=(-i)
    fi
}

# Whether descriptor $1 is a terminal. SANDBOX_FAKE_TERMINALS names those that
# are, for the tests, which have none.
terminal_at() {
    if [ -n "${SANDBOX_FAKE_TERMINALS+x}" ]; then
        case " $SANDBOX_FAKE_TERMINALS " in *" $1 "*) return 0 ;; *) return 1 ;; esac
    fi
    [ -t "$1" ]
}

run_container() {
    local src dst
    src=$(host_workdir)
    dst=$(container_workdir)
    session_env_reset
    git_session_env
    docker_sock_args
    gpu_args
    nest_args
    # Last, and only here: the lists above are nobody's arguments until now,
    # and this is also where a secret enters docker's own environment.
    docker_env_args
    docker_bind_args
    docker_tty_args
    # The ${a[@]+"${a[@]}"} form, not a bare "${a[@]}": expanding an *empty*
    # array under `set -u` is fatal on bash 3.2, which is still macOS /bin/bash.
    #
    # --init puts docker-init (tini) at PID 1. Without it the agent is PID 1,
    # and every process orphaned inside the container (a backgrounded dev
    # server, a shell that exits before its child) is reparented to it on
    # exit. Neither Claude Code nor node reaps children it did not spawn, so
    # each one would stay a zombie until the session ended.
    exec docker run ${DOCKER_TTY_ARGS[@]+"${DOCKER_TTY_ARGS[@]}"} --rm --init \
        --name "$(container_name)" \
        -v "$src:$dst" \
        -w "$dst" \
        "${MOUNT_ARGS[@]}" \
        ${DOCKER_BIND_ARGS[@]+"${DOCKER_BIND_ARGS[@]}"} \
        ${DOCKER_ENV_ARGS[@]+"${DOCKER_ENV_ARGS[@]}"} \
        ${DOCKER_ARGS[@]+"${DOCKER_ARGS[@]}"} \
        ${GPU_ARGS[@]+"${GPU_ARGS[@]}"} \
        ${NEST_ARGS[@]+"${NEST_ARGS[@]}"} \
        --cap-drop=ALL \
        --security-opt=no-new-privileges \
        "$IMAGE" "$AGENT_BIN" "$@"
}

# Overridden by codex-sandbox, which has no self-updater to lean on.
# shellcheck disable=SC2317
pre_run_hook() { :; }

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
# Not by who built it alone: an image that a later release found to be what it
# would build itself is that release's too (good_for, which the installer notes).
sif_older() {
    local b
    b=$(sidecar_get good_for)
    [ -n "$b" ] || b=$(sif_built)
    [ -n "$b" ] && version_gt "$SANDBOX_VERSION" "$b"
}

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

# Where a login's directory is: the one it is in, which may itself be reached by a
# link, and where a link of its own name leads. Not by entering it: a session can
# close its own login's directory, and two that are closed would look alike.
login_at() {
    printf '%s\n%s\n' "$(unset CDPATH; cd -- "${1%/*}" 2>/dev/null && pwd -P)" "$(led_to "$1")"
}

apptainer_delete_profile() {
    local name=${1:-} yes=${2:-} dir reply claim=0 led other at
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
    # Where that cannot be read (a session can close its own login directory),
    # the link would go and the login stay.
    ! link_unread "$dir" || ldie "could not delete $dir: it is a link, and where it leads cannot be read. The login is still there."
    led=$(led_to "$dir")
    at=$(login_at "$dir")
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
        ! no_login_dir "$led" || ldie "could not delete $dir: it is a link to $led, which is no login's directory"
        if other=$(kept_beside "$(apptainer_state_dir)" "$led" "$AGENT-profile-$name"); then
            ldie "could not delete $dir: it is a link to $led, and $other is kept in the same place"
        fi
    fi
    # While the question waited, that link may have been put elsewhere, or one
    # that the directory of all the logins is.
    [ "$(login_at "$dir")" = "$at" ] \
        || ldie "did not delete $dir: it does not lead where it did when you were shown it"
    if remove_through "$dir" "$led"; then
        lwarn "deleted profile $name${led:+, and $led, which its directory was a link to}"
        return 0
    fi
    { [ -z "$led" ] || [ ! -e "$led" ]; } || ldie "could not delete $led, which $dir is a link to — the login is still there"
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
    printf '  image system        %s\n' "$(age_text "$(days_since "$(sidecar_get base_fetched)")")"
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

# --- which runtime -----------------------------------------------------------
# Chosen per launch: --sandbox-runtime, then SANDBOX_RUNTIME, then Docker.
# Nothing recorded at install time takes part, and nothing here ever picks
# Apptainer by itself. From this point down, whatever is Docker's alone is
# reached through one of these.
RUNTIME=docker
RUNTIME_FLAG=''          # non-empty when the flag, not the variable, named it
DOCKER_FLAG=''           # likewise for --sandbox-docker
HOST_SERVICES_FLAG=''    # and --sandbox-host-services
NO_GPU_FLAG=''           # and --sandbox-no-gpu

# How "no GPU" was asked for, to begin a message that has to say.
no_gpu_setting() {
    if [ -n "$NO_GPU_FLAG" ]; then printf '%s' '--sandbox-no-gpu:'
    else printf '%s' 'SANDBOX_NO_GPU is set, but'; fi
}

# The runtime, from SANDBOX_RUNTIME, which the flag has set by now if there
# was one. $1 is what is asked for: a name that is no runtime stops
# everything but the help and the version, which say the same under either
# and are where somebody with a wrong name in a shell profile goes to look.
resolve_runtime() {
    local how=SANDBOX_RUNTIME
    [ -z "$RUNTIME_FLAG" ] || how=--sandbox-runtime
    case "${SANDBOX_RUNTIME:-}" in
        ''|docker) RUNTIME=docker ;;
        apptainer) RUNTIME=apptainer ;;
        *)  case "${1:-}" in
                --sandbox-help|--sandbox-version) RUNTIME=docker; return 0 ;;
            esac
            ldie "$how names \"$SANDBOX_RUNTIME\", which is not a runtime: it is docker or apptainer" ;;
    esac
}

# --- settings that belong to one runtime -------------------------------------
# Why this launch cannot go ahead under the runtime it named, one line of
# text per line, or nothing. Each runtime refuses the setting that belongs to
# the other: a setting is never dropped in silence, because whoever set it
# would get something other than what they asked for. A setting that came
# from the environment is named as the variable, so that someone who has it
# in a shell profile knows what to change.
runtime_refusal() {
    local os
    if [ "$RUNTIME" = apptainer ]; then
        os=$(host_os)
        if [ "$os" != Linux ]; then
            [ "$os" != Darwin ] || os=macOS
            if [ -n "$RUNTIME_FLAG" ]; then
                printf '%s\n' "--sandbox-runtime=apptainer: the Apptainer runtime needs Linux, and this is $os." \
                    "  Leave the flag out to use Docker here."
            else
                printf '%s\n' "SANDBOX_RUNTIME is set to apptainer, and the Apptainer runtime needs Linux: this is $os." \
                    "  Unset it to use Docker here."
            fi
            return
        fi
        if [ -n "${SANDBOX_DOCKER:-}" ]; then
            if [ -n "$DOCKER_FLAG" ]; then
                printf '%s\n' "--sandbox-docker cannot be used with the Apptainer runtime: it hands a session"
            else
                printf '%s\n' "SANDBOX_DOCKER is set, and cannot be used with the Apptainer runtime: it hands a session"
            fi
            printf '%s\n' "  the Docker daemon's socket, and there is no Docker in this runtime."
            [ -n "$DOCKER_FLAG" ] || printf '%s\n' "  Unset it, or start a Docker session by leaving the runtime out."
        fi
        return
    fi
    if [ -n "${SANDBOX_HOST_SERVICES:-}" ]; then
        if [ -n "$HOST_SERVICES_FLAG" ]; then
            printf '%s\n' "--sandbox-host-services applies only to the Apptainer runtime (--sandbox-runtime=apptainer)." \
                "  A Docker session is not restricted that way: it needs nothing to reach services" \
                "  on this machine."
        else
            printf '%s\n' "SANDBOX_HOST_SERVICES is set, and applies only to the Apptainer runtime" \
                "  (--sandbox-runtime=apptainer). A Docker session is not restricted that way: it" \
                "  needs nothing to reach services on this machine. Unset it to start one."
        fi
    fi
}

# The runtime, its image, and the login this launch uses. Run before a tmux
# session is made, and again by the launch inside it.
ensure_runtime() {
    if [ "$RUNTIME" = apptainer ]; then
        require_sif
        apptainer_terminal_check
        apptainer_mount_check
        ensure_login_dirs
    else
        ensure_docker_and_image
    fi
}

start_session() {
    if [ "$RUNTIME" = apptainer ]; then
        apptainer_session "$@"
    else
        pre_run_hook
        run_container "$@"
    fi
}

# --- tmux ------------------------------------------------------------------
# A session per project directory. Two directories with the same basename get
# distinct sessions (the second is suffixed with a hash of its path) rather
# than one silently hijacking the other's session. A profile is part of the
# name for the same reason: without it, a second login started in the same
# directory would attach to the first one's session. The @ cannot appear in a
# project slug, so "proj@work" is never also some directory's own name.
# It goes by the directory itself and not by the path that was typed, as the
# project's mount does: through a link it is the same project, and a second
# session there is a second agent on the same files.
tmux_session_for_pwd() {
    local base own here stored
    here=$(host_workdir)
    # tmux has no dot in a name: it makes an underscore of it, and then knows no
    # session by the name that was asked for. The session of `next.js` could
    # not be attached to, and its agent ran on where nobody saw it.
    base="$AGENT-$(project_slug "$here" | tr . _)${SANDBOX_PROFILE:+@$SANDBOX_PROFILE}"
    # And the runtime, or an Apptainer launch would attach to the Docker
    # session of the same directory, which has another login. Under Apptainer
    # only: a Docker session keeps the name it has always had, so that one
    # left detached before an upgrade can still be found. The + cannot be in
    # a project slug or a profile name either.
    [ "$RUNTIME" != apptainer ] || base="$base+apptainer"
    # The name with the hash first. It was given while another directory had
    # the plain one, and that session may have ended since: asked for the other
    # way round, the plain name was free, and this project got a second session
    # while its first ran on where nobody saw it.
    own="$base-$(short_hash "$here")"
    if tmux has-session -t "=$own" 2>/dev/null; then
        printf '%s' "$own"; return 0
    fi
    if ! tmux has-session -t "=$base" 2>/dev/null; then
        printf '%s' "$base"; return 0
    fi
    stored=$(tmux show-environment -t "=$base" SANDBOX_PWD 2>/dev/null | cut -d= -f2-)
    # -ef is for a session that a release up to v1.11.0 started: it noted the
    # path as typed.
    if [ "$stored" = "$here" ] || [ "$stored" -ef "$here" ]; then
        printf '%s' "$base"; return 0
    fi
    printf '%s' "$own"
}

# Every setting the session's own launch reads from its environment, whether a
# flag set it in this shell or the user exported it. CODEX_SANDBOX_SRC is the
# Codex launcher's own. The three after it are docker's: they decide which
# daemon the session runs on, and the image was just checked against the one
# this shell sees. The last line is the second runtime's: which runtime, and
# the two settings only Apptainer has. They are written out for a Docker
# launch too, empty, and that is the point of them there: a tmux server
# started by an Apptainer launch must not make the next plain launch one.
#
# Add a name here when the launcher starts reading one. tests/unit/launcher-env.bats
# fails on a SANDBOX_* read that is neither listed here nor excused there.
TMUX_FORWARD=(
    SANDBOX_GIT SANDBOX_NO_GIT SANDBOX_DOCKER
    SANDBOX_APPTAINER SANDBOX_APPARMOR_PROFILE
    SANDBOX_GPU SANDBOX_NO_GPU
    SANDBOX_PROFILE SANDBOX_WORKDIR
    SANDBOX_STATE_DIR SANDBOX_NO_UPDATE_CHECK CODEX_SANDBOX_SRC
    DOCKER_HOST DOCKER_CONTEXT DOCKER_CONFIG
    SANDBOX_RUNTIME SANDBOX_HOST_SERVICES SANDBOX_SESSION_DIR
    SANDBOX_ALLOW_HOME
)

# The settings above as assignments for the pane's command line, each one
# written out, and an unset one as an empty value.
#
# A tmux pane does not inherit the shell that asked for it. It inherits the
# tmux *server*, which keeps the environment of whichever shell started it,
# perhaps hours ago and in another project. Left to that, a setting given here
# never reaches the session (SANDBOX_NO_GIT=1 still hands over the git
# identity), and, worse, a setting from the launch that started the server
# sticks to every session after it: one SANDBOX_DOCKER=1 gives the docker
# socket to sessions that have not asked. So nothing is left to inheritance.
# Empty reads as unset everywhere, in the launcher and in docker's own three.
tmux_env_prefix() {
    local name
    for name in "${TMUX_FORWARD[@]}"; do
        # Under Apptainer the state directory is handed over as it was worked
        # out here, where the image and the login were checked. Left empty,
        # the pane works it out again from the tmux server's XDG_DATA_HOME
        # and HOME, which may be another install's. Docker's pane is as it
        # was: nothing of a session's is in that directory there.
        if [ "$name" = SANDBOX_STATE_DIR ] && [ "$RUNTIME" = apptainer ]; then
            printf ' %s=%q' "$name" "$(state_dir)"
            continue
        fi
        printf ' %s=%q' "$name" "${!name:-}"
    done
    # Under Apptainer the pane gets this shell's PATH as well. On a cluster
    # `apptainer` is often a module's, on the PATH of the shell that loaded
    # it and not on that of a tmux server started before. Docker's pane is
    # left as v1.8.1 has it.
    [ "$RUNTIME" != apptainer ] || printf ' PATH=%q' "$PATH"
}

# The tokens --sandbox-git takes from the environment: the first two are read
# here (git_resolve_cred), and all four by `gh auth token`, the last two for a
# GitHub Enterprise host. They reach the pane like the settings above, from
# this shell and not from the tmux server's, but not by the same road: what is
# on a command line can be read by everybody on the machine. So they go
# through a file that only this user can read, which the pane's launch reads
# and removes, and the command line has the file's name.
TMUX_TOKENS=(GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN)

# The directory $1 by its physical name, where a file made in it stays the file
# it was made as: nothing when another user could put one of theirs in its
# place, between the making and the writing or the writing and the reading.
# They could where they own the directory or may write in it, and just as well
# where that is so of one it is in, by moving the whole away. The sticky bit
# keeps everybody to their own files (/tmp), except the directory's owner. Root
# is trusted: it can read the token anyway.
file_safe_dir() {
    local safe dir owner
    safe=$(unset CDPATH; cd -- "$1" 2>/dev/null && pwd -P) || return 1
    safe=$(one_root "$safe")
    dir=$safe
    while :; do
        owner=$(stat -L -c '%u' "$dir" 2>/dev/null || stat -L -f '%u' "$dir" 2>/dev/null) || return 1
        [ "$owner" = 0 ] || [ "$owner" = "$(id -u)" ] || return 1
        if [ ! -k "$dir" ]; then
            # No write for the group or for the others.
            case "$(path_mode "$dir")" in *[0145][0145]) ;; *) return 1 ;; esac
        fi
        [ "$dir" != / ] || break
        dir=${dir%/*}
        dir=${dir:-/}
    done
    printf '%s' "$safe"
}

# Take the file $1 away, and the token in it. Where it cannot be removed it is
# emptied, and the answer is 1: nobody goes on from there as if it were gone.
tmux_tokens_drop() {
    rm -f "$1" 2>/dev/null || true
    [ -e "$1" ] || [ -L "$1" ] || return 0
    ( : > "$1" ) 2>/dev/null || true
    lwarn "cannot remove $1, which your git token was handed over in"
    [ ! -s "$1" ] || lwarn "  your token is still in it: remove it yourself"
    return 1
}

# Write the tokens this shell has into such a file, and print its name;
# nothing when it has none. The user's own directory in memory first, where
# there is one, so that a token need not touch a disk. Each is one record that
# ends in a NUL, the one character that cannot be in it, and a full stop is the
# last: a file without it was cut short, which a full disk or a quota may do
# after every write has been answered with success.
tmux_tokens_put() {
    local name dir file='' any=''
    for name in "${TMUX_TOKENS[@]}"; do [ -z "${!name:-}" ] || any=1; done
    [ -n "$any" ] || return 0
    for dir in "${XDG_RUNTIME_DIR:-}" "${TMPDIR:-}" /tmp; do
        case "$dir" in /*) ;; *) continue ;; esac
        dir=$(file_safe_dir "$dir") || continue
        # mktemp makes it readable by its owner alone, whatever the umask.
        file=$(mktemp "${dir%/}/agent-sandbox-git.XXXXXXXX" 2>/dev/null) || { file=''; continue; }
        if ( for name in "${TMUX_TOKENS[@]}"; do
                 [ -z "${!name:-}" ] || printf '%s=%s\0' "$name" "${!name}" || exit 1
             done; printf '.\0' ) 2>/dev/null > "$file"
        then
            printf '%s' "$file"
            return 0
        fi
        tmux_tokens_drop "$file" || return 1
    done
    return 1
}

# The other end, in the pane: the tokens become this launch's environment, as
# they were in the shell that asked for the session. With the file gone (the
# pane's command run a second time) or not whole the launch stops: whatever
# answered in the token's place could be another account's.
tmux_tokens_take() {
    local file=${SANDBOX_TMUX_TOKENS:-} rec name whole=''
    unset SANDBOX_TMUX_TOKENS
    { [ -n "$file" ] && [ -n "${SANDBOX_IN_TMUX:-}" ]; } || return 0
    if [ -r "$file" ]; then
        while IFS= read -r -d '' rec; do
            [ "$rec" != . ] || whole=1
            for name in "${TMUX_TOKENS[@]}"; do
                [ "${rec%%=*}" != "$name" ] || export "$name=${rec#*=}"
            done
        done < "$file"
    fi
    tmux_tokens_drop "$file" || exit 1
    if [ -z "$whole" ]; then
        lwarn "the git token this tmux session was started with could not be read: it is handed over once"
        ldie "  start the session again from a shell that has it"
    fi
}

# Whether the pane's launch will look for a git credential, given the words
# that go to it. --sandbox-git may stand behind --sandbox-tmux too, where this
# launch has not read it. They are read here as the pane's launch will read
# them, in a shell of their own: the same word further on is the agent's, and
# a launch with that one is not to differ from one without. What is wrong with
# them is the pane's launch to say.
tmux_wants_git() {
    [ -z "${SANDBOX_NO_GIT:-}" ] || return 1
    ( take_flags "$@"; [ -n "${SANDBOX_GIT:-}" ] ) 2>/dev/null
}

tmux_launch() {
    local mode=$1; shift
    have tmux || ldie "tmux is not installed (try: sudo apt-get install tmux, or brew install tmux)"

    if [ -n "${TMUX:-}" ]; then
        lwarn "already inside tmux — running directly instead of nesting a session"
        ensure_runtime
        update_check
        start_session "$@"
        return $?
    fi

    local session self cmd tokens='' settings
    session=$(tmux_session_for_pwd)

    if tmux has-session -t "=$session" 2>/dev/null; then
        if [ "$mode" = "detach" ]; then
            printf 'sandbox: session %s is already running; attach with: tmux attach -t %s\n' "$session" "$session" >&2
            return 0
        fi
        printf 'sandbox: attaching to the existing session %s\n' "$session" >&2
        exec tmux attach-session -t "=$session"
    fi

    ensure_runtime
    # Where an Apptainer session keeps its files is worked out here and
    # handed on, since by default it is $TMPDIR, and the pane's TMPDIR is the
    # tmux server's: under a scheduler, perhaps the directory of a job that
    # ended yesterday.
    # shellcheck disable=SC2034  # read by tmux_env_prefix, by name
    [ "$RUNTIME" != apptainer ] || SANDBOX_SESSION_DIR=$(session_parent)
    self=$(launcher_self)
    # %q keeps arguments with spaces intact through tmux's shell — including
    # the --sandbox-ro=PATH and --sandbox-rw=PATH flags, which were consumed before the dispatch and
    # are re-emitted here so the session's own launch sees them again.
    cmd=$(printf '%q ' "$self" ${HOST_MOUNT_FLAGS[@]+"${HOST_MOUNT_FLAGS[@]}"} "$@")
    # --sandbox-git, --sandbox-docker and the other switches were consumed too.
    # They travel as environment, with everything else the session's launch
    # reads: see tmux_env_prefix for why none of it may be left to tmux.
    settings=$(tmux_env_prefix)
    # Only where a token is going to be read. Written out empty first: one
    # that this shell has not got is not to be the tmux server's either.
    if tmux_wants_git "$@"; then
        settings="$settings$(printf ' %s=' "${TMUX_TOKENS[@]}")"
        tokens=$(tmux_tokens_put) || ldie "cannot hand your git token to the tmux session: no file that only you can write can be made in ${TMPDIR:-/tmp} or /tmp"
        [ -z "$tokens" ] || settings="$settings SANDBOX_TMUX_TOKENS=$(printf '%q' "$tokens")"
    fi
    # The file is the pane's launch to remove. The second rm is for one that
    # ended before it came to that.
    cmd="SANDBOX_IN_TMUX=1$settings $cmd; ec=\$?; ${tokens:+rm -f $(printf '%q' "$tokens"); }if [ \$ec -ne 0 ]; then printf 'exited with status %s — press Enter to close\\n' \"\$ec\"; read -r _; fi"

    if ! tmux new-session -d -s "$session" -c "$PWD" "$cmd"; then
        [ -z "$tokens" ] || tmux_tokens_drop "$tokens" || true
        ldie "could not create the tmux session $session"
    fi
    tmux set-environment -t "=$session" SANDBOX_PWD "$(host_workdir)" 2>/dev/null || true

    if [ "$mode" = "detach" ]; then
        printf 'sandbox: started %s in the background; attach with: tmux attach -t %s\n' "$session" "$session" >&2
        return 0
    fi
    exec tmux attach-session -t "=$session"
}

# --- listing and deleting logins ---------------------------------------------
# Who a config volume is logged in as, in the agent's own words: it is asked,
# in a container with that volume mounted, and what it prints is passed on.
# Its account file is not read here, because how that file is laid out is the
# agent's business and changes. Each launcher supplies the command.
# shellcheck disable=SC2317
profile_login_status() { :; }

list_one_profile() {
    local name=$1 vol=$2 status
    printf '  %-14s %s\n' "$name" "$vol"
    if ! docker volume inspect "$vol" >/dev/null 2>&1; then
        printf '                 no volume yet: never used\n'
        return 0
    fi
    status=$(profile_login_status "$vol" | tr -d '\r')
    case "$status" in
        '') status='could not be determined' ;;
        'Not logged in'*) status='not logged in' ;;
    esac
    # What answers is the login's own copy of the agent, which a session can
    # replace: its words go to the terminal without what a terminal acts on.
    printf '%s\n' "$status" | while IFS= read -r line; do
        [ -z "$line" ] || printf '                 %s\n' "$(shown "$line")"
    done
}

list_profiles() {
    local name
    require_image
    printf '%s logins for %s\n' "$AGENT_NAME" "$(sandbox_user)"
    list_one_profile default "$AGENT-config-$(sandbox_user)"
    for name in $(profile_names); do
        list_one_profile "$name" "$AGENT-profile-$name-$(sandbox_user)"
    done
    printf '\nUse one with --sandbox-profile NAME; remove one with --sandbox-delete-profile NAME.\n'
}

# Deleting a profile deletes a login, and whatever settings were made under
# it, for good. So it asks, and with no terminal to ask on it wants --yes
# rather than guessing either way.
delete_profile() {
    local name=${1:-} yes=${2:-} vol reply out
    [ -n "$name" ] || ldie "--sandbox-delete-profile needs a name"
    have docker || ldie "docker is not installed or not on PATH — see $REPO_URL"
    if [ "$name" = default ]; then
        lwarn "the default login is not a profile, and is not deleted this way"
        [ -z "${SHARED_DIRS:-}" ] || lwarn "  (its volume also holds what every login shares: $SHARED_DIRS)"
        ldie "  to remove the sandbox and every login: the installer's --uninstall --purge"
    fi
    profile_valid "$name" || ldie "\"$name\" is not a profile name"
    vol="$AGENT-profile-$name-$(sandbox_user)"
    if ! docker volume inspect "$vol" >/dev/null 2>&1; then
        lwarn "there is no profile called $name"
        ldie "  $LAUNCHER_NAME --sandbox-list-profiles shows the ones there are"
    fi
    if [ "$yes" != --yes ]; then
        lwarn "this deletes the $AGENT_NAME login \"$name\": its account, and the settings and"
        lwarn "  plugins set up under it (volume $vol)."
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
    if out=$(docker volume rm "$vol" 2>&1); then
        lwarn "deleted profile $name"
        return 0
    fi
    [ -z "$out" ] || printf '%s\n' "$out" >&2
    ldie "could not delete $vol — is a session still running under that profile?"
}

# --- doctor ----------------------------------------------------------------
# What --sandbox-ro or --sandbox-rw would mount, or why it would refuse.
# Reported, never fatal: doctor is for finding out.
doctor_host_mounts() {
    local mode=$1 given src reason note label other
    shift
    if [ "$mode" = ro ]; then label='read-only mount '; other=rw; else label='read-write mount'; other=ro; fi
    for given in "$@"; do
        # As a launch takes it (host_mount_look), so that what is refused
        # there is what is shown as refused here.
        host_mount_look "$mode" "$given"
        src=$HM_SRC; reason=''
        case "$HM_IS" in
            missing)
                printf '  %s    %s REFUSED — does not exist (or cannot be entered)\n' "$label" "$given"
                DOCTOR_REFUSED=1
                continue ;;
            refused) reason=$HM_WHY ;;
            # Under the Apptainer runtime, where what a launch refuses fails
            # the report. Docker's report is v1.8.1's, which showed the path
            # once for each flag.
            both) [ "$RUNTIME" != apptainer ] || reason="is also given to --sandbox-$other; pick one" ;;
        esac
        # And what the Apptainer runtime refuses besides: a path that takes
        # in the sandbox's own files.
        if [ -z "$reason" ] && [ "$RUNTIME" = apptainer ]; then reason=$(apptainer_mount_refusal "$src"); fi
        if [ -n "$reason" ]; then
            printf '  %s    %s REFUSED — %s\n' "$label" "$given" "$reason"
            DOCTOR_REFUSED=1
            continue
        fi
        note=$(host_mount_note "$mode" "$src")
        if [ -n "$note" ]; then
            printf '  %s    %s -> %s (%s)\n' "$label" "$src" "$src" "$note"
        else
            printf '  %s    %s -> %s\n' "$label" "$src" "$src"
        fi
    done
}

# For a Docker launch, the whole of what doctor says about the other runtime:
# one line, from a file and a version. It starts no container. Nothing at all
# where Apptainer cannot run.
doctor_apptainer_line() {
    local v
    [ "$(host_os)" = Linux ] || return 0
    if [ -f "$(sif_path)" ]; then
        printf '  apptainer runtime   also set up — start a session under it with --sandbox-runtime=apptainer\n'
    elif v=$(apptainer_version) && ! version_gt "$APPTAINER_MIN" "$v"; then
        printf "  apptainer runtime   not set up (Apptainer %s is installed; the installer's --runtime apptainer sets it up)\n" "$v"
    else
        printf '  apptainer runtime   not set up\n'
    fi
}

doctor() {
    local vol owner label_uid sock gid others api reason rc info
    printf '%s sandbox — doctor\n' "$AGENT_NAME"
    printf '  launcher version    %s (%s)\n' "$SANDBOX_VERSION" "$(launcher_self)"
    printf '  user / uid          %s / %s\n' "$(sandbox_user)" "$(id -u)"
    printf '  login profile       %s\n' "${SANDBOX_PROFILE:-default}"
    DOCTOR_REFUSED=''; HOST_MOUNT_SEEN=''
    reason=$(workdir_refusal)
    [ -n "$reason" ] || reason=$(home_refusal)
    if [ -z "$reason" ] && [ "$RUNTIME" = apptainer ]; then
        reason=$(apptainer_mount_refusal "$(host_workdir)")
    fi
    if [ -n "$reason" ]; then
        DOCTOR_REFUSED=1
        printf '  project mount       REFUSED — %s\n' "$reason"
    else
        printf '  project mount       %s -> %s\n' "$(host_workdir)" "$(container_workdir)"
    fi
    doctor_host_mounts ro ${RO_PATHS[@]+"${RO_PATHS[@]}"}
    doctor_host_mounts rw ${RW_PATHS[@]+"${RW_PATHS[@]}"}

    # A setting that belongs to the other runtime stops a launch. Here it is
    # reported, and the report goes on.
    reason=$(runtime_refusal | head -1)
    if [ -n "$reason" ]; then
        DOCTOR_REFUSED=1
        printf '  settings            REFUSED — %s\n' "$reason"
    fi

    if [ "$RUNTIME" = apptainer ]; then
        rc=0
        if [ "$(host_os)" = Linux ]; then apptainer_doctor || rc=1; else rc=1; fi
        # A mount or a setting that every such launch would be refused
        # for. (Under Docker the report's status is as it was in v1.8.1.)
        [ -z "$DOCTOR_REFUSED" ] || rc=1
        doctor_tail
        return "$rc"
    fi

    if ! have docker; then printf '  docker              NOT INSTALLED\n'; doctor_apptainer_line; return 1; fi
    if ! info=$(docker info 2>/dev/null); then printf '  docker              UNREACHABLE\n'; doctor_apptainer_line; return 1; fi
    printf '  docker              ok (%s)\n' "$(docker version -f '{{.Server.Version}}' 2>/dev/null || printf 'unknown')"
    if docker_rootless "$info"; then
        printf '                      ROOTLESS: the agent can read your project and not change it.\n'
        printf '                      Use an ordinary Docker, or --sandbox-runtime=apptainer\n'
    fi
    doctor_apptainer_line

    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        label_uid=$(docker image inspect -f '{{index .Config.Labels "sandbox.agent_uid"}}' "$IMAGE" 2>/dev/null)
        printf '  image               %s\n' "$IMAGE"
        printf '  image built by      installer v%s\n' \
            "$(docker image inspect -f '{{index .Config.Labels "sandbox.installer_version"}}' "$IMAGE" 2>/dev/null)"
        printf '  image system        %s\n' \
            "$(age_text "$(days_since "$(docker image inspect -f '{{index .Config.Labels "sandbox.base_fetched"}}' "$IMAGE" 2>/dev/null)")")"
        if [ -n "$label_uid" ] && [ "$label_uid" != "$(id -u)" ]; then
            printf '  image agent UID     %s  MISMATCH (you are %s) — re-run the installer\n' "$label_uid" "$(id -u)"
        else
            printf '  image agent UID     %s\n' "${label_uid:-unknown}"
        fi
    else
        printf '  image               MISSING (%s)\n' "$IMAGE"
    fi

    # What --sandbox-docker would mount, and whether the agent could use it.
    # Reported always: knowing the flag is unavailable is worth as much as
    # knowing it works, and neither costs anything unless the flag is passed.
    if sock=$(docker_socket_path); then
        gid=''
        if docker image inspect "$IMAGE" >/dev/null 2>&1; then
            gid=$(docker_socket_gid "$sock")
        fi
        if [ -n "$gid" ]; then
            printf '  docker socket       %s (group %s inside) — mount it with --sandbox-docker\n' "$sock" "$gid"
        else
            printf '  docker socket       %s (group undetermined)\n' "$sock"
        fi
    else
        printf '  docker socket       %s is not a unix socket — --sandbox-docker cannot work here\n' "$(docker_endpoint)"
    fi
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        if docker run --rm "$IMAGE" docker --version >/dev/null 2>&1; then
            printf '  docker CLI in image present\n'
        else
            printf '  docker CLI in image MISSING — re-run the installer\n'
        fi
    fi

    # Whether a session would get a GPU, and why not. Probed whatever the host
    # gate says: doctor is for finding out, and a daemon elsewhere can have a
    # GPU this host shows no sign of.
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        if gpu_probe; then
            if [ -n "${SANDBOX_NO_GPU:-}" ]; then
                printf '  gpu                 %s — left out, SANDBOX_NO_GPU is set\n' "$GPU_NAMES"
            elif nvidia_on_host || [ -n "${SANDBOX_GPU:-}" ]; then
                printf '  gpu                 %s — passed through\n' "$GPU_NAMES"
            else
                printf '  gpu                 %s — the daemon has it but this host shows no\n' "$GPU_NAMES"
                printf '                      NVIDIA driver, so pass it with --sandbox-gpu\n'
            fi
        elif nvidia_on_host; then
            printf '  gpu                 an NVIDIA driver is on this host, but docker cannot pass it\n'
            printf '                      through (%s) — install the NVIDIA Container Toolkit\n' \
                "${GPU_PROBE_ERR:-no GPU was visible inside the container}"
        else
            printf '  gpu                 none\n'
        fi
    fi

    # Whether --sandbox-apptainer would work, and whether there is an Apptainer
    # for it to run. Probed whether or not the flag was given.
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        if image_has_apptainer; then
            printf '  apptainer in image  yes\n'
        else
            printf '  apptainer in image  no — add it with: %s --sandbox-upgrade --with-apptainer\n' "$LAUNCHER_NAME"
        fi
        if nest_resolve; then
            case "$NEST_APPARMOR" in
                '')         printf '  nested containers   ok — run Apptainer with --sandbox-apptainer\n' ;;
                unconfined) printf '  nested containers   ok (AppArmor: unconfined) — run Apptainer with --sandbox-apptainer\n' ;;
                *)          printf '  nested containers   ok (AppArmor profile %s) — run Apptainer with --sandbox-apptainer\n' "$NEST_APPARMOR" ;;
            esac
        else
            printf '  nested containers   UNAVAILABLE (%s)\n' "${NEST_ERR:-the probe failed without saying why}"
            case "$NEST_WHY" in
                fuse)            printf '                      the docker host has no /dev/fuse — there: sudo modprobe fuse\n' ;;
                apparmor)        printf '                      AppArmor needs a profile loaded once, as root; a launch\n'
                                 printf '                      with --sandbox-apptainer prints the commands\n' ;;
                apparmor-custom) printf '                      is the profile in SANDBOX_APPARMOR_PROFILE loaded? (sudo aa-status)\n' ;;
                *)               printf '                      are user namespaces switched off on the docker host?\n' ;;
            esac
        fi
    fi

    for vol in "${VOLUMES[@]}"; do
        if docker volume inspect "$vol" >/dev/null 2>&1; then
            owner=$(docker run --rm --user 0:0 -v "$vol:/v" "$IMAGE" \
                sh -c 'stat -c %u /v 2>/dev/null || stat -f %u /v 2>/dev/null' 2>/dev/null | tr -d '\r\n ')
            if [ -n "$owner" ] && [ "$owner" != "$(id -u)" ]; then
                printf '  volume %-12s owned by UID %s, expected %s — re-run the installer\n' "$vol" "$owner" "$(id -u)"
            else
                printf '  volume %-12s ok\n' "$vol"
            fi
        elif [ -n "${SANDBOX_PROFILE:-}" ] && [ "$vol" = "$CONFIG_VOL" ]; then
            printf '  volume %-12s not created yet — the first launch under this profile does it\n' "$vol"
        else
            printf '  volume %-12s MISSING\n' "$vol"
        fi
    done

    # What every login of this agent has in common, and where it is kept.
    # Reported for the default login too: it is the one whose volume holds it.
    if [ -n "${SHARED_DIRS:-}" ]; then
        if docker_has_subpath; then
            printf '  shared by logins    %s\n' "$SHARED_DIRS"
            printf '                      kept in %s, whichever login is used\n' "$STORE_VOL"
        else
            printf '  shared by logins    not possible here: it needs Docker Engine 26 (API %s),\n' "$DOCKER_SUBPATH_API"
            api=$(docker_api_version)
            printf '                      and this docker speaks API %s. --sandbox-profile will\n' "${api:-unknown}"
            printf '                      refuse to start; the default login is unaffected\n'
        fi
    fi

    # Every other login this user has for this agent, so that a profile made
    # by a typo, or one no longer wanted, can be seen and removed.
    others=$(profile_names | grep -vx -- "${SANDBOX_PROFILE:-default}" | tr '\n' ' ')
    if [ -n "$others" ]; then
        printf '  other profiles      %s(--sandbox-profile NAME)\n' "$others"
        printf '                      --sandbox-list-profiles shows who each is logged in as;\n'
        printf '                      --sandbox-delete-profile NAME removes one\n'
    fi

    # State recorded before the mount mirrored the host path is pooled under one
    # directory named for the old fixed mount. Nothing can attribute any of it
    # back to a project, so it is reported, never migrated.
    if [ "$AGENT" = claude ] \
        && docker image inspect "$IMAGE" >/dev/null 2>&1 \
        && docker volume inspect "$CONFIG_VOL" >/dev/null 2>&1 \
        && docker run --rm --user 0:0 -v "$CONFIG_VOL:/v" "$IMAGE" \
            sh -c 'test -d /v/projects/-workspace' >/dev/null 2>&1; then
        printf '  legacy state        projects/-workspace holds sessions and memory recorded\n'
        printf '                      before the mount mirrored the host path, pooled across\n'
        printf '                      every project. Nothing is lost; list it with:\n'
        printf '                        docker run --rm -v %s:/v %s ls /v/projects\n' "$CONFIG_VOL" "$IMAGE"
    fi

    doctor_tail
}

# What is the same whichever runtime the report is for: the manifest, git,
# and whether a newer sandbox has been released.
doctor_tail() {
    local manifest latest name email host below
    manifest="$(state_dir)/$AGENT.manifest"
    if [ -r "$manifest" ]; then
        printf '  manifest            %s\n' "$manifest"
    else
        printf '  manifest            missing (installed by hand?)\n'
    fi

    # Availability only — the credential itself is never printed.
    # With SANDBOX_NO_GIT set a launch passes neither identity nor credential,
    # so neither is listed.
    if [ -n "${SANDBOX_NO_GIT:-}" ]; then
        printf '  git                 switched off for this launch (SANDBOX_NO_GIT): no identity and no credential is passed\n'
    elif ! have git; then
        printf '  git                 NOT INSTALLED on this host\n'
    else
        name=$(git_config_get user.name)
        email=$(git_config_get user.email)
        if [ -n "$name" ] || [ -n "$email" ]; then
            printf '  git identity        %s <%s>\n' "$(shown "${name:-?}")" "$(shown "${email:-?}")"
        else
            printf '  git identity        NONE configured — commits will fail\n'
        fi
        git_find_hosts
        if [ "${#GIT_HOSTS[@]}" -eq 0 ]; then
            if [ -n "$GIT_HOSTS_BELOW" ]; then
                printf '  git credential      no https remote here or in a repository directly below\n'
            else
                printf '  git credential      no https remote here\n'
            fi
        else
            below=''
            [ -z "$GIT_HOSTS_BELOW" ] || below=' (a repository below this directory)'
            for host in "${GIT_HOSTS[@]}"; do
                if git_resolve_cred "$host"; then
                    printf '  git credential      available for %s%s — forward with --sandbox-git\n' "$host" "$below"
                elif [ -n "$GIT_CRED_TOO_OLD" ]; then
                    printf '  git credential      not asked for %s%s — this git (%s) is too old to be asked\n' "$host" "$below" "$(git_version)"
                    printf '                      without running what the repository configures, and its credential\n'
                    printf '                      settings in this project differ from those outside it. git 2.31 or later\n'
                    printf '                      is needed for --sandbox-git here\n'
                else
                    printf '  git credential      none stored for %s%s\n' "$host" "$below"
                fi
                if [ -n "$GIT_CRED_ASKED" ] && git_repo_passed "$host"; then
                    if [ "${#GIT_REPO_PASSED[@]}" -eq 1 ]; then
                        printf '                      the %s this repository sets is not used:\n' "${GIT_REPO_PASSED[0]}"
                        printf '                      a session can change it. Set it in your global git config\n'
                    else
                        printf '                      the %s this repository sets are not used:\n' "$(names_joined "${GIT_REPO_PASSED[@]}")"
                        printf '                      a session can change them. Set them in your global git config\n'
                    fi
                fi
                if [ "$host" = github.com ] && [ -n "$GIT_CRED_TOKEN" ]; then
                    printf '  gh                  logged in to github.com by the same flag\n'
                fi
            done
        fi
    fi

    if have curl; then
        latest=$(curl -fsSL --max-time 3 "$RAW_BASE/VERSION" 2>/dev/null | head -1 | tr -d ' \r\n')
        if [ -n "$latest" ] && version_gt "$latest" "$SANDBOX_VERSION"; then
            printf '  upstream            v%s available — %s --sandbox-upgrade\n' "$latest" "$(launcher_cmd)"
        elif [ -n "$latest" ]; then
            printf '  upstream            up to date\n'
        fi
    fi
}

# The installer sets up Docker unless it is told otherwise, so an upgrade
# asked for under Apptainer says so: someone who lives in
# SANDBOX_RUNTIME=apptainer upgrades the runtime they use without typing it.
# Given first, so that a --runtime of the user's own still wins. Not with
# --uninstall, which removes the sandbox under every runtime and refuses one
# that is named: nobody typed it.
has_word() {
    local want=$1 w
    shift
    for w in "$@"; do [ "$w" != "$want" ] || return 0; done
    return 1
}
do_upgrade() {
    have curl || ldie "curl is required to upgrade"
    printf 'sandbox: fetching the latest installer from %s\n' "$RAW_BASE" >&2
    if [ "$RUNTIME" = apptainer ] && ! has_word --uninstall "$@"; then
        curl -fsSL "$RAW_BASE/install/$AGENT.sh" | bash -s -- --runtime apptainer "$@"
    else
        curl -fsSL "$RAW_BASE/install/$AGENT.sh" | bash -s -- "$@"
    fi
}

launcher_usage() {
    cat >&2 <<USAGE
$LAUNCHER_NAME — run $AGENT_NAME sandboxed in the current directory (v$SANDBOX_VERSION)

  $LAUNCHER_NAME [agent arguments...]

Everything is passed through to $AGENT_BIN untouched, except these flags,
which are only recognised in first position:

  --sandbox-git [args...]            also forward a git credential (see below)
  --sandbox-docker [args...]         also mount the host Docker socket (see below)
  --sandbox-gpu [args...]            require an NVIDIA GPU; refuse to start without one
  --sandbox-no-gpu [args...]         leave the GPU out, even when there is one
  --sandbox-apptainer [args...]      let Apptainer run inside the session (see below)
  --sandbox-ro PATH [args...]        also mount PATH read-only, repeatable (see below)
  --sandbox-rw PATH [args...]        also mount PATH read-write, repeatable (see below)
  --sandbox-profile NAME [args...]   use the login called NAME, not the default (see below)
  --sandbox-runtime NAME [args...]   run under docker (the default) or apptainer (see below)
  --sandbox-host-services [args...]  under Apptainer, let the session reach this machine's
                                     own addresses (see below)
  --sandbox-list-profiles            list the logins, and who each is logged in as
  --sandbox-delete-profile NAME      delete a profile and the login in it (asks; --yes to skip)
  --sandbox-tmux [args...]           run inside a tmux session for this project
  --sandbox-tmux-detached [args...]  same, but do not attach
  --sandbox-doctor                   report on image, volumes, UIDs and versions
  --sandbox-upgrade [installer opts] re-run the installer to update
  --sandbox-version                  print the sandbox version
  --sandbox-help                     this message

Your git name and email are always passed through, so the agent can commit.
--sandbox-git additionally forwards a credential for the origin remote's host,
so it can push. That credential is scoped to that one host, but within it the
token's own permissions apply — prefer a fine-grained one. Started in a
directory that is not a repository, it looks at the repositories directly
below instead, and forwards one credential for each host they push to.
For github.com the same token also logs in gh, the GitHub CLI in the image, so
the agent can open pull requests, read issues and CI logs, and do anything
else on GitHub that the token allows.

--sandbox-docker lets the agent use Docker, by mounting the host's socket. Be
deliberate about it: the containers it starts are siblings on your daemon and
can mount any host path, so the sandbox stops being a boundary for that
session. It grants nothing you did not already have — talking to the daemon is
root-equivalent on a rootful one — but it hands that to an autonomous agent.
Bind mounts of the project work because the project keeps its host path; a path
that only exists inside the container silently mounts as an empty directory.

An NVIDIA GPU is passed through automatically when this host has the driver
and docker can hand the GPU over (the NVIDIA Container Toolkit on Linux,
Docker Desktop under WSL2); the launch names it. The agent gets the driver and
nvidia-smi, not a CUDA toolkit: PyTorch and the like bring their own. It keeps
the sandbox's boundary, but widens the kernel surface the agent reaches and
lets it use GPU time and memory. --sandbox-no-gpu leaves it out. --sandbox-gpu
asks the daemon even when this host shows no driver (a remote daemon), and
refuses to start without a GPU rather than carrying on quietly.

--sandbox-apptainer lets the agent run Apptainer containers inside the
session. It allows what unprivileged Apptainer needs and a stock container is
denied: creating user namespaces, mounting inside them, /dev/fuse, and a
/proc that Docker has not partly hidden. The sandbox stays the boundary, with
the same dropped capabilities, but more of the host's kernel is reachable
from inside it, so it is opt-in. On Ubuntu
23.10 and later AppArmor needs a profile loaded once, as root; the launcher
notices, prints the two commands, and stops. Apptainer itself is in the image
only if the installer was run with --with-apptainer.

--sandbox-ro PATH (or --sandbox-ro=PATH) mounts a host directory or file into
the session read-only, at the same path it has on the host. Repeat it for more.
Relative paths resolve against the current directory. Refused: a path that
does not exist, a system path, the project itself, and your home directory or
anything above it: read-only is not confidentiality, and egress is open. A
path inside the project works, and pins that part of the project read-only. A
directory containing the project works too, with a warning: the project inside
it stays writable, and everything else under it becomes readable. Note that
--sandbox-docker bypasses this: a sibling container can mount the same path
writable.

--sandbox-rw PATH (or --sandbox-rw=PATH) mounts a host directory or file
read-write, the same way. It refuses everything --sandbox-ro does, and also
every hidden entry directly in your home (~/.bashrc, ~/.config, ~/.local, ...),
~/Library and ~/AppData: your host runs code from there at login, so a writable
mount would let the agent out of the sandbox. A path given to both flags is
refused. A directory containing the project works, with a warning: everything
under it becomes writable.

--sandbox-profile NAME (or --sandbox-profile=NAME) runs the session under a
second login. Each profile is its own config volume, so it has its own
account, settings and plugins, kept from one launch to the next and never
copied from another login. A name not used before starts a new, logged-out
profile, and the launch says so. Names are lowercase letters, digits and _,
at most 32 characters. "default" is the login used when no profile is named.
--sandbox-doctor lists the profiles.

Claude Code logins share what is recorded per project: memory, session
history, file checkpoints and plans. A directory therefore has one memory,
whichever login opens it. That is kept in the default login's volume, and
mounting it into a profile needs Docker Engine 26 or later; on an older one a
Claude profile refuses to start. Codex logins share nothing.

--sandbox-runtime apptainer (or --sandbox-runtime=apptainer) runs the session
under Apptainer and not Docker, for a Linux machine where Docker is not
allowed. It has to be set up first, by the installer's --runtime apptainer.
Nothing picks it for you: a launch that names no runtime uses Docker, on
every machine, and fails where Docker cannot be used. It keeps its own logins
and memory, separate from Docker's: a login there is a directory in your home
and not a volume, and what Claude Code logins share needs no particular
Docker. Every other flag here works under it but --sandbox-docker.
It is not --sandbox-apptainer, which lets the agent run Apptainer inside a
session, under either runtime.

An Apptainer session has no network of its own. It reaches the internet
through a proxy the launcher runs beside it, which carries https (anything
that speaks CONNECT) and refuses plain http, this machine's loopback, and
this machine's own addresses. --sandbox-host-services allows the last of
those, for a service on this machine the agent is meant to use, which has to
speak https or be reached by CONNECT: it is still the proxy that carries it.
Loopback stays closed. Under Docker it is an error: a Docker session is not
restricted that way. A session's home and /tmp are kept on this machine for as long as it
runs, in a directory under \$TMPDIR, or under /tmp where that is not set;
SANDBOX_SESSION_DIR names another local directory.

The project is mounted inside the container at the same path it has on the
host, so each project keeps its own agent memory, session history and
approvals. SANDBOX_WORKDIR overrides that if you need the old fixed path.

Environment:
  SANDBOX_NO_UPDATE_CHECK=1   never check upstream for a newer sandbox
  SANDBOX_NO_GIT=1            pass no git identity or credential at all
  SANDBOX_GIT=1               same as --sandbox-git
  SANDBOX_DOCKER=1            same as --sandbox-docker
  SANDBOX_GPU=1               same as --sandbox-gpu
  SANDBOX_NO_GPU=1            same as --sandbox-no-gpu
  SANDBOX_APPTAINER=1         same as --sandbox-apptainer
  SANDBOX_PROFILE=NAME        same as --sandbox-profile NAME; the flag wins,
                              and --sandbox-profile default overrides it
  SANDBOX_APPARMOR_PROFILE=N  with --sandbox-apptainer, the AppArmor profile to
                              run under, if not the default sandbox-userns
  SANDBOX_WORKDIR=/workspace  mount the project at this fixed path instead
                              (its agent state is then shared with every
                              other project run the same way)
  SANDBOX_ALLOW_HOME=1        start in your home directory, or above it, all the
                              same; the agent gets everything in it
  SANDBOX_RUNTIME=apptainer   same as --sandbox-runtime apptainer; the flag wins
  SANDBOX_HOST_SERVICES=1     same as --sandbox-host-services
  SANDBOX_SESSION_DIR=DIR     under Apptainer, keep a session's home and /tmp
                              under DIR, not \$TMPDIR or /tmp (a local disk)
USAGE
}

# The launcher's own flags at the front of the command line, into the settings
# they stand for. FLAGS_TAKEN is how many words that was.
FLAGS_TAKEN=0
take_flags() {
    local given=$#
    # Consumed before the dispatch below, so they compose in any order:
    # `--sandbox-docker --sandbox-git --sandbox-tmux` works. The loop stops at
    # the first argument that is not one of them, so a flag still only counts
    # at the front and everything else reaches the agent untouched.
    while [ $# -gt 0 ]; do
        case "$1" in
            --sandbox-git)    SANDBOX_GIT=1; shift ;;
            --sandbox-docker) SANDBOX_DOCKER=1; DOCKER_FLAG=1; shift ;;
            --sandbox-apptainer) SANDBOX_APPTAINER=1; shift ;;
            # Each GPU flag clears the other, so a flag on the command line
            # overrides the opposite setting exported in the environment.
            --sandbox-gpu)    SANDBOX_GPU=1; SANDBOX_NO_GPU=''; shift ;;
            --sandbox-no-gpu) SANDBOX_NO_GPU=1; SANDBOX_GPU=''; NO_GPU_FLAG=1; shift ;;
            # The flag sets the variable, as the switches above set theirs, so
            # that the two travel into a tmux pane the same way.
            --sandbox-runtime) [ -n "${2:-}" ] || ldie "--sandbox-runtime needs a name: docker or apptainer"
                              SANDBOX_RUNTIME=$2; RUNTIME_FLAG=1; shift 2 ;;
            --sandbox-runtime=*) [ -n "${1#*=}" ] || ldie "--sandbox-runtime needs a name: docker or apptainer"
                              SANDBOX_RUNTIME=${1#*=}; RUNTIME_FLAG=1; shift ;;
            --sandbox-host-services) SANDBOX_HOST_SERVICES=1; HOST_SERVICES_FLAG=1; shift ;;
            --sandbox-ro)     [ $# -ge 2 ] || ldie "--sandbox-ro needs a path"
                              RO_PATHS+=("$2"); shift 2 ;;
            --sandbox-ro=*)   RO_PATHS+=("${1#*=}"); shift ;;
            --sandbox-rw)     [ $# -ge 2 ] || ldie "--sandbox-rw needs a path"
                              RW_PATHS+=("$2"); shift 2 ;;
            --sandbox-rw=*)   RW_PATHS+=("${1#*=}"); shift ;;
            # An empty name on the command line is a mistake, not a request
            # for the default login; only the environment may be empty.
            --sandbox-profile) [ -n "${2:-}" ] || ldie "--sandbox-profile needs a name"
                              SANDBOX_PROFILE=$2; shift 2 ;;
            --sandbox-profile=*) [ -n "${1#*=}" ] || ldie "--sandbox-profile needs a name"
                              SANDBOX_PROFILE=${1#*=}; shift ;;
            *) break ;;
        esac
    done
    FLAGS_TAKEN=$((given - $#))
}

launcher_main() {
    local reason
    # First, so that the file is gone whatever this launch comes to.
    tmux_tokens_take
    IMAGE="$IMAGE_BASENAME-$(sandbox_user)"
    SANDBOX_PROFILE=${SANDBOX_PROFILE:-}
    SANDBOX_RUNTIME=${SANDBOX_RUNTIME:-}
    take_flags "$@"
    shift "$FLAGS_TAKEN"
    # "default" names the login that has no name, so that the flag can undo a
    # SANDBOX_PROFILE exported in the environment.
    [ "$SANDBOX_PROFILE" != default ] || SANDBOX_PROFILE=''
    if [ -n "$SANDBOX_PROFILE" ] && ! profile_valid "$SANDBOX_PROFILE"; then
        lwarn "\"$SANDBOX_PROFILE\" is not a usable profile name"
        ldie "  use lowercase letters, digits and _, starting with a letter or digit, at most 32 characters"
    fi
    resolve_runtime "${1:-}"
    # Only now are the volumes known: the profile decides the config volume.
    # Under Apptainer a login is a directory, not a volume.
    set_volumes
    [ "$RUNTIME" != apptainer ] || set_state_dirs
    # Only the environment can set both; neither reading is safe to guess.
    if [ -n "${SANDBOX_GPU:-}" ] && [ -n "${SANDBOX_NO_GPU:-}" ]; then
        ldie "SANDBOX_GPU and SANDBOX_NO_GPU are both set; pick one"
    fi
    case "${1:-}" in
        --sandbox-help)           launcher_usage; exit 0 ;;
        --sandbox-version)        printf '%s\n' "$SANDBOX_VERSION"; exit 0 ;;
        --sandbox-doctor)         doctor; exit $? ;;
        --sandbox-upgrade)        ;;
        # A setting that belongs to the other runtime: refused before anything
        # is started. The three above are not held up by it.
        *)  reason=$(runtime_refusal)
            if [ -n "$reason" ]; then
                printf '%s\n' "$reason" | sed 's/^/sandbox: /' >&2
                exit 1
            fi ;;
    esac
    case "${1:-}" in
        --sandbox-list-profiles)
            if [ "$RUNTIME" = apptainer ]; then apptainer_list_profiles; else list_profiles; fi
            exit $? ;;
        --sandbox-delete-profile)
            shift
            if [ "$RUNTIME" = apptainer ]; then apptainer_delete_profile "${1:-}" "${2:-}"
            else delete_profile "${1:-}" "${2:-}"; fi
            exit $? ;;
    esac
    # Resolve and refuse here, before a tmux session exists: a bad path should
    # fail at the prompt, not inside a pane waiting for Enter.
    host_mount_args
    case "${1:-}" in
        --sandbox-upgrade)        shift; do_upgrade "$@"; exit $? ;;
    esac
    reason=$(workdir_refusal)
    [ -n "$reason" ] || reason=$(home_refusal)
    [ -z "$reason" ] || ldie "$reason"
    case "${1:-}" in
        --sandbox-tmux)           shift; tmux_launch attach "$@"; exit $? ;;
        --sandbox-tmux-detached)  shift; tmux_launch detach "$@"; exit $? ;;
    esac
    ensure_runtime
    update_check
    start_session "$@"
    exit $?
}

# Called by launcher_main once it knows the login profile: the config volume
# is the login, so --sandbox-profile picks a different one.
set_volumes() {
    CONFIG_VOL=$(config_volume_name)
    VOLUMES=("$CONFIG_VOL")
    MOUNT_ARGS=(-v "$CONFIG_VOL:/home/agent/.codex")
}

profile_login_status() {
    docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
        -v "$1:/home/agent/.codex" "$IMAGE" codex login status 2>&1
}

# Where the installer put the Dockerfile. Absolute, because this script runs
# from arbitrary project directories.
#
# By the manifest's own record of the Dockerfile, where it has one, and not
# by src_dir=: that names where the last run put its files, and a run for the
# Apptainer runtime with another --src-dir moves it and leaves Docker's
# Dockerfile where it was. An install that is Apptainer's alone records no
# Dockerfile, and src_dir= is what there is to go by.
codex_src_dir() {
    local manifest line src='' dockerfile=''
    if [ -n "${CODEX_SANDBOX_SRC:-}" ]; then printf '%s' "$CODEX_SANDBOX_SRC"; return; fi
    manifest="$(state_dir)/codex.manifest"
    if [ -r "$manifest" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                src_dir=*)    src=${line#*=} ;;
                dockerfile=*) dockerfile=${line#*=} ;;
            esac
        done < "$manifest"
    fi
    # Only a path that begins at the root. v1.8.1's installer recorded
    # --src-dir as it was typed, and a relative one is whatever has that name
    # under the project: the image would be built from the project's own
    # src/Dockerfile.
    case "$dockerfile" in
        /*/Dockerfile) printf '%s' "${dockerfile%/Dockerfile}"; return ;;
    esac
    case "$src" in
        /*) printf '%s' "$src"; return ;;
    esac
    printf '%s/codex-sandbox' "$HOME"
}

# Codex has no self-updater, so the launcher is where updates happen: ask the
# npm registry, and rebuild only when the version actually changed (tracked by
# an image label, so an up-to-date launch does no work at all). The other
# labels are re-applied so the installer's own freshness check stays accurate.
pre_run_hook() {
    local latest current src dockerfile_sha apptainer_args base
    have curl || return 0
    latest=$(curl -fsSL --max-time 5 https://registry.npmjs.org/@openai/codex/latest 2>/dev/null \
        | { jq -r .version 2>/dev/null || grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4; })
    latest=$(printf '%s' "$latest" | tr -d ' \r\n')

    if [ -z "$latest" ] || [ "$latest" = "null" ]; then
        lwarn "npm version check failed; running the existing image"
        return 0
    fi
    current=$(docker image inspect -f '{{index .Config.Labels "codex_version"}}' "$IMAGE" 2>/dev/null)
    [ "$latest" != "$current" ] || return 0

    src=$(codex_src_dir)
    if [ ! -f "$src/Dockerfile" ]; then
        lwarn "Codex $latest is available but no Dockerfile at $src"
        lwarn "(set CODEX_SANDBOX_SRC, or re-run the installer); running the existing image"
        return 0
    fi

    printf 'sandbox: Codex %s available (have: %s); rebuilding — this can take a minute...\n' \
        "$latest" "${current:-none}" >&2
    if have sha256sum; then dockerfile_sha=$(sha256sum "$src/Dockerfile" | cut -d' ' -f1)
    elif have shasum; then dockerfile_sha=$(shasum -a 256 "$src/Dockerfile" | cut -d' ' -f1)
    else dockerfile_sha=unknown
    fi

    # An image the installer built with --with-apptainer keeps its Apptainer
    # through this rebuild; the label is the record of that choice.
    apptainer_args=()
    if image_has_apptainer; then
        apptainer_args=(--build-arg WITH_APPTAINER=1 --label sandbox.apptainer=1)
    fi

    # This build replays all but its last step, so the system in the image stays
    # as old as it was, and goes on saying so.
    base=$(docker image inspect -f '{{index .Config.Labels "sandbox.base_fetched"}}' "$IMAGE" 2>/dev/null)

    if docker build -q \
        --build-arg "CODEX_VERSION=$latest" \
        --build-arg "UID=$(id -u)" --build-arg "GID=$(id -g)" \
        ${apptainer_args[@]+"${apptainer_args[@]}"} \
        --label "codex_version=$latest" \
        --label "sandbox.dockerfile_sha=$dockerfile_sha" \
        --label "sandbox.agent_uid=$(id -u)" \
        --label "sandbox.installer_version=$SANDBOX_VERSION" \
        --label "sandbox.base_fetched=$base" \
        -t "$IMAGE" "$src" >/dev/null; then
        printf 'sandbox: now on Codex %s\n' "$latest" >&2
    else
        lwarn "rebuild failed; running the existing image"
    fi
}

# --- under the Apptainer runtime ---------------------------------------------
# Codex is not in the Apptainer image. An image cannot be rebuilt a layer at a
# time, and a rebuild for each Codex release, several a week, would be minutes
# at the prompt each time. It is installed beside the image instead, one
# directory a version, and the session gets the current one bound read-only
# where the Docker image has it.
#
#   <state>/apptainer/codex-bin/<version>/   what `npm install -g --prefix` made
#   <state>/apptainer/codex-bin/current      a link to the version in use
#
# The link is the record of which version is installed; there is no second
# one to disagree with it.
CODEX_DIR=''

set_state_dirs() {
    CONFIG_DIR="$(apptainer_state_dir)/$(config_dir_name)"
    STATE_DIRS=("$CONFIG_DIR")
    KEPT_DIRS=("$(codex_bin_dir)")
}

codex_bin_dir() { printf '%s/codex-bin' "$(apptainer_state_dir)"; }

# The version installed, or nothing.
codex_current() {
    local link
    link=$(readlink "$(codex_bin_dir)/current" 2>/dev/null) || return 0
    case "$link" in ''|*/*) return 0 ;; esac
    [ -x "$(codex_bin_dir)/$link/bin/codex" ] || return 0
    printf '%s' "$link"
}

# Point the link at VERSION, in one step where the host can: a launch that
# reads it meanwhile must find the old version or the new one.
codex_switch() {
    local dir=$1 version=$2
    ln -s "$version" "$dir/.current.$$" || return 1
    if mv -Tf "$dir/.current.$$" "$dir/current" 2>/dev/null; then return 0; fi
    rm -f "$dir/.current.$$"
    ln -sfn "$version" "$dir/current"
}

# Everything but the two versions named: the one now in use, and the one
# before it, which a session started earlier may still be running from.
codex_prune() {
    local dir=$1 keep=$2 also=$3 d name
    for d in "$dir"/*; do
        if [ ! -d "$d" ] || [ -L "$d" ]; then continue; fi
        name=${d##*/}
        if [ "$name" = "$keep" ] || [ "$name" = "$also" ]; then continue; fi
        chmod -R u+rwX "$d" 2>/dev/null || true
        rm -rf "$d"
    done
}

# Run once the proxy is up, and through it: npm runs the scripts of what it
# installs, and they get the session's confinement, not the host's network.
# The only directory they can write is the new version's own.
agent_apptainer_prepare() {
    local dir latest current new out version log
    dir=$(codex_bin_dir)
    current=$(codex_current)
    CODEX_DIR=''
    [ -z "$current" ] || CODEX_DIR="$dir/$current"

    latest=''
    if have curl; then
        latest=$(let_go; curl -fsSL --max-time 5 https://registry.npmjs.org/@openai/codex/latest 2>/dev/null \
            | { jq -r .version 2>/dev/null || grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4; })
        latest=$(printf '%s' "$latest" | tr -d ' \r\n')
        # It becomes a directory name and an argument to npm.
        case "$latest" in null|*[!A-Za-z0-9.+_-]*) latest='' ;; esac
        if [ -z "$latest" ] && [ -n "$current" ]; then
            lwarn "npm version check failed; running the installed Codex $current"
            return 0
        fi
    elif [ -n "$current" ]; then
        return 0
    fi
    if [ -n "$current" ] && [ "$latest" = "$current" ]; then return 0; fi

    private_dir "$dir"
    # One install at a time, where there is a way to say so. Without one the
    # worst is two downloads of the same thing: each goes into a directory
    # of its own and is moved into place whole.
    if have flock; then
        exec 7> "$dir/.lock"
        # Waited for without the lifeline and the session's locks: flock is a
        # process, and for as long as it waits it would hold them open after
        # a launcher that was killed.
        if flock -w 300 7 6>&- 8>&- 9>&-; then
            current=$(codex_current)
            [ -z "$current" ] || CODEX_DIR="$dir/$current"
            if [ -n "$latest" ] && [ "$latest" = "$current" ]; then exec 7>&-; return 0; fi
            # Whatever an install that was killed left behind.
            rm -rf "$dir"/.new.* 2>/dev/null || true
        fi
    fi

    if [ -n "$latest" ]; then
        printf 'sandbox: Codex %s available (have: %s); installing it — this can take a minute...\n' \
            "$latest" "${current:-none}" >&2
    else
        printf 'sandbox: Codex is not installed yet; installing the latest release — this can take a minute...\n' >&2
    fi
    new="$dir/.new.$$"
    log="$APT_SESS/codex-install.log"
    rm -rf "$new"
    mkdir "$new" || ldie "cannot create $new"
    session_env_reset
    apptainer_network_env
    APT_BINDS=()
    apptainer_bind "$APT_RT/sock" /egress ro
    apptainer_bind "$new" /opt/agent-sandbox/codex rw
    # shellcheck disable=SC2016  # $1 is the container shell's
    if out=$(let_go; apptainer_aux sh -c 'npm install -g --prefix /opt/agent-sandbox/codex --no-fund --no-audit --loglevel=error "@openai/codex@$1" >&2 && /opt/agent-sandbox/codex/bin/codex --version' sh "${latest:-latest}" 2>"$log"); then
        version=$latest
        [ -n "$version" ] || version=$(printf '%s\n' "$out" | sed -n 's/^[^0-9]*\([0-9][0-9A-Za-z.+_-]*\).*/\1/p' | head -1)
    else
        version=''
    fi
    session_env_reset

    if [ -n "$version" ] && [ -x "$new/bin/codex" ]; then
        if [ -d "$dir/$version" ]; then
            chmod -R u+rwX "$new" 2>/dev/null || true
            rm -rf "$new"
        else
            mv "$new" "$dir/$version" || ldie "cannot install Codex into $dir/$version"
        fi
        codex_switch "$dir" "$version" || ldie "cannot switch $dir/current to $version"
        codex_prune "$dir" "$version" "$current"
        CODEX_DIR="$dir/$version"
        printf 'sandbox: now on Codex %s\n' "$version" >&2
    else
        grep -v '^[[:space:]]*$' "$log" 2>/dev/null | tail -n 6 | sed 's/^/sandbox:   /' >&2
        chmod -R u+rwX "$new" 2>/dev/null || true
        rm -rf "$new"
        if [ -n "$current" ]; then
            lwarn "could not install Codex ${latest:-latest}; running the installed Codex $current"
        else
            ldie "Codex is not installed yet, and installing it failed (above); there is nothing to run"
        fi
    fi
    exec 7>&-
}

agent_apptainer_binds() {
    apptainer_bind "$CONFIG_DIR" /home/agent/.codex rw
    [ -z "$CODEX_DIR" ] || apptainer_bind "$CODEX_DIR" /opt/agent-sandbox/codex ro
}

agent_apptainer_doctor() {
    local current
    current=$(codex_current)
    if [ -n "$current" ]; then
        printf '  codex               %s (in %s)\n' "$current" "$(codex_bin_dir)"
    else
        printf '  codex               not installed yet — the first session installs it\n'
    fi
}

apptainer_login_status() {
    local current
    current=$(codex_current)
    if [ -z "$current" ]; then
        printf 'Codex is not installed yet: the first session installs it\n'
        return 0
    fi
    session_env_reset
    apptainer_network_env
    APT_BINDS=()
    apptainer_bind "$1" /home/agent/.codex rw
    apptainer_bind "$(codex_bin_dir)/$current" /opt/agent-sandbox/codex ro
    apptainer_bind "$APT_RT/sock" /egress ro
    apptainer_aux codex login status 2>&1
    session_env_reset
}

launcher_main "$@"
__SANDBOX_ASSET_EOF__
}
ASSET_LAUNCHER=$(__asset_ASSET_LAUNCHER)
__asset_ASSET_DEF() {
cat <<'__SANDBOX_ASSET_EOF__'
# Apptainer image for the Codex CLI sandbox: what the sandbox's Dockerfile
# builds for Docker, for a machine where Docker is not allowed. (Where Docker
# is set up too, that Dockerfile is beside this file.)
#
# Managed by the agent-sandbox installer. Re-running the
# installer rewrites this file; local edits are backed up first, and are never
# built by it: it builds this file as it shipped. To build one you have
# changed, keep your copy and run the command below yourself.
#
# The steps under "from the Dockerfile" are that file's own, each made to
# stop the build if it fails. The Dockerfile's steps marked `@docker-only`
# have no counterpart here. Nothing on your machine translates the one file
# into the other: change a step in the Dockerfile, and to have it under
# Apptainer you change it here as well.
#
# Codex itself is not in this image. An image cannot be rebuilt a layer at a
# time, and Codex ships several times a week, so the launcher keeps it in a
# directory of the host and binds it at /opt/agent-sandbox/codex.
#
# The installer builds it with
#   apptainer build --fakeroot --ignore-fakeroot-command \
#       --bind DIR/tmp:/tmp --bind DIR/var-tmp:/var/tmp codex.sif codex.def
# where DIR is a directory of the build's own. The steps below keep what they
# download in /tmp, and `apptainer build` would otherwise give them the
# machine's, which everybody on it shares.

Bootstrap: docker
From: node:24-slim

%post
    # Files made here have to be readable by whoever runs the image, whatever
    # the umask of whoever builds it.
    umask 022

    # apt changes to a user of its own to download. A build by an account with
    # no subordinate IDs has one ID to its name, root's, and cannot.
    echo 'APT::Sandbox::User "root";' > /etc/apt/apt.conf.d/99sandbox-root || exit 1

    # The base image's `node` user has the UID most people have. A session
    # runs as whoever starts it, and must not find itself named `node`, with
    # /home/node for a home.
    if getent passwd node >/dev/null; then userdel node || exit 1; fi

    # ---- from the Dockerfile ----------------------------------------------

    ( apt-get update && apt-get install -y --no-install-recommends \
    git curl ca-certificates \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    jq ripgrep procps \
    && rm -rf /var/lib/apt/lists/*
    )
    [ $? -eq 0 ] || exit 1

    export RUSTUP_HOME="/usr/local/rustup" CARGO_HOME="/usr/local/cargo"
    # Downloaded to a file rather than piped into sh: a failed `curl | sh` exits 0
    # because sh simply reads empty input, so a transient network blip silently
    # installs nothing and only surfaces two commands later as a confusing
    # "chmod: cannot access /usr/local/rustup". With && the download failure is fatal.
    ( curl -fsSL --retry 3 --retry-connrefused https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
    && rm -f /tmp/rustup-init.sh \
    && chmod -R a+rX ${RUSTUP_HOME} ${CARGO_HOME}
    )
    [ $? -eq 0 ] || exit 1

    # Apptainer, for --sandbox-apptainer, when the installer is run with
    # --with-apptainer; see the Claude Dockerfile note, including why the agent's
    # subuid and subgid ranges are removed.
    export WITH_APPTAINER=""
    export APPTAINER_VERSION="1.6.0"
    ( if [ -n "${WITH_APPTAINER}" ]; then set -eux; \
        arch="$(dpkg --print-architecture)"; \
        curl -fsSL --retry 3 --retry-connrefused -o /tmp/apptainer.deb \
            "https://github.com/apptainer/apptainer/releases/download/v${APPTAINER_VERSION}/apptainer_${APPTAINER_VERSION}_${arch}.deb"; \
        apt-get update; \
        apt-get install -y --no-install-recommends /tmp/apptainer.deb; \
        rm -rf /tmp/apptainer.deb /var/lib/apt/lists/*; \
        : > /etc/subuid; : > /etc/subgid; \
    fi
    )
    [ $? -eq 0 ] || exit 1

    # GitHub CLI; see the Claude Dockerfile note. Above Codex, so that a Codex
    # release does not fetch it again.
    ( mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL --retry 3 --retry-connrefused https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update --error-on=any && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*
    )
    [ $? -eq 0 ] || exit 1
    export GH_TELEMETRY="false" GH_NO_UPDATE_NOTIFIER="1"

    # Codex autonomy, for every login. The container is the security boundary, so
    # Codex's own OS-level sandbox is off and approvals are disabled. Codex reads
    # this as a layer below ~/.codex/config.toml, so the config volume can still
    # override it. It is here, and not only in that volume, because a volume
    # nobody seeded would otherwise run Codex with approvals on and a sandbox it
    # cannot set up in this container, and every --sandbox-profile login starts
    # as one.
    ( mkdir -p /etc/codex \
    && printf '%s\n' 'approval_policy = "never"' 'sandbox_mode = "danger-full-access"' \
        > /etc/codex/config.toml
    )
    [ $? -eq 0 ] || exit 1

    export CARGO_HOME="/home/agent/.cargo"

    # Writable (ephemeral) prefix, so the agent can `npm install -g` a tool; see
    # the Claude Dockerfile note. Codex itself is not installed there.
    export NPM_CONFIG_PREFIX="/home/agent/.npm-global"

    # The agent's own prefix first: a `npm install -g` in a session wins, as it
    # did when Codex shared that prefix.
    export PATH="/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH"

    # ---- for Apptainer alone ----------------------------------------------

    # The session's way out. It has no network of its own: the proxy runs
    # outside it, on the host's network, and the relay inside it, between
    # 127.0.0.1:3128 and the proxy's socket at /egress/e.sock. The launcher
    # starts the first and %runscript the second.
    #
    # No step above is certain to have made the directory: in the Codex image
    # the only one that did is Docker's.
    mkdir -p /opt/agent-sandbox || exit 1
    cat > /opt/agent-sandbox/egress-proxy.js <<'SANDBOX_FILE_END' || exit 1
// egress-proxy.js: the one way out of a session under the Apptainer runtime.
//
// A session there has no network of its own (--net --network=none). This
// runs outside it, on the host's network, and listens on a unix socket that
// the session reaches through the relay beside this file. It speaks HTTP
// CONNECT and nothing else: a client asks for host:port, and gets a tunnel
// or a refusal.
//
//   node egress-proxy.js --socket PATH [--lifeline FIFO] [--host-services]
//
// It is a trust boundary. The agent in the session writes every byte this
// parses, and what it must not be talked into is the thing the session was
// denied: this machine's own loopback and its own services. So:
//   - a destination is judged by address, never by name: the name is
//     resolved here, every address it resolves to is checked, and the
//     connection is made to an address that was checked
//   - the request line is the only part of a request that is read, and
//     nothing from a request is ever sent back
//   - an option it does not know stops it. The launcher that starts it is
//     installed separately and may be newer than the image this is in, and
//     a setting it asked for must not be quietly ignored
//
// It writes a file named `ready` beside the socket once it is listening, and
// exits when the lifeline, a fifo the launcher holds open, reaches its end:
// a proxy must not outlive the session it serves. The lifeline is open
// before `ready` is written, and one that nobody holds ends the proxy at once.
//
// No dependencies beyond node itself. Kept to what node 18 has, because the
// tests run it with whatever node the machine running them has.
'use strict';

const net = require('net');
const dns = require('dns');
const dgram = require('dgram');
const fs = require('fs');
const os = require('os');
const path = require('path');

const MAX_HEAD = 8192;            // a request's header block, in bytes
const HEAD_TIMEOUT_MS = 30000;    // how long a client has to send one
const CONNECT_TIMEOUT_MS = 20000; // per address tried
const DRAIN_MS = 2000;            // how long a refused client is still read
const ROUTE_TIMEOUT_MS = 2000;    // how long the kernel has to say where an address is
const LIFELINE_POLL_MS = 250;     // how often the lifeline is looked at

// ---------------------------------------------------------------------------
// Addresses. One form inside: { family: 4 | 6, bytes: [...] }. An IPv4
// address written as IPv6 (::ffff:a.b.c.d) is the IPv4 address.
// ---------------------------------------------------------------------------

function parseIPv4Strict(s) {
    if (typeof s !== 'string') return null;
    const m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(s);
    if (!m) return null;
    const bytes = [];
    for (let i = 1; i <= 4; i++) {
        if (m[i].length > 1 && m[i][0] === '0') return null;
        const n = Number(m[i]);
        if (n > 255) return null;
        bytes.push(n);
    }
    return { family: 4, bytes };
}

// The forms inet_aton takes, which is what a resolver does with a "name"
// made of numbers: one to four parts, each decimal, octal (leading 0) or hex
// (leading 0x), the last one filling whatever bytes are left. 2130706433,
// 0x7f.1 and 0177.0.0.1 are all 127.0.0.1.
function parseIPv4Loose(s) {
    if (typeof s !== 'string' || s.length === 0 || s.length > 64) return null;
    const parts = s.split('.');
    if (parts.length > 4) return null;
    const nums = [];
    for (const p of parts) {
        let n;
        if (/^0[xX][0-9a-fA-F]{1,8}$/.test(p)) n = parseInt(p.slice(2), 16);
        else if (/^0[0-7]{0,11}$/.test(p)) n = parseInt(p, 8);
        else if (/^[1-9][0-9]{0,9}$/.test(p)) n = parseInt(p, 10);
        else return null;
        nums.push(n);
    }
    const last = nums.pop();
    for (const n of nums) if (n > 255) return null;
    if (last >= Math.pow(256, 4 - nums.length)) return null;
    const bytes = nums.slice();
    for (let i = 3 - nums.length; i >= 0; i--) bytes.push(Math.floor(last / Math.pow(256, i)) % 256);
    return { family: 4, bytes };
}

function parseIPv6(s) {
    if (typeof s !== 'string' || s.length < 2 || s.length > 45) return null;
    if (!/^[0-9A-Fa-f:.]+$/.test(s)) return null;
    let text = s;
    if (text.indexOf('.') !== -1) {
        // A dotted IPv4 address may stand for the last two groups.
        const i = text.lastIndexOf(':');
        if (i === -1) return null;
        const v4 = parseIPv4Strict(text.slice(i + 1));
        if (!v4) return null;
        text = text.slice(0, i + 1) +
            ((v4.bytes[0] << 8) | v4.bytes[1]).toString(16) + ':' +
            ((v4.bytes[2] << 8) | v4.bytes[3]).toString(16);
    }
    let groups;
    const halves = text.split('::');
    if (halves.length > 2) return null;
    if (halves.length === 2) {
        const left = halves[0] === '' ? [] : halves[0].split(':');
        const right = halves[1] === '' ? [] : halves[1].split(':');
        if (left.length + right.length > 7) return null;
        groups = left.slice();
        for (let i = left.length + right.length; i < 8; i++) groups.push('0');
        groups = groups.concat(right);
    } else {
        groups = text.split(':');
        if (groups.length !== 8) return null;
    }
    const bytes = [];
    for (const g of groups) {
        if (!/^[0-9A-Fa-f]{1,4}$/.test(g)) return null;
        const n = parseInt(g, 16);
        bytes.push(n >> 8, n & 255);
    }
    let mapped = bytes[10] === 255 && bytes[11] === 255;
    for (let i = 0; i < 10 && mapped; i++) if (bytes[i] !== 0) mapped = false;
    if (mapped) return { family: 4, bytes: bytes.slice(12) };
    return { family: 6, bytes };
}

// An address as a resolver or the interface list gives it. A zone
// (fe80::1%eth0) does not parse, which callers treat as a refusal.
function parseAddress(s) {
    return parseIPv4Strict(s) || parseIPv6(s);
}

// One spelling per address, so that two can be compared as strings and what
// is handed to connect() is what was checked.
function formatAddress(a) {
    if (a.family === 4) return a.bytes.join('.');
    const groups = [];
    for (let i = 0; i < 16; i += 2) groups.push(((a.bytes[i] << 8) | a.bytes[i + 1]).toString(16));
    return groups.join(':');
}

// ---------------------------------------------------------------------------
// The destination policy. Docker's bridge, in effect: anything but this
// machine. Private ranges are allowed (a cluster's git server and package
// mirror live there). Refused, always: loopback, the "this host" addresses
// that reach it, link-local (where most cloud metadata services are), the
// metadata services that are elsewhere, multicast.
// Refused unless the session was started with --sandbox-host-services: any
// address that belongs to one of this machine's own interfaces.
// ---------------------------------------------------------------------------

// Metadata services outside the link-local range. They hand a machine's own
// credentials to whoever asks from it, and what usually keeps a container
// from them, a limit of one network hop, does not hold here: this connects
// from the machine itself.
const METADATA = new Set([
    '100.100.100.200',                                              // Alibaba Cloud
    '168.63.129.16',                                                // Azure
    'fd00:ec2:0:0:0:0:0:254',                                       // AWS, over IPv6
    'fd00:ec2:0:0:0:0:0:23',                                        // AWS, a pod's role (EKS), over IPv6
    'fd20:ce:0:0:0:0:0:254',                                        // Google Cloud, over IPv6
    'fd00:c1:0:0:0:0:a9fe:a9fe',                                    // Oracle Cloud, over IPv6
    'fd00:42:0:0:0:0:0:42',                                         // Scaleway, over IPv6
]);

// The IPv4 address an IPv6 one carries: the deprecated ::a.b.c.d, and
// NAT64's 64:ff9b::/96 and 64:ff9b:1::/48. null when it carries none.
function carriedV4(a) {
    if (a.family !== 6) return null;
    const b = a.bytes;
    const low = b.slice(0, 12).every((x) => x === 0);
    const nat64 = b[0] === 0 && b[1] === 0x64 && b[2] === 0xff && b[3] === 0x9b &&
        (b.slice(4, 12).every((x) => x === 0) || (b[4] === 0 && b[5] === 1));
    return low || nat64 ? { family: 4, bytes: b.slice(12) } : null;
}

function refusalV4(b) {
    if (METADATA.has(b.join('.'))) return 'metadata';
    if (b[0] === 0) return 'unspecified';
    if (b[0] === 127) return 'loopback';
    if (b[0] === 169 && b[1] === 254) return 'link-local';
    if (b[0] >= 224 && b[0] <= 239) return 'multicast';
    if (b[0] >= 240) return 'reserved';
    return null;
}

// null when the address may be connected to, otherwise the rule that
// refuses it. `own` is ownAddresses() of the machine's interface list.
function refusal(a, own, allowHost) {
    let fixed = null;
    if (a.family === 4) {
        fixed = refusalV4(a.bytes);
    } else {
        const b = a.bytes;
        let zeros = 0;
        while (zeros < 16 && b[zeros] === 0) zeros++;
        if (zeros === 16) return 'unspecified';
        if (zeros === 15 && b[15] === 1) return 'loopback';
        if (b[0] === 0xfe && (b[1] & 0xc0) === 0x80) return 'link-local';
        if (b[0] === 0xff) return 'multicast';
        if (METADATA.has(formatAddress(a))) return 'metadata';
        // An IPv4 address carried in an IPv6 one is judged as the IPv4
        // address as well, by every rule.
        const v4 = carriedV4(a);
        if (v4) {
            fixed = refusalV4(v4.bytes);
            if (!fixed && !allowHost && own.has(formatAddress(v4))) return 'own-address';
        }
    }
    if (fixed) return fixed;
    if (!allowHost && own.has(formatAddress(a))) return 'own-address';
    return null;
}

// The set of this machine's own addresses, from os.networkInterfaces().
function ownAddresses(interfaces) {
    const own = new Set();
    for (const name of Object.keys(interfaces || {})) {
        for (const entry of interfaces[name] || []) {
            const a = parseAddress(String(entry && entry.address).split('%')[0]);
            if (a) own.add(formatAddress(a));
        }
    }
    return own;
}

// The interface list is not the whole of it. node leaves out every interface
// that is not up and running, and the kernel goes on delivering to their
// addresses: a docker bridge with no container on it, an empty libvirt
// bridge, a cluster's service addresses on a dummy interface. A service
// listening on every address answers at each of those. So the kernel is
// asked as well, without privilege: see routesToSelf.
// EINVAL is the kernel's answer for a destination under a `blackhole` route
// (a VPN's kill switch null-routes a range that way). Nothing sent there
// arrives anywhere, this machine included: it is elsewhere, and the next
// two questions are still asked of it. Taken for "no answer", one such
// address among a name's refused the whole name.
const NO_ROUTE = { ENETUNREACH: 1, EHOSTUNREACH: 1, EADDRNOTAVAIL: 1, EAFNOSUPPORT: 1, EACCES: 1, EINVAL: 1 };

const NOBODYS = { 4: '192.0.2.1', 6: '2001:db8:0:0:0:0:0:1' };   // set aside for documentation

// cb gets 'yes', 'no' or 'unknown'.
function canBind(family, address, cb) {
    let sock = null;
    let done = false;
    const finish = (answer) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        if (sock) { try { sock.close(); } catch (e) { /* never opened */ } }
        cb(answer);
    };
    const failed = (e) => finish(e && (e.code === 'EADDRNOTAVAIL' || e.code === 'EAFNOSUPPORT') ? 'no' : 'unknown');
    const timer = setTimeout(() => finish('unknown'), ROUTE_TIMEOUT_MS);
    try {
        sock = dgram.createSocket(family === 4 ? 'udp4' : 'udp6');
        sock.on('error', failed);
        sock.bind({ port: 0, address, exclusive: true }, () => finish('yes'));
    } catch (e) {
        failed(e);
    }
}

// Whether an IPv6 address is inside a route the kernel calls local. The
// kernel's own list of IPv6 routes is one line a route, in a form that has
// not changed: destination, prefix length, and in the ninth place its
// flags, of which 0x80000000 is "local". 'yes', 'no', or 'unknown' when the
// list is there and cannot be read.
const RTF_LOCAL = 0x80000000;
function localRoute6(a, read) {
    let text;
    try { text = (read || fs.readFileSync)('/proc/net/ipv6_route', 'latin1'); } catch (e) {
        // No such file: no IPv6 on this machine, or no Linux under it.
        return e && e.code === 'ENOENT' ? 'no' : 'unknown';
    }
    for (const line of String(text).split('\n')) {
        const f = line.trim().split(/\s+/);
        if (f.length < 10 || !/^[0-9a-f]{32}$/i.test(f[0])) continue;
        if (((parseInt(f[8], 16) >>> 0) & RTF_LOCAL) === 0) continue;
        const bits = parseInt(f[1], 16);
        // A local route to every address is a transparent proxy's (`ip -6
        // route add local ::/0 dev lo table N`), which only the packets its
        // own rule marks ever take. The list does not say which table a
        // route is in, and no machine's own addresses are all of them.
        if (!(bits >= 1 && bits <= 128)) continue;
        let same = true;
        for (let i = 0; i < 16 && same; i++) {
            const want = bits >= (i + 1) * 8 ? 0xff : bits <= i * 8 ? 0 : (0xff << (8 - (bits - i * 8))) & 0xff;
            if ((a.bytes[i] & want) !== (parseInt(f[0].substr(i * 2, 2), 16) & want)) same = false;
        }
        if (same) return 'yes';
    }
    return 'no';
}

// Is this address the machine's own? Three questions, in this order:
//   1. Which address would the kernel send from (routeAnswer)? A datagram
//      socket is pointed at the address, nothing is sent, and the kernel
//      names the source. The destination itself, whatever state its
//      interface is in, or loopback (nothing sent from ::1 or 127.0.0.1
//      leaves the machine): the machine's own. Another address: go on.
//   2. Can a socket be bound to it (canBind)? The kernel allows that for
//      the machine's own alone, so yes is the machine's own: a second
//      address in one subnet, or a range made local with `src`, whose route
//      names another address to send from. No: go on. And where a machine
//      allows it for any address (ip_nonlocal_bind, found by trying one
//      that is nobody's), yes says nothing: go on.
//   3. For IPv6, is it inside a route the kernel calls local (localRoute6)?
//      A range routed to the machine (`ip -6 route add local ...`) answers
//      the first "another address" once the machine has a global one, and
//      no socket can be bound in it. Yes is the machine's own. No, and every
//      IPv4 address that comes this far, is elsewhere.
// cb gets 'own', 'other', or 'unknown' when an answer could not be had,
// which callers treat as a refusal: the agent in the session can make this
// process run out of descriptors, and must gain nothing by it.
function routesToSelf(address, cb) {
    routeAnswer(address, (answer) => {
        if (answer !== 'other') return cb(answer);
        const a = parseAddress(address);
        const text = formatAddress(a);
        // "Elsewhere", by the first two questions: the third.
        const elsewhere = () => {
            if (a.family !== 6) return cb('other');
            const local = localRoute6(a);
            cb(local === 'yes' ? 'own' : local === 'no' ? 'other' : 'unknown');
        };
        canBind(a.family, text, (bound) => {
            if (bound !== 'yes') return bound === 'no' ? elsewhere() : cb('unknown');
            canBind(a.family, NOBODYS[a.family], (any) => {
                if (any === 'unknown') return cb('unknown');
                if (any === 'yes' && text !== NOBODYS[a.family]) return elsewhere();
                cb('own');
            });
        });
    });
}

function routeAnswer(address, cb) {
    const a = parseAddress(address);
    if (!a) return cb('unknown');
    const want = formatAddress(a);
    let sock = null;
    let done = false;
    const finish = (answer) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        if (sock) { try { sock.close(); } catch (e) { /* never opened */ } }
        cb(answer);
    };
    const failed = (e) => finish(e && NO_ROUTE[e.code] ? 'other' : 'unknown');
    const timer = setTimeout(() => finish('unknown'), ROUTE_TIMEOUT_MS);
    try {
        sock = dgram.createSocket(a.family === 4 ? 'udp4' : 'udp6');
        sock.on('error', failed);
        // The discard port. No datagram is sent: connect() on a datagram
        // socket only has the kernel choose a route.
        // An error comes to this callback and not to the 'error' event:
        // unread, every failure would look like "from elsewhere".
        sock.connect(9, want, (err) => {
            if (err) return failed(err);
            let from = null;
            try { from = parseAddress(String(sock.address().address).split('%')[0]); } catch (e) { return failed(e); }
            if (!from) return finish('unknown');
            const loop = from.family === 4 ? from.bytes[0] === 127
                : from.bytes.slice(0, 15).every((x) => x === 0) && from.bytes[15] === 1;
            finish(loop || formatAddress(from) === want ? 'own' : 'other');
        });
    } catch (e) {
        failed(e);
    }
}

// The order a name's addresses are tried in: IPv4 before IPv6, each kind in
// the order the resolver gave. They are tried one after another, each for
// CONNECT_TIMEOUT_MS, and on a machine that has an IPv6 address and no IPv6
// way out (a filtered one is common on a cluster) a connection to a name
// with both kinds would wait out the first. A Docker container's bridge is
// IPv4 alone and never meets this. All of them have been judged by then.
function v4First(addresses) {
    return addresses.filter((x) => !x.includes(':')).concat(addresses.filter((x) => x.includes(':')));
}

// Judge everything a name resolved to. One refused address refuses the name:
// a name that answers with a public address and a loopback one is an attack,
// not a choice of routes.
function decide(addresses, own, allowHost) {
    if (!addresses || addresses.length === 0) return { ok: false, rule: 'unresolved', address: '' };
    const checked = [];
    for (const text of addresses) {
        const a = parseAddress(text);
        if (!a) return { ok: false, rule: 'unparsed', address: '' };
        const rule = refusal(a, own, allowHost);
        if (rule) return { ok: false, rule, address: formatAddress(a) };
        checked.push(formatAddress(a));
    }
    return { ok: true, addresses: checked };
}

// ---------------------------------------------------------------------------
// The parser
// ---------------------------------------------------------------------------

// The header block ends at the first empty line, and has to do so within
// MAX_HEAD bytes. Returns the request line and whatever followed the block,
// which belongs to the tunnel.
function splitHead(buf) {
    const end = buf.indexOf('\r\n\r\n');
    if (end === -1 || end + 4 > MAX_HEAD) {
        return { state: buf.length > MAX_HEAD || end !== -1 ? 'toolarge' : 'more' };
    }
    const head = buf.toString('latin1', 0, end);
    const eol = head.indexOf('\r\n');
    return { state: 'done', line: eol === -1 ? head : head.slice(0, eol), rest: buf.slice(end + 4) };
}

const LABEL = /^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?$/;

// "CONNECT host:port HTTP/1.x", exactly. The host is a name, an IPv4 address
// in any numeric form, or an IPv6 address in brackets. Anything else that is
// a well-formed HTTP/1 request is 405 (plain http is not carried); anything
// that is not is 400.
function parseRequestLine(line) {
    const bad = { ok: false, status: 400 };
    const m = /^([A-Z]+) (\S+) HTTP\/1\.[01]$/.exec(line);
    if (!m) return bad;
    if (m[1] !== 'CONNECT') return { ok: false, status: 405 };
    const target = m[2];
    if (!/^[\x21-\x7e]+$/.test(target) || target.length > 300) return bad;

    let hostText, portText;
    if (target[0] === '[') {
        const b = /^\[([0-9A-Fa-f:.]+)\]:(\d+)$/.exec(target);
        if (!b) return bad;
        hostText = b[1]; portText = b[2];
    } else {
        const i = target.lastIndexOf(':');
        if (i <= 0) return bad;
        hostText = target.slice(0, i); portText = target.slice(i + 1);
    }
    if (!/^[1-9][0-9]{0,4}$/.test(portText)) return bad;
    const port = Number(portText);
    if (port > 65535) return bad;

    if (target[0] === '[') {
        const a = parseIPv6(hostText);
        if (!a) return bad;
        return { ok: true, kind: a.family === 4 ? 'v4' : 'v6', host: formatAddress(a), port };
    }

    const host = hostText.toLowerCase();
    const bare = host.endsWith('.') ? host.slice(0, -1) : host;
    if (bare.length === 0 || bare.length > 253) return bad;
    const labels = bare.split('.');
    const last = labels[labels.length - 1];
    // A host whose last label is a number is an address, or it is nothing.
    // Left to a resolver, "2130706433" and "0x7f.1" are both 127.0.0.1.
    if (/^[0-9]+$/.test(last) || /^0x[0-9a-f]*$/.test(last)) {
        const a = parseIPv4Loose(bare);
        if (!a) return bad;
        return { ok: true, kind: 'v4', host: formatAddress(a), port };
    }
    for (const label of labels) if (!LABEL.test(label)) return bad;
    return { ok: true, kind: 'name', host, port };
}

function parseArgs(argv) {
    const out = { socket: null, lifeline: null, hostServices: false };
    const seen = {};
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (seen[a]) return { error: 'option given twice: ' + a };
        seen[a] = true;
        if (a === '--host-services') { out.hostServices = true; continue; }
        if (a === '--socket' || a === '--lifeline') {
            const v = argv[++i];
            if (typeof v !== 'string' || v === '' || v.slice(0, 2) === '--') return { error: a + ' needs a path' };
            out[a.slice(2)] = v;
            continue;
        }
        return { error: 'unknown option: ' + a };
    }
    if (!out.socket) return { error: '--socket is required' };
    return out;
}

// ---------------------------------------------------------------------------
// The server
// ---------------------------------------------------------------------------

const REASONS = {
    'loopback': "That is this machine's own loopback address, which a sandbox session does not reach.",
    'unspecified': 'That address means "this machine", which a sandbox session does not reach.',
    'link-local': 'That is a link-local address (where cloud metadata services live), which a sandbox session does not reach.',
    'metadata': "That is a cloud provider's metadata service, which a sandbox session does not reach.",
    'multicast': 'That is a multicast address, which a sandbox session does not reach.',
    'reserved': 'That is a reserved address, which a sandbox session does not reach.',
    'own-address': 'That address belongs to the machine this session runs on. A sandbox session does not reach ' +
        'services on its own machine unless it is started with --sandbox-host-services (or SANDBOX_HOST_SERVICES=1).',
    'interfaces-unreadable': "This machine's own addresses could not be listed, so no destination can be told apart from " +
        'them. Starting the session with --sandbox-host-services (or SANDBOX_HOST_SERVICES=1) allows them.',
};
const PLAIN_HTTP = 'This sandbox session reaches the network through a proxy that carries https only. ' +
    'Plain http:// is not available here; use an https:// address.';

// Built from constants only: nothing a client sent goes into a response.
function response(status, reason, body, extra) {
    const text = body + '\n';
    return 'HTTP/1.1 ' + status + ' ' + reason + '\r\n' + (extra || '') +
        'Content-Type: text/plain; charset=utf-8\r\nContent-Length: ' + Buffer.byteLength(text) +
        '\r\nConnection: close\r\n\r\n' + text;
}

// opts: allowHost, and for the tests lookup(host, cb), connect(port, address),
// interfaces(), routesToSelf(address, cb) and log(...).
function createProxy(opts) {
    const allowHost = !!opts.allowHost;
    const log = opts.log || (() => {});
    const interfaces = opts.interfaces || os.networkInterfaces;
    const toSelf = opts.routesToSelf || routesToSelf;
    const lookup = opts.lookup || ((host, cb) => dns.lookup(host, { all: true, verbatim: true }, cb));
    const connect = opts.connect || ((port, host) => net.connect({ port, host, allowHalfOpen: true }));
    const headTimeout = opts.headTimeoutMs || HEAD_TIMEOUT_MS;

    // Read at every request, not once: interfaces come and go in a session's
    // life (a VPN, a docker bridge). null when the list cannot be had, which
    // refuses everything unless the setting makes the list unnecessary.
    function own() {
        if (allowHost) return new Set();
        try { return ownAddresses(interfaces()); } catch (e) { return null; }
    }

    // Whether asking the kernel works here at all, found by asking it about
    // loopback, which is this machine on every machine. Until that has been
    // seen to answer 'own', an 'other' about anything else means nothing,
    // and nothing is let through on the strength of one.
    let asked = false;
    function kernelAnswers(cb) {
        if (asked) return cb(true);
        toSelf('127.0.0.1', (v4) => {
            if (v4 === 'own') { asked = true; return cb(true); }
            toSelf('::1', (v6) => { asked = v6 === 'own'; cb(asked); });
        });
    }

    // The first of `addresses` that the kernel says is this machine's own,
    // or that it would not say anything about: cb(address, answer). With
    // neither, cb(null).
    function firstOwn(addresses, i, cb) {
        if (i >= addresses.length) return cb(null);
        toSelf(addresses[i], (answer) => {
            if (answer !== 'other') return cb(addresses[i], answer);
            const v4 = carriedV4(parseAddress(addresses[i]));
            if (!v4) return firstOwn(addresses, i + 1, cb);
            toSelf(formatAddress(v4), (carried) => {
                if (carried !== 'other') return cb(addresses[i], carried);
                firstOwn(addresses, i + 1, cb);
            });
        });
    }

    return net.createServer({ allowHalfOpen: true }, (client) => {
        let buf = Buffer.alloc(0);
        let upstream = null;
        let gone = false;
        const headTimer = setTimeout(() => client.destroy(), headTimeout);
        client.on('error', () => {});
        client.on('close', () => { gone = true; clearTimeout(headTimer); if (upstream) upstream.destroy(); });

        // Answer and hang up. What the client is still sending is read and
        // dropped for a moment first: closing with bytes unread resets the
        // connection, and the answer can be lost with it.
        function refuse(text) {
            if (gone) return;
            client.removeAllListeners('data');
            client.on('data', () => {});
            client.resume();
            client.end(text);
            setTimeout(() => client.destroy(), DRAIN_MS).unref();
        }

        function onData(chunk) {
            buf = Buffer.concat([buf, chunk]);
            const head = splitHead(buf);
            if (head.state === 'more') return;
            clearTimeout(headTimer);
            client.removeListener('data', onData);
            // Whatever comes next belongs to the tunnel. It waits in the
            // socket until there is an upstream to give it to.
            client.pause();
            buf = null;
            if (head.state === 'toolarge') {
                log('REFUSED', 'a header block over', MAX_HEAD, 'bytes');
                return refuse(response(431, 'Request Header Fields Too Large', 'The request headers are too large.'));
            }
            const req = parseRequestLine(head.line);
            if (!req.ok && req.status === 405) {
                log('REFUSED', 'not CONNECT (plain http is not carried)');
                return refuse(response(405, 'Method Not Allowed', PLAIN_HTTP, 'Allow: CONNECT\r\n'));
            }
            if (!req.ok) {
                log('REFUSED', 'a request that is not "CONNECT host:port HTTP/1.x"');
                return refuse(response(400, 'Bad Request', 'Expected "CONNECT host:port HTTP/1.1".'));
            }
            const target = (req.kind === 'v6' ? '[' + req.host + ']' : req.host) + ':' + req.port;
            if (req.kind === 'name') {
                lookup(req.host, (err, found) => {
                    if (gone) return;
                    if (err) {
                        log('DNSFAIL', target, String(err.code || err.message));
                        return refuse(response(502, 'Bad Gateway', 'The name could not be resolved.'));
                    }
                    judge(target, req.port, (found || []).map((f) => f && f.address), head.rest);
                });
            } else {
                judge(target, req.port, [req.host], head.rest);
            }
        }

        function judge(target, port, addresses, rest) {
            const mine = own();
            if (mine === null) {
                log('REFUSED', target, "(this machine's own addresses could not be listed)");
                return refuse(response(403, 'Forbidden', REASONS['interfaces-unreadable']));
            }
            const d = decide(addresses, mine, allowHost);
            if (!d.ok && (d.rule === 'unresolved' || d.rule === 'unparsed')) {
                log('DNSFAIL', target, d.rule);
                return refuse(response(502, 'Bad Gateway', 'The name did not resolve to an address.'));
            }
            if (!d.ok) {
                log('REFUSED', target, d.address, 'rule=' + d.rule +
                    (d.rule === 'own-address' ? " (this machine's own address; --sandbox-host-services allows it)" : ''));
                return refuse(response(403, 'Forbidden', REASONS[d.rule]));
            }
            // With the setting, this machine's own addresses are allowed
            // and there is nothing to ask.
            if (allowHost) return dial(target, port, v4First(d.addresses), 0, rest);
            kernelAnswers((works) => {
                if (gone) return;
                if (!works) {
                    log('REFUSED', target, '(the kernel would not say which addresses are this machine\'s own)');
                    return refuse(response(403, 'Forbidden', REASONS['interfaces-unreadable']));
                }
                firstOwn(d.addresses, 0, (address, answer) => {
                    if (gone) return;
                    if (address === null) return dial(target, port, v4First(d.addresses), 0, rest);
                    if (answer === 'own') {
                        log('REFUSED', target, address, 'rule=own-address' +
                            " (this machine's own address, on an interface that is not up; --sandbox-host-services allows it)");
                        return refuse(response(403, 'Forbidden', REASONS['own-address']));
                    }
                    log('REFUSED', target, address, "(the kernel would not say whether this is one of this machine's own addresses)");
                    refuse(response(403, 'Forbidden', REASONS['interfaces-unreadable']));
                });
            });
        }

        function dial(target, port, addresses, i, rest) {
            if (gone) return;
            if (i >= addresses.length) {
                return refuse(response(502, 'Bad Gateway', 'The destination could not be connected to.'));
            }
            const address = addresses[i];
            const sock = connect(port, address);
            upstream = sock;
            let settled = false;
            const fail = (code) => {
                if (settled) return;
                settled = true;
                clearTimeout(timer);
                sock.destroy();
                upstream = null;
                log('UPERR', target, address, code);
                dial(target, port, addresses, i + 1, rest);
            };
            const timer = setTimeout(() => fail('ETIMEDOUT'), CONNECT_TIMEOUT_MS);
            sock.once('error', (e) => fail(String((e && e.code) || 'error')));
            sock.once('connect', () => {
                if (settled) return;
                settled = true;
                clearTimeout(timer);
                if (gone) return sock.destroy();
                log('CONNECT', target, '->', address);
                sock.on('error', () => client.destroy());
                sock.on('close', () => { if (!client.writableEnded) client.destroy(); });
                client.removeAllListeners('error');
                client.on('error', () => sock.destroy());
                client.write('HTTP/1.1 200 Connection established\r\n\r\n');
                if (rest && rest.length) sock.write(rest);
                client.pipe(sock);
                sock.pipe(client);
            });
        }

        client.on('data', onData);
    });
}

// ---------------------------------------------------------------------------
// The program
// ---------------------------------------------------------------------------

function main() {
    const log = (...a) => console.error(new Date().toISOString().slice(11, 23), ...a);
    const args = parseArgs(process.argv.slice(2));
    if (args.error) {
        console.error('egress-proxy: ' + args.error);
        console.error('usage: egress-proxy.js --socket PATH [--lifeline FIFO] [--host-services]');
        process.exit(64);
    }
    // Anything unforeseen ends the proxy, and with it the session's way out.
    process.on('uncaughtException', (e) => { log('FATAL', (e && e.stack) || e); process.exit(70); });

    // A socket left by an earlier run would make listen() fail. Remove only
    // that: never some other kind of file that happens to be at the path.
    try {
        if (fs.lstatSync(args.socket).isSocket()) fs.unlinkSync(args.socket);
    } catch (e) { /* nothing there */ }

    // The lifeline first, and held before anything says "ready": a launcher
    // that goes away a moment after starting this must still end it.
    //
    // Opened without blocking, and then simply read, a few times a second.
    // A fifo that no process has open for writing reads as end of file, and
    // that is the whole test. Not either of two other ways:
    //   - a plain open waits for a writer, and if the launcher is already
    //     gone that wait never ends
    //   - waiting to be told the fifo has closed depends on the kernel
    //     saying so, which Linux does not do for a fifo that never had a
    //     writer, and macOS does not do at all
    if (args.lifeline) {
        let fd;
        try {
            fd = fs.openSync(args.lifeline, fs.constants.O_RDONLY | fs.constants.O_NONBLOCK);
            if (!fs.fstatSync(fd).isFIFO()) throw Object.assign(new Error('not a fifo'), { code: 'ENOTFIFO' });
        } catch (e) {
            log('FATAL', 'lifeline', args.lifeline, String(e.code || e.message));
            process.exit(1);
        }
        const scratch = Buffer.alloc(256);
        const held = () => {
            for (;;) {
                let n;
                try {
                    n = fs.readSync(fd, scratch, 0, scratch.length, null);
                } catch (e) {
                    // Nothing to read, and somebody could still write: held.
                    if (e.code === 'EAGAIN' || e.code === 'EWOULDBLOCK') return true;
                    log('FATAL', 'lifeline', String(e.code || e.message));
                    process.exit(1);
                }
                if (n === 0) return false;
                // Whatever was written is of no interest; look again.
            }
        };
        if (!held()) { log('lifeline is not held by anyone, exiting'); process.exit(0); }
        setInterval(() => {
            if (!held()) { log('lifeline closed, exiting'); process.exit(0); }
        }, LIFELINE_POLL_MS);
    }

    const server = createProxy({ allowHost: args.hostServices, log });
    server.on('error', (e) => { log('FATAL', 'cannot listen on', args.socket, String(e.code || e.message)); process.exit(1); });
    // The socket is its owner's alone from the moment it exists.
    process.umask(0o177);
    server.listen(args.socket, () => {
        fs.chmodSync(args.socket, 0o600);
        fs.writeFileSync(path.join(path.dirname(args.socket), 'ready'), '');
        log('listening on', args.socket, args.hostServices ? "(this machine's own addresses allowed)" : '');
    });
}

module.exports = {
    parseIPv4Strict, parseIPv6, parseAddress, formatAddress,
    refusal, ownAddresses, routesToSelf, localRoute6, v4First, decide, splitHead, parseRequestLine, parseArgs, createProxy,
};

if (require.main === module) main();
SANDBOX_FILE_END
    cat > /opt/agent-sandbox/egress-relay.js <<'SANDBOX_FILE_END' || exit 1
// egress-relay.js: inside a session under the Apptainer runtime, the other
// half of egress-proxy.js.
//
// The session has no network but its own loopback, and the proxy is a unix
// socket bound in from outside. Programs want a proxy at an address, so this
// listens on 127.0.0.1:3128 and hands each connection to the socket, byte
// for byte. It decides nothing: what may be reached is the proxy's business.
//
//   node egress-relay.js [SOCKET [PORT]]     (/egress/e.sock, 3128)
'use strict';

const net = require('net');

const socket = process.argv[2] || '/egress/e.sock';
const port = Number(process.argv[3] || 3128);
const log = (...a) => console.error('egress-relay:', ...a);

// An interrupt from the keyboard goes to every process in the terminal's
// foreground, and this is one of them. It is meant for whatever the agent is
// running. A session that takes it and carries on must still have a network,
// so this does not die of it. It ends when the session does.
process.on('SIGINT', () => {});
process.on('SIGQUIT', () => {});

const server = net.createServer({ allowHalfOpen: true }, (client) => {
    const upstream = net.connect({ path: socket, allowHalfOpen: true });
    upstream.on('error', (e) => { log('cannot reach the proxy at', socket, String(e.code || e.message)); client.destroy(); });
    client.on('error', () => upstream.destroy());
    upstream.on('close', () => { if (!client.writableEnded) client.destroy(); });
    client.on('close', () => { if (!upstream.writableEnded) upstream.destroy(); });
    client.pipe(upstream);
    upstream.pipe(client);
});
server.on('error', (e) => { log('cannot listen on 127.0.0.1:' + port, String(e.code || e.message)); process.exit(1); });
server.listen(port, '127.0.0.1');
SANDBOX_FILE_END

    # Where the launcher binds things. A bind onto a path the image lacks
    # needs more of the host than one onto a path it has.
    mkdir -p /home/agent /egress || exit 1
    : > /egress-life || exit 1
    mkdir -p /opt/agent-sandbox/codex || exit 1
    chmod -R a+rX /opt/agent-sandbox || exit 1

%environment
    export RUSTUP_HOME="/usr/local/rustup"
    export CARGO_HOME="/home/agent/.cargo"
    export GH_TELEMETRY="false"
    export GH_NO_UPDATE_NOTIFIER="1"
    export NPM_CONFIG_PREFIX="/home/agent/.npm-global"
    export PATH="/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH"

%runscript
    # What Apptainer says it bound for this session. An Apptainer started
    # inside the session would take it for its own list of binds.
    unset APPTAINER_BIND SINGULARITY_BIND

    # The relay, when the session was given a proxy to reach. It answers to
    # PID 1, which reaps it, and not to the agent. Nothing goes on until it
    # is listening: the first thing a new session does may be a download.
    if [ -S /egress/e.sock ]; then
        relay_log=/dev/null
        if ( : >> /tmp/egress-relay.log ) 2>/dev/null; then relay_log=/tmp/egress-relay.log; fi
        ( node /opt/agent-sandbox/egress-relay.js /egress/e.sock </dev/null >/dev/null 2>>"$relay_log" & )
        tries=0
        until node -e 'require("net").connect(3128, "127.0.0.1").on("connect", () => process.exit(0)).on("error", () => process.exit(1))' 2>/dev/null; do
            tries=$((tries + 1))
            if [ "$tries" -ge 100 ]; then
                echo "sandbox: the network relay did not start (see $relay_log); not starting a session without a network" >&2
                exit 1
            fi
            sleep 0.1
        done
    fi
    [ $# -gt 0 ] || set -- codex
    exec "$@"
__SANDBOX_ASSET_EOF__
}
ASSET_DEF=$(__asset_ASSET_DEF)
__asset_ASSET_CONFIG_TOML() {
cat <<'__SANDBOX_ASSET_EOF__'
# Codex autonomy inside the container. The container is the security
# boundary, so Codex's own OS-level sandbox is turned off and approvals
# are disabled. Seeded by the agent-sandbox installer (v1.11.0);
# your edits here are preserved across upgrades.
approval_policy = "never"
sandbox_mode = "danger-full-access"
__SANDBOX_ASSET_EOF__
}
ASSET_CONFIG_TOML=$(__asset_ASSET_CONFIG_TOML)

# The config.toml that is seeded into a login, whichever runtime holds it.
agent_install_files() {
    install_asset_if_absent "$SRC_DIR/config.toml" 644 "$ASSET_CONFIG_TOML"
    EXTRA_SHA=$(sha256_file "$SRC_DIR/config.toml")
}

# Bake the current Codex release into the first build, so the very first
# launch does not immediately rebuild. A registry that will not answer is not
# fatal: the Dockerfile defaults to `latest`.
agent_pre_build() {
    local latest

    latest=$(download https://registry.npmjs.org/@openai/codex/latest 10 \
        | { jq -r .version 2>/dev/null || grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4; } \
        | tr -d ' \r\n') || latest=''
    if [ -n "$latest" ] && [ "$latest" != "null" ]; then
        info "pinning Codex $latest into the image"
        BUILD_EXTRA_ARGS=(--build-arg "CODEX_VERSION=$latest" --label "codex_version=$latest")
        # Re-running the installer is documented as the upgrade path, so it has
        # to cover the Codex release too — not just the Dockerfile. Without
        # this, only the launcher would ever pick up a new version.
        if image_exists "$IMAGE"; then
            local current
            current=$(image_label "$IMAGE" codex_version)
            if [ -n "$current" ] && [ "$current" != "$latest" ]; then
                FORCE_BUILD=1
                FORCE_BUILD_REASON="Codex $current -> $latest"
            fi
        fi
    else
        warn "could not reach the npm registry; building with CODEX_VERSION=latest"
    fi
}

# The failure this repo has hit most: a config.toml (or a whole volume) left
# root-owned, after which Codex cannot open its state DB. The decision about
# whether to seed is made here rather than inside the container, so that what
# gets reported is what actually happened.
volume_has_config() {
    docker run --rm --user 0:0 -v "$1:/cfg" "$2" test -f /cfg/config.toml >/dev/null 2>&1
}

# Before --force puts the shipped settings into a login that has its own: a copy
# of those beside them, where they are not the shipped ones already. Without
# the copy they are not replaced.
keep_volume_config() {
    local stamp out
    stamp=$(timestamp)
    # shellcheck disable=SC2016  # for the shell in the container
    if ! out=$(docker run --rm --user 0:0 \
        -v "$1:/cfg" -v "$SRC_DIR/config.toml:/src/config.toml:ro" \
        "$2" sh -c 'test ! -f /cfg/config.toml || cmp -s /cfg/config.toml /src/config.toml || { cp -p /cfg/config.toml "/cfg/config.toml.bak.$1" && echo saved; }' \
        sh "$stamp" 2>/dev/null); then
        warn "could not keep a copy of the settings in $1, so they are left as they are"
        return 1
    fi
    case "$out" in
        *saved*) warn "the settings in $1 were modified — yours are saved beside them, as ~/.codex/config.toml.bak.$stamp in a session" ;;
    esac
}

agent_post_build() {
    local vol helper
    vol="codex-config-$(sandbox_user)"
    helper=$(helper_image)

    if [ -n "${NO_BUILD:-}" ] && ! image_exists "$IMAGE"; then
        warn "skipping config.toml seeding (no image available)"
        return 0
    fi

    step "Seeding config.toml into $vol"
    # Not "if it has one": a question that fails is no answer, and the settings
    # would be replaced without a copy.
    if [ -n "${FORCE:-}" ]; then
        keep_volume_config "$vol" "$helper" || return 0
    fi
    if [ -n "${FORCE:-}" ] || ! volume_has_config "$vol" "$helper"; then
        if docker run --rm --user 0:0 \
            -v "$vol:/cfg" \
            -v "$SRC_DIR/config.toml:/src/config.toml:ro" \
            "$helper" cp /src/config.toml /cfg/config.toml >/dev/null 2>&1; then
            ok "seeded config.toml"
        else
            warn "could not seed config.toml into $vol — Codex may prompt for approvals"
            info "retry with:  $LAUNCHER_NAME --sandbox-doctor"
            return 0
        fi
    else
        info "config.toml already present in the volume — left alone"
    fi

    # Unconditional: this is the step whose absence broke Codex's state DB.
    if docker run --rm --user 0:0 -v "$vol:/cfg" \
        "$helper" chown -R "$(host_uid):$(host_gid)" /cfg >/dev/null 2>&1; then
        ok "volume contents owned by $(host_uid):$(host_gid)"
    else
        warn "could not set ownership on $vol; see the troubleshooting notes in MANUAL.md"
    fi
}

# Under Apptainer the login is a directory of the host, so seeding it is a
# copy. Nothing here can be left root-owned: no step runs as anyone else.
#
# But the directory is one every Codex session can write, so a name in it is
# not to be written through. A config.toml that a session had made a link
# would send a plain `cp` wherever it pointed, on the host and as the user:
# under Docker the same copy runs in a container and can reach nothing. So
# the copy is made beside the directory, where no session reaches, and is
# given its name with link(2), which fails on a name that is taken, whatever
# has taken it. `ln -n`, or a link to a directory would be entered.
agent_apptainer_post_build() {
    local state dir dest tmp bak
    state=$(apptainer_state_dir)
    dir="$state/codex-config"
    dest="$dir/config.toml"
    if [ -f "$dest" ] && [ -z "${FORCE:-}" ]; then
        info "config.toml already present in $dir — left alone"
        return 0
    fi
    # A copy of what is replaced, by link(2) again and for the same reason. Not of
    # a link: what it leads to stays where it is, and may be no settings at all.
    if [ -f "$dest" ] && [ ! -L "$dest" ] && ! cmp -s "$dest" "$SRC_DIR/config.toml"; then
        bak="$dest.bak.$(timestamp)"
        if ! ln -n "$dest" "$bak" 2>/dev/null; then
            warn "could not keep a copy of $dest, so it is left as it is"
            return 0
        fi
        warn "$dest was modified — your version is saved as $(basename "$bak")"
    fi
    tmp="$state/.codex-config.toml.$$"
    if cp "$SRC_DIR/config.toml" "$tmp" 2>/dev/null \
        && rm -f "$dest" 2>/dev/null \
        && ln -n "$tmp" "$dest" 2>/dev/null; then
        ok "seeded config.toml into $dir"
    else
        warn "could not seed config.toml into $dir — Codex may prompt for approvals"
    fi
    rm -f "$tmp"
}

# Under Apptainer, Codex is not in the image: the launcher installs it beside
# the image, one directory a version, and `current` is a link to the one in
# use. The installer only reports on that directory, and removes it.
codex_bin_dir() { printf '%s/codex-bin' "$(apptainer_state_dir)"; }

agent_check_extra() {
    local codex_version
    if [ -f "$SRC_DIR/config.toml" ]; then
        printf '  config.toml         present (%s)\n' "$SRC_DIR/config.toml"
    else
        printf '  config.toml         %smissing%s\n' "$C_YELLOW" "$C_RESET"
    fi
    if manifest_has_runtime docker && have docker && image_exists "$IMAGE"; then
        codex_version=$(image_label "$IMAGE" codex_version)
        printf '  codex in image      %s\n' "${codex_version:-unknown (built without a pin)}"
    fi
    if manifest_has_runtime apptainer; then
        codex_version=$(readlink "$(codex_bin_dir)/current" 2>/dev/null || printf '')
        if [ -n "$codex_version" ] && [ -d "$(codex_bin_dir)/$codex_version" ]; then
            printf '  Codex               %s (installed by the launcher, in %s)\n' "$codex_version" "$(codex_bin_dir)"
        else
            printf '  Codex               not installed yet (the first session under Apptainer installs it)\n'
        fi
    fi
}

agent_uninstall_extra() {
    local dir led
    if [ -f "$SRC_DIR/config.toml" ]; then
        rm -f "$SRC_DIR/config.toml"
        ok "removed $SRC_DIR/config.toml"
    fi
    # A program, not a login: it goes with the image, whether or not --purge.
    # Through a link, if it is one: on scratch space, say, for its size.
    dir=$(codex_bin_dir)
    if [ -d "$dir" ]; then
        led=$(led_to "$dir")
        if remove_through "$dir" "$led"; then
            if [ -n "$led" ]; then ok "removed $dir, and $led, which it was a link to"
            else ok "removed $dir"; fi
        elif [ -n "$led" ]; then
            warn "could not remove $led, which $dir is a link to"
        else
            warn "could not remove $dir"
        fi
        rmdir "$(apptainer_state_dir)" 2>/dev/null || true
    fi
    return 0
}

print_next_steps() {
    say ""
    say "${C_BOLD}Next steps${C_RESET}"
    print_path_step
    say "  1. Log in once — device code, approve at chatgpt.com from any device:"
    local cmd
    cmd=$(launch_cmd)
    say "       cd ~/some-project && $cmd login --device-auth"
    say ""
    say "  2. Daily use, from any project directory (no flag needed — autonomy"
    say "     comes from config.toml):"
    say "       $cmd"
    say "       $cmd --sandbox-tmux      # survives SSH drops"
    say ""
    say "  codex-sandbox --sandbox-help    for the sandbox-specific flags"
    say "  $REPO_URL"
}

# In braces, so that no cut of this line is a command: a download that ends
# after `main` would run a plain install with the caller's arguments dropped,
# and `--uninstall` would be an install. A group that is not closed runs
# nothing.
{ main "$@"; }
