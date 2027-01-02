# --- shared launcher machinery (generated; see @@REPO_URL@@) ----------------
SANDBOX_VERSION="@@VERSION@@"
RAW_BASE="@@RAW_BASE@@"
REPO_URL="@@REPO_URL@@"

have() { command -v "$1" >/dev/null 2>&1; }
ldie() { printf 'sandbox: %s\n' "$*" >&2; exit 1; }
lwarn() { printf 'sandbox: %s\n' "$*" >&2; }

# @include lib/shared.sh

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
# @include assets/seccomp-nested.json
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

# @include assets/launcher-apptainer.sh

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
