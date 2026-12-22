#!/usr/bin/env bash
#
#  THIS FILE IS GENERATED — do not edit it directly.
#  Source: src/, assembled by tools/build.sh. Edit there and rebuild.
#  Version 1.8.1
#
#
# Claude Code sandbox installer.
#
#   curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
#
# Creates ~/claude-sandbox/Dockerfile, ~/.local/bin/claude-sandbox, a per-user
# image, and the named volumes that hold your login. Re-run it to upgrade.
set -euo pipefail

INSTALLER_VERSION="1.8.1"
RAW_BASE="https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main"
REPO_URL="https://github.com/mriffle/llm-cli-docker-sandbox"

AGENT=claude
AGENT_NAME="Claude Code"
LAUNCHER_NAME=claude-sandbox
IMAGE_BASENAME=claude-sandbox
SRC_DIR_DEFAULT="$HOME/claude-sandbox"
VOLUME_BASENAMES="claude-config claude-local"

# ---------------------------------------------------------------------------
# common.sh — shared helpers for the sandbox installers.
#
# Targets bash 3.2 (macOS still ships it): no associative arrays, no ${v,,},
# no mapfile, no `local -n`. Every external tool with GNU/BSD divergence
# (sha256sum, stat, sed -i, readlink -f) is feature-detected, never assumed.
#
# Test seams: SANDBOX_OS_RELEASE, SANDBOX_PROC_VERSION, SANDBOX_FAKE_UNAME_S,
# SANDBOX_FAKE_UID, SANDBOX_FAKE_GID let the suite drive platform detection
# without pretending to be another machine.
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

# ---- version comparison ---------------------------------------------------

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
    say "On a shared machine where users are not mutually trusted, prefer rootless Docker:"
    say "  https://docs.docker.com/engine/security/rootless/"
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
    if out=$(docker info 2>&1); then return 0; fi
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
# <agent>-profile-<name>-<user>, and a profile name is lowercase letters,
# digits and _ only: the characters are spelled out because a range in a case
# pattern also matches capitals in some locales. A name with a dash in it is
# another user's volume (for bob, claude-profile-a-work-bob is profile "a" of
# the user work-bob), and is left alone.
profile_volumes() {
    local prefix suffix vol name
    prefix="$AGENT-profile-"
    suffix="-$(sandbox_user)"
    docker volume ls -q 2>/dev/null | while IFS= read -r vol; do
        case "$vol" in "$prefix"*"$suffix") ;; *) continue ;; esac
        name=${vol#"$prefix"}
        name=${name%"$suffix"}
        case "$name" in
            ''|_*|*[!abcdefghijklmnopqrstuvwxyz0123456789_]*) continue ;;
        esac
        [ "${#name}" -le 32 ] || continue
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

manifest_write() {
    local file dir
    dir=$(manifest_dir); file=$(manifest_path)
    mkdir -p "$dir" || die "cannot create state directory: $dir"
    atomic_write "$file" 644 <<EOF
schema=1
agent=$AGENT
installer_version=$INSTALLER_VERSION
installed_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
src_dir=$SRC_DIR
dockerfile=$SRC_DIR/Dockerfile
dockerfile_sha=$(sha256_file "$SRC_DIR/Dockerfile")
launcher=$BIN_DIR/$LAUNCHER_NAME
launcher_sha=$(sha256_file "$BIN_DIR/$LAUNCHER_NAME")
bin_dir=$BIN_DIR
image=$IMAGE
image_uid=$(host_uid)
rc_file=${RC_FILE_EDITED:-}
extra_sha=${EXTRA_SHA:-}
apptainer=${WITH_APPTAINER:-}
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
# time round. Those differ, and the difference is a real bug: installing the
# second agent finds the marker already present, edits nothing, and used to say
# nothing, leaving the launcher un-runnable with no explanation.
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
  --uninstall      Remove the launcher, Dockerfile and image (volumes/auth survive)
  --purge          With --uninstall, also delete the named volumes (destroys auth)
  --prefix DIR     Directory for the launcher script (default: \$HOME/.local/bin)
  --src-dir DIR    Directory for the Dockerfile (default: $SRC_DIR_DEFAULT)
  --no-build       Install files but skip the docker build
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
USAGE
}

MODE=install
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
            --prefix)       shift; [ $# -gt 0 ] || die "--prefix needs a directory"; BIN_DIR=$1 ;;
            --prefix=*)     BIN_DIR=${1#*=} ;;
            --src-dir)      shift; [ $# -gt 0 ] || die "--src-dir needs a directory"; SRC_DIR=$1 ;;
            --src-dir=*)    SRC_DIR=${1#*=} ;;
            -*)             oops "unknown option: $1"; say "Try --help."; exit 64 ;;
            *)              oops "unexpected argument: $1"; say "Try --help."; exit 64 ;;
        esac
        shift
    done
}

# ---- preflight ------------------------------------------------------------

preflight() {
    local kind rc space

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

    # `docker_check; rc=$?` would never be reached under `set -e`: the
    # non-zero return aborts the script before the assignment.
    if docker_check; then rc=0; else rc=$?; fi
    if [ "$rc" -ne 0 ]; then exit $((rc + 8)); fi

    if ! have curl && ! have wget; then
        warn "neither curl nor wget found — update checks will be skipped"
    fi

    space=$(free_space_gb "${HOME:-/}")
    if [ -n "$space" ] && [ "$space" -lt 3 ] 2>/dev/null; then
        warn "only ${space}GB free on $HOME — the image needs roughly 2GB"
    fi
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

build_image() {
    local want_sha reason log rc
    want_sha=$(sha256_file "$SRC_DIR/Dockerfile")

    if [ -n "${NO_BUILD:-}" ]; then
        warn "--no-build given; skipping docker build"
        return 0
    fi

    if image_is_current "$want_sha" && [ -z "${FORCE:-}" ] && [ -z "${FORCE_BUILD:-}" ]; then
        info "image $IMAGE is up to date"
        return 0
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
    else
        reason="rebuilding $IMAGE (--force)"
    fi
    step "$reason — this can take a few minutes"

    log=$(mktemp "${TMPDIR:-/tmp}/sandbox-build.XXXXXX")
    local args
    args=(
        --build-arg "UID=$(host_uid)"
        --build-arg "GID=$(host_gid)"
        --label "$LABEL_SHA=$want_sha"
        --label "$LABEL_UID=$(host_uid)"
        --label "$LABEL_VER=$INSTALLER_VERSION"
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

# ---- modes ----------------------------------------------------------------

do_install() {
    preflight

    step "Installing the $AGENT_NAME sandbox (v$INSTALLER_VERSION)"
    if is_installed; then
        local prev
        WAS_INSTALLED=1
        prev=$(manifest_get_or installer_version 'unknown')
        if [ "$prev" = "$INSTALLER_VERSION" ]; then
            info "already at v$INSTALLER_VERSION — checking that everything matches"
        else
            info "upgrading from v$prev to v$INSTALLER_VERSION"
        fi
    fi

    mkdir -p "$SRC_DIR" || die "cannot create $SRC_DIR"
    install_asset "$SRC_DIR/Dockerfile" 644 "$ASSET_DOCKERFILE" dockerfile_sha

    mkdir -p "$BIN_DIR" || die "cannot create $BIN_DIR"
    install_asset "$BIN_DIR/$LAUNCHER_NAME" 755 "$ASSET_LAUNCHER" launcher_sha

    ensure_on_path "$BIN_DIR"

    agent_pre_build
    build_image
    setup_volumes
    agent_post_build

    manifest_write
    blank
    step "Done."
    # First-run instructions are for a first run; an upgrade already has a
    # logged-in user who does not need to be told how to log in.
    if [ -n "${WAS_INSTALLED:-}" ]; then
        say "  $AGENT_NAME sandbox is at v$INSTALLER_VERSION."
        say "  $LAUNCHER_NAME --sandbox-doctor    to confirm image, volumes and versions"
        blank
        print_path_step
    else
        print_next_steps
    fi
    emit_shell_eval
}

do_check() {
    local rc=0 want_sha cur_sha latest vol owner helper

    printf '%s%s sandbox — status%s\n' "$C_BOLD" "$AGENT_NAME" "$C_RESET"
    printf '  installer version   %s\n' "$INSTALLER_VERSION"

    if ! is_installed; then
        printf '  state               %snot installed%s\n' "$C_YELLOW" "$C_RESET"
        printf '\nInstall with:\n  curl -fsSL %s/install/%s.sh | bash\n' "$RAW_BASE" "$AGENT"
        return 1
    fi
    printf '  installed version   %s\n' "$(manifest_get_or installer_version unknown)"
    printf '  installed at        %s\n' "$(manifest_get_or installed_at unknown)"

    if [ -f "$SRC_DIR/Dockerfile" ]; then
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

    if [ -x "$BIN_DIR/$LAUNCHER_NAME" ]; then
        if [ "$(sha256_file "$BIN_DIR/$LAUNCHER_NAME")" = "$(asset_sha "$ASSET_LAUNCHER")" ]; then
            printf '  launcher            %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$BIN_DIR/$LAUNCHER_NAME"
        else
            printf '  launcher            %sout of date%s (%s)\n' "$C_YELLOW" "$C_RESET" "$BIN_DIR/$LAUNCHER_NAME"; rc=1
        fi
    else
        printf '  launcher            %smissing%s\n' "$C_RED" "$C_RESET"; rc=1
    fi

    if path_has_dir "$BIN_DIR"; then
        printf '  PATH                %sok%s\n' "$C_GREEN" "$C_RESET"
    else
        printf '  PATH                %s%s is not on PATH%s\n' "$C_YELLOW" "$BIN_DIR" "$C_RESET"; rc=1
    fi

    if ! have docker; then
        printf '  docker              %snot installed%s\n' "$C_RED" "$C_RESET"
        return 1
    elif ! docker info >/dev/null 2>&1; then
        printf '  docker              %sinstalled but unreachable%s\n' "$C_RED" "$C_RESET"
        return 1
    fi
    printf '  docker              %sok%s\n' "$C_GREEN" "$C_RESET"

    if image_exists "$IMAGE"; then
        if image_is_current "$(sha256_file "$SRC_DIR/Dockerfile")"; then
            printf '  image               %scurrent%s (%s)\n' "$C_GREEN" "$C_RESET" "$IMAGE"
        else
            printf '  image               %sneeds rebuild%s (%s)\n' "$C_YELLOW" "$C_RESET" "$IMAGE"; rc=1
        fi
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

    agent_check_extra

    latest=$(latest_version || printf '')
    if [ -n "$latest" ]; then
        if version_gt "$latest" "$INSTALLER_VERSION"; then
            printf '  upstream            %sv%s available%s\n' "$C_YELLOW" "$latest" "$C_RESET"; rc=1
        else
            printf '  upstream            %slatest%s\n' "$C_GREEN" "$C_RESET"
        fi
    fi

    if [ "$rc" -ne 0 ]; then
        printf '\nRe-run the installer to bring everything up to date:\n'
        printf '  curl -fsSL %s/install/%s.sh | bash\n' "$RAW_BASE" "$AGENT"
    fi
    return $rc
}

do_uninstall() {
    local vol launcher dockerfile purge_vols

    if ! is_installed; then
        say "$AGENT_NAME sandbox is not installed (no manifest at $(manifest_path))."
        say "Nothing to do."
        return 0
    fi

    step "Removing the $AGENT_NAME sandbox"

    launcher=$(manifest_get_or launcher "$BIN_DIR/$LAUNCHER_NAME")
    if [ -f "$launcher" ]; then rm -f "$launcher" && ok "removed $launcher"; fi

    dockerfile=$(manifest_get_or dockerfile "$SRC_DIR/Dockerfile")
    if [ -f "$dockerfile" ]; then rm -f "$dockerfile" && ok "removed $dockerfile"; fi
    agent_uninstall_extra
    if rmdir "$SRC_DIR" 2>/dev/null; then ok "removed $SRC_DIR"; fi

    if have docker && docker info >/dev/null 2>&1 && image_exists "$IMAGE"; then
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
        purge_vols=''
        for vol in $VOLUME_BASENAMES; do purge_vols="$purge_vols $vol-$(sandbox_user)"; done
        if have docker && docker info >/dev/null 2>&1; then
            for vol in $(profile_volumes); do purge_vols="$purge_vols $vol"; done
        fi
        warn "--purge will delete these volumes, including your $AGENT_NAME login:"
        for vol in $purge_vols; do say "    $vol"; done
        if confirm "Delete them?"; then
            for vol in $purge_vols; do
                volume_exists "$vol" || continue
                if docker volume rm "$vol" >/dev/null 2>&1; then
                    ok "removed volume $vol"
                else
                    warn "could not remove volume $vol"
                fi
            done
        else
            say "Volumes kept."
        fi
    else
        info "volumes kept (your login survives); pass --purge to delete them"
    fi

    rm -f "$(manifest_path)" && ok "removed $(manifest_path)"
    if [ -n "$(manifest_get_or rc_file '')" ]; then
        blank
        info "The PATH line this installer added to $(manifest_get_or rc_file '') was left alone; remove it by hand if you want."
    fi
}

main() {
    setup_colors
    : "${BIN_DIR:=$HOME/.local/bin}"
    : "${SRC_DIR:=$SRC_DIR_DEFAULT}"
    parse_args "$@"
    IMAGE="$IMAGE_BASENAME-$(sandbox_user)"
    resolve_apptainer
    case "$MODE" in
        help)      usage ;;
        version)   printf '%s\n' "$INSTALLER_VERSION" ;;
        check)     do_check ;;
        uninstall) do_uninstall ;;
        install)   do_install ;;
    esac
}

# ---- agent hooks (default no-ops; agents override after the include) ------

# Each is a no-op unless the agent section below replaces it.
# shellcheck disable=SC2317
agent_pre_build()      { :; }
# shellcheck disable=SC2317
agent_post_build()     { :; }
# shellcheck disable=SC2317
agent_check_extra()    { :; }
# shellcheck disable=SC2317
agent_uninstall_extra() { :; }

# For files the user is *expected* to edit (Codex's config.toml): create it
# once, then never touch it again unless --force.
install_asset_if_absent() {
    local dest=$1 mode=$2 content=$3
    if [ -f "$dest" ] && [ -z "${FORCE:-}" ]; then
        info "keeping your $(basename "$dest")"
        FILE_ACTION=kept
        return 0
    fi
    printf '%s\n' "$content" | atomic_write "$dest" "$mode"
    FILE_ACTION=created
    ok "wrote $dest"
}

__asset_ASSET_DOCKERFILE() {
cat <<'__SANDBOX_ASSET_EOF__'
# Sandbox image for running Claude Code with --dangerously-skip-permissions.
# Philosophy: sandbox skeleton plus everyday toolchains (C, Python, Rust).
# Anything else a project needs gets installed into that project's own
# directory (./.jdk, ./.bin, etc.) — resist adding it here.
#
# Managed by the agent-sandbox installer (v1.8.1). Re-running the
# installer rewrites this file; local edits are backed up first, but the
# supported way to customise is to keep your own copy elsewhere and build
# with --src-dir.
#
# Claude Code version is NOT managed here: the binary built into the image
# only seeds the per-user claude-local volume (mounted at /home/agent/.local);
# the auto-updater keeps it current there, where updates survive the session.

FROM node:24-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl ca-certificates \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    jq ripgrep procps \
    && rm -rf /var/lib/apt/lists/*

# Docker CLI, for --sandbox-docker (Docker-out-of-Docker). Inert on its own:
# without the socket, which only that flag mounts, every command fails with
# "cannot connect to the Docker daemon". Copied from the official image rather
# than installed from Docker's apt repository — no key or source-list handling,
# and the multi-arch image gives the right binary on arm64 as well as amd64.
# The CLI is a static Go binary despite being built on Alpine, so it runs here.
# @docker-only: there is a Docker socket to hand to a session only under Docker.
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/

# Rust toolchain (read-only at runtime; update = rebuild image)
ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo
# Downloaded to a file rather than piped into sh: a failed `curl | sh` exits 0
# because sh simply reads empty input, so a transient network blip silently
# installs nothing and only surfaces two commands later as a confusing
# "chmod: cannot access /usr/local/rustup". With && the download failure is fatal.
RUN curl -fsSL --retry 3 --retry-connrefused https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
    && rm -f /tmp/rustup-init.sh \
    && chmod -R a+rX ${RUSTUP_HOME} ${CARGO_HOME}

# Non-root user (required: claude rejects --dangerously-skip-permissions as
# root). UID/GID must match the host user so the bind-mounted project is
# writable — pass them at build time; the image is therefore built per user.
#
# node:24-slim already ships a `node` user at UID/GID 1000, which is the first
# non-root UID on most Linux hosts. Take that identity over instead of failing
# the build with "UID 1000 is not unique".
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

# Apptainer, for --sandbox-apptainer. Only when the installer is run with
# --with-apptainer: it adds about 200 MB that most sessions never use. Inert on
# its own, like the docker CLI above — in a session started without that flag
# it stops at "failed to create user namespace".
#
# From the project's own release, not Debian's, which does not package it; the
# .deb pulls in the rest (squashfuse and fuse-overlayfs come bundled).
#
# The agent's /etc/subuid and /etc/subgid ranges go, because with them
# Apptainer maps IDs through the setuid newuidmap, which no-new-privileges
# stops, and `apptainer build` and --fakeroot fail outright. Without them it
# maps the agent to root in the namespace directly, which needs no helper.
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

# Cargo runtime writes (registry cache, `cargo install`) go to writable
# (ephemeral) home; the toolchain itself stays read-only in the image.
ENV CARGO_HOME=/home/agent/.cargo

# Writable (ephemeral) prefix, so the agent can `npm install -g` a tool. Set
# in the environment, not with `npm config set`: that writes ~/.npmrc, and the
# setting has to hold wherever the home directory comes from.
ENV NPM_CONFIG_PREFIX=/home/agent/.npm-global

# Claude Code, installed natively into ~/.local — not with npm. An npm install
# records itself as "global", and its updater then rewrites the npm copy in
# place, in the image layer, so every update was lost when the session ended.
# The native install lives in ~/.local, which is the claude-local volume, and
# Docker fills a new volume from what the image has there. So this runs as the
# agent, with the agent's home: the volume must be the agent's to write, and
# the links the installer makes must point to where the volume is mounted.
# Downloaded to a file for the same reason as rustup above.
#
# The binary is also hard-linked to /opt/agent-sandbox/claude-seed, outside
# both volumes (same RUN, so the link costs no space; it is 300 MB): Docker
# fills a volume only while it is empty, so a claude-local volume from an
# npm-era image never gets this ~/.local, and the entrypoint below installs
# from the seed instead. The config the installer wrote goes, so a new
# claude-config volume starts empty.
#
# Last, the directories that back named volumes, made by the agent so that
# each volume is agent-owned at its first mount.
# @docker-only: Docker fills a new volume from the image and gives it the image directory's owner; Apptainer binds directories of the host, and the entrypoint fills an empty one.
RUN mkdir -p /opt/agent-sandbox/claude-seed && chown agent:agent /opt/agent-sandbox/claude-seed
USER agent
RUN curl -fsSL --retry 3 --retry-connrefused https://claude.ai/install.sh -o /tmp/claude-install.sh \
    && HOME=/home/agent bash /tmp/claude-install.sh latest \
    && rm -f /tmp/claude-install.sh \
    && ln /home/agent/.local/share/claude/versions/* /opt/agent-sandbox/claude-seed/claude \
    && rm -rf /home/agent/.claude /home/agent/.claude.json /home/agent/.cache/claude \
    && mkdir -p /home/agent/.claude /home/agent/.local/bin /home/agent/.local/share \
        /home/agent/.cargo
USER root

# The seed, for an image the step above did not already give one: the same
# installer, run as root under a home of its own that is removed again, with
# only the binary kept. Everything the sandbox itself needs at run time is
# under /opt/agent-sandbox and nowhere in the agent's home, because a session
# may get that home from outside the image.
RUN if [ ! -x /opt/agent-sandbox/claude-seed/claude ]; then \
        mkdir -p /opt/agent-sandbox/claude-seed /opt/agent-sandbox/claude-home \
        && curl -fsSL --retry 3 --retry-connrefused https://claude.ai/install.sh -o /tmp/claude-install.sh \
        && HOME=/opt/agent-sandbox/claude-home bash /tmp/claude-install.sh latest \
        && rm -f /tmp/claude-install.sh \
        && ln /opt/agent-sandbox/claude-home/.local/share/claude/versions/* /opt/agent-sandbox/claude-seed/claude \
        && rm -rf /opt/agent-sandbox/claude-home; \
    fi

# Runs before every command, and only ever acts on `claude`. On a claude-local
# volume with no native install yet it runs `claude install` once (a download
# of ten seconds or so), which also switches the updater to the volume. If that
# fails, the seed on PATH runs this session and the next launch tries again.
RUN printf '%s\n' \
    '#!/bin/sh' \
    'if [ "${1:-}" = claude ] && [ ! -x "$HOME/.local/bin/claude" ]; then' \
    '    echo "sandbox: moving Claude Code into the claude-local volume (once)..." >&2' \
    '    if out=$(/opt/agent-sandbox/claude-seed/claude install 2>&1); then' \
    '        echo "sandbox: done; Claude Code now updates itself there" >&2' \
    '    else' \
    '        printf "%s\n" "$out" >&2' \
    '        echo "sandbox: that failed; using the built-in Claude Code for now" >&2' \
    '    fi' \
    'fi' \
    'exec "$@"' \
    > /opt/agent-sandbox/entrypoint \
    && chmod 755 /opt/agent-sandbox/entrypoint

USER agent
# Only the default, for a container run by hand. The launchers override it with
# `docker run -w`, mounting the project at the same path it has on the host so
# that each project keeps its own agent memory and session history.
WORKDIR /workspace

# Order matters: the volume's self-updating claude (~/.local/bin) shadows the seed
ENV PATH=/home/agent/.local/bin:/opt/agent-sandbox/claude-seed:/home/agent/.npm-global/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH
ENV CLAUDE_CONFIG_DIR=/home/agent/.claude
ENTRYPOINT ["/opt/agent-sandbox/entrypoint"]
CMD ["claude"]
__SANDBOX_ASSET_EOF__
}
ASSET_DOCKERFILE=$(__asset_ASSET_DOCKERFILE)
__asset_ASSET_LAUNCHER() {
cat <<'__SANDBOX_ASSET_EOF__'
#!/usr/bin/env bash
# claude-sandbox — run Claude Code sandboxed in the current directory.
#
# Installed by the agent-sandbox installer (v1.8.1):
#   curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
# Edits here are backed up, not preserved, when you upgrade.
#
# The only host path the container can write is $PWD, unless you add others
# with --sandbox-rw; --sandbox-ro adds them read-only. Auth and the self-updated claude binary live in
# per-user named volumes, so they survive every rebuild.
set -uo pipefail

AGENT=claude
AGENT_BIN=claude
AGENT_NAME="Claude Code"
IMAGE_BASENAME=claude-sandbox
LAUNCHER_NAME=claude-sandbox

# --- shared launcher machinery (generated; see https://github.com/mriffle/llm-cli-docker-sandbox) ----------------
SANDBOX_VERSION="1.8.1"
RAW_BASE="https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main"
REPO_URL="https://github.com/mriffle/llm-cli-docker-sandbox"

have() { command -v "$1" >/dev/null 2>&1; }
ldie() { printf 'sandbox: %s\n' "$*" >&2; exit 1; }
lwarn() { printf 'sandbox: %s\n' "$*" >&2; }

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
# is shared or copied between profiles.
#
# The characters are spelled out, not written as a-z: in some locales a range
# in a case pattern also matches capitals. No dash is allowed, because the
# volume name below is parsed back apart at its dashes.
profile_valid() {
    case "$1" in
        ''|_*|*[!abcdefghijklmnopqrstuvwxyz0123456789_]*) return 1 ;;
    esac
    [ "${#1}" -le 32 ]
}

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

version_gt() {
    local a=${1#v} b=${2#v} i a_i b_i
    [ -n "$a" ] || return 1
    [ -n "$b" ] || return 0
    i=1
    while [ "$i" -le 4 ]; do
        a_i=$(printf '%s' "$a" | cut -d. -f"$i"); b_i=$(printf '%s' "$b" | cut -d. -f"$i")
        case "$a_i" in ''|*[!0-9]*) a_i=0 ;; esac
        case "$b_i" in ''|*[!0-9]*) b_i=0 ;; esac
        [ "$a_i" -gt "$b_i" ] && return 0
        [ "$a_i" -lt "$b_i" ] && return 1
        i=$((i + 1))
    done
    return 1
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
        lwarn "upgrade with: $LAUNCHER_NAME --sandbox-upgrade   (or SANDBOX_NO_UPDATE_CHECK=1 to silence)"
    fi
}

# Listing the logins needs the image, to ask the agent who each one is, but
# must not create the profile it was started under; hence two functions.
ensure_docker_and_image() {
    require_image
    ensure_profile_volume
}

require_image() {
    have docker || ldie "docker is not installed or not on PATH — see $REPO_URL"
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then return 0; fi
    if ! docker info >/dev/null 2>&1; then
        ldie "cannot reach the docker daemon (is it running, and are you in the docker group?)"
    fi
    printf 'sandbox: image %s does not exist.\n' "$IMAGE" >&2
    printf 'sandbox: install it with:\n  curl -fsSL %s/install/%s.sh | bash\n' "$RAW_BASE" "$AGENT" >&2
    exit 1
}

# Docker demands [a-zA-Z0-9][a-zA-Z0-9_.-]* — project directories do not.
# Note the printf: piping `basename` into tr would turn its trailing newline
# into another separator and leave every name with a stray dash.
project_slug() {
    local base=${PWD##*/}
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
    if [ -n "${SANDBOX_FAKE_PWD:-}" ]; then printf '%s' "$SANDBOX_FAKE_PWD"; return; fi
    pwd -P 2>/dev/null || printf '%s' "$PWD"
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
        /*) return 1 ;;
        *) return 0 ;;
    esac
}

# Why SANDBOX_WORKDIR cannot be used, or nothing when it can. It is not held
# to the list above: any value is used as given, and /home/agent/proj, /srv
# and /mnt all work. The exception is a value that would mount the project
# over the sandbox's own directory, because that session could not start: the
# image's entrypoint would be under the mount. /opt is its parent, and hides
# it just the same.
workdir_refusal() {
    case "${SANDBOX_WORKDIR:-}" in
        /opt|/opt/agent-sandbox|/opt/agent-sandbox/*)
            printf 'SANDBOX_WORKDIR=%s would mount the project over /opt/agent-sandbox, where the image keeps what the sandbox itself runs' "$SANDBOX_WORKDIR" ;;
    esac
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
    printf '%s' "$url"
}

# The hosts a credential could be forwarded for, into GIT_HOSTS.
#
# A repository answers for itself: its origin's host, or nothing when that is
# not https. A directory with no origin at all is taken to be an umbrella over
# several clones, and the hosts come from the repositories directly below it.
# Without that, --sandbox-git forwarded nothing from such a directory, and the
# agent could push from none of the repositories it had been handed.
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
git_resolve_cred() {
    local host=$1 line out
    GIT_CRED_USER=''; GIT_CRED_TOKEN=''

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
    out=$(printf 'protocol=https\nhost=%s\n\n' "$host" \
        | GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null)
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
                    lwarn "--sandbox-git: no credential stored for $host; pushing will fail"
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
                git_env_add "credential.https://$host.helper" "$(git_cred_helper "$sfx")"
                # Found rather than asked for, so said out loud: which hosts
                # get a credential is no longer readable off one remote.
                [ -z "$GIT_HOSTS_BELOW" ] \
                    || lwarn "--sandbox-git: forwarding a credential for $host, the remote of a repository below this directory"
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
# mount. The last is why the probe goes as far as a PID namespace: stopping
# at the user namespace passed on a host where --pid then failed.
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
resolve_host_path() {
    local p=$1 dir
    if [ -d "$p" ]; then
        (unset CDPATH; cd -- "$p" 2>/dev/null && pwd -P)
    elif [ -e "$p" ]; then
        dir=$(unset CDPATH; cd -- "$(dirname "$p")" 2>/dev/null && pwd -P) || return 1
        printf '%s/%s' "$dir" "$(basename "$p")"
    else
        return 1
    fi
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

# Appends MODE's mounts for the paths that follow. HOST_MOUNT_SEEN carries
# "mode:path" lines across both calls, so a path given twice in one mode is
# mounted once, and one given in both modes is refused rather than settled by
# whichever docker happens to apply last.
HOST_MOUNT_SEEN=''
add_host_mounts() {
    local mode=$1 given src reason note other label nl
    shift
    nl='
'
    if [ "$mode" = ro ]; then other=rw; label=read-only; else other=ro; label=read-write; fi
    for given in "$@"; do
        if ! src=$(resolve_host_path "$given"); then
            # Refuse rather than let docker create the path on the host as a
            # root-owned directory and mount that.
            ldie "--sandbox-$mode: $given does not exist (or cannot be entered)"
        fi
        reason=$(host_mount_check "$mode" "$src")
        [ -z "$reason" ] || ldie "--sandbox-$mode: $reason"
        case "$HOST_MOUNT_SEEN" in
            *"$nl$mode:$src$nl"*) continue ;;
            *"$nl$other:$src$nl"*) ldie "--sandbox-$mode: $src is also given to --sandbox-$other; pick one" ;;
        esac
        HOST_MOUNT_SEEN="$HOST_MOUNT_SEEN$nl$mode:$src$nl"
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
    # The ${a[@]+"${a[@]}"} form, not a bare "${a[@]}": expanding an *empty*
    # array under `set -u` is fatal on bash 3.2, which is still macOS /bin/bash.
    #
    # --init puts docker-init (tini) at PID 1. Without it the agent is PID 1,
    # and every process orphaned inside the container (a backgrounded dev
    # server, a shell that exits before its child) is reparented to it on
    # exit. Neither Claude Code nor node reaps children it did not spawn, so
    # each one stayed a zombie until the session ended.
    exec docker run -it --rm --init \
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

# --- tmux ------------------------------------------------------------------
# A session per project directory. Two directories with the same basename get
# distinct sessions (the second is suffixed with a hash of its path) rather
# than one silently hijacking the other's session. A profile is part of the
# name for the same reason: without it, a second login started in the same
# directory would attach to the first one's session. The @ cannot appear in a
# project slug, so "proj@work" is never also some directory's own name.
tmux_session_for_pwd() {
    local base session stored
    base="$AGENT-$(project_slug)${SANDBOX_PROFILE:+@$SANDBOX_PROFILE}"
    if ! tmux has-session -t "=$base" 2>/dev/null; then
        printf '%s' "$base"; return 0
    fi
    stored=$(tmux show-environment -t "=$base" SANDBOX_PWD 2>/dev/null | cut -d= -f2-)
    if [ "$stored" = "$PWD" ]; then printf '%s' "$base"; return 0; fi
    session="$base-$(short_hash "$PWD")"
    printf '%s' "$session"
}

# Every setting the session's own launch reads from its environment, whether a
# flag set it in this shell or the user exported it. CODEX_SANDBOX_SRC is the
# Codex launcher's own. The last three are docker's: they decide which daemon
# the session runs on, and the image was just checked against the one this
# shell sees.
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
)

# The settings above as assignments for the pane's command line, each one
# written out, and an unset one as an empty value.
#
# A tmux pane does not inherit the shell that asked for it. It inherits the
# tmux *server*, which keeps the environment of whichever shell started it,
# perhaps hours ago and in another project. Left to that, a setting given here
# never reached the session (SANDBOX_NO_GIT=1 still handed over the git
# identity), and, worse, a setting from the launch that started the server
# stuck to every session after it: one SANDBOX_DOCKER=1 gave the docker socket
# to sessions that had not asked. So nothing is left to inheritance. Empty
# reads as unset everywhere, in the launcher and in docker's own three.
tmux_env_prefix() {
    local name
    for name in "${TMUX_FORWARD[@]}"; do
        printf ' %s=%q' "$name" "${!name:-}"
    done
}

tmux_launch() {
    local mode=$1; shift
    have tmux || ldie "tmux is not installed (try: sudo apt-get install tmux, or brew install tmux)"

    if [ -n "${TMUX:-}" ]; then
        lwarn "already inside tmux — running directly instead of nesting a session"
        ensure_docker_and_image
        update_check
        pre_run_hook
        run_container "$@"
        return $?
    fi

    local session self cmd
    session=$(tmux_session_for_pwd)

    if tmux has-session -t "=$session" 2>/dev/null; then
        if [ "$mode" = "detach" ]; then
            printf 'sandbox: session %s is already running; attach with: tmux attach -t %s\n' "$session" "$session" >&2
            return 0
        fi
        printf 'sandbox: attaching to the existing session %s\n' "$session" >&2
        exec tmux attach-session -t "=$session"
    fi

    ensure_docker_and_image
    self=$(launcher_self)
    # %q keeps arguments with spaces intact through tmux's shell — including
    # the --sandbox-ro=PATH and --sandbox-rw=PATH flags, which were consumed before the dispatch and
    # are re-emitted here so the session's own launch sees them again.
    cmd=$(printf '%q ' "$self" ${HOST_MOUNT_FLAGS[@]+"${HOST_MOUNT_FLAGS[@]}"} "$@")
    # --sandbox-git, --sandbox-docker and the other switches were consumed too.
    # They travel as environment, with everything else the session's launch
    # reads: see tmux_env_prefix for why none of it may be left to tmux.
    cmd="SANDBOX_IN_TMUX=1$(tmux_env_prefix) $cmd; ec=\$?; if [ \$ec -ne 0 ]; then printf 'exited with status %s — press Enter to close\\n' \"\$ec\"; read -r _; fi"

    tmux new-session -d -s "$session" -c "$PWD" "$cmd" \
        || ldie "could not create the tmux session $session"
    tmux set-environment -t "=$session" SANDBOX_PWD "$PWD" 2>/dev/null || true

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
    printf '%s\n' "$status" | while IFS= read -r line; do
        [ -z "$line" ] || printf '                 %s\n' "$line"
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
    local mode=$1 given src reason note label
    shift
    if [ "$mode" = ro ]; then label='read-only mount '; else label='read-write mount'; fi
    for given in "$@"; do
        if ! src=$(resolve_host_path "$given"); then
            printf '  %s    %s REFUSED — does not exist (or cannot be entered)\n' "$label" "$given"
            continue
        fi
        reason=$(host_mount_check "$mode" "$src")
        if [ -n "$reason" ]; then
            printf '  %s    %s REFUSED — %s\n' "$label" "$given" "$reason"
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

doctor() {
    local manifest vol owner latest label_uid name email host below sock gid others api reason
    printf '%s sandbox — doctor\n' "$AGENT_NAME"
    printf '  launcher version    %s (%s)\n' "$SANDBOX_VERSION" "$(launcher_self)"
    printf '  user / uid          %s / %s\n' "$(sandbox_user)" "$(id -u)"
    printf '  login profile       %s\n' "${SANDBOX_PROFILE:-default}"
    reason=$(workdir_refusal)
    if [ -n "$reason" ]; then
        printf '  project mount       REFUSED — %s\n' "$reason"
    else
        printf '  project mount       %s -> %s\n' "$(host_workdir)" "$(container_workdir)"
    fi
    doctor_host_mounts ro ${RO_PATHS[@]+"${RO_PATHS[@]}"}
    doctor_host_mounts rw ${RW_PATHS[@]+"${RW_PATHS[@]}"}

    if ! have docker; then printf '  docker              NOT INSTALLED\n'; return 1; fi
    if ! docker info >/dev/null 2>&1; then printf '  docker              UNREACHABLE\n'; return 1; fi
    printf '  docker              ok (%s)\n' "$(docker version -f '{{.Server.Version}}' 2>/dev/null || printf 'unknown')"

    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        label_uid=$(docker image inspect -f '{{index .Config.Labels "sandbox.agent_uid"}}' "$IMAGE" 2>/dev/null)
        printf '  image               %s\n' "$IMAGE"
        printf '  image built by      installer v%s\n' \
            "$(docker image inspect -f '{{index .Config.Labels "sandbox.installer_version"}}' "$IMAGE" 2>/dev/null)"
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

    manifest="$(state_dir)/$AGENT.manifest"
    if [ -r "$manifest" ]; then
        printf '  manifest            %s\n' "$manifest"
    else
        printf '  manifest            missing (installed by hand?)\n'
    fi

    # Availability only — the credential itself is never printed.
    if ! have git; then
        printf '  git                 NOT INSTALLED on this host\n'
    else
        name=$(git_config_get user.name)
        email=$(git_config_get user.email)
        if [ -n "$name" ] || [ -n "$email" ]; then
            printf '  git identity        %s <%s>\n' "${name:-?}" "${email:-?}"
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
                else
                    printf '  git credential      none stored for %s%s\n' "$host" "$below"
                fi
            done
        fi
    fi

    if have curl; then
        latest=$(curl -fsSL --max-time 3 "$RAW_BASE/VERSION" 2>/dev/null | head -1 | tr -d ' \r\n')
        if [ -n "$latest" ] && version_gt "$latest" "$SANDBOX_VERSION"; then
            printf '  upstream            v%s available — %s --sandbox-upgrade\n' "$latest" "$LAUNCHER_NAME"
        elif [ -n "$latest" ]; then
            printf '  upstream            up to date\n'
        fi
    fi
}

do_upgrade() {
    have curl || ldie "curl is required to upgrade"
    printf 'sandbox: fetching the latest installer from %s\n' "$RAW_BASE" >&2
    curl -fsSL "$RAW_BASE/install/$AGENT.sh" | bash -s -- "$@"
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
USAGE
}

launcher_main() {
    local reason
    IMAGE="$IMAGE_BASENAME-$(sandbox_user)"
    SANDBOX_PROFILE=${SANDBOX_PROFILE:-}
    # Consumed before the dispatch below, so they compose in any order:
    # `--sandbox-docker --sandbox-git --sandbox-tmux` works. The loop stops at
    # the first argument that is not one of them, so a flag still only counts
    # at the front and everything else reaches the agent untouched.
    while [ $# -gt 0 ]; do
        case "$1" in
            --sandbox-git)    SANDBOX_GIT=1; shift ;;
            --sandbox-docker) SANDBOX_DOCKER=1; shift ;;
            --sandbox-apptainer) SANDBOX_APPTAINER=1; shift ;;
            # Each GPU flag clears the other, so a flag on the command line
            # overrides the opposite setting exported in the environment.
            --sandbox-gpu)    SANDBOX_GPU=1; SANDBOX_NO_GPU=''; shift ;;
            --sandbox-no-gpu) SANDBOX_NO_GPU=1; SANDBOX_GPU=''; shift ;;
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
    # "default" names the login that has no name, so that the flag can undo a
    # SANDBOX_PROFILE exported in the environment.
    [ "$SANDBOX_PROFILE" != default ] || SANDBOX_PROFILE=''
    if [ -n "$SANDBOX_PROFILE" ] && ! profile_valid "$SANDBOX_PROFILE"; then
        lwarn "\"$SANDBOX_PROFILE\" is not a usable profile name"
        ldie "  use lowercase letters, digits and _, starting with a letter or digit, at most 32 characters"
    fi
    # Only now are the volumes known: the profile decides the config volume.
    set_volumes
    # Only the environment can set both; neither reading is safe to guess.
    if [ -n "${SANDBOX_GPU:-}" ] && [ -n "${SANDBOX_NO_GPU:-}" ]; then
        ldie "SANDBOX_GPU and SANDBOX_NO_GPU are both set; pick one"
    fi
    case "${1:-}" in
        --sandbox-help)           launcher_usage; exit 0 ;;
        --sandbox-version)        printf '%s\n' "$SANDBOX_VERSION"; exit 0 ;;
        --sandbox-doctor)         doctor; exit $? ;;
        --sandbox-list-profiles)  list_profiles; exit $? ;;
        --sandbox-delete-profile) shift; delete_profile "${1:-}" "${2:-}"; exit $? ;;
    esac
    # Resolve and refuse here, before a tmux session exists: a bad path should
    # fail at the prompt, not inside a pane waiting for Enter.
    host_mount_args
    case "${1:-}" in
        --sandbox-upgrade)        shift; do_upgrade "$@"; exit $? ;;
    esac
    reason=$(workdir_refusal)
    [ -z "$reason" ] || ldie "$reason"
    case "${1:-}" in
        --sandbox-tmux)           shift; tmux_launch attach "$@"; exit $? ;;
        --sandbox-tmux-detached)  shift; tmux_launch detach "$@"; exit $? ;;
    esac
    ensure_docker_and_image
    update_check
    pre_run_hook
    run_container "$@"
}

# What every login shares: the directories in which Claude Code records things
# per project. projects/ holds each project's memory and its session
# transcripts, in one directory per project whose name is Claude's to work out
# (it follows the git repository, so that worktrees share), which is why the
# whole directory is shared and not one project's part of it. The other three
# are keyed by session, and go along so that a session resumed under another
# login still has its file checkpoints, its plan and what was pasted into it.
SHARED_DIRS="projects file-history plans paste-cache"

# Called by launcher_main once it knows the login profile. The config volume
# is the login, so --sandbox-profile picks a different one; the volume holding
# the claude binary has no account in it and is shared by every profile.
#
# STORE_VOL is where the shared directories live: in the default login's
# volume, because that is where they already are. Nothing has to be moved, and
# someone who never names a profile is not affected at all.
set_volumes() {
    CONFIG_VOL=$(config_volume_name)
    STORE_VOL="claude-config-$(sandbox_user)"
    LOCAL_VOL="claude-local-$(sandbox_user)"
    VOLUMES=("$CONFIG_VOL" "$LOCAL_VOL")
    MOUNT_ARGS=(
        -v "$CONFIG_VOL:/home/agent/.claude"
        -v "$LOCAL_VOL:/home/agent/.local"
    )
}

# A profile's session gets each shared directory mounted over its own, out of
# the default login's volume. One directory at a time and never the volume
# itself: that would put the default login's credentials inside the session of
# another account.
#
# Docker refuses to mount a directory that is not there, and it is not there
# until Claude Code has had a reason to make it: none of them on a default
# login that has never been run, plans/ on one that has never planned. So
# they are made first, by the agent user in a container of its own, and on
# every launch, because nothing cheaper can say whether they still exist. The
# tmux pane skips it: the launch that created the pane has just done it.
agent_profile_prepare() {
    local dir out api
    if ! docker_has_subpath; then
        api=$(docker_api_version)
        lwarn "--sandbox-profile: a Claude Code login shares its project memory with your other"
        lwarn "  logins, by mounting one directory of a volume. That needs Docker Engine 26"
        lwarn "  (API $DOCKER_SUBPATH_API) or later, and this docker speaks API ${api:-unknown}."
        ldie "  upgrade docker to use a profile; the default login works as it is"
    fi
    if ! docker volume inspect "$STORE_VOL" >/dev/null 2>&1; then
        docker volume create "$STORE_VOL" >/dev/null \
            || ldie "could not create the docker volume $STORE_VOL"
    fi
    if [ -z "${SANDBOX_IN_TMUX:-}" ]; then
        if ! out=$(docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
                -v "$STORE_VOL:/home/agent/.claude" "$IMAGE" \
                sh -c "cd /home/agent/.claude && mkdir -p $SHARED_DIRS" 2>&1); then
            [ -z "$out" ] || printf '%s\n' "$out" >&2
            ldie "could not prepare the shared project store in $STORE_VOL (see $LAUNCHER_NAME --sandbox-doctor)"
        fi
    fi
    for dir in $SHARED_DIRS; do
        MOUNT_ARGS+=(--mount "type=volume,src=$STORE_VOL,dst=/home/agent/.claude/$dir,volume-subpath=$dir")
    done
}

# The binary volume is mounted too, or the entrypoint would find no claude in
# it and install one before answering.
profile_login_status() {
    docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
        -v "$1:/home/agent/.claude" -v "$LOCAL_VOL:/home/agent/.local" \
        "$IMAGE" claude auth status --text 2>&1
}

launcher_main "$@"
__SANDBOX_ASSET_EOF__
}
ASSET_LAUNCHER=$(__asset_ASSET_LAUNCHER)

print_next_steps() {
    say ""
    say "${C_BOLD}Next steps${C_RESET}"
    print_path_step
    say "  1. Log in once — the token persists in claude-config-$(sandbox_user):"
    say "       cd ~/some-project && claude-sandbox"
    say "     On a headless server, open the printed URL in a browser anywhere,"
    say "     sign in, and paste the code back at the prompt."
    say ""
    say "  2. Accept the bypass-permissions dialog once, interactively:"
    say "       claude-sandbox --dangerously-skip-permissions"
    say ""
    say "  3. Daily use, from any project directory:"
    say "       claude-sandbox --dangerously-skip-permissions"
    say "       claude-sandbox --sandbox-tmux --dangerously-skip-permissions   # survives SSH drops"
    say ""
    say "  claude-sandbox --sandbox-help    for the sandbox-specific flags"
    say "  $REPO_URL"
}

main "$@"
