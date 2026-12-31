#!/usr/bin/env bats
# End-to-end against a real Docker daemon. Builds real images, so it is slow;
# tools/test.sh skips this tier when no daemon is reachable.
#
# Everything is namespaced with a throwaway user so it can never collide with
# (or clean up) the images and volumes of whoever is running it.

# These name a real install wherever HOME is: whoever runs this may have them.
unset SANDBOX_STATE_DIR BIN_DIR SRC_DIR

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

setup_file() {
    if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
        skip "no reachable docker daemon"
    fi
    export E2E_USER="e2e$$"
    export E2E_HOME="${BATS_FILE_TMPDIR:-/tmp}/e2e-home"
    mkdir -p "$E2E_HOME"
}

teardown_file() {
    command -v docker >/dev/null 2>&1 || return 0
    docker info >/dev/null 2>&1 || return 0
    for agent in claude codex; do
        docker image rm -f "$agent-sandbox-$E2E_USER" >/dev/null 2>&1 || true
    done
    for vol in claude-config claude-local codex-config claude-e2e-fresh claude-e2e-legacy \
        claude-profile-work claude-profile-personal codex-profile-work \
        claude-e2e-store claude-profile-temp codex-profile-temp; do
        docker volume rm -f "$vol-$E2E_USER" >/dev/null 2>&1 || true
    done
    rm -rf "$E2E_HOME"
}

setup() {
    command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || skip "no reachable docker daemon"
    export HOME="$E2E_HOME"
    export SANDBOX_FAKE_USER="$E2E_USER"
    export XDG_DATA_HOME="$E2E_HOME/.local/share"
    export SANDBOX_NO_UPDATE_CHECK=1
    export NO_COLOR=1
    CLAUDE_IMAGE="claude-sandbox-$E2E_USER"
    CODEX_IMAGE="codex-sandbox-$E2E_USER"
}

file_sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

fail_with() { printf '%s\n' "$1" >&2; printf -- '--- output ---\n%s\n' "${output:-<none>}" >&2; return 1; }
assert_success() { [ "$status" -eq 0 ] || fail_with "expected success, got $status"; }
assert_output_contains() { case "$output" in *"$1"*) return 0 ;; *) fail_with "expected output to contain: $1" ;; esac; }

@test "e2e: the Claude installer builds a real image" {
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    docker image inspect "$CLAUDE_IMAGE" >/dev/null
    [ -f "$HOME/claude-sandbox/Dockerfile" ]
    [ -x "$HOME/.local/bin/claude-sandbox" ]
}

@test "e2e: the image's agent user has the host UID — the bug this repo kept hitting" {
    run docker run --rm "$CLAUDE_IMAGE" id -u
    assert_success
    [ "$output" = "$(id -u)" ]
    run docker run --rm "$CLAUDE_IMAGE" id -g
    [ "$output" = "$(id -g)" ]
}

@test "e2e: the freshness labels are on the image" {
    run docker image inspect -f '{{index .Config.Labels "sandbox.agent_uid"}}' "$CLAUDE_IMAGE"
    [ "$output" = "$(id -u)" ]
    run docker image inspect -f '{{index .Config.Labels "sandbox.dockerfile_sha"}}' "$CLAUDE_IMAGE"
    [ "$output" = "$(file_sha "$HOME/claude-sandbox/Dockerfile")" ]
}

@test "e2e: the project is mounted at its host path, and is writable there" {
    # The mount the launchers actually use. The container's cwd being the
    # host's path is the whole point: Claude Code keys its memory and session
    # transcripts on it, and Codex records it in every rollout, so a fixed
    # /workspace made every project on the machine one project. The space in
    # the directory name is deliberate — it has to survive as one argument.
    local proj="$BATS_TEST_TMPDIR/some project"
    mkdir -p "$proj"
    run docker run --rm -v "$proj:$proj" -w "$proj" --cap-drop=ALL \
        --security-opt=no-new-privileges "$CLAUDE_IMAGE" \
        sh -c 'pwd; echo written-by-agent > proof.txt'
    assert_success
    assert_output_contains "$proj"
    [ "$(cat "$proj/proof.txt")" = "written-by-agent" ]
    [ -O "$proj/proof.txt" ]
}

# Zombies left behind by a container whose PID 1 never reaps. `sleep` stands
# in for the agent: like Claude Code and node it never waits on children it did
# not spawn, and the entrypoint execs it into PID 1 exactly as it does the
# agent. Each `docker exec` orphans a short sleep, which the kernel hands to
# PID 1 when its subshell exits.
zombies_left() {
    local name="sandbox-e2e-init-$E2E_USER-$1" k n; shift
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker run -d --name "$name" "$@" --cap-drop=ALL \
        --security-opt=no-new-privileges "$CLAUDE_IMAGE" sleep 60 >/dev/null || return 1
    for k in 1 2 3; do docker exec "$name" sh -c '(sleep 0.2 &); exit 0'; done
    sleep 2
    n=$(docker exec "$name" sh -c 'grep -l "^State:[[:space:]]*Z" /proc/[0-9]*/status 2>/dev/null | wc -l')
    docker rm -f "$name" >/dev/null 2>&1 || true
    printf '%s' "$n" | tr -d ' '
}

@test "e2e: --init reaps processes orphaned inside the container" {
    local without with
    # The control: with no init, the orphans stay zombies. If this ever stops
    # holding, the assertion below proves nothing.
    without=$(zombies_left noinit)
    [ "$without" -ge 1 ] || fail_with "control: expected zombies without --init, got '$without'"
    with=$(zombies_left init --init)
    [ "$with" = 0 ] || fail_with "expected no zombies with --init, got '$with'"
}

@test "e2e: under --init the entrypoint still runs the agent" {
    # docker-init at PID 1, the image's entrypoint and then claude beneath it.
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" sh -c 'cat /proc/1/comm; claude --version'
    assert_success
    assert_output_contains "docker-init"
    assert_output_contains "Claude Code"
}

@test "e2e: two projects mounted this way have two different cwds" {
    local a="$BATS_TEST_TMPDIR/alpha" b="$BATS_TEST_TMPDIR/beta" out_a out_b
    mkdir -p "$a" "$b"
    out_a=$(docker run --rm -v "$a:$a" -w "$a" "$CLAUDE_IMAGE" pwd)
    out_b=$(docker run --rm -v "$b:$b" -w "$b" "$CLAUDE_IMAGE" pwd)
    [ "$out_a" = "$a" ] || fail_with "expected cwd $a, got $out_a"
    [ "$out_b" = "$b" ] || fail_with "expected cwd $b, got $out_b"
    [ "$out_a" != "$out_b" ] || fail_with "both projects reported the same cwd"
}

@test "e2e: claude actually runs inside the image" {
    run docker run --rm "$CLAUDE_IMAGE" claude --version
    assert_success
    assert_output_contains "."
}

# Self-updates only survive the session when claude runs from ~/.local, the
# claude-local volume. Until v1.3.2 it was an npm install in the image layer,
# whose updates were discarded at every exit.
@test "e2e: a new claude-local volume gets Claude Code from the image, with no download" {
    local vol="claude-e2e-fresh-$E2E_USER"
    run docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" sh -c 'readlink -f "$(command -v claude)"'
    assert_success
    case "$output" in /home/agent/.local/share/claude/versions/*) ;;
        *) fail_with "claude does not run from the volume" ;; esac
    run docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" claude --version
    assert_success
    case "$output" in *"claude-local volume"*) fail_with "a new volume should need no install" ;; esac
}

@test "e2e: the entrypoint leaves every command but claude alone" {
    # An npm-era volume: tools in it, but no Claude Code. docker_socket_gid and
    # volume_owner_uid run stat and sh in this image, and must not trigger the
    # one-time install (or its output).
    local vol="claude-e2e-legacy-$E2E_USER"
    docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" \
        sh -c 'rm -rf ~/.local/bin/claude ~/.local/share/claude && touch ~/.local/bin/uv'
    run docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" sh -c 'test ! -e ~/.local/bin/claude && echo untouched'
    assert_success
    [ "$output" = "untouched" ] || fail_with "expected only 'untouched'"
}

@test "e2e: an npm-era claude-local volume gets Claude Code installed into it, once" {
    local vol="claude-e2e-legacy-$E2E_USER"
    run docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" claude --version
    assert_success
    assert_output_contains "moving Claude Code into the claude-local volume"
    assert_output_contains "sandbox: done"
    # A new container, as the next session is: the install persisted.
    run docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" claude --version
    assert_success
    case "$output" in *"claude-local volume"*) fail_with "installed again: it did not persist" ;; esac
    run docker run --rm -v "$vol:/home/agent/.local" "$CLAUDE_IMAGE" sh -c 'readlink -f ~/.local/bin/claude; ls ~/.local/bin'
    assert_output_contains "/home/agent/.local/share/claude/versions/"
    assert_output_contains "uv"
}

@test "e2e: the everyday toolchains are present" {
    run docker run --rm "$CLAUDE_IMAGE" sh -c 'git --version && python3 --version && cargo --version && rg --version && jq --version'
    assert_success
}

@test "e2e: gh is in the image, logged in to nothing, and by GH_TOKEN alone" {
    run docker run --rm "$CLAUDE_IMAGE" gh pr list -R cli/cli
    [ "$status" -ne 0 ] || fail_with "gh is logged in with no token"
    assert_output_contains 'gh auth login'
    # A token that is none: what is asked is whether gh takes it from there,
    # and it is asked of gh itself, with no network.
    run docker run --rm --network none -e GH_TOKEN=not-a-token "$CLAUDE_IMAGE" sh -c 'gh auth token; echo "telemetry=$GH_TELEMETRY"'
    assert_success
    assert_output_contains 'not-a-token'
    assert_output_contains 'telemetry=false'
}

@test "e2e: the docker CLI is in the image, and inert without a socket" {
    run docker run --rm "$CLAUDE_IMAGE" sh -c 'docker --version && docker buildx version && docker compose version'
    assert_success
    # Shipped unconditionally, so it must be harmless when --sandbox-docker is
    # not given: no socket, no daemon, and a clear error rather than a hang.
    run docker run --rm "$CLAUDE_IMAGE" docker ps
    [ "$status" -ne 0 ] || fail_with "docker ps worked with no socket mounted"
    assert_output_contains "docker.sock"
}

@test "e2e: the volumes exist and are owned by the host user" {
    docker volume inspect "claude-config-$E2E_USER" >/dev/null
    docker volume inspect "claude-local-$E2E_USER" >/dev/null
    run docker run --rm --user 0:0 -v "claude-config-$E2E_USER:/v" "$CLAUDE_IMAGE" stat -c %u /v
    assert_success
    [ "$output" = "$(id -u)" ]
}

@test "e2e: re-running the installer rebuilds nothing" {
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    assert_output_contains "is up to date"
}

@test "e2e: --check reports a healthy install" {
    PATH="$HOME/.local/bin:$PATH" run bash "$REPO_ROOT/install/claude.sh" --check --no-path-edit
    assert_success
    assert_output_contains "image               current"
}

@test "e2e: --sandbox-doctor agrees with reality" {
    run "$HOME/.local/bin/claude-sandbox" --sandbox-doctor
    assert_success
    assert_output_contains "$CLAUDE_IMAGE"
    assert_output_contains "image agent UID     $(id -u)"
}

@test "e2e: a shipped Dockerfile change triggers exactly one rebuild" {
    # A real upgrade arrives as a *new installer* carrying a different embedded
    # Dockerfile. Editing the installed copy instead is a hand-edit, which the
    # installer is supposed to back up and overwrite — a different path, covered
    # in the integration suite.
    awk '{ print } /^ENV CLAUDE_CONFIG_DIR=/ { print "# e2e upgrade marker" }' \
        "$REPO_ROOT/install/claude.sh" > "$BATS_TEST_TMPDIR/claude-v2.sh"
    grep -q 'e2e upgrade marker' "$BATS_TEST_TMPDIR/claude-v2.sh" \
        || fail_with "the v2 fixture did not change the embedded Dockerfile"

    run bash "$BATS_TEST_TMPDIR/claude-v2.sh" --no-path-edit
    assert_success
    assert_output_contains "the Dockerfile changed"
    grep -q 'e2e upgrade marker' "$HOME/claude-sandbox/Dockerfile"

    # Every layer is a cache hit, but the labels are rewritten, so the next run
    # must consider the image current again.
    run bash "$BATS_TEST_TMPDIR/claude-v2.sh" --no-path-edit
    assert_success
    assert_output_contains "is up to date"
}

@test "e2e: a hand-edited Dockerfile is backed up and the shipped one restored" {
    printf '\n# a local edit\n' >> "$HOME/claude-sandbox/Dockerfile"
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    assert_output_contains "was modified locally"
    grep -q 'a local edit' "$HOME"/claude-sandbox/Dockerfile.bak.*
    ! grep -q 'a local edit' "$HOME/claude-sandbox/Dockerfile"
}

@test "e2e: a UID-mismatched volume is repaired without losing its contents" {
    docker run --rm --user 0:0 -v "claude-config-$E2E_USER:/v" "$CLAUDE_IMAGE" \
        sh -c 'echo secret-token > /v/auth.json && chown -R 0:0 /v'
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    assert_output_contains "owned by UID 0"
    run docker run --rm --user 0:0 -v "claude-config-$E2E_USER:/v" "$CLAUDE_IMAGE" cat /v/auth.json
    [ "$output" = "secret-token" ]
    run docker run --rm --user 0:0 -v "claude-config-$E2E_USER:/v" "$CLAUDE_IMAGE" stat -c %u /v/auth.json
    [ "$output" = "$(id -u)" ]
}

@test "e2e: the Codex installer builds, seeds config.toml and pins a version" {
    run bash "$REPO_ROOT/install/codex.sh" --no-path-edit
    assert_success
    docker image inspect "$CODEX_IMAGE" >/dev/null
    [ -f "$HOME/codex-sandbox/config.toml" ]
    run docker run --rm --user 0:0 -v "codex-config-$E2E_USER:/cfg" "$CODEX_IMAGE" cat /cfg/config.toml
    assert_success
    assert_output_contains 'approval_policy = "never"'
}

@test "e2e: codex runs inside its image and its volume is agent-owned" {
    run docker run --rm "$CODEX_IMAGE" codex --version
    assert_success
    run docker run --rm "$CODEX_IMAGE" gh --version
    assert_success
    run docker run --rm --user 0:0 -v "codex-config-$E2E_USER:/cfg" "$CODEX_IMAGE" stat -c %u /cfg/config.toml
    [ "$output" = "$(id -u)" ]
}


# What the fake-docker tier cannot prove: that the environment the launcher
# builds is one a *real* git, in the real image, actually accepts. That the
# launcher emits exactly these arguments is asserted in launcher.bats; here we
# check the other half of the contract, against a real container.
#
# The launcher itself is not invoked: it runs `docker run -it`, which cannot
# attach under bats (stdin is not a terminal). The env below is verbatim what
# launcher.bats asserts on.
#
# GIT_CONFIG_COUNT needs git >= 2.31, so a commit succeeding here is also the
# check that the image's git is new enough.
@test "e2e: the identity env the launcher passes makes a real commit work" {
    local proj="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$proj"
    git -C "$proj" init -q
    printf 'hello\n' > "$proj/f.txt"
    git -C "$proj" add f.txt

    run docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "$proj:/workspace" \
        -e GIT_CONFIG_COUNT=2 \
        -e GIT_CONFIG_KEY_0=user.name  -e "GIT_CONFIG_VALUE_0=E2E Tester" \
        -e GIT_CONFIG_KEY_1=user.email -e GIT_CONFIG_VALUE_1=e2e@example.com \
        --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" git commit -m "from the sandbox"
    assert_success

    run git -C "$proj" log -1 --format='%an <%ae>'
    assert_success
    [ "$output" = "E2E Tester <e2e@example.com>" ] \
        || fail_with "commit landed with the wrong author: $output"

    # And the config reads back, which GIT_AUTHOR_* would not give us.
    run docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "$proj:/workspace" \
        -e GIT_CONFIG_COUNT=2 \
        -e GIT_CONFIG_KEY_0=user.name  -e "GIT_CONFIG_VALUE_0=E2E Tester" \
        -e GIT_CONFIG_KEY_1=user.email -e GIT_CONFIG_VALUE_1=e2e@example.com \
        "$CLAUDE_IMAGE" git config --get user.email
    assert_success
    [ "$output" = "e2e@example.com" ] || fail_with "config did not read back: $output"
}

@test "e2e: with no identity the same commit fails, as it did before this feature" {
    local proj="$BATS_TEST_TMPDIR/repo-noident"
    mkdir -p "$proj"
    git -C "$proj" init -q
    printf 'hello\n' > "$proj/f.txt"
    git -C "$proj" add f.txt

    run docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "$proj:/workspace" \
        --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" git commit -m nope
    [ "$status" -ne 0 ] || fail_with "expected the commit to fail without an identity"
    assert_output_contains "Please tell me who you are"
}

# The credential helper is a shell snippet that survives two levels of embedding
# (build.sh splices it into a quoted heredoc inside the installer). This proves
# it arrives intact and that a real git will call it — and that it is scoped to
# one host, so another host gets nothing. The credential travels as the
# launcher sends it: bare `-e NAME`s that real docker fills from its own
# environment, so the token is never in an argv another user could read.
@test "e2e: the forwarded credential helper works and is scoped to one host" {
    local helper
    helper='!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f'

    SANDBOX_GIT_USER=ada SANDBOX_GIT_TOKEN=s3cret \
    run docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -e SANDBOX_GIT_USER -e SANDBOX_GIT_TOKEN \
        -e GIT_CONFIG_COUNT=1 \
        -e "GIT_CONFIG_KEY_0=credential.https://github.com.helper" \
        -e "GIT_CONFIG_VALUE_0=$helper" \
        "$CLAUDE_IMAGE" sh -c 'printf "protocol=https\nhost=github.com\n\n" | git credential fill'
    assert_success
    assert_output_contains "username=ada"
    assert_output_contains "password=s3cret"

    SANDBOX_GIT_USER=ada SANDBOX_GIT_TOKEN=s3cret \
    run docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -e SANDBOX_GIT_USER -e SANDBOX_GIT_TOKEN \
        -e GIT_TERMINAL_PROMPT=0 \
        -e GIT_CONFIG_COUNT=1 \
        -e "GIT_CONFIG_KEY_0=credential.https://github.com.helper" \
        -e "GIT_CONFIG_VALUE_0=$helper" \
        "$CLAUDE_IMAGE" sh -c 'printf "protocol=https\nhost=gitlab.com\n\n" | git credential fill'
    [ "$status" -ne 0 ] || fail_with "another host was served the credential"
    case "$output" in *s3cret*) fail_with "the token leaked to another host" ;; esac
}

# Launched above clones of two hosts, the launcher sends a second helper that
# reads a second pair of variables. The integration tier proves the launcher
# builds that; this proves a real git, asked about either host, is given that
# host's token and not the other's.
@test "e2e: two forwarded credentials each answer for their own host only" {
    local h1 h2 ask
    h1='!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f'
    h2='!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER_2" "$SANDBOX_GIT_TOKEN_2"; }; f'
    ask='for h in github.com gitlab.com; do printf "protocol=https\nhost=%s\n\n" "$h" | git credential fill | tr "\n" " "; echo; done'

    SANDBOX_GIT_USER=ada SANDBOX_GIT_TOKEN=gh-s3cret \
    SANDBOX_GIT_USER_2=lovelace SANDBOX_GIT_TOKEN_2=gl-s3cret \
    run docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -e SANDBOX_GIT_USER -e SANDBOX_GIT_TOKEN \
        -e SANDBOX_GIT_USER_2 -e SANDBOX_GIT_TOKEN_2 \
        -e GIT_TERMINAL_PROMPT=0 \
        -e GIT_CONFIG_COUNT=2 \
        -e "GIT_CONFIG_KEY_0=credential.https://github.com.helper" \
        -e "GIT_CONFIG_VALUE_0=$h1" \
        -e "GIT_CONFIG_KEY_1=credential.https://gitlab.com.helper" \
        -e "GIT_CONFIG_VALUE_1=$h2" \
        "$CLAUDE_IMAGE" sh -c "$ask"
    assert_success
    assert_output_contains "host=github.com username=ada password=gh-s3cret"
    assert_output_contains "host=gitlab.com username=lovelace password=gl-s3cret"
}

# --- --sandbox-docker against the real daemon ------------------------------
# The socket path the launcher would hand to --sandbox-docker, or non-zero when
# this host's daemon is not on a unix socket (ssh://, tcp://, a Windows pipe).
e2e_docker_sock() {
    local ep
    ep=$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null | head -1 | tr -d ' \r\n')
    [ -n "$ep" ] || ep=${DOCKER_HOST:-unix:///var/run/docker.sock}
    case "$ep" in unix://*) printf '%s' "${ep#unix://}" ;; *) return 1 ;; esac
}

# The group as the daemon presents it once mounted — not the host's view of the
# same file, which Docker Desktop makes wrong.
e2e_sock_gid() {
    docker run --rm -v "$1:/var/run/docker.sock" "$CLAUDE_IMAGE" stat -c %g /var/run/docker.sock 2>/dev/null | head -1 | tr -d ' \r\n'
}

@test "e2e: the mounted socket really reaches the daemon, hardening and all" {
    local sock gid
    sock=$(e2e_docker_sock) || skip "this daemon is not on a unix socket"
    gid=$(e2e_sock_gid "$sock")
    [ -n "$gid" ] || skip "could not read the socket's group"
    # --cap-drop=ALL and no-new-privileges stay on: a supplementary group is
    # applied before capabilities are dropped, so it still works.
    run docker run --rm -v "$sock:/var/run/docker.sock" --group-add "$gid" \
        --cap-drop=ALL --security-opt=no-new-privileges "$CLAUDE_IMAGE" docker version -f '{{.Server.Version}}'
    assert_success
}

@test "e2e: a container the agent starts sees the project at the same path" {
    # The whole feature rests on this. Because the project is mounted at its
    # host path, a -v issued *inside* the session names a directory the host
    # daemon can resolve. Under a fixed /workspace mount this silently mounted
    # the wrong thing, so it is a regression guard for container_workdir too.
    local sock gid proj
    sock=$(e2e_docker_sock) || skip "this daemon is not on a unix socket"
    gid=$(e2e_sock_gid "$sock")
    [ -n "$gid" ] || skip "could not read the socket's group"
    proj="$BATS_TEST_TMPDIR/dood project"
    mkdir -p "$proj"
    echo "written-on-the-host" > "$proj/proof.txt"
    # The sibling image is the sandbox image itself: already local, so the test
    # neither pulls nor depends on a registry.
    run docker run --rm -v "$proj:$proj" -w "$proj" \
        -v "$sock:/var/run/docker.sock" --group-add "$gid" \
        -e "SIBLING=$CLAUDE_IMAGE" \
        --cap-drop=ALL --security-opt=no-new-privileges "$CLAUDE_IMAGE" \
        sh -c 'docker run --rm -v "$PWD:/m" "$SIBLING" cat /m/proof.txt'
    assert_success
    assert_output_contains "written-on-the-host"
}

# --- GPU passthrough against the real daemon -------------------------------
# The integration tests pin the launcher's argv. These check, where the daemon
# really has an NVIDIA GPU, that what the launcher passes gives the agent CUDA
# under the full hardening, as its own non-root user. Skipped everywhere else,
# which includes every hosted CI runner.

# The first GPU the daemon can pass through, or non-zero when it has none.
e2e_gpu_name() {
    local line
    line=$(docker run --rm --gpus all "$CLAUDE_IMAGE" nvidia-smi -L 2>/dev/null | head -1)
    case "$line" in 'GPU '[0-9]*': '*) ;; *) return 1 ;; esac
    line=${line#*: }
    printf '%s' "${line% (UUID*}"
}

# The driver API through ctypes: initialise, count devices, create a context
# and allocate 64 MiB on device 0. nvidia-smi answering proves the device is
# visible; this proves it can be computed on.
E2E_CUDA_PY='
import ctypes, sys
try:
    cuda = ctypes.CDLL("libcuda.so.1")
except OSError as e:
    print("no libcuda:", e); sys.exit(2)
n = ctypes.c_int(); dev = ctypes.c_int(); ctx = ctypes.c_void_p(); ptr = ctypes.c_uint64()
for step, rc in (("cuInit", lambda: cuda.cuInit(0)),
                 ("cuDeviceGetCount", lambda: cuda.cuDeviceGetCount(ctypes.byref(n))),
                 ("cuDeviceGet", lambda: cuda.cuDeviceGet(ctypes.byref(dev), 0)),
                 ("cuCtxCreate", lambda: cuda.cuCtxCreate_v2(ctypes.byref(ctx), 0, dev)),
                 ("cuMemAlloc", lambda: cuda.cuMemAlloc_v2(ctypes.byref(ptr), 64 << 20))):
    r = rc()
    if r != 0:
        print(step, "failed:", r); sys.exit(1)
print("cuda ok, devices:", n.value)
'

@test "e2e: a GPU passed through as the launcher does runs CUDA, hardening and all" {
    e2e_gpu_name >/dev/null || skip "this daemon has no NVIDIA GPU to pass through"
    run docker run --rm --init --gpus all --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" python3 -c "$E2E_CUDA_PY"
    assert_success
    assert_output_contains "cuda ok, devices:"
    # And as the agent, not root: the device nodes must be usable by the UID
    # the image was built for.
    run docker run --rm --gpus all --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" id -u
    assert_success
    [ "$output" = "$(id -u)" ] || fail_with "the GPU check ran as UID $output, not the host's $(id -u)"
}

@test "e2e: without --gpus the same image has no CUDA at all" {
    # The control for the test above: the image carries no driver of its own,
    # so everything the agent gets comes from passing the GPU through.
    e2e_gpu_name >/dev/null || skip "this daemon has no NVIDIA GPU to pass through"
    run docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" python3 -c "$E2E_CUDA_PY"
    [ "$status" -ne 0 ] || fail_with "CUDA worked without --gpus; the passthrough test proves nothing"
}

@test "e2e: --sandbox-doctor names the GPU the daemon really has" {
    local name
    name=$(e2e_gpu_name) || skip "this daemon has no NVIDIA GPU to pass through"
    run "$HOME/.local/bin/claude-sandbox" --sandbox-doctor
    assert_success
    assert_output_contains "gpu                 $name"
}

# --- --sandbox-ro against the real daemon ----------------------------------
# The launcher's own argv is pinned by the integration tests; these check that
# the mount docker actually makes behaves as promised.

@test "e2e: a read-only mount can be read, cannot be written, and leaves the project writable" {
    local data="$BATS_TEST_TMPDIR/shared data" proj="$BATS_TEST_TMPDIR/ro project"
    mkdir -p "$data" "$proj"
    echo shared-on-the-host > "$data/in.txt"
    run docker run --rm -v "$proj:$proj" -w "$proj" -v "$data:$data:ro" \
        --cap-drop=ALL --security-opt=no-new-privileges "$CLAUDE_IMAGE" \
        sh -c 'cat "$1/in.txt"; touch "$1/out.txt" 2>&1; echo written-by-agent > proof.txt' sh "$data"
    assert_success
    assert_output_contains "shared-on-the-host"
    assert_output_contains "Read-only file system"
    [ ! -e "$data/out.txt" ] || fail_with "the read-only mount took a write"
    [ "$(cat "$proj/proof.txt")" = "written-by-agent" ]
}

@test "e2e: a read-only path inside the project pins that part, and only that part" {
    # The launcher allows a --sandbox-ro path under the project. It works
    # because docker applies the deeper mount on top of the shallower one; if
    # that ever changes, the launcher must start refusing such paths.
    local proj="$BATS_TEST_TMPDIR/nested project"
    mkdir -p "$proj/fixtures"
    echo fixture > "$proj/fixtures/a.txt"
    run docker run --rm -v "$proj:$proj" -w "$proj" -v "$proj/fixtures:$proj/fixtures:ro" \
        --cap-drop=ALL --security-opt=no-new-privileges "$CLAUDE_IMAGE" \
        sh -c 'cat fixtures/a.txt; touch fixtures/b.txt 2>&1; echo written-by-agent > proof.txt'
    assert_success
    assert_output_contains "fixture"
    assert_output_contains "Read-only file system"
    [ ! -e "$proj/fixtures/b.txt" ] || fail_with "the nested read-only mount took a write"
    [ "$(cat "$proj/proof.txt")" = "written-by-agent" ]
}

@test "e2e: under a read-only parent the project stays writable, and its siblings do not" {
    # The launcher allows a --sandbox-ro path that contains the project. The
    # parent is given first on purpose: docker must order mounts by depth, not
    # by argv, or the project would end up read-only under it.
    local tree="$BATS_TEST_TMPDIR/ro tree"
    local proj="$tree/proj" sib="$tree/sibling"
    mkdir -p "$proj" "$sib"
    echo sibling-on-the-host > "$sib/in.txt"
    run docker run --rm -v "$tree:$tree:ro" -v "$proj:$proj" -w "$proj" \
        --cap-drop=ALL --security-opt=no-new-privileges "$CLAUDE_IMAGE" \
        sh -c 'cat "$1/in.txt"; touch "$1/out.txt" 2>&1; echo written-by-agent > proof.txt' sh "$sib"
    assert_success
    assert_output_contains "sibling-on-the-host"
    assert_output_contains "Read-only file system"
    [ ! -e "$sib/out.txt" ] || fail_with "the read-only parent took a write"
    [ "$(cat "$proj/proof.txt")" = "written-by-agent" ]
}

@test "e2e: a read-write mount takes a write, owned by the host user, and nests with read-only" {
    # What --sandbox-rw produces: a plain -v, here with a read-only path pinned
    # inside it, given first to show the order of the flags does not matter.
    local data="$BATS_TEST_TMPDIR/rw data"
    mkdir -p "$data/pinned"
    run docker run --rm -v "$data/pinned:$data/pinned:ro" -v "$data:$data" \
        --cap-drop=ALL --security-opt=no-new-privileges "$CLAUDE_IMAGE" \
        sh -c 'touch "$1/pinned/no.txt" 2>&1; echo written-by-agent > "$1/out.txt"' sh "$data"
    assert_success
    assert_output_contains "Read-only file system"
    [ "$(cat "$data/out.txt")" = "written-by-agent" ]
    [ ! -e "$data/pinned/no.txt" ] || fail_with "the read-only path inside took a write"
    local uid
    uid=$(stat -c %u "$data/out.txt" 2>/dev/null || stat -f %u "$data/out.txt")
    [ "$uid" = "$(id -u)" ] \
        || fail_with "the agent's file is not owned by the host user"
}

@test "e2e: --sandbox-doctor reports a read-only mount as it would be made" {
    local data="$BATS_TEST_TMPDIR/doctor data"
    mkdir -p "$data"
    run "$HOME/.local/bin/claude-sandbox" --sandbox-ro "$data" --sandbox-doctor
    assert_success
    assert_output_contains "read-only mount     $data -> $data"
}

# --- Apptainer against the real daemon -------------------------------------
# The launcher's argv is pinned by the integration tests. These check what the
# options buy: Apptainer really runs, under the session's hardening, and
# nothing more than was meant is opened. The options come from the launcher's
# own probe (through --sandbox-doctor), so on a host with AppArmor they include
# whichever profile it settled on.

E2E_NEST_OPTS=()
e2e_nest_opts() {
    local out seccomp profile
    E2E_NEST_OPTS=()
    out=$("$HOME/.local/bin/claude-sandbox" --sandbox-doctor 2>&1) || return 1
    case "$out" in *"nested containers   ok"*) ;; *) return 1 ;; esac
    seccomp="${XDG_CACHE_HOME:-$HOME/.cache}/agent-sandbox/seccomp-nested-$(tr -d ' \n' < "$REPO_ROOT/VERSION").json"
    [ -f "$seccomp" ] || return 1
    E2E_NEST_OPTS=("--security-opt=seccomp=$seccomp" --security-opt=systempaths=unconfined --device=/dev/fuse)
    case "$out" in
        *"(AppArmor: unconfined)"*)
            E2E_NEST_OPTS+=(--security-opt=apparmor=unconfined) ;;
        *"(AppArmor profile "*)
            profile=${out#*"(AppArmor profile "}
            E2E_NEST_OPTS+=("--security-opt=apparmor=${profile%%")"*}") ;;
    esac
}

# Skip on a daemon that cannot nest containers (an Ubuntu host without the
# profile, say), unless the run insists — as CI does, having loaded it.
e2e_need_nesting() {
    e2e_nest_opts && return 0
    if [ -n "${SANDBOX_E2E_REQUIRE_APPTAINER:-}" ]; then
        "$HOME/.local/bin/claude-sandbox" --sandbox-doctor >&2 || true
        fail_with "SANDBOX_E2E_REQUIRE_APPTAINER is set, but this daemon cannot nest containers"
        return 1
    fi
    skip "this daemon cannot nest containers (claude-sandbox --sandbox-doctor says why)"
}

@test "e2e: --with-apptainer rebuilds the image with Apptainer in it" {
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit --with-apptainer
    assert_success
    assert_output_contains "adding Apptainer"
    run docker image inspect -f '{{index .Config.Labels "sandbox.apptainer"}}' "$CLAUDE_IMAGE"
    [ "$output" = 1 ] || fail_with "the image is not labelled as carrying Apptainer"
    run docker run --rm "$CLAUDE_IMAGE" apptainer --version
    assert_success
    assert_output_contains "apptainer version"
    # With subuid ranges Apptainer would go through the setuid newuidmap, which
    # no-new-privileges stops, and builds would fail.
    run docker run --rm "$CLAUDE_IMAGE" sh -c 'test ! -s /etc/subuid && test ! -s /etc/subgid'
    assert_success
    # And it is remembered: a plain re-run rebuilds nothing and keeps it.
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    assert_output_contains "is up to date"
}

@test "e2e: in a stock session a nested user namespace is refused" {
    # The control for the tests below: without the flag's options the hardened
    # container cannot do what Apptainer needs, so they are what makes it work.
    run docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" unshare -Urpfm --mount-proc true
    [ "$status" -ne 0 ] || fail_with "a user namespace worked in a stock session; the tests below prove nothing"
}

@test "e2e: --sandbox-apptainer's options allow nesting and leave the rest of the hardening on" {
    e2e_need_nesting
    # What the launcher's own probe runs: a user namespace, and inside it a
    # PID namespace with a /proc of its own.
    run docker run --rm "${E2E_NEST_OPTS[@]}" --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" unshare -Urpfm --mount-proc true
    assert_success
    # Still filtered (mode 2), not unconfined; still no capabilities; still
    # the host's UID.
    run docker run --rm "${E2E_NEST_OPTS[@]}" --cap-drop=ALL --security-opt=no-new-privileges \
        "$CLAUDE_IMAGE" sh -c 'grep -E "^(Seccomp|CapEff|NoNewPrivs):" /proc/self/status; id -u'
    assert_success
    printf '%s\n' "$output" | grep -qE '^Seccomp:[[:space:]]+2$' || fail_with "seccomp is not filtering"
    printf '%s\n' "$output" | grep -qE '^CapEff:[[:space:]]+0+$' || fail_with "the session holds capabilities"
    printf '%s\n' "$output" | grep -qE '^NoNewPrivs:[[:space:]]+1$' || fail_with "no-new-privileges is off"
    printf '%s\n' "$output" | grep -qx "$(id -u)" || fail_with "the session is not the host's UID"
}

@test "e2e: Apptainer pulls, runs and builds an image inside the hardened session" {
    e2e_need_nesting
    run docker run --rm --init "${E2E_NEST_OPTS[@]}" --cap-drop=ALL --security-opt=no-new-privileges \
        -w /tmp "$CLAUDE_IMAGE" sh -c '
            set -e
            apptainer pull -F base.sif docker://alpine:3.20 >/dev/null 2>&1
            printf "ran: "; apptainer exec base.sif cat /etc/alpine-release
            # A PID namespace with a private /proc, which the kernel refuses
            # while Docker masks parts of the outer one. --pid is how Nextflow
            # runs Apptainer, and the Ubuntu runner in CI is where this failed.
            apptainer exec --pid base.sif true && echo pid-ok
            apptainer exec --containall base.sif true && echo contained-ok
            # A build runs %post as root in the nested namespace. Alpine is
            # musl, so the host fakeroot helper cannot be used inside it.
            printf "Bootstrap: localimage\nFrom: base.sif\n%%post\n    id -u > /built-as\n" > x.def
            apptainer build --ignore-fakeroot-command -F built.sif x.def >/dev/null 2>&1
            printf "built as uid: "; apptainer exec built.sif cat /built-as
        '
    assert_success
    assert_output_contains "ran: 3.20"
    assert_output_contains "pid-ok"
    assert_output_contains "contained-ok"
    assert_output_contains "built as uid: 0"
}

@test "e2e: --sandbox-doctor reports Apptainer and whether it would run" {
    run "$HOME/.local/bin/claude-sandbox" --sandbox-doctor
    assert_success
    assert_output_contains "apptainer in image  yes"
    assert_output_contains "nested containers   "
    # Into the log, pass or fail: which AppArmor option this daemon needed is
    # the one thing about the run that cannot be read off the result.
    local nested
    nested=$(printf '%s\n' "$output" | grep 'nested containers') || nested='(no nested containers line)'
    echo "# $nested" >&3
    e2e_need_nesting
    assert_output_contains "nested containers   ok"
}

# --sandbox-profile, against real volumes. The launcher is not invoked, for
# the reason given above the git tests; these are the volume name and the
# options launcher.bats asserts it passes.
#
# The launcher only runs `docker volume create`. Everything else a new login
# needs — the directory the agent can write, and for Codex the autonomy
# settings — has to come from the image, and the fake docker cannot say
# whether it does.
@test "e2e: a new profile volume is filled from the image and is the agent's to write" {
    docker volume create "claude-profile-work-$E2E_USER" >/dev/null
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        -v "claude-profile-work-$E2E_USER:/home/agent/.claude" \
        -v "claude-local-$E2E_USER:/home/agent/.local" \
        "$CLAUDE_IMAGE" sh -c 'test -O "$HOME/.claude" && echo owned-by-agent && echo work > "$HOME/.claude/marker" && claude --version'
    assert_success
    # The agent user has the host UID (checked near the top of this file), so
    # owned by the agent is owned by whoever launched it.
    assert_output_contains 'owned-by-agent'
    assert_output_contains 'Claude Code'
}

@test "e2e: a profile keeps its state from one container to the next, and to itself" {
    run docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
        -v "claude-profile-work-$E2E_USER:/home/agent/.claude" "$CLAUDE_IMAGE" cat /home/agent/.claude/marker
    assert_success
    [ "$output" = work ]
    # Neither another profile nor the default login can see it.
    docker volume create "claude-profile-personal-$E2E_USER" >/dev/null
    local vol
    for vol in "claude-profile-personal-$E2E_USER" "claude-config-$E2E_USER"; do
        run docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
            -v "$vol:/home/agent/.claude" "$CLAUDE_IMAGE" test -e /home/agent/.claude/marker
        [ "$status" -ne 0 ] || fail_with "$vol can see another login's state"
    done
}

@test "e2e: a Codex profile nobody seeded still runs with approvals off" {
    docker volume create "codex-profile-work-$E2E_USER" >/dev/null
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        -v "codex-profile-work-$E2E_USER:/home/agent/.codex" "$CODEX_IMAGE" \
        sh -c 'test -O "$HOME/.codex" && echo owned-by-agent; test ! -e "$HOME/.codex/config.toml" && echo unseeded; cat /etc/codex/config.toml'
    assert_success
    assert_output_contains 'owned-by-agent'
    assert_output_contains 'unseeded'
    assert_output_contains 'approval_policy = "never"'
    assert_output_contains 'sandbox_mode = "danger-full-access"'
    # The file being there is only the first step: what matters is that Codex
    # reads it. `codex doctor` reports the policy it would actually run under.
    # Its exit status is not checked, because it also reports not being
    # logged in.
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        -v "codex-profile-work-$E2E_USER:/home/agent/.codex" "$CODEX_IMAGE" codex doctor
    printf '%s\n' "$output" | grep -qiE 'approval[^[:alnum:]]+(policy[^[:alnum:]]+)?never' \
        || fail_with "codex does not report approvals off on an unseeded volume"
}

# What every Claude login shares. The fake docker can say that the launcher
# passes four --mount arguments; only a real daemon can say that they do what
# they are for. E2E_STORE stands in for a default login's volume that has
# never been used, which is the case the user asked about and the one Docker
# makes hardest: it will not mount a directory that is not there.
store_mounts() {
    local dir
    for dir in projects file-history plans paste-cache; do
        printf -- '--mount\ntype=volume,src=%s,dst=/home/agent/.claude/%s,volume-subpath=%s\n' "$1" "$dir" "$dir"
    done
}

@test "e2e: docker will not mount a shared directory that does not exist yet" {
    docker volume create "claude-e2e-store-$E2E_USER" >/dev/null
    # Not under `run`: docker's exit status here is 127, which bats takes for
    # a command it could not find and warns about.
    if docker run --rm -v "claude-profile-work-$E2E_USER:/home/agent/.claude" \
        --mount "type=volume,src=claude-e2e-store-$E2E_USER,dst=/home/agent/.claude/projects,volume-subpath=projects" \
        "$CLAUDE_IMAGE" true >/dev/null 2>&1; then
        fail_with "docker mounted a subpath that does not exist; the launcher's preparation would be unnecessary"
    fi
}

@test "e2e: the launcher's own command creates the shared directories, as the agent" {
    # Verbatim what launcher.bats asserts the launcher runs.
    run docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
        -v "claude-e2e-store-$E2E_USER:/home/agent/.claude" "$CLAUDE_IMAGE" \
        sh -c "cd /home/agent/.claude && mkdir -p projects file-history plans paste-cache"
    assert_success
    run docker run --rm --cap-drop=ALL --security-opt=no-new-privileges \
        -v "claude-e2e-store-$E2E_USER:/home/agent/.claude" "$CLAUDE_IMAGE" \
        sh -c 'cd ~/.claude && for d in projects file-history plans paste-cache; do test -d "$d" && test -O "$d" || exit 1; done; echo all-owned'
    assert_success
    assert_output_contains 'all-owned'
}

@test "e2e: what one login records per project, every login sees and can add to" {
    local store="claude-e2e-store-$E2E_USER" mounts=() line
    while IFS= read -r line; do mounts+=("$line"); done < <(store_mounts "$store")
    # Under a profile, in a project the default login has never opened.
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        -v "claude-profile-work-$E2E_USER:/home/agent/.claude" "${mounts[@]}" "$CLAUDE_IMAGE" sh -c '
            cd ~/.claude && mkdir -p projects/-srv-repo/memory file-history/sess1 &&
            echo "- learned under work" > projects/-srv-repo/memory/MEMORY.md &&
            echo checkpoint > file-history/sess1/a && echo plan > plans/p.md && echo pasted > paste-cache/c.txt'
    assert_success
    # The default login, whose volume this is, sees all of it and adds to it.
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        -v "$store:/home/agent/.claude" "$CLAUDE_IMAGE" sh -c '
            cd ~/.claude && cat projects/-srv-repo/memory/MEMORY.md file-history/sess1/a plans/p.md paste-cache/c.txt &&
            echo "- learned under default" >> projects/-srv-repo/memory/MEMORY.md'
    assert_success
    assert_output_contains '- learned under work'
    assert_output_contains 'checkpoint'
    assert_output_contains 'plan'
    assert_output_contains 'pasted'
    # And a second profile sees both.
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        -v "claude-profile-personal-$E2E_USER:/home/agent/.claude" "${mounts[@]}" "$CLAUDE_IMAGE" \
        cat /home/agent/.claude/projects/-srv-repo/memory/MEMORY.md
    assert_success
    assert_output_contains '- learned under work'
    assert_output_contains '- learned under default'
}

@test "e2e: a profile's session gets the shared directories and nothing else of the default login" {
    local store="claude-e2e-store-$E2E_USER" mounts=() line
    while IFS= read -r line; do mounts+=("$line"); done < <(store_mounts "$store")
    # Stands in for the default login's credentials and account file.
    docker run --rm -v "$store:/home/agent/.claude" "$CLAUDE_IMAGE" \
        sh -c 'echo token > ~/.claude/.credentials.json; echo account > ~/.claude/.claude.json'
    run docker run --rm --init --cap-drop=ALL --security-opt=no-new-privileges \
        -v "claude-profile-work-$E2E_USER:/home/agent/.claude" "${mounts[@]}" "$CLAUDE_IMAGE" sh -c '
            test ! -e ~/.claude/.credentials.json || { echo "credentials visible"; exit 1; }
            ! grep -q "^account$" ~/.claude/.claude.json 2>/dev/null || { echo "account file visible"; exit 1; }
            echo isolated'
    assert_success
    assert_output_contains 'isolated'
    # The profile's own copy of what it now shares was never written to.
    run docker run --rm -v "claude-profile-work-$E2E_USER:/p" "$CLAUDE_IMAGE" sh -c 'ls -A /p/projects | wc -l'
    [ "$(printf '%s' "$output" | tr -d ' ')" = 0 ] || fail_with "project state was written into the profile's own volume"
}

@test "e2e: --sandbox-list-profiles asks each real login, and --sandbox-delete-profile removes one" {
    docker volume create "claude-profile-temp-$E2E_USER" >/dev/null
    run bash "$HOME/.local/bin/claude-sandbox" --sandbox-list-profiles
    assert_success
    assert_output_contains "default        claude-config-$E2E_USER"
    assert_output_contains "work           claude-profile-work-$E2E_USER"
    assert_output_contains "temp           claude-profile-temp-$E2E_USER"
    # Nobody has logged in to any of them, and the real claude says so.
    assert_output_contains 'not logged in'
    run bash "$HOME/.local/bin/claude-sandbox" --sandbox-delete-profile temp --yes
    assert_success
    run docker volume inspect "claude-profile-temp-$E2E_USER"
    [ "$status" -ne 0 ] || fail_with "the profile's volume is still there"
    docker volume inspect "claude-profile-work-$E2E_USER" >/dev/null
    docker volume inspect "claude-config-$E2E_USER" >/dev/null
}

@test "e2e: the Codex launcher lists its logins with the real codex" {
    run bash "$HOME/.local/bin/codex-sandbox" --sandbox-list-profiles
    assert_success
    assert_output_contains "default        codex-config-$E2E_USER"
    assert_output_contains "work           codex-profile-work-$E2E_USER"
    assert_output_contains 'not logged in'
}

@test "e2e: uninstall removes the image but keeps the login volumes" {
    run bash "$REPO_ROOT/install/codex.sh" --uninstall
    assert_success
    run docker image inspect "$CODEX_IMAGE"
    [ "$status" -ne 0 ]
    docker volume inspect "codex-config-$E2E_USER" >/dev/null
}

@test "e2e: uninstall --purge --yes finally removes the volumes" {
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    run bash "$REPO_ROOT/install/claude.sh" --uninstall --purge --yes
    assert_success
    run docker volume inspect "claude-config-$E2E_USER"
    [ "$status" -ne 0 ]
    # The login profiles created above go with it, and only Claude's: this
    # was the Claude installer.
    run docker volume inspect "claude-profile-work-$E2E_USER"
    [ "$status" -ne 0 ] || fail_with "--purge left a Claude login profile behind"
    run docker volume inspect "claude-profile-personal-$E2E_USER"
    [ "$status" -ne 0 ] || fail_with "--purge left a Claude login profile behind"
    docker volume inspect "codex-profile-work-$E2E_USER" >/dev/null \
        || fail_with "the Claude installer's --purge deleted a Codex login profile"
}
