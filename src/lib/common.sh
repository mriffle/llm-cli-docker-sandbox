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

# @include lib/shared.sh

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

# @embed assets/seccomp-apptainer-amd64.json AS ASSET_SECCOMP_AMD64
# @embed assets/seccomp-apptainer-arm64.json AS ASSET_SECCOMP_ARM64
# @embed assets/seccomp-apptainer-nested-amd64.json AS ASSET_SECCOMP_NESTED_AMD64
# @embed assets/seccomp-apptainer-nested-arm64.json AS ASSET_SECCOMP_NESTED_ARM64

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
        # By the launcher's own rule, which knows the root and a directory
        # that has two names. Written out here it was `"${1%/}"/*`, which
        # bash from 4.2 on does not match when $1 is `/`: the one directory
        # everything is in was the one this did not know.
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
remove_through() {
    local path=$1 target
    ! link_unread "$path" || return 1
    target=$(led_to "$path")
    if [ -n "$target" ]; then
        ! no_login_dir "$target" || return 1
        # Files a session made read-only must not stop this.
        chmod -R u+rwX "$target" 2>/dev/null || true
        rm -rf "${target:?}" 2>/dev/null || true
        [ ! -e "$target" ] || return 1
        rm -f "$path" 2>/dev/null || true
    else
        chmod -R u+rwX "$path" 2>/dev/null || true
        rm -rf "${path:?}" 2>/dev/null || true
    fi
    [ ! -e "$path" ] && [ ! -L "$path" ]
}

# What a purge is about to delete: names of volumes, and of directories under
# apptainer_state_dir.
PURGE_VOLS=''
PURGE_DIRS=''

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
    local dir state led other
    state=$(apptainer_state_dir)
    for dir in $PURGE_DIRS; do
        led=$(led_to "$state/$dir")
        other=''
        [ -z "$led" ] || other=$(kept_beside "$state" "$led" "$dir") || other=''
        if link_unread "$state/$dir"; then
            warn_more "    $state/$dir, a link that cannot be followed from here, which is left as it is"
        elif [ -n "$led" ] && no_login_dir "$led"; then
            warn_more "    $state/$dir, a link to $led, which is no login and is left as it is"
        elif [ -n "$other" ]; then
            warn_more "    $state/$dir, a link to $led, which is left as it is: $other is kept in the same place"
        elif [ -n "$led" ]; then
            warn_more "    $state/$dir, a link to $led, which is deleted with it"
        else
            warn_more "    $state/$dir"
        fi
    done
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
        if remove_through "$state/$dir"; then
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
