#!/usr/bin/env bats
# The Apptainer runtime against a real Apptainer: the installers, the images
# they build, and the proxy and relay those images carry.
#
# The integration tier drives the installer against a fake apptainer, which
# says what a machine was understood to do. This file is the check on that
# understanding: real builds from the generated definition files, real
# containers under a session's own options, and the real proxy on the real
# network. It needs Linux, an Apptainer of 1.2 or later that can build, and
# the internet; anywhere else it skips. CI sets
# SANDBOX_E2E_REQUIRE_APPTAINER_RUNTIME=1, which turns the skip into a failure.
#
# What it does not do is start a session with the launcher, which knows
# nothing of a second runtime yet. The containers here are started by hand,
# with the options the launcher is to use (APPTAINER-PLAN.md, section 5.6).

# These name a real install wherever HOME is: whoever runs this may have them.
unset SANDBOX_STATE_DIR BIN_DIR SRC_DIR

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

usable_apptainer() {
    [ "$(uname -s)" = Linux ] || return 1
    command -v apptainer >/dev/null 2>&1 || return 1
    apptainer --version >/dev/null 2>&1 || return 1
    case "$(uname -m)" in x86_64|aarch64|arm64) ;; *) return 1 ;; esac
}

need_apptainer() {
    if usable_apptainer; then return 0; fi
    if [ -n "${SANDBOX_E2E_REQUIRE_APPTAINER_RUNTIME:-}" ]; then
        echo "an Apptainer that can be used is required here (SANDBOX_E2E_REQUIRE_APPTAINER_RUNTIME)" >&2
        return 1
    fi
    skip "no usable Apptainer on this machine"
}

setup_file() {
    need_apptainer
    export E2E_HOME="$BATS_FILE_TMPDIR/home"
    mkdir -p "$E2E_HOME"
    # A build unpacks an image here, and a unix socket's path is short: both
    # want a directory of their own directly under /tmp.
    E2E_TMP=$(mktemp -d /tmp/sbx-e2e.XXXXXX)
    export E2E_TMP
    mkdir -p "$E2E_TMP/build"
    export HOME="$E2E_HOME"
    export XDG_DATA_HOME="$E2E_HOME/.local/share"
    export XDG_CACHE_HOME="$E2E_HOME/.cache"
    export SANDBOX_APPTAINER_TMPDIR="$E2E_TMP/build"
    export SANDBOX_NO_UPDATE_CHECK=1 NO_COLOR=1
    # A purge looks in Docker as well, whichever runtime is set up, and the
    # real docker is on PATH: under the user's own name it would find, and
    # delete, the logins of whoever runs this.
    export SANDBOX_FAKE_USER="e2eapptainer$(id -u)"
    unset XDG_CONFIG_HOME SANDBOX_RUNTIME

    # Both images, once, for the whole file. Codex's under a umask that
    # leaves nothing readable by others: the image still has to be.
    bash "$REPO_ROOT/install/claude.sh" --runtime apptainer --no-path-edit \
        > "$BATS_FILE_TMPDIR/claude.out" 2> "$BATS_FILE_TMPDIR/claude.err"
    echo "$?" > "$BATS_FILE_TMPDIR/claude.rc"
    ( umask 077
      bash "$REPO_ROOT/install/codex.sh" --runtime apptainer --no-path-edit \
        > "$BATS_FILE_TMPDIR/codex.out" 2> "$BATS_FILE_TMPDIR/codex.err"
      echo "$?" > "$BATS_FILE_TMPDIR/codex.rc" )
}

teardown_file() {
    [ -n "${E2E_TMP:-}" ] || return 0
    chmod -R u+rwX "$E2E_TMP" 2>/dev/null || true
    rm -rf "$E2E_TMP"
}

setup() {
    need_apptainer
    export HOME="$E2E_HOME"
    export XDG_DATA_HOME="$E2E_HOME/.local/share"
    export XDG_CACHE_HOME="$E2E_HOME/.cache"
    export SANDBOX_APPTAINER_TMPDIR="$E2E_TMP/build"
    export SANDBOX_NO_UPDATE_CHECK=1 NO_COLOR=1
    export SANDBOX_FAKE_USER="e2eapptainer$(id -u)"
    unset XDG_CONFIG_HOME SANDBOX_RUNTIME
    STATE="$XDG_DATA_HOME/agent-sandbox/apptainer"
    CLAUDE_SIF="$STATE/claude.sif"
    CODEX_SIF="$STATE/codex.sif"
    case "$(uname -m)" in x86_64) ARCH=amd64 ;; *) ARCH=arm64 ;; esac
    PROFILE="$STATE/seccomp-$ARCH.json"
    NESTED="$STATE/seccomp-nested-$ARCH.json"
    BASE=(--containall --no-eval --no-privs --no-mount 'bind-paths,hostfs')
    SESSION=("${BASE[@]}" --net --network=none --security "seccomp:$PROFILE")
    PROXY_PID=''
}

teardown() {
    exec 9>&- 2>/dev/null || true
    [ -z "${PROXY_PID:-}" ] || kill "$PROXY_PID" 2>/dev/null || true
}

fail_with() { printf '%s\n' "$1" >&2; printf -- '--- output ---\n%s\n' "${output:-<none>}" >&2; return 1; }
assert_success() { [ "$status" -eq 0 ] || fail_with "expected success, got $status"; }
assert_failure() { [ "$status" -ne 0 ] || fail_with "expected failure, got 0"; }
assert_output_contains() { case "$output" in *"$1"*) return 0 ;; *) fail_with "expected output to contain: $1" ;; esac; }
refute_output_contains() { case "$output" in *"$1"*) fail_with "expected output NOT to contain: $1" ;; *) return 0 ;; esac; }
# This tier runs on Linux only, and these are written as the rest of the
# suite writes them all the same.
file_sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1
    fi
}
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

# A container with nothing of this shell's environment but what it needs to
# start, as the launcher will start one. NAME=value arguments come first.
clean() {
    local vars=()
    while [ $# -gt 0 ]; do
        case "$1" in [A-Za-z_]*=*) vars+=("$1"); shift ;; *) break ;; esac
    done
    env -i PATH="$PATH" HOME="$HOME" TERM=dumb ${vars[@]+"${vars[@]}"} "$@"
}

# ---------------------------------------------------------------------------
# The installers
# ---------------------------------------------------------------------------

@test "apptainer: both installers build their image, and say nothing on stdout but the PATH line" {
    [ "$(cat "$BATS_FILE_TMPDIR/claude.rc")" = 0 ] || { tail -40 "$BATS_FILE_TMPDIR/claude.err" >&2; false; }
    [ "$(cat "$BATS_FILE_TMPDIR/codex.rc")" = 0 ] || { tail -40 "$BATS_FILE_TMPDIR/codex.err" >&2; false; }
    [ "$(cat "$BATS_FILE_TMPDIR/claude.out")" = 'export PATH="$HOME/.local/bin:$PATH"' ]
    [ "$(cat "$BATS_FILE_TMPDIR/codex.out")" = 'export PATH="$HOME/.local/bin:$PATH"' ]
    grep -q 'this account can build an image' "$BATS_FILE_TMPDIR/claude.err"
    grep -q 'a container gets the system-call filter, no privileges and no network of its own' "$BATS_FILE_TMPDIR/claude.err"
    # Docker's half was not set up, whether or not this machine has a Docker.
    [ ! -e "$HOME/claude-sandbox/Dockerfile" ] && [ ! -e "$HOME/codex-sandbox/Dockerfile" ]
}

@test "apptainer: what is on disk afterwards is private, recorded, and nothing is left in the build directory" {
    local d
    for d in "$STATE" "$STATE/claude-config" "$STATE/claude-local" "$STATE/codex-config"; do
        [ "$(mode_of "$d")" = 700 ] || fail_with "$d is mode $(mode_of "$d")"
    done
    [ "$(mode_of "$CLAUDE_SIF")" = 644 ]
    # Built under umask 077, and still readable.
    [ "$(mode_of "$CODEX_SIF")" = 644 ]
    [ "$(sed -n 's/^def_sha=//p' "$CLAUDE_SIF.labels")" = "$(file_sha "$HOME/claude-sandbox/claude.def")" ]
    [ "$(sed -n 's/^def_sha=//p' "$CODEX_SIF.labels")" = "$(file_sha "$HOME/codex-sandbox/codex.def")" ]
    cmp -s "$PROFILE" "$REPO_ROOT/src/assets/seccomp-apptainer-$ARCH.json"
    cmp -s "$NESTED" "$REPO_ROOT/src/assets/seccomp-apptainer-nested-$ARCH.json"
    grep -q '^runtimes=apptainer$' "$XDG_DATA_HOME/agent-sandbox/claude.manifest"
    cmp -s "$STATE/codex-config/config.toml" "$HOME/codex-sandbox/config.toml"
    [ -z "$(ls -A "$E2E_TMP/build")" ] || fail_with "left in the build directory: $(ls -A "$E2E_TMP/build")"
    ! ls "$STATE"/*.new.* >/dev/null 2>&1
}

@test "apptainer: --check passes, and a second run builds nothing" {
    PATH="$HOME/.local/bin:$PATH" run bash "$REPO_ROOT/install/claude.sh" --check
    assert_success
    assert_output_contains "image               current ($CLAUDE_SIF)"
    PATH="$HOME/.local/bin:$PATH" run bash "$REPO_ROOT/install/codex.sh" --check
    assert_success
    local before
    before=$(file_sha "$CLAUDE_SIF.labels")
    run bash "$REPO_ROOT/install/claude.sh" --runtime apptainer --no-path-edit
    assert_success
    assert_output_contains "image $CLAUDE_SIF is up to date"
    refute_output_contains 'Starting build'
    # The record beside the image carries when it was built.
    [ "$(file_sha "$CLAUDE_SIF.labels")" = "$before" ]
}

# ---------------------------------------------------------------------------
# The images
# ---------------------------------------------------------------------------

@test "apptainer: the Claude image has the sandbox's own files, and nothing that is Docker's" {
    run clean apptainer exec "${BASE[@]}" "$CLAUDE_SIF" sh -c '
        set -e
        test -x /opt/agent-sandbox/entrypoint
        test -x /opt/agent-sandbox/claude-seed/claude
        test -d /egress && test -f /egress-life && test -d /home/agent
        echo "claude=$(command -v claude) $(claude --version)"
        echo "user=$(id -un)"
        getent passwd node >/dev/null && echo "node-user-present"
        command -v docker >/dev/null && echo "docker-cli-present"
        command -v apptainer >/dev/null && echo "apptainer-present"
        test -e /home/agent/.local/bin/claude && echo "claude-in-the-home"
        echo "PATH=$PATH"
        echo "env=$CARGO_HOME $RUSTUP_HOME $NPM_CONFIG_PREFIX $CLAUDE_CONFIG_DIR"
        cat /etc/apt/apt.conf.d/99sandbox-root
    '
    assert_success
    # On PATH, the seed: there is no volume to hold a newer one here.
    assert_output_contains 'claude=/opt/agent-sandbox/claude-seed/claude '
    assert_output_contains '(Claude Code)'
    # Whoever starts it, by their own name, and not as the base image's user.
    assert_output_contains "user=$(id -un)"
    refute_output_contains 'node-user-present'
    refute_output_contains 'docker-cli-present'
    refute_output_contains 'apptainer-present'
    refute_output_contains 'claude-in-the-home'
    assert_output_contains 'PATH=/home/agent/.local/bin:/opt/agent-sandbox/claude-seed:/home/agent/.npm-global/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:'
    assert_output_contains 'env=/home/agent/.cargo /usr/local/rustup /home/agent/.npm-global /home/agent/.claude'
    assert_output_contains 'APT::Sandbox::User "root";'
}

@test "apptainer: the proxy and relay in both images are the files in this repository" {
    local sif f
    for sif in "$CLAUDE_SIF" "$CODEX_SIF"; do
        for f in egress-proxy.js egress-relay.js; do
            clean apptainer exec "${BASE[@]}" "$sif" cat "/opt/agent-sandbox/$f" > "$BATS_TEST_TMPDIR/$f"
            cmp -s "$BATS_TEST_TMPDIR/$f" "$REPO_ROOT/src/assets/$f" || fail_with "$sif: $f differs from src/assets"
        done
    done
}

@test "apptainer: the toolchains run from the read-only image" {
    run clean apptainer exec "${BASE[@]}" "$CLAUDE_SIF" sh -c '
        set -e
        cd /tmp
        printf "#include <stdio.h>\nint main(void){puts(\"c-ok\");return 0;}\n" > t.c && gcc -o t t.c && ./t
        python3 -c "print(\"python-ok\")"
        cargo --version
        git --version
        rg --version | head -1
        jq --version
        node -e "console.log(\"node-ok\")"
        touch /usr/local/x 2>/dev/null && echo image-writable || echo image-read-only
    '
    assert_success
    assert_output_contains 'c-ok'
    assert_output_contains 'python-ok'
    assert_output_contains 'cargo '
    assert_output_contains 'node-ok'
    assert_output_contains 'image-read-only'
}

@test "apptainer: the Codex image has its system config and a place for Codex, and not Codex" {
    run clean apptainer exec "${BASE[@]}" "$CODEX_SIF" sh -c '
        set -e
        cat /etc/codex/config.toml
        test -d /opt/agent-sandbox/codex && echo "codex-dir=$(ls -A /opt/agent-sandbox/codex | wc -l)"
        command -v codex >/dev/null && echo "codex-present"
        command -v claude >/dev/null && echo "claude-present"
        node --version
        echo "PATH=$PATH"
    '
    assert_success
    assert_output_contains 'approval_policy = "never"'
    assert_output_contains 'sandbox_mode = "danger-full-access"'
    assert_output_contains 'codex-dir=0'
    refute_output_contains 'codex-present'
    refute_output_contains 'claude-present'
    assert_output_contains 'PATH=/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:'
}

# ---------------------------------------------------------------------------
# A container under a session's options
# ---------------------------------------------------------------------------

@test "apptainer: under the session profile a container is filtered, unprivileged and off the network" {
    run clean apptainer exec "${SESSION[@]}" "$CLAUDE_SIF" sh -c '
        grep -E "^(Seccomp|NoNewPrivs|CapEff):" /proc/self/status | tr -s "\t " " "
        echo "interfaces=$(awk -F: "NR > 2 { gsub(/ /, \"\", \$1); printf \"%s \", \$1 }" /proc/net/dev)"
        unshare -Ur true 2>&1 | head -1
        unshare -m true 2>&1 | head -1
        getent hosts github.com >/dev/null 2>&1 && echo dns-works || echo no-dns
        node -e "new (require(\"worker_threads\").Worker)(\"1\", {eval: true}).on(\"exit\", () => console.log(\"thread-ok\"))"
        python3 -c "import threading; t = threading.Thread(target=lambda: print(\"pythread-ok\")); t.start(); t.join()"
    '
    assert_success
    assert_output_contains 'Seccomp: 2'
    assert_output_contains 'NoNewPrivs: 1'
    assert_output_contains 'CapEff: 0000000000000000'
    assert_output_contains 'interfaces=lo '
    assert_output_contains 'unshare failed: Operation not permitted'
    assert_output_contains 'no-dns'
    # clone3 answers ENOSYS and glibc falls back to clone: threads start.
    assert_output_contains 'thread-ok'
    assert_output_contains 'pythread-ok'
}

@test "apptainer: a missing profile stops the container, and never runs it unfiltered" {
    run clean apptainer exec "${BASE[@]}" --net --network=none --security "seccomp:$STATE/no-such-profile.json" "$CLAUDE_SIF" true
    assert_failure
}

@test "apptainer: the nested profile lets a container make the namespaces Apptainer needs, and the session one does not" {
    run clean apptainer exec "${BASE[@]}" --net --network=none --security "seccomp:$NESTED" "$CLAUDE_SIF" \
        unshare -Urpfm --mount-proc true
    assert_success
    run clean apptainer exec "${SESSION[@]}" "$CLAUDE_SIF" unshare -Urpfm --mount-proc true
    assert_failure
}

# ---------------------------------------------------------------------------
# The proxy and the relay, as the launcher will run them
# ---------------------------------------------------------------------------

# start_proxy [proxy options]: the proxy on the host's network, from the
# image, holding the read end of a lifeline this shell keeps open on fd 9.
start_proxy() {
    S=$(mktemp -d "$E2E_TMP/s.XXXXXX")
    mkdir "$S/sock" "$S/work" "$S/home"
    mkfifo "$S/life.fifo"
    exec 9<>"$S/life.fifo"
    # Every descriptor of this shell's is closed for it: with the lifeline's
    # write end it would never see the end, and with fd 3 bats would wait for
    # it for ever.
    clean apptainer exec "${BASE[@]}" \
        --bind /etc/resolv.conf:/etc/resolv.conf:ro --bind /etc/hosts:/etc/hosts:ro \
        --bind "$S/sock:/egress" --bind "$S/life.fifo:/egress-life" \
        "$CLAUDE_SIF" node /opt/agent-sandbox/egress-proxy.js --socket /egress/e.sock --lifeline /egress-life "$@" \
        > "$S/proxy.log" 2>&1 9>&- 3>&- &
    PROXY_PID=$!
    local i=0
    while [ ! -e "$S/sock/ready" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
    [ -e "$S/sock/ready" ] || { cat "$S/proxy.log" >&2; echo "the proxy did not come up" >&2; return 1; }
}

# in_session COMMAND...: a session from the Claude image through its
# runscript, which starts the relay, with the variables a session is given.
in_session() {
    local P=http://127.0.0.1:3128
    clean APPTAINERENV_HTTPS_PROXY=$P APPTAINERENV_HTTP_PROXY=$P APPTAINERENV_https_proxy=$P APPTAINERENV_http_proxy=$P \
        APPTAINERENV_NO_PROXY=localhost,127.0.0.1,::1 APPTAINERENV_NODE_USE_ENV_PROXY=1 \
        apptainer run "${SESSION[@]}" --workdir "$S/work" --home "$S/home:/home/agent" \
        --bind "$S/sock:/egress:ro" ${EXTRA_BINDS[@]+"${EXTRA_BINDS[@]}"} "${SIF_FOR_SESSION:-$CLAUDE_SIF}" "$@" 9>&- 3>&-
}

@test "apptainer: a session reaches the internet through the proxy, and only through it" {
    start_proxy
    run in_session sh -c '
        echo "bind=[${APPTAINER_BIND-unset}]"
        for url in https://api.anthropic.com/ https://github.com/ https://registry.npmjs.org/; do
            node -e "fetch(process.argv[1], {signal: AbortSignal.timeout(30000)}).then(r => console.log(\"fetch \" + process.argv[1] + \" \" + (r.status > 0 ? \"answered\" : \"?\")), e => console.log(\"fetch \" + process.argv[1] + \" FAILED \" + ((e.cause && (e.cause.code || e.cause.message)) || e.message)))" "$url"
        done
        echo "curl=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 30 https://github.com/ 2>&1)"
        git ls-remote https://github.com/apptainer/apptainer HEAD 2>&1 | cut -c1-40 | sed "s/^/git=/"
        node -e "const s = require(\"net\").connect({host: \"1.1.1.1\", port: 443, timeout: 4000}); s.on(\"connect\", () => { console.log(\"direct=open\"); process.exit(); }); s.on(\"error\", () => { console.log(\"direct=none\"); process.exit(); }); s.on(\"timeout\", () => { console.log(\"direct=none\"); process.exit(); })"
    '
    assert_success
    assert_output_contains 'fetch https://api.anthropic.com/ answered'
    assert_output_contains 'fetch https://github.com/ answered'
    assert_output_contains 'fetch https://registry.npmjs.org/ answered'
    assert_output_contains 'curl=200'
    [ "$(printf '%s\n' "$output" | sed -n 's/^git=//p' | tr -d '0-9a-f\t ')" = '' ] || fail_with "git ls-remote did not answer with a commit"
    assert_output_contains 'direct=none'
    # What Apptainer bound for the session is not handed on to one started inside it.
    assert_output_contains 'bind=[unset]'
    grep -q 'CONNECT api.anthropic.com:443 -> ' "$S/proxy.log" || fail_with "the proxy's log does not show the tunnel: $(cat "$S/proxy.log")"
}

@test "apptainer: the proxy refuses this machine, plain http, and anything that is not a CONNECT" {
    start_proxy
    local own
    own=$(hostname -I 2>/dev/null | awk '{ print $1 }')
    run in_session sh -c '
        ask() { node -e "const s = require(\"net\").connect(3128, \"127.0.0.1\"); let d = \"\"; s.on(\"connect\", () => s.write(process.argv[1] + \"\\r\\n\\r\\n\")); s.on(\"data\", x => { d += x; }); s.on(\"close\", () => console.log(process.argv[2] + \"=\" + d.split(\"\\r\\n\")[0])); s.on(\"error\", e => console.log(process.argv[2] + \"=ERR \" + e.code)); setTimeout(() => process.exit(), 15000).unref()" "$1" "$2"; }
        ask "CONNECT 127.0.0.1:22 HTTP/1.1" loopback
        ask "CONNECT localhost:22 HTTP/1.1" localhost
        ask "CONNECT [::1]:22 HTTP/1.1" loopback6
        ask "CONNECT 2130706433:22 HTTP/1.1" decimal
        ask "CONNECT 169.254.169.254:80 HTTP/1.1" metadata
        ask "CONNECT 0.0.0.0:22 HTTP/1.1" zero
        [ -z "$1" ] || ask "CONNECT $1:22 HTTP/1.1" own
        ask "GET http://example.com/ HTTP/1.1" plainhttp
        ask "CONNECT example.com:0 HTTP/1.1" badport
        echo "curlhttp=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 20 http://example.com/ 2>&1)"
    ' _ "$own"
    assert_success
    local name
    for name in loopback localhost loopback6 decimal metadata zero; do
        assert_output_contains "$name=HTTP/1.1 403 Forbidden"
    done
    if [ -n "$own" ]; then assert_output_contains 'own=HTTP/1.1 403 Forbidden'; fi
    assert_output_contains 'plainhttp=HTTP/1.1 405 Method Not Allowed'
    assert_output_contains 'badport=HTTP/1.1 400 Bad Request'
    assert_output_contains 'curlhttp=405'
    grep -q 'REFUSED 127.0.0.1:22 127.0.0.1 rule=loopback' "$S/proxy.log" || fail_with "the refusal is not in the proxy's log, with its rule"
    if [ -n "$own" ]; then grep -q "rule=own-address" "$S/proxy.log"; fi
}

@test "apptainer: with host services allowed the machine's own address is let through, and loopback still is not" {
    local own
    own=$(hostname -I 2>/dev/null | awk '{ print $1 }')
    [ -n "$own" ] || skip "this machine reports no address of its own"
    start_proxy --host-services
    run in_session sh -c '
        ask() { node -e "const s = require(\"net\").connect(3128, \"127.0.0.1\"); let d = \"\"; s.on(\"connect\", () => s.write(process.argv[1] + \"\\r\\n\\r\\n\")); s.on(\"data\", x => { d += x; }); s.on(\"close\", () => console.log(process.argv[2] + \"=\" + d.split(\"\\r\\n\")[0])); s.on(\"error\", e => console.log(process.argv[2] + \"=ERR \" + e.code)); setTimeout(() => process.exit(), 15000).unref()" "$1" "$2"; }
        ask "CONNECT $1:1 HTTP/1.1" own
        ask "CONNECT 127.0.0.1:22 HTTP/1.1" loopback
    ' _ "$own"
    assert_success
    # Nothing listens on port 1, so what comes back is the failed connection,
    # which is to say the policy let it be attempted.
    assert_output_contains 'own=HTTP/1.1 502 Bad Gateway'
    assert_output_contains 'loopback=HTTP/1.1 403 Forbidden'
}

@test "apptainer: an option the proxy does not know stops it before it listens" {
    local d
    d=$(mktemp -d "$E2E_TMP/s.XXXXXX"); mkdir "$d/sock"
    run clean apptainer exec "${BASE[@]}" --bind "$d/sock:/egress" "$CLAUDE_SIF" \
        node /opt/agent-sandbox/egress-proxy.js --socket /egress/e.sock --a-setting-from-the-future
    [ "$status" -eq 64 ] || fail_with "expected exit 64, got $status"
    assert_output_contains 'unknown option: --a-setting-from-the-future'
    [ ! -e "$d/sock/e.sock" ] && [ ! -e "$d/sock/ready" ]
}

@test "apptainer: the proxy is gone within seconds of its lifeline closing" {
    # Closed the moment the proxy says it is ready. The first version of the
    # proxy opened its lifeline after saying so, and this test, which then
    # closed it before it was open, left a proxy that never exited.
    start_proxy
    kill -0 "$PROXY_PID"
    exec 9>&-
    local i=0
    while kill -0 "$PROXY_PID" 2>/dev/null && [ "$i" -lt 80 ]; do sleep 0.1; i=$((i + 1)); done
    ! kill -0 "$PROXY_PID" 2>/dev/null || fail_with "the proxy is still running 8 s after its lifeline closed"
    grep -q 'lifeline closed, exiting' "$S/proxy.log"
    PROXY_PID=''
}

@test "apptainer: an empty claude-local is filled by the entrypoint, through the relay and the proxy" {
    # What a first session does: the home is a directory of the host's with
    # nothing in it, so the entrypoint runs `claude install`, which downloads.
    start_proxy
    mkdir -p "$S/home/.claude" "$S/home/.local"
    run in_session claude --version
    assert_success
    assert_output_contains 'sandbox: moving Claude Code into the claude-local volume (once)...'
    assert_output_contains 'sandbox: done; Claude Code now updates itself there'
    assert_output_contains '(Claude Code)'
    # A link to a path inside the session, so it is looked at, not followed.
    [ -L "$S/home/.local/bin/claude" ] || fail_with "nothing was installed into the bound home"
    [ -n "$(ls -A "$S/home/.local/share/claude/versions" 2>/dev/null)" ] || fail_with "no Claude Code binary in the bound home"
    # And the second time it is simply there.
    run in_session claude --version
    assert_success
    refute_output_contains 'sandbox: moving'
}

@test "apptainer: with no proxy socket the runscript starts no relay and runs the command" {
    run clean apptainer run "${SESSION[@]}" "$CODEX_SIF" sh -c 'echo ran; ls /egress | wc -l'
    assert_success
    assert_output_contains 'ran'
    run clean apptainer run "${SESSION[@]}" "$CODEX_SIF" node --version
    assert_success
}

# ---------------------------------------------------------------------------
# The translator's promise, for real: a failing step fails the build
# ---------------------------------------------------------------------------

@test "apptainer: a step that fails stops a real build, whichever way its body is written" {
    cat > "$BATS_TEST_TMPDIR/stub.in" <<'EOF'
# @from

%post
# @steps
    echo REACHED-THE-END

%environment
# @environment

%runscript
    exec "$@"
EOF
    export APPTAINER_TMPDIR="$E2E_TMP/build" APPTAINER_CACHEDIR="$XDG_CACHE_HOME/agent-sandbox/apptainer"
    mkdir -p "$APPTAINER_CACHEDIR"
    local kind
    # An && chain, which `set -e` alone lets through; and a `set -e` body,
    # which `( body ) || exit 1` lets through.
    for kind in 'true && false && echo WENT-ON' 'set -e; false; echo WENT-ON'; do
        printf 'FROM node:24-slim\nRUN %s\nRUN echo SECOND-STEP\n' "$kind" > "$BATS_TEST_TMPDIR/Dockerfile"
        "$REPO_ROOT/tools/gen-def.sh" "$BATS_TEST_TMPDIR/Dockerfile" "$BATS_TEST_TMPDIR/stub.in" > "$BATS_TEST_TMPDIR/bad.def"
        rm -f "$BATS_TEST_TMPDIR/bad.sif"
        run apptainer build --fakeroot --ignore-fakeroot-command "$BATS_TEST_TMPDIR/bad.sif" "$BATS_TEST_TMPDIR/bad.def"
        assert_failure
        [ ! -e "$BATS_TEST_TMPDIR/bad.sif" ] || fail_with "an image was written from a build whose first step failed"
        refute_output_contains 'WENT-ON'
        refute_output_contains 'SECOND-STEP'
        refute_output_contains 'REACHED-THE-END'
    done
    printf 'FROM node:24-slim\nRUN true && echo FINE\n' > "$BATS_TEST_TMPDIR/Dockerfile"
    "$REPO_ROOT/tools/gen-def.sh" "$BATS_TEST_TMPDIR/Dockerfile" "$BATS_TEST_TMPDIR/stub.in" > "$BATS_TEST_TMPDIR/good.def"
    run apptainer build --fakeroot --ignore-fakeroot-command "$BATS_TEST_TMPDIR/good.sif" "$BATS_TEST_TMPDIR/good.def"
    assert_success
    assert_output_contains 'REACHED-THE-END'
    [ -f "$BATS_TEST_TMPDIR/good.sif" ]
}

# ---------------------------------------------------------------------------
# Apptainer in the image, and taking it all away again
# ---------------------------------------------------------------------------

@test "apptainer: --with-apptainer rebuilds the image with Apptainer in it" {
    run bash "$REPO_ROOT/install/claude.sh" --runtime apptainer --no-path-edit --with-apptainer
    assert_success
    assert_output_contains "rebuilding $CLAUDE_SIF: adding Apptainer"
    grep -q '^apptainer=1$' "$CLAUDE_SIF.labels"
    run clean apptainer exec "${BASE[@]}" "$CLAUDE_SIF" sh -c 'apptainer --version; wc -c < /etc/subuid; claude --version'
    assert_success
    assert_output_contains 'apptainer version '
    # The ranges are emptied in the image, as in the Docker one.
    [ "$(printf '%s\n' "$output" | sed -n 2p)" = 0 ]
    assert_output_contains '(Claude Code)'
}

@test "apptainer: --uninstall --purge removes the images, the profiles and the logins" {
    : > "$STATE/claude-config/.credentials.json"
    run bash "$REPO_ROOT/install/claude.sh" --uninstall --purge --yes
    assert_success
    [ ! -e "$CLAUDE_SIF" ] && [ ! -e "$STATE/claude-config" ] && [ ! -e "$STATE/claude-local" ]
    # Codex is still there, and still has its profile.
    [ -f "$CODEX_SIF" ] && [ -f "$PROFILE" ]
    run bash "$REPO_ROOT/install/codex.sh" --uninstall --purge --yes
    assert_success
    [ ! -e "$STATE" ] || fail_with "left under $STATE: $(ls -A "$STATE")"
    [ ! -e "$XDG_CACHE_HOME/agent-sandbox/apptainer" ]
}

@test "a build's steps have a /tmp and a /var/tmp of the build's own, not this machine's" {
    # Under Docker a RUN step's /tmp is the build container's, and the steps
    # were written for that: they download to fixed names there and run them.
    # `apptainer build` gives %post the host's, which everybody on it shares.
    local marker="sbx-post-marker-$$"
    cat > "$BATS_TEST_TMPDIR/build.sh" <<EOF
set -u
AGENT=claude; AGENT_NAME='Claude Code'
. "$REPO_ROOT/src/lib/shared.sh"
. "$REPO_ROOT/src/lib/common.sh"
build_begin
printf 'Bootstrap: docker\nFrom: node:24-slim\n\n%%post\n    touch /tmp/$marker /var/tmp/$marker\n    ls -A /tmp | grep -v -x -e $marker -e seen > /tmp/seen || true\n' > "\$SANDBOX_BUILD_DIR/t.def"
apptainer_clean build --fakeroot --ignore-fakeroot-command "\${BUILD_BINDS[@]}" "\$SANDBOX_BUILD_DIR/t.sif" "\$SANDBOX_BUILD_DIR/t.def" > "$BATS_TEST_TMPDIR/build.log" 2>&1 || { cat "$BATS_TEST_TMPDIR/build.log"; exit 1; }
echo "in the build's own: \$(ls "\$SANDBOX_BUILD_DIR/post/tmp" | tr '\n' ' ')/ \$(ls "\$SANDBOX_BUILD_DIR/post/var-tmp" | tr '\n' ' ')"
echo "what %post saw in /tmp besides: [\$(tr '\n' ' ' < "\$SANDBOX_BUILD_DIR/post/tmp/seen")]"
EOF
    run bash "$BATS_TEST_TMPDIR/build.sh"
    assert_success
    assert_output_contains "in the build's own: $marker seen / $marker"
    assert_output_contains 'what %post saw in /tmp besides: []'
    [ ! -e "/tmp/$marker" ] && [ ! -e "/var/tmp/$marker" ] || { rm -f "/tmp/$marker" "/var/tmp/$marker"; fail_with "the build's steps wrote into this machine's own /tmp"; }
}
