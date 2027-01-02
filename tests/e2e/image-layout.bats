#!/usr/bin/env bats
# The layout of the two images, against a real Docker daemon: where the
# sandbox's own files are, that moving them cost nothing, and that the steps
# the Dockerfiles share with a second image format stand on their own.
#
# real-docker.bats checks what the images do, and passes unedited across the
# layout change; upgrade.bats checks that nothing a v1.8.1 user has is lost.
# This file is the rest: what is new, and what the change was for.
#
# Namespaced with its own throwaway user. With the same UID and the same
# Dockerfile, the builds here and in the other files share docker's cache.

# These name a real install wherever HOME is: whoever runs this may have them.
unset SANDBOX_STATE_DIR BIN_DIR SRC_DIR

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

setup_file() {
    if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
        skip "no reachable docker daemon"
    fi
    export IMG_USER="e2eimg$$"
    export IMG_HOME="$BATS_FILE_TMPDIR/home"
    mkdir -p "$IMG_HOME"
}

teardown_file() {
    command -v docker >/dev/null 2>&1 || return 0
    docker info >/dev/null 2>&1 || return 0
    local name
    for name in claude-sandbox codex-sandbox; do
        docker image rm -f "$name-$IMG_USER" "$name-$IMG_USER-bump" "$name-$IMG_USER-shared" >/dev/null 2>&1 || true
    done
    for name in claude-config claude-local codex-config claude-img-empty; do
        docker volume rm -f "$name-$IMG_USER" >/dev/null 2>&1 || true
    done
}

setup() {
    command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || skip "no reachable docker daemon"
    export HOME="$IMG_HOME"
    export SANDBOX_FAKE_USER="$IMG_USER"
    export XDG_DATA_HOME="$IMG_HOME/.local/share"
    export SANDBOX_NO_UPDATE_CHECK=1
    export NO_COLOR=1
    CLAUDE_IMAGE="claude-sandbox-$IMG_USER"
    CODEX_IMAGE="codex-sandbox-$IMG_USER"
    HARDEN=(--cap-drop=ALL --security-opt=no-new-privileges)
}

fail_with() { printf '%s\n' "$1" >&2; printf -- '--- output ---\n%s\n' "${output:-<none>}" >&2; return 1; }
assert_success() { [ "$status" -eq 0 ] || fail_with "expected success, got $status"; }
assert_output_contains() { case "$output" in *"$1"*) return 0 ;; *) fail_with "expected output to contain: $1" ;; esac; }

# A Dockerfile as the second image format will read it: without the blocks
# marked `# @docker-only:` (the marker, and the instructions up to the next
# blank line), and without USER and WORKDIR, which mean nothing where the
# session runs as whoever started it. The real translator is not written
# yet; this is the rule it will follow, and enough to build what is left.
shared_steps() {
    awk '/^[[:space:]]*$/ { skip = 0 }
         /^# @docker-only/ { skip = 1 }
         skip { next }
         $1 == "USER" || $1 == "WORKDIR" { next }
         { print }' "$1"
}

@test "layout: the installers build both images" {
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    run bash "$REPO_ROOT/install/codex.sh" --no-path-edit
    assert_success
}

@test "layout: the image holds one copy of Claude Code, under two names" {
    # 300 MB. The seed is a hard link to the copy in ~/.local, and stays one
    # only while nothing touches either in a later layer: a chmod or chown
    # there would quietly make it a second copy.
    run docker run --rm "$CLAUDE_IMAGE" sh -c 'v=$(readlink -f ~/.local/bin/claude); echo "$v"; [ /opt/agent-sandbox/claude-seed/claude -ef "$v" ] && echo one-file'
    assert_success
    assert_output_contains "/home/agent/.local/share/claude/versions/"
    assert_output_contains "one-file"
}

@test "layout: the entrypoint and the seed are outside the agent's home" {
    run docker image inspect -f '{{json .Config.Entrypoint}}' "$CLAUDE_IMAGE"
    [ "$output" = '["/opt/agent-sandbox/entrypoint"]' ] || fail_with "unexpected entrypoint"
    run docker run --rm "$CLAUDE_IMAGE" sh -c 'test -x /opt/agent-sandbox/entrypoint && test ! -w /opt/agent-sandbox/entrypoint &&
        test ! -e /home/agent/.claude-seed && test ! -e /opt/agent-sandbox/claude-home && echo in-place'
    assert_success
    assert_output_contains "in-place"
    # With nothing of the image's left in ~/.local, as on a volume from the
    # npm era, the seed is still there to run and to install from.
    # Something is left in it, because a volume that is empty again is
    # filled from the image again.
    local vol="claude-img-empty-$IMG_USER"
    docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" \
        sh -c 'rm -rf ~/.local/bin ~/.local/share ~/.local/state && touch ~/.local/not-empty'
    run docker run --rm "${HARDEN[@]}" -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" sh -c 'command -v claude; claude --version'
    assert_success
    assert_output_contains "/opt/agent-sandbox/claude-seed/claude"
    assert_output_contains "Claude Code"
}

@test "layout: the agent's npm prefix is set without an ~/.npmrc, and a tool installed there runs" {
    local image
    for image in "$CLAUDE_IMAGE" "$CODEX_IMAGE"; do
        # A package made on the spot, so that nothing is downloaded.
        run docker run --rm "${HARDEN[@]}" -w /tmp "$image" sh -c '
            set -e
            test ! -e ~/.npmrc
            npm prefix -g
            mkdir p && cd p
            printf "{\"name\":\"hello-e2e\",\"version\":\"1.0.0\",\"bin\":{\"hello-e2e\":\"h.js\"}}" > package.json
            printf "#!/usr/bin/env node\nconsole.log(\"hello from the prefix\")\n" > h.js && chmod +x h.js
            npm install -g . >/dev/null 2>&1
            command -v hello-e2e && hello-e2e'
        assert_success
        assert_output_contains "/home/agent/.npm-global"
        assert_output_contains "/home/agent/.npm-global/bin/hello-e2e"
        assert_output_contains "hello from the prefix"
    done
}

@test "layout: Codex runs from the sandbox's own directory, which the agent cannot change" {
    run docker run --rm "${HARDEN[@]}" "$CODEX_IMAGE" sh -c 'command -v codex && codex --version &&
        test ! -w /opt/agent-sandbox/codex && test ! -w /opt/agent-sandbox/codex/bin/codex &&
        test ! -e /home/agent/.npm-global/bin/codex && echo read-only'
    assert_success
    assert_output_contains "/opt/agent-sandbox/codex/bin/codex"
    assert_output_contains "codex-cli"
    assert_output_contains "read-only"
}

# The launcher rebuilds the Codex image for every Codex release, several
# times a week. Until v1.8.1 that rebuilt every layer from the first apt-get
# on, because the version was declared at the top of the Dockerfile.
@test "layout: a Codex release rebuilds one layer, built as the launcher builds it" {
    local before after n same
    before=$(docker image inspect -f '{{range .RootFS.Layers}}{{println .}}{{end}}' "$CODEX_IMAGE")
    # Any release other than the one in the image; this one will always exist.
    # On the images it was built on, as the launcher does: the machine may have a
    # node:24-slim of its own, which is another.
    # shellcheck disable=SC1091
    source "$REPO_ROOT/src/lib/shared.sh"
    base_args "$(docker image inspect -f '{{index .Config.Labels "sandbox.base_images"}}' "$CODEX_IMAGE")"
    [ "${#BASE_ARGS[@]}" -eq 4 ] || fail_with "the image does not say what it was built on"
    run docker build -q "${BASE_ARGS[@]}" --build-arg CODEX_VERSION=0.178.0 \
        --build-arg "UID=$(id -u)" --build-arg "GID=$(id -g)" \
        -t "$CODEX_IMAGE-bump" "$HOME/codex-sandbox"
    assert_success
    after=$(docker image inspect -f '{{range .RootFS.Layers}}{{println .}}{{end}}' "$CODEX_IMAGE-bump")
    n=$(printf '%s\n' "$before" | grep -c .)
    [ "$n" -gt 3 ] || fail_with "could not read the image's layers"
    [ "$(printf '%s\n' "$after" | grep -c .)" -eq "$n" ] || fail_with "the rebuild has a different number of layers"
    same=$(printf '%s\n' "$before" | head -n $((n - 1)))
    [ "$(printf '%s\n' "$after" | head -n $((n - 1)))" = "$same" ] \
        || fail_with "a layer below the Codex install was rebuilt"
    [ "$(printf '%s\n' "$after" | tail -n 1)" != "$(printf '%s\n' "$before" | tail -n 1)" ] \
        || fail_with "the Codex layer did not change; the build argument is not reaching it"
    run docker run --rm "$CODEX_IMAGE-bump" codex --version
    assert_success
    assert_output_contains "0.178.0"
}

# What the layout change is for. Built without its Docker-only steps, each
# Dockerfile must still give an image that works: as root throughout, with no
# agent user, the way a second image format builds. Docker stands in for that
# format's builder here, which shows the steps, not the format.
@test "layout: Claude's shared steps build a working image without the Docker-only ones" {
    local ctx="$BATS_TEST_TMPDIR/claude-shared" image="$CLAUDE_IMAGE-shared"
    mkdir -p "$ctx"
    shared_steps "$HOME/claude-sandbox/Dockerfile" > "$ctx/Dockerfile"
    ! grep -v '^#' "$ctx/Dockerfile" | grep -q -e '^COPY' -e 'ARG UID' -e 'agent:agent' \
        || fail_with "a Docker-only step survived"
    run docker build -q -t "$image" "$ctx"
    assert_success
    # The seed was made by the shared step, and its scratch home is gone.
    run docker run --rm --user 0:0 --entrypoint sh "$image" -c '
        ! id agent >/dev/null 2>&1 && test ! -e /usr/local/bin/docker &&
        test -x /opt/agent-sandbox/entrypoint && test ! -e /opt/agent-sandbox/claude-home &&
        test ! -e /home/agent/.local && /opt/agent-sandbox/claude-seed/claude --version'
    assert_success
    assert_output_contains "Claude Code"
    # A session of that format: some UID the image has never heard of, and a
    # home that starts empty. The entrypoint installs Claude Code into it
    # from the seed, and runs.
    run docker run --rm "${HARDEN[@]}" --user 54321:54321 -e HOME=/tmp/home --entrypoint sh "$image" -c '
        mkdir -p "$HOME" && /opt/agent-sandbox/entrypoint claude --version && test -x "$HOME/.local/bin/claude" && echo installed'
    assert_success
    assert_output_contains "sandbox: done"
    assert_output_contains "Claude Code"
    assert_output_contains "installed"
}

@test "layout: Codex's shared steps build an image that is everything but Codex" {
    local ctx="$BATS_TEST_TMPDIR/codex-shared" image="$CODEX_IMAGE-shared"
    mkdir -p "$ctx"
    shared_steps "$HOME/codex-sandbox/Dockerfile" > "$ctx/Dockerfile"
    ! grep -v '^#' "$ctx/Dockerfile" | grep -q -e '^COPY' -e 'ARG UID' -e 'CODEX_VERSION' -e '@openai/codex' \
        || fail_with "a Docker-only step survived"
    run docker build -q -t "$image" "$ctx"
    assert_success
    # Codex itself comes from outside that image. What Codex reads its
    # autonomy from, and the toolchains, must be in it.
    run docker run --rm "${HARDEN[@]}" --user 54321:54321 "$image" sh -c '
        cat /etc/codex/config.toml && node --version && cargo --version && test ! -e /opt/agent-sandbox/codex && echo no-codex
        echo "prefix=$NPM_CONFIG_PREFIX"; echo "path=$PATH"'
    assert_success
    assert_output_contains 'approval_policy = "never"'
    assert_output_contains "no-codex"
    assert_output_contains "prefix=/home/agent/.npm-global"
    assert_output_contains "path=/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:"
}
