#!/usr/bin/env bats
# The upgrade every existing user makes: v1.8.1 installed and used, then this
# tree's installer run over it. Against a real Docker daemon, with v1.8.1's
# own installers (tests/fixtures/v1.8.1, byte for byte as released), so the
# image, the launcher, the manifest and the volumes are the ones a user has.
#
# What it is for: a change to the image's layout must not cost anyone their
# login, their memory, or a download at the next launch. Docker gives a new
# volume the contents and the ownership of the directory it is mounted on, and
# never touches a volume that already holds something, so both directions are
# checked: old volumes under the new image, and what the new image would hand
# a new volume.
#
# Unlike real-docker.bats this runs the launchers' own sessions. A session is
# `docker run -it`, which wants a terminal, and script(1) lends it one.
#
# Namespaced with a throwaway user, like real-docker.bats, and a different one:
# the two files never see each other's images or volumes.

# These name a real install wherever HOME is: whoever runs this may have them.
unset SANDBOX_STATE_DIR BIN_DIR SRC_DIR

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
OLD="$REPO_ROOT/tests/fixtures/v1.8.1"

setup_file() {
    if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
        skip "no reachable docker daemon"
    fi
    export UP_USER="e2eup$$"
    export UP_HOME="$BATS_FILE_TMPDIR/home"
    export UP_FACTS="$BATS_FILE_TMPDIR/facts"
    export UP_PROJECT="$BATS_FILE_TMPDIR/some project"
    mkdir -p "$UP_HOME" "$UP_FACTS" "$UP_PROJECT"
}

teardown_file() {
    command -v docker >/dev/null 2>&1 || return 0
    docker info >/dev/null 2>&1 || return 0
    local name
    for name in claude-sandbox codex-sandbox; do
        docker image rm -f "$name-$UP_USER" >/dev/null 2>&1 || true
    done
    for name in claude-config claude-local codex-config claude-profile-work claude-up-legacy; do
        docker volume rm -f "$name-$UP_USER" >/dev/null 2>&1 || true
    done
}

setup() {
    command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || skip "no reachable docker daemon"
    export HOME="$UP_HOME"
    export SANDBOX_FAKE_USER="$UP_USER"
    export XDG_DATA_HOME="$UP_HOME/.local/share"
    export XDG_CACHE_HOME="$UP_HOME/.cache"
    export SANDBOX_NO_UPDATE_CHECK=1
    export NO_COLOR=1
    # The launchers run here, and read the host's git identity. Nothing of
    # the developer's belongs in a container this suite starts.
    export XDG_CONFIG_HOME="$UP_HOME/.config"
    export GIT_CONFIG_GLOBAL="$UP_HOME/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1
    # And nothing the developer has exported decides what a session gets. The
    # GPU is left out: it is not what is being upgraded, and probing for one
    # costs a container start per launch on a machine that has it.
    unset SANDBOX_PROFILE SANDBOX_GIT SANDBOX_NO_GIT SANDBOX_DOCKER SANDBOX_APPTAINER
    unset SANDBOX_WORKDIR SANDBOX_GPU SANDBOX_STATE_DIR CODEX_SANDBOX_SRC
    export SANDBOX_NO_GPU=1
    CLAUDE_IMAGE="claude-sandbox-$UP_USER"
    CODEX_IMAGE="codex-sandbox-$UP_USER"
    HARDEN=(--cap-drop=ALL --security-opt=no-new-privileges)
}

file_sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

fail_with() { printf '%s\n' "$1" >&2; printf -- '--- output ---\n%s\n' "${output:-<none>}" >&2; return 1; }
assert_success() { [ "$status" -eq 0 ] || fail_with "expected success, got $status"; }
assert_output_contains() { case "$output" in *"$1"*) return 0 ;; *) fail_with "expected output to contain: $1" ;; esac; }
refute_output_contains() { case "$output" in *"$1"*) fail_with "expected output NOT to contain: $1" ;; *) return 0 ;; esac; }

# Run a command with a terminal for its stdin and stdout. Lines come back
# ending in a carriage return, so compare by substring.
in_pty() {
    command -v script >/dev/null 2>&1 || { echo "script(1) is needed to give a session a terminal" >&2; return 127; }
    if script --version 2>/dev/null | grep -q util-linux; then
        script -qec "$(printf '%q ' "$@")" /dev/null
    else
        script -q /dev/null "$@"
    fi
}

# The launcher this tree's installer carries, without installing anything:
# the installer writes it before it builds, so after a build that failed, it
# is what runs against the image that is still there.
new_launcher() {
    local agent=$1 out="$BATS_FILE_TMPDIR/new-$1-sandbox"
    if [ ! -s "$out" ]; then
        sed -n '/^__asset_ASSET_LAUNCHER() {$/,/^__SANDBOX_ASSET_EOF__$/p' \
            "$REPO_ROOT/install/$agent.sh" | sed '1,2d;$d' > "$out"
        [ -s "$out" ] || return 1
    fi
    printf '%s' "$out"
}

image_label() { docker image inspect -f "{{index .Config.Labels \"$2\"}}" "$1"; }

# Who owns each directory a volume is mounted on, and how it is moded. A new
# volume takes exactly this, so a change here is a login nobody can save.
mount_point_facts() {
    local image=$1; shift
    docker run --rm "$image" stat -c '%n %u:%g %a' "$@"
}
CLAUDE_MOUNT_POINTS=(/workspace /home/agent /home/agent/.claude /home/agent/.local
    /home/agent/.local/bin /home/agent/.local/share /home/agent/.cargo)
CODEX_MOUNT_POINTS=(/workspace /home/agent /home/agent/.codex /home/agent/.cargo)

# Where a volume's Claude Code really is, and its version. One line, so that
# the portability check sees the GNU-only readlink runs in a container.
claude_in_volume() {
    docker run --rm -v "$1:/home/agent/.local" "$CLAUDE_IMAGE" sh -c 'readlink -f "$(command -v claude)"; claude --version'
}

# The four --mount arguments a profile's session gets, one argument per line.
store_mounts() {
    local dir
    for dir in projects file-history plans paste-cache; do
        printf -- '--mount\ntype=volume,src=%s,dst=/home/agent/.claude/%s,volume-subpath=%s\n' "$1" "$dir" "$dir"
    done
}

# --- Claude Code -----------------------------------------------------------

@test "upgrade: v1.8.1's installer sets Claude Code up as its users have it" {
    run bash "$OLD/claude.sh" --no-path-edit
    assert_success
    [ "$(image_label "$CLAUDE_IMAGE" sandbox.installer_version)" = 1.8.1 ] \
        || fail_with "the fixture did not build a v1.8.1 image"
    grep -qx 'installer_version=1.8.1' "$XDG_DATA_HOME/agent-sandbox/claude.manifest"
    mount_point_facts "$CLAUDE_IMAGE" "${CLAUDE_MOUNT_POINTS[@]}" > "$UP_FACTS/claude.owners"
}

@test "upgrade: a v1.8.1 session runs, and leaves its state in the volumes" {
    cd "$UP_PROJECT"
    run in_pty "$HOME/.local/bin/claude-sandbox" --version
    assert_success
    assert_output_contains "Claude Code"
    # Nobody logs in. What a session writes is stood in for: settings, and a
    # project's memory. Run as the launcher runs it, volumes and hardening.
    run docker run --rm "${HARDEN[@]}" \
        -v "claude-config-$UP_USER:/home/agent/.claude" -v "claude-local-$UP_USER:/home/agent/.local" \
        "$CLAUDE_IMAGE" sh -c '
            mkdir -p ~/.claude/projects/-srv-repo/memory &&
            echo "- learned under 1.8.1" > ~/.claude/projects/-srv-repo/memory/MEMORY.md &&
            echo "{}" > ~/.claude/settings.json'
    assert_success
    claude_in_volume "claude-local-$UP_USER" > "$UP_FACTS/claude.binary"
    grep -q '^/home/agent/.local/share/claude/versions/' "$UP_FACTS/claude.binary" \
        || fail_with "v1.8.1 did not run Claude Code from its volume; the fixture is not what it should be"
}

@test "upgrade: a second login is made under v1.8.1" {
    cd "$UP_PROJECT"
    run in_pty "$HOME/.local/bin/claude-sandbox" --sandbox-profile work --version
    assert_success
    assert_output_contains "profile work is new"
    assert_output_contains "Claude Code"
    docker volume inspect "claude-profile-work-$UP_USER" >/dev/null
}

# Until v1.3.2 the image installed Claude Code with npm, and a claude-local
# volume from then has none in it. Every release since has moved it in at the
# first launch, from the seed in the image, whose path this work changes.
@test "upgrade: v1.8.1's entrypoint moves Claude Code into a volume that has none" {
    local vol="claude-up-legacy-$UP_USER"
    docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" \
        sh -c 'rm -rf ~/.local/bin/claude ~/.local/share/claude && touch ~/.local/bin/uv'
    run docker run --rm "${HARDEN[@]}" -v "claude-config-$UP_USER:/home/agent/.claude" \
        -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" claude --version
    assert_success
    assert_output_contains "sandbox: done"
}

# The installer writes the launcher before it builds the image. When the
# build then fails, or --no-build skipped it, the new launcher runs against
# the image that is still there.
@test "upgrade: this tree's Claude launcher drives the v1.8.1 image" {
    local new
    new=$(new_launcher claude)
    cd "$UP_PROJECT"
    run bash "$new" --sandbox-doctor
    assert_success
    assert_output_contains "image built by      installer v1.8.1"
    run in_pty bash "$new" --version
    assert_success
    assert_output_contains "Claude Code"
    refute_output_contains "claude-local volume"
    run in_pty bash "$new" --sandbox-profile work --version
    assert_success
    assert_output_contains "profile work"
    refute_output_contains "is new"
    assert_output_contains "Claude Code"
    run bash "$new" --sandbox-list-profiles
    assert_success
    assert_output_contains "work           claude-profile-work-$UP_USER"
    assert_output_contains "not logged in"
}

@test "upgrade: this tree's installer upgrades Claude Code in place" {
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    # The Dockerfile on disk was v1.8.1's own, so nothing is backed up, and
    # the volumes were the agent's already, so nothing is repaired.
    refute_output_contains "was modified locally"
    refute_output_contains "repairing"
    [ "$(image_label "$CLAUDE_IMAGE" sandbox.dockerfile_sha)" = "$(file_sha "$HOME/claude-sandbox/Dockerfile")" ] \
        || fail_with "the image was not built from the Dockerfile now installed"
    cmp -s "$(new_launcher claude)" "$HOME/.local/bin/claude-sandbox" \
        || fail_with "the installed launcher is not this tree's"
}

@test "upgrade: an image whose system is old is built again on the newest base, and the one it replaces goes" {
    local was
    [ -n "$(image_label "$CLAUDE_IMAGE" sandbox.base_fetched)" ] || fail_with "the image does not say when its system was fetched"
    # The same image, said to be from 1970.
    printf 'FROM %s\n' "$CLAUDE_IMAGE" | docker build -q --label sandbox.base_fetched=1 -t "$CLAUDE_IMAGE" - >/dev/null
    was=$(docker image inspect -f '{{.Id}}' "$CLAUDE_IMAGE")
    run bash "$REPO_ROOT/install/claude.sh"
    assert_success
    assert_output_contains "for a newer system"
    [ "$(image_label "$CLAUDE_IMAGE" sandbox.base_fetched)" -gt 1700000000 ] || fail_with "not fetched again"
    ! docker image inspect "$was" >/dev/null 2>&1 || fail_with "the image that was replaced is still there"
    run bash "$REPO_ROOT/install/claude.sh"
    assert_success
    assert_output_contains "is up to date"
}

@test "upgrade: the Claude image's mount points are owned as v1.8.1's were" {
    run mount_point_facts "$CLAUDE_IMAGE" "${CLAUDE_MOUNT_POINTS[@]}"
    assert_success
    [ "$output" = "$(cat "$UP_FACTS/claude.owners")" ] \
        || fail_with "ownership changed; v1.8.1 had: $(cat "$UP_FACTS/claude.owners")"
}

@test "upgrade: a session on v1.8.1's volumes starts Claude Code from the volume, with no download" {
    cd "$UP_PROJECT"
    run in_pty "$HOME/.local/bin/claude-sandbox" --version
    assert_success
    assert_output_contains "Claude Code"
    refute_output_contains "claude-local volume"
    # The same file at the same version as before the upgrade: it is the
    # volume's Claude Code that ran, not the newer one built into the image.
    run claude_in_volume "claude-local-$UP_USER"
    assert_success
    [ "$output" = "$(cat "$UP_FACTS/claude.binary")" ] \
        || fail_with "not the volume's Claude Code; before the upgrade: $(cat "$UP_FACTS/claude.binary")"
}

@test "upgrade: a session starts with no terminal: from a pipe, with no input, and into a file" {
    # docker refuses `-t` there, and v1.8.1 to v1.10.0 always asked for it.
    cd "$UP_PROJECT"
    run bash -c "printf 'a question\n' | bash '$HOME/.local/bin/claude-sandbox' --version 2>&1"
    assert_success
    assert_output_contains "Claude Code"
    run bash -c "bash '$HOME/.local/bin/claude-sandbox' --version < /dev/null 2>/dev/null"
    assert_success
    assert_output_contains "Claude Code"
    case "$output" in *$'\r'*) fail_with "a carriage return in the output" ;; esac
    # At a terminal, into a file: no terminal in front of the file either.
    in_pty bash -c "bash '$HOME/.local/bin/claude-sandbox' --version > '$BATS_TEST_TMPDIR/out' 2>/dev/null"
    grep -q "Claude Code" "$BATS_TEST_TMPDIR/out" || fail_with "nothing in the file: $(cat "$BATS_TEST_TMPDIR/out")"
    ! grep -q $'\r' "$BATS_TEST_TMPDIR/out" || fail_with "a carriage return in the file"
}

@test "upgrade: the config volume keeps what v1.8.1 left, and is still the agent's to write" {
    run docker run --rm "${HARDEN[@]}" \
        -v "claude-config-$UP_USER:/home/agent/.claude" -v "claude-local-$UP_USER:/home/agent/.local" \
        "$CLAUDE_IMAGE" sh -c '
            cat ~/.claude/projects/-srv-repo/memory/MEMORY.md ~/.claude/settings.json &&
            test -O ~/.claude && test -O ~/.claude/settings.json &&
            echo "- learned after the upgrade" >> ~/.claude/projects/-srv-repo/memory/MEMORY.md &&
            echo token > ~/.claude/.credentials.json && echo writable'
    assert_success
    assert_output_contains "- learned under 1.8.1"
    assert_output_contains "writable"
    run docker run --rm --user 0:0 -v "claude-config-$UP_USER:/v" "$CLAUDE_IMAGE" stat -c %u /v /v/.credentials.json
    [ "$output" = "$(id -u)
$(id -u)" ] || fail_with "the config volume is not the host user's"
}

@test "upgrade: the login made under v1.8.1 is still there, and still shares the project store" {
    cd "$UP_PROJECT"
    run in_pty "$HOME/.local/bin/claude-sandbox" --sandbox-profile work --version
    assert_success
    assert_output_contains "profile work"
    refute_output_contains "is new"
    assert_output_contains "Claude Code"
    # What the launcher mounts for that session, and what it is for: memory
    # the default login recorded, readable and writable from the profile.
    local mounts=() line
    while IFS= read -r line; do mounts+=("$line"); done < <(store_mounts "claude-config-$UP_USER")
    run docker run --rm "${HARDEN[@]}" -v "claude-profile-work-$UP_USER:/home/agent/.claude" \
        "${mounts[@]}" "$CLAUDE_IMAGE" sh -c '
            cat ~/.claude/projects/-srv-repo/memory/MEMORY.md &&
            echo "- learned under work" >> ~/.claude/projects/-srv-repo/memory/MEMORY.md &&
            test ! -e ~/.claude/.credentials.json && echo isolated'
    assert_success
    assert_output_contains "- learned under 1.8.1"
    assert_output_contains "- learned after the upgrade"
    assert_output_contains "isolated"
}

@test "upgrade: a volume v1.8.1's entrypoint installed into is not installed into again" {
    local vol="claude-up-legacy-$UP_USER"
    run docker run --rm "${HARDEN[@]}" -v "claude-config-$UP_USER:/home/agent/.claude" \
        -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" claude --version
    assert_success
    assert_output_contains "Claude Code"
    refute_output_contains "claude-local volume"
    run claude_in_volume "$vol"
    assert_success
    assert_output_contains "/home/agent/.local/share/claude/versions/"
    run docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" ls /home/agent/.local/bin
    assert_output_contains "uv"
}

# --- Codex -----------------------------------------------------------------

@test "upgrade: v1.8.1's installer sets Codex up as its users have it" {
    run bash "$OLD/codex.sh" --no-path-edit
    assert_success
    [ "$(image_label "$CODEX_IMAGE" sandbox.installer_version)" = 1.8.1 ] \
        || fail_with "the fixture did not build a v1.8.1 image"
    mount_point_facts "$CODEX_IMAGE" "${CODEX_MOUNT_POINTS[@]}" > "$UP_FACTS/codex.owners"
    cd "$UP_PROJECT"
    run in_pty "$HOME/.local/bin/codex-sandbox" --version
    assert_success
    assert_output_contains "codex"
    # A session's state, stood in for as above. Codex keeps a login and its
    # session database in this one volume.
    run docker run --rm "${HARDEN[@]}" -v "codex-config-$UP_USER:/home/agent/.codex" "$CODEX_IMAGE" \
        sh -c 'echo "state from 1.8.1" > ~/.codex/marker && cat ~/.codex/config.toml'
    assert_success
    assert_output_contains 'approval_policy = "never"'
}

@test "upgrade: this tree's Codex launcher drives the v1.8.1 image" {
    local new
    new=$(new_launcher codex)
    cd "$UP_PROJECT"
    run bash "$new" --sandbox-doctor
    assert_success
    assert_output_contains "image built by      installer v1.8.1"
    run in_pty bash "$new" --version
    assert_success
    assert_output_contains "codex"
}

@test "upgrade: this tree's installer upgrades Codex in place" {
    run bash "$REPO_ROOT/install/codex.sh" --no-path-edit
    assert_success
    refute_output_contains "was modified locally"
    refute_output_contains "repairing"
    assert_output_contains "config.toml already present in the volume"
    [ "$(image_label "$CODEX_IMAGE" sandbox.dockerfile_sha)" = "$(file_sha "$HOME/codex-sandbox/Dockerfile")" ] \
        || fail_with "the image was not built from the Dockerfile now installed"
    cmp -s "$(new_launcher codex)" "$HOME/.local/bin/codex-sandbox" \
        || fail_with "the installed launcher is not this tree's"
}

@test "upgrade: --force keeps a copy of the settings in the Codex login" {
    local cfg
    docker run --rm --user 0:0 -v "codex-config-$UP_USER:/cfg" "$CODEX_IMAGE" \
        sh -c 'printf "model = \"mine\"\n" >> /cfg/config.toml'
    run bash "$REPO_ROOT/install/codex.sh" --force
    assert_success
    assert_output_contains "yours are saved beside them"
    cfg=$(docker run --rm -v "codex-config-$UP_USER:/cfg" "$CODEX_IMAGE" sh -c 'cat /cfg/config.toml.bak.*')
    case "$cfg" in *'model = "mine"'*) ;; *) fail_with "no copy of them: $cfg" ;; esac
    cfg=$(docker run --rm -v "codex-config-$UP_USER:/cfg" "$CODEX_IMAGE" cat /cfg/config.toml)
    case "$cfg" in *'model = "mine"'*) fail_with "they were not put back as shipped" ;; esac
}

@test "upgrade: the Codex image's mount points are owned as v1.8.1's were" {
    run mount_point_facts "$CODEX_IMAGE" "${CODEX_MOUNT_POINTS[@]}"
    assert_success
    [ "$output" = "$(cat "$UP_FACTS/codex.owners")" ] \
        || fail_with "ownership changed; v1.8.1 had: $(cat "$UP_FACTS/codex.owners")"
}

@test "upgrade: a Codex session runs on v1.8.1's volume, which keeps its state and stays writable" {
    cd "$UP_PROJECT"
    run in_pty "$HOME/.local/bin/codex-sandbox" --version
    assert_success
    assert_output_contains "codex"
    run docker run --rm "${HARDEN[@]}" -v "codex-config-$UP_USER:/home/agent/.codex" "$CODEX_IMAGE" \
        sh -c 'cat ~/.codex/marker ~/.codex/config.toml && test -O ~/.codex && test -O ~/.codex/config.toml &&
               echo more >> ~/.codex/marker && echo writable'
    assert_success
    assert_output_contains "state from 1.8.1"
    assert_output_contains 'approval_policy = "never"'
    assert_output_contains "writable"
    # Autonomy is read from the image as well as from the volume (v1.8.0).
    run docker run --rm "$CODEX_IMAGE" cat /etc/codex/config.toml
    assert_success
    assert_output_contains 'sandbox_mode = "danger-full-access"'
}
