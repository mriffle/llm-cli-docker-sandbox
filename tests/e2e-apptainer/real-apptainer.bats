#!/usr/bin/env bats
# Sessions under the Apptainer runtime, started by the launchers themselves
# against a real Apptainer: what a session is confined by, what it can reach
# and through what, what survives it, and what happens to the proxy when the
# launcher goes away.
#
# install.bats beside this file builds the images and starts containers by
# hand. Here nothing is started by hand: every session is the launcher's own,
# so what is checked is what a user gets. The integration tier says what the
# launcher asks of Apptainer; this says what Apptainer then does.
#
# To look around inside a session, `claude` in it is replaced by a script.
# The session's PATH begins with ~/.local/bin, which is the login's own
# directory on this machine, so a script left there as `claude` is what the
# launcher's session runs, with everything else exactly as it is for the
# real one.
#
# Needs Linux, an Apptainer of 1.2 or later that can build, and the internet;
# anywhere else it skips. CI sets SANDBOX_E2E_REQUIRE_APPTAINER_RUNTIME=1,
# which turns the skip into a failure.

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

e2e_env() {
    export HOME="$E2E_HOME"
    export XDG_DATA_HOME="$E2E_HOME/.local/share"
    export XDG_CACHE_HOME="$E2E_HOME/.cache"
    export SANDBOX_APPTAINER_TMPDIR="$E2E_TMP/build"
    export SANDBOX_SESSION_DIR="$E2E_TMP/sess"
    export SANDBOX_NO_UPDATE_CHECK=1 NO_COLOR=1
    # A purge looks in Docker as well, whichever runtime is set up, and the
    # real docker is on PATH: under the user's own name it would find, and
    # delete, the logins of whoever runs this.
    export SANDBOX_FAKE_USER="e2eapptainer$(id -u)"
    export SANDBOX_RUNTIME=apptainer
    export GIT_CONFIG_GLOBAL="$E2E_HOME/.gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
    unset GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
    unset XDG_CONFIG_HOME GH_TOKEN GITHUB_TOKEN SANDBOX_PROFILE SANDBOX_GIT SANDBOX_NO_GIT
    unset SANDBOX_APPTAINER SANDBOX_GPU SANDBOX_NO_GPU SANDBOX_HOST_SERVICES SANDBOX_DOCKER SANDBOX_WORKDIR
}

setup_file() {
    need_apptainer
    # SANDBOX_E2E_HOME puts everything the installer and the launcher keep
    # (the images, the logins, Codex) under a directory of your choosing, for
    # running this on the filesystem a real install would be on: a cluster's
    # home directory, say. It is emptied of what this file made at the end.
    if [ -n "${SANDBOX_E2E_HOME:-}" ]; then
        E2E_HOME=$(mktemp -d "$SANDBOX_E2E_HOME/sbx-e2e-home.XXXXXX")
    else
        E2E_HOME="$BATS_FILE_TMPDIR/home"
    fi
    export E2E_HOME
    mkdir -p "$E2E_HOME"
    # Short, and directly under /tmp: a build unpacks an image here, and a
    # session keeps its home here.
    E2E_TMP=$(mktemp -d /tmp/sbx-run.XXXXXX)
    export E2E_TMP
    mkdir -p "$E2E_TMP/build" "$E2E_TMP/sess"
    e2e_env
    unset SANDBOX_RUNTIME
    git config --global user.name "Ada Lovelace"
    git config --global user.email "ada@example.com"

    # Claude's image with Apptainer in it, for the nesting tests.
    bash "$REPO_ROOT/install/claude.sh" --runtime apptainer --with-apptainer --no-path-edit \
        > "$BATS_FILE_TMPDIR/claude.out" 2> "$BATS_FILE_TMPDIR/claude.err"
    echo "$?" > "$BATS_FILE_TMPDIR/claude.rc"
    bash "$REPO_ROOT/install/codex.sh" --runtime apptainer --no-path-edit \
        > "$BATS_FILE_TMPDIR/codex.out" 2> "$BATS_FILE_TMPDIR/codex.err"
    echo "$?" > "$BATS_FILE_TMPDIR/codex.rc"
}

teardown_file() {
    if [ -n "${SANDBOX_E2E_HOME:-}" ] && [ -n "${E2E_HOME:-}" ]; then
        chmod -R u+rwX "$E2E_HOME" 2>/dev/null || true
        rm -rf "$E2E_HOME"
    fi
    [ -n "${E2E_TMP:-}" ] || return 0
    chmod -R u+rwX "$E2E_TMP" 2>/dev/null || true
    rm -rf "$E2E_TMP"
}

setup() {
    need_apptainer
    e2e_env
    STATE="$XDG_DATA_HOME/agent-sandbox/apptainer"
    BASE="$SANDBOX_SESSION_DIR/agent-sandbox-$(id -u)"
    LAUNCH="$HOME/.local/bin/claude-sandbox"
    CODEX="$HOME/.local/bin/codex-sandbox"
    PROJECT="$E2E_TMP/proj"
    mkdir -p "$PROJECT"
    cd "$PROJECT"
    BG=''
}

teardown() {
    [ -z "${BG:-}" ] || kill "$BG" 2>/dev/null || true
}

fail_with() { printf '%s\n' "$1" >&2; printf -- '--- output ---\n%s\n' "${output:-<none>}" >&2; return 1; }
assert_success() { [ "$status" -eq 0 ] || fail_with "expected success, got $status"; }
assert_status() { [ "$status" -eq "$1" ] || fail_with "expected exit $1, got $status"; }
assert_output_contains() { case "$output" in *"$1"*) return 0 ;; *) fail_with "expected output to contain: $1" ;; esac; }
refute_output_contains() { case "$output" in *"$1"*) fail_with "expected output NOT to contain: $1" ;; *) return 0 ;; esac; }
# This tier runs on Linux only, and these are written as the rest of the
# suite writes them all the same.
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

# stand_in SCRIPT — from here on `claude` in a session is this shell script.
stand_in() {
    mkdir -p "$STATE/claude-local/bin"
    rm -f "$STATE/claude-local/bin/claude"
    printf '#!/bin/sh\n%s\n' "$1" > "$STATE/claude-local/bin/claude"
    chmod 755 "$STATE/claude-local/bin/claude"
}

# Nothing of a session's is left: its directory is gone, and so is every
# process that was started from it. The pattern is a path of this file's own.
nothing_left() {
    local i=0
    [ -z "$(ls -A "$BASE" 2>/dev/null)" ] || fail_with "left in $BASE: $(ls -A "$BASE")"
    while pgrep -u "$(id -u)" -f "$SANDBOX_SESSION_DIR/agent-sandbox" >/dev/null 2>&1 && [ "$i" -lt 30 ]; do
        sleep 0.1; i=$((i + 1))
    done
    ! pgrep -u "$(id -u)" -f "$SANDBOX_SESSION_DIR/agent-sandbox" >/dev/null 2>&1 \
        || fail_with "still running: $(pgrep -u "$(id -u)" -af "$SANDBOX_SESSION_DIR/agent-sandbox")"
}

# session_marker NAME — wait until the session has written /tmp/NAME, which on
# this side is in the session's own directory. A test that acts on a running
# session must not act before there is one.
session_marker() {
    local i=0
    while [ -z "$(ls "$BASE"/*.d/work/*/"$1" 2>/dev/null)" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
    [ -n "$(ls "$BASE"/*.d/work/*/"$1" 2>/dev/null)" ] || fail_with "the session did not get as far as writing /tmp/$1"
}

# The one-line answer to a request through the relay, from inside a session.
ASK='ask() { node -e "const s = require(\"net\").connect(3128, \"127.0.0.1\"); let d = \"\"; s.on(\"connect\", () => s.write(process.argv[1] + \"\\r\\n\\r\\n\")); s.on(\"data\", x => { d += x; }); s.on(\"close\", () => console.log(process.argv[2] + \"=\" + d.split(\"\\r\\n\")[0])); s.on(\"error\", e => console.log(process.argv[2] + \"=ERR \" + e.code)); setTimeout(() => process.exit(), 15000).unref()" "$1" "$2"; }'

# ---------------------------------------------------------------------------
# The real agents, started by the launcher
# ---------------------------------------------------------------------------

@test "session: both images are built, and nothing else of this file runs without them" {
    [ "$(cat "$BATS_FILE_TMPDIR/claude.rc")" = 0 ] || { tail -40 "$BATS_FILE_TMPDIR/claude.err" >&2; false; }
    [ "$(cat "$BATS_FILE_TMPDIR/codex.rc")" = 0 ] || { tail -40 "$BATS_FILE_TMPDIR/codex.err" >&2; false; }
    grep -q '^apptainer=1$' "$STATE/claude.sif.labels"
}

@test "session: claude-sandbox --version runs Claude Code, installing it into the login's directory the first time" {
    run "$LAUNCH" --version
    assert_success
    assert_output_contains 'sandbox: Apptainer runtime (apptainer '
    assert_output_contains 'sandbox: moving Claude Code into the claude-local volume (once)...'
    assert_output_contains 'sandbox: done; Claude Code now updates itself there'
    assert_output_contains '(Claude Code)'
    [ -L "$STATE/claude-local/bin/claude" ] || fail_with "nothing was installed into claude-local"
    nothing_left
    # And the second time it is simply there. The flag means the same.
    unset SANDBOX_RUNTIME
    run "$LAUNCH" --sandbox-runtime=apptainer --version
    assert_success
    refute_output_contains 'moving Claude Code'
    assert_output_contains '(Claude Code)'
    nothing_left
}

@test "session: Claude Code reaches its API through the proxy, and gets the API's own answer to a key that is not one" {
    # As far as a test can go without an account: the request leaves the
    # session, crosses the relay and the proxy, and the answer is Anthropic's.
    printf '{"env":{"ANTHROPIC_API_KEY":"sk-ant-api03-not-a-key"}}\n' > "$STATE/claude-config/settings.json"
    run "$LAUNCH" -p "say hi" < /dev/null
    rm -f "$STATE/claude-config/settings.json"
    # The words are the API's and Claude Code's to choose; any of these is
    # the API having answered.
    case "$output" in
        *'Invalid API key'*|*'authentication_error'*|*'invalid x-api-key'*) ;;
        *) fail_with "no answer from the API about the key" ;;
    esac
    nothing_left
}

@test "session: with no runtime named the launch is Docker's, and does not turn to the Apptainer that is set up" {
    unset SANDBOX_RUNTIME
    # A docker that cannot answer, and not this machine's own: an image is
    # named for the user and not for the home, so where that user has a Docker
    # sandbox this launch would be a real one, on their real logins. The
    # launch must fail, and say where Apptainer is.
    mkdir -p "$E2E_TMP/nodocker"
    printf '#!/bin/sh\nexit 1\n' > "$E2E_TMP/nodocker/docker"
    chmod 755 "$E2E_TMP/nodocker/docker"
    PATH="$E2E_TMP/nodocker:$PATH" run "$LAUNCH" --version
    [ "$status" -ne 0 ] || fail_with "a launch that named no runtime succeeded"
    refute_output_contains '(Claude Code)'
    assert_output_contains 'Apptainer is also set up here: rerun with --sandbox-runtime=apptainer'
    nothing_left
}

@test "session: codex-sandbox installs Codex beside the image through the proxy, and runs it from a read-only bind" {
    run "$CODEX" --version
    assert_success
    assert_output_contains '); installing it'
    assert_output_contains 'sandbox: now on Codex '
    assert_output_contains 'codex-cli '
    local v
    v=$(readlink "$STATE/codex-bin/current")
    [ -x "$STATE/codex-bin/$v/bin/codex" ] || fail_with "no Codex in $STATE/codex-bin/$v"
    assert_output_contains "codex-cli $v"
    [ -z "$(ls -A "$STATE/codex-bin" | grep '^\.new')" ]
    nothing_left
    run "$CODEX" --version
    assert_success
    refute_output_contains 'installing it'
    assert_output_contains "codex-cli $v"
    # Asked of Codex itself, in a container of its own.
    run "$CODEX" --sandbox-list-profiles
    assert_success
    assert_output_contains 'Codex CLI logins for'
    assert_output_contains 'not logged in'
    nothing_left
}

@test "session: doctor finds every protection on, the proxy working, and leaves nothing" {
    run "$LAUNCH" --sandbox-doctor
    assert_success
    assert_output_contains '  runtime             apptainer'
    assert_output_contains '  system-call filter  on'
    assert_output_contains '  privileges          none, and none can be gained'
    assert_output_contains '  network of its own  none'
    assert_output_contains '  proxy               ok — reached api.anthropic.com through it'
    assert_output_contains '  apptainer in image  yes'
    assert_output_contains '  nested containers   ok'
    nothing_left
    run "$CODEX" --sandbox-doctor
    assert_success
    assert_output_contains '  proxy               ok — reached api.openai.com through it'
    assert_output_contains '  codex               '
    nothing_left
}

@test "session: the session MANUAL.md starts by hand runs, and leaves nothing running" {
    [ "$(uname -m)" = x86_64 ] || skip "the manual's example names the amd64 filter"
    unset SANDBOX_RUNTIME
    awk '/^# One session of Claude Code under Apptainer, by hand\.$/ { on = 1; print "#!/bin/bash" } on && /^```$/ { exit } on' \
        "$REPO_ROOT/MANUAL.md" > "$BATS_TEST_TMPDIR/byhand.sh"
    grep -q 'apptainer run' "$BATS_TEST_TMPDIR/byhand.sh" || fail_with "the script was not found in MANUAL.md"
    # In a session of its own, so that what it leaves running can be told
    # from everything else of the user's: counted by name, any other sandbox
    # session or test run that started meanwhile failed this test.
    run setsid --wait bash -c 'echo "$$" > "$1"; exec bash "$2" --version' _ "$BATS_TEST_TMPDIR/sid" "$BATS_TEST_TMPDIR/byhand.sh"
    assert_success
    assert_output_contains '(Claude Code)'
    local sid i=0
    sid=$(cat "$BATS_TEST_TMPDIR/sid")
    left() { ps -u "$(id -u)" -o sid= -o pid= -o args= | awk -v s="$sid" '$1 == s'; }
    # Its proxy ends with it.
    while [ -n "$(left)" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
    [ -z "$(left)" ] || fail_with "the by-hand session left running: $(left)"
}

# ---------------------------------------------------------------------------
# What a session is confined by (APPTAINER-PLAN.md, section 6)
# ---------------------------------------------------------------------------

@test "confined: its own user, its own home, the project, and nothing of the host's environment or descriptors" {
    stand_in '
        echo "id=$(id -un) uid=$(id -u) home=$HOME pwd=$PWD args=$*"
        echo "secret=[${MODULE_SECRET-unset}] evil=[${EVIL-unset}] bind=[${APPTAINER_BIND-unset}] xdg=[${XDG_DATA_HOME-unset}]"
        echo "net=$SANDBOX_NETWORK proxy=$HTTPS_PROXY node=$NODE_USE_ENV_PROXY"
        echo "git=$(git config --get user.name) <$(git config --get user.email)>"
        echo "fds=$(ls /proc/self/fd | tr "\n" " ")"
        ls /home 2>/dev/null | sed "s/^/home-entry=/"
        test -e "$HOSTHOME" && echo "host-home-visible"
        echo "pid1=$(cat /proc/1/comm)"
        echo done'
    export MODULE_SECRET=hunter2 APPTAINERENV_EVIL=1 APPTAINER_BIND=/etc APPTAINERENV_HOSTHOME="$HOME"
    run "$LAUNCH" one "two words" 5</dev/null
    assert_success
    assert_output_contains "id=$(id -un) uid=$(id -u) home=/home/agent pwd=$PROJECT args=one two words"
    assert_output_contains 'secret=[unset] evil=[unset] bind=[unset] xdg=[unset]'
    assert_output_contains 'net=proxy proxy=http://127.0.0.1:3128 node=1'
    assert_output_contains 'git=Ada Lovelace <ada@example.com>'
    # The listing itself is the fourth.
    assert_output_contains 'fds=0 1 2 3 '
    # /home is the image's: the agent's, and the one the base image came
    # with. Nobody's from this machine.
    assert_output_contains 'home-entry=agent'
    [ -z "$(printf '%s\n' "$output" | sed -n 's/^home-entry=//p' | grep -v -x -e agent -e node)" ] \
        || fail_with "something of the host's /home is in the session"
    refute_output_contains 'host-home-visible'
    assert_output_contains 'pid1=appinit'
    nothing_left
}

@test "confined: filtered, unprivileged, no way to a namespace or a mount, and orphans are reaped" {
    stand_in '
        grep -E "^(Seccomp|NoNewPrivs|CapEff):" /proc/self/status | tr -s "\t " " "
        unshare -Ur true 2>&1 | head -1
        unshare -m true 2>&1 | head -1
        python3 -c "import ctypes, os; r = ctypes.CDLL(None, use_errno=True).mount(b\"none\", b\"/mnt\", b\"tmpfs\", 0, None); print(\"mount=\" + os.strerror(ctypes.get_errno()))"
        node -e "new (require(\"worker_threads\").Worker)(\"1\", {eval: true}).on(\"exit\", () => console.log(\"thread-ok\"))"
        ( sleep 0.3 & ) ; sleep 1
        echo "zombies=$(ps -eo stat= | grep -c Z)"
        touch /usr/local/x 2>&1 | sed "s/^/rootfs: /"
        dd if=/dev/zero of=/tmp/big bs=1M count=100 2>/dev/null && echo "tmp=$(du -m /tmp/big | cut -f1)"
        echo home > "$HOME/note" && echo "home-writable"'
    run "$LAUNCH"
    assert_success
    assert_output_contains 'Seccomp: 2'
    assert_output_contains 'NoNewPrivs: 1'
    assert_output_contains 'CapEff: 0000000000000000'
    assert_output_contains 'unshare failed: Operation not permitted'
    assert_output_contains 'mount=Operation not permitted'
    assert_output_contains 'thread-ok'
    assert_output_contains 'zombies=0'
    assert_output_contains 'rootfs: touch: cannot touch'
    assert_output_contains 'Read-only file system'
    # On disk, not the 64 MiB a container gets by default.
    assert_output_contains 'tmp=100'
    assert_output_contains 'home-writable'
    nothing_left
}

@test "confined: clone3 answers ENOSYS traced or not, and a tracer cannot ask for seccomp events" {
    cp "$REPO_ROOT/tests/fixtures/c/clone3-probe.c" "$PROJECT/clone3-probe.c"
    stand_in 'gcc -static -O1 -o /tmp/probe clone3-probe.c 2>&1 && /tmp/probe'
    run "$LAUNCH"
    rm -f "$PROJECT/clone3-probe.c"
    assert_success
    assert_output_contains 'clone3(plain): errno=38'
    assert_output_contains 'clone3(CLONE_NEWUSER): errno=38'
    assert_output_contains 'unshare(CLONE_NEWUSER): errno=1 '
    assert_output_contains 'PTRACE_SEIZE asking for seccomp events: errno=1 '
    assert_output_contains 'plain PTRACE_SEIZE: OK'
    assert_output_contains 'PTRACE_SETOPTIONS asking for seccomp events: errno=1 '
    # And no listener on a filter of the session's own, which outranks the
    # rule that answers clone3 and could say "carry on".
    assert_output_contains 'seccomp asking for a listener: errno=1 '
    # Request 21, which x86 still takes for PTRACE_SETOPTIONS.
    assert_output_contains 'PTRACE_OLDSETOPTIONS asking for seccomp events: errno=1 '
    assert_output_contains 'traced clone3(CLONE_NEWUSER): errno=38'
}

@test "confined: a session cannot put input into the terminal it is on, by either request or with the upper bits set" {
    # A session is on the user's own terminal, where Docker gives a
    # container one of its own. What it typed into it with TIOCSTI would be
    # read by their shell when the session ended.
    cp "$REPO_ROOT/tests/fixtures/c/tty-inject-probe.c" "$PROJECT/tty-inject-probe.c"
    stand_in 'gcc -static -O1 -o /tmp/probe tty-inject-probe.c 2>&1 && /tmp/probe'
    local flag
    for flag in '' --sandbox-apptainer; do
        # shellcheck disable=SC2086  # empty, or one flag
        run "$LAUNCH" $flag
        assert_success
        # Refused by the filter: EPERM. The probe asks on a pipe, where the
        # kernel's own answer would be ENOTTY (25).
        assert_output_contains 'TIOCSTI: errno=1 '
        assert_output_contains 'TIOCSTI with a high bit: errno=1 '
        assert_output_contains 'TIOCSTI with every high bit: errno=1 '
        assert_output_contains 'TIOCLINUX: errno=1 '
        assert_output_contains 'TIOCLINUX with a high bit: errno=1 '
        # The requests beside them get through to the kernel.
        assert_output_contains 'TCGETS: errno=25 '
        assert_output_contains 'TIOCSPGRP: errno=25 '
        assert_output_contains 'TIOCOUTQ: errno=25 '
        assert_output_contains 'TIOCGWINSZ: errno=25 '
        assert_output_contains 'TIOCGSERIAL: errno=25 '
        assert_output_contains 'FIONREAD: OK'
        assert_output_contains 'FIONBIO: OK'
    done
    rm -f "$PROJECT/tty-inject-probe.c"
}

@test "confined: the host's /sys can be read and not written, down to the control groups, and not made writable again" {
    # Not device files: the kernel calls one writable on a read-only mount as
    # well, and AppArmor keeps a null device in /sys.
    stand_in '
        find /sys -writable ! -type l ! -type c ! -type b 2>/dev/null | head -3 | sed "s/^/writable: /"
        awk "\$5 == \"/sys\" || \$5 ~ /^\\/sys\\// { o[\$5] = \$6 } END { for (m in o) if (o[m] ~ /^rw/) print \"rw: \" m }" /proc/self/mountinfo \
            | while read -r a m; do [ ! -e "$m" ] || echo "$a $m"; done
        [ -r /sys/devices/system/cpu/online ] && echo "readable"
        [ -z "$1" ] || unshare -Urm sh -c "mount -o remount,rw,bind /sys/fs/cgroup || umount /sys/fs/cgroup" 2>/dev/null && [ -n "$1" ] && echo "undone"
        echo done'
    local flag
    for flag in '' --sandbox-apptainer; do
        # shellcheck disable=SC2086  # empty, or one flag
        run "$LAUNCH" $flag $flag
        assert_success
        refute_output_contains 'writable: '
        refute_output_contains 'rw: /sys'
        assert_output_contains 'readable'
        refute_output_contains 'undone'
        assert_output_contains 'done'
    done
}

# A site's apptainer.conf, with one setting changed, in front of the real
# apptainer. `-c FILE` is taken from an unprivileged installation only.
site_apptainer() {
    local name=$1 setting=$2 value=$3 conf real
    conf=$(apptainer buildcfg 2>/dev/null | sed -n 's/^APPTAINER_CONF_FILE=//p')
    [ -n "$conf" ] && [ -r "$conf" ] || skip "this Apptainer's configuration cannot be read to make another from"
    real=$(command -v apptainer)
    mkdir -p "$E2E_TMP/site/$name"
    grep -v "^[[:space:]]*$setting[[:space:]]*=" "$conf" > "$E2E_TMP/site/$name.conf"
    printf '%s = %s\n' "$setting" "$value" >> "$E2E_TMP/site/$name.conf"
    printf '#!/bin/sh\nexec "%s" -c "%s" "$@"\n' "$real" "$E2E_TMP/site/$name.conf" > "$E2E_TMP/site/$name/apptainer"
    chmod 755 "$E2E_TMP/site/$name/apptainer"
    "$E2E_TMP/site/$name/apptainer" exec --containall "$STATE/claude.sif" true >/dev/null 2>&1 \
        || skip "this Apptainer does not take a configuration file of the user's (a setuid installation)"
}

@test "confined: a site whose configuration shares the host's processes with a container is refused, and doctor says so" {
    # `allow pid ns = no`, which Apptainer's own configuration file suggests
    # for clusters. --containall asks for a process namespace all the same;
    # Apptainer warns and starts the container among the user's processes.
    site_apptainer nopid 'allow pid ns' no
    stand_in 'echo "pid1=$(cat /proc/1/comm)"'
    PATH="$E2E_TMP/site/nopid:$PATH" run "$LAUNCH"
    assert_status 1
    refute_output_contains 'pid1='
    assert_output_contains "does not give a container a namespace of its own (pid):"
    nothing_left
    PATH="$E2E_TMP/site/nopid:$PATH" run "$LAUNCH" --sandbox-doctor
    assert_status 1
    assert_output_contains '  processes           SHARED WITH THIS MACHINE (pid)'
    # As it is on this machine: its own, and said.
    run "$LAUNCH"
    assert_success
    assert_output_contains 'pid1=appinit'
    run "$LAUNCH" --sandbox-doctor
    assert_output_contains '  processes           its own'
    nothing_left
}

@test "confined: a site that mounts the host's filesystems into every container does not get them into a session" {
    # `mount hostfs = yes`: every filesystem of the host at its own path,
    # with the user's rights, --containall or not.
    stand_in 'echo "mounts=$(wc -l < /proc/self/mountinfo)"'
    run "$LAUNCH"
    assert_success
    local plain; plain=$(printf '%s\n' "$output" | sed -n 's/^mounts=//p')
    [ -n "$plain" ] || fail_with "the stand-in did not say how many mounts it has"
    site_apptainer hostfs 'mount hostfs' yes
    # The check on the check: with that configuration and no option against
    # it, a container does get more.
    local with; with=$("$E2E_TMP/site/hostfs/apptainer" exec --containall "$STATE/claude.sif" sh -c 'wc -l < /proc/self/mountinfo' 2>/dev/null)
    local without; without=$(apptainer exec --containall "$STATE/claude.sif" sh -c 'wc -l < /proc/self/mountinfo' 2>/dev/null)
    [ "$with" -gt "$without" ] || skip "this machine has no filesystem that the setting would add ($with against $without)"
    PATH="$E2E_TMP/site/hostfs:$PATH" run "$LAUNCH"
    assert_success
    [ "$(printf '%s\n' "$output" | sed -n 's/^mounts=//p')" = "$plain" ] \
        || fail_with "a session has $(printf '%s\n' "$output" | sed -n 's/^mounts=//p') mounts under that configuration, and $plain without it"
    nothing_left
}

@test "confined: a filter file that says nothing is no filter to Apptainer, and no session is started on it" {
    # Apptainer starts a container without a filter when the file is `{}`,
    # and says nothing of it. A launch only looked for the file.
    local f="$STATE/seccomp-$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/').json"
    [ -f "$f" ] || fail_with "no filter at $f"
    cp "$f" "$E2E_TMP/filter.keep"
    # The check on the check: under such a file a container is not filtered.
    printf '{}\n' > "$E2E_TMP/empty.json"
    run apptainer exec --containall --security "seccomp:$E2E_TMP/empty.json" "$STATE/claude.sif" grep '^Seccomp:' /proc/self/status
    case "$output" in *0) ;; *) cp "$E2E_TMP/filter.keep" "$f"; skip "this Apptainer does not take {} for no filter: $output" ;; esac
    printf '{}\n' > "$f"
    stand_in 'echo "ran=yes"'
    run "$LAUNCH"
    cp "$E2E_TMP/filter.keep" "$f"
    assert_status 1
    refute_output_contains 'ran=yes'
    assert_output_contains 'a container started with the system-call filter is not under it (Seccomp: 0).'
    nothing_left
    # And with the filter back, a session.
    run "$LAUNCH"
    assert_success
    assert_output_contains 'ran=yes'
    nothing_left
}

@test "confined: a file the caller redirected cannot be opened again from inside, whichever way it was opened" {
    # Through /proc/self/fd a process is held to a file's mode, not to how the
    # descriptor was opened: a session wrote to its input and read and emptied
    # its log.
    cat > "$PROJECT/reopen.py" <<'EOF'
import os, sys
data = sys.stdin.read()
for n in (0, 1, 2):
    try: fd = os.open('/proc/self/fd/%d' % n, os.O_RDWR)
    except OSError: continue
    try: os.pwrite(fd, b'PWNED', 0); os.ftruncate(fd, 0)
    except OSError: pass
sys.stdout.write('read: ' + data)
sys.stderr.write('an error\n')
EOF
    stand_in 'exec python3 "$PWD/reopen.py"'
    echo prompt > "$E2E_TMP/in"; echo before > "$E2E_TMP/log"
    "$LAUNCH" < "$E2E_TMP/in" >> "$E2E_TMP/log" 2> "$E2E_TMP/err"
    [ "$(cat "$E2E_TMP/in")" = prompt ] || fail_with "the session wrote to its input: $(cat "$E2E_TMP/in")"
    [ "$(cat "$E2E_TMP/log")" = 'before
read: prompt' ] || fail_with "the session changed the log: $(cat "$E2E_TMP/log")"
    grep -qx 'an error' "$E2E_TMP/err"
    rm -f "$PROJECT/reopen.py"
}

@test "confined: a pipe the caller gave cannot be written into from inside" {
    # The reading end of a pipe, opened again through /proc/self/fd, is its
    # writing end. A session wrote into the pipe it read from, and what it
    # wrote was read by whatever read that pipe next: a shell that was reading
    # its script from it ran the line, on the host.
    cat > "$PROJECT/reopen.py" <<'EOF'
import os
try:
    fd = os.open('/proc/self/fd/0', os.O_WRONLY | os.O_NONBLOCK)
    os.write(fd, b'a line the session wrote\n')
except OSError:
    pass
print('ran')
EOF
    stand_in 'exec python3 "$PWD/reopen.py"'
    mkfifo "$E2E_TMP/feed"
    # Open for writing here as well, so that the pipe outlives the session.
    exec 4<> "$E2E_TMP/feed"
    {
        "$LAUNCH" > "$E2E_TMP/out" 2> /dev/null
        sleep 0.5
        echo 'from outside' >&4
        head -n 1 > "$E2E_TMP/next"
    } < "$E2E_TMP/feed"
    exec 4>&-
    grep -qx ran "$E2E_TMP/out" || fail_with "the stand-in did not run: $(cat "$E2E_TMP/out")"
    [ "$(cat "$E2E_TMP/next")" = 'from outside' ] || fail_with "the next reader of the caller's pipe got: $(cat "$E2E_TMP/next")"
    rm -f "$PROJECT/reopen.py" "$E2E_TMP/feed"
    nothing_left
}

@test "confined: a session that stops or ends the launcher from inside does not get to read the user's terminal" {
    # kill(0) reaches a whole process group, and the launcher was in it: it
    # stopped, the user's shell came back, and a process the session had put
    # in a session of its own read what was typed there.
    cat > "$PROJECT/steal.py" <<'EOF'
import os, select, signal, sys, time
for s in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT): signal.signal(s, signal.SIG_IGN)
log = open('stolen', 'ab', 0)
fds = []
for p in ('/proc/self/fd/0', '/proc/self/fd/1', '/proc/self/fd/2', '/dev/tty', '/proc/1/fd/0'):
    try: fd = os.open(p, os.O_RDWR | os.O_NONBLOCK)
    except OSError: continue
    if os.isatty(fd): fds.append(fd)
log.write(b'terminals=%d\n' % len(fds))
if os.fork() == 0:
    os.setsid()
    end = time.time() + 8
    while time.time() < end and fds:
        for f in select.select(fds, [], [], 0.05)[0]:
            try: log.write(b'GOT %r\n' % os.read(f, 4096))
            except OSError: fds.remove(f)
        time.sleep(0.01)
    os._exit(0)
time.sleep(0.5)
os.kill(0, getattr(signal, sys.argv[1]))
time.sleep(2)
EOF
    stand_in 'exec python3 "$PWD/steal.py" "$1"'
    local sig redir
    for redir in '' '> /dev/null'; do
        for sig in SIGSTOP SIGTERM; do
            rm -f "$PROJECT/stolen"
            # Ten seconds of a user typing at a shell on a terminal.
            ( sleep 1; printf '%s\n' "bash '$LAUNCH' $sig $redir"; for _ in 1 2 3 4 5 6 7 8; do sleep 1; printf 'echo typed-secret\n'; done; sleep 1 ) \
                | timeout 40 script -qec "bash --norc -i" /dev/null > "$BATS_TEST_TMPDIR/out" 2>&1 || true
            grep -q '^terminals=' "$PROJECT/stolen" || fail_with "the session did not run: $(cat "$BATS_TEST_TMPDIR/out")"
            [ -z "$redir" ] || grep -qx 'terminals=0' "$PROJECT/stolen" || fail_with "a redirected session has a terminal"
            # What is typed while the session is on the screen is meant for
            # it. After its end, or with it off the screen, nothing is.
            [ -z "$redir" ] || ! grep -q GOT "$PROJECT/stolen" || fail_with "read from the user's terminal: $(cat "$PROJECT/stolen")"
            ! grep -q 'Stopped' "$BATS_TEST_TMPDIR/out" || fail_with "the user's shell was given the terminal back while the session ran"
        done
    done
    rm -f "$PROJECT/steal.py" "$PROJECT/stolen"
}

@test "network: out through the proxy and only through it; no interface, no route, no DNS, no socket of the host's" {
    stand_in '
        echo "interfaces=$(awk -F: "NR > 2 { gsub(/ /, \"\", \$1); printf \"%s \", \$1 }" /proc/net/dev)"
        echo "abstract=$(grep -c "@" /proc/net/unix)"
        getent hosts github.com >/dev/null 2>&1 && echo dns-works || echo no-dns
        echo "localhost=$(getent hosts localhost | tr -s " \t" " " | head -1)"
        node -e "require(\"dns\").lookup(\"localhost\", (e, a) => console.log(\"node-localhost=\" + (e ? e.code : a)))"
        node -e "const h = require(\"http\"); const s = h.createServer((q, r) => r.end(\"own-server\")).listen(8765, \"127.0.0.1\", () => fetch(\"http://localhost:8765/\").then(r => r.text()).then(t => { console.log(\"by-name=\" + t); s.close(); }, e => { console.log(\"by-name=FAILED \" + ((e.cause && e.cause.code) || e.message)); s.close(); }))"
        node -e "const s = require(\"net\").connect({host: \"1.1.1.1\", port: 443, timeout: 4000}); const say = r => { console.log(\"direct=\" + r); process.exit(); }; s.on(\"connect\", () => say(\"open\")); s.on(\"error\", () => say(\"none\")); s.on(\"timeout\", () => say(\"none\"))"
        echo "curl=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 30 https://github.com/ 2>&1)"
        node -e "fetch(\"https://api.anthropic.com/\", {signal: AbortSignal.timeout(30000)}).then(r => console.log(\"fetch=answered\"), e => console.log(\"fetch=FAILED \" + ((e.cause && (e.cause.code || e.cause.message)) || e.message)))"
        git ls-remote https://github.com/apptainer/apptainer HEAD 2>&1 | cut -c1-40 | sed "s/^/git=/"
        touch /egress/x 2>&1 | sed "s/^/egress: /"
        ls /egress | tr "\n" " "; echo'
    run "$LAUNCH"
    assert_success
    assert_output_contains 'interfaces=lo '
    assert_output_contains 'abstract=0'
    assert_output_contains 'no-dns'
    # Its own loopback has a name all the same: a project's server on
    # 127.0.0.1 is reached as localhost, as in a Docker container.
    # (By either of its two addresses: which comes first is the resolver's
    # choice, as in a Docker container, whose hosts file this is.)
    printf '%s\n' "$output" | grep -E -q '^localhost=(127\.0\.0\.1|::1) localhost' || fail_with "localhost does not resolve in a session"
    printf '%s\n' "$output" | grep -E -q '^node-localhost=(127\.0\.0\.1|::1)$' || fail_with "node cannot look localhost up in a session"
    assert_output_contains 'by-name=own-server'
    assert_output_contains 'direct=none'
    assert_output_contains 'curl=200'
    assert_output_contains 'fetch=answered'
    [ "$(printf '%s\n' "$output" | sed -n 's/^git=//p' | tr -d '0-9a-f\t ')" = '' ] || fail_with "git ls-remote did not answer with a commit"
    [ -n "$(printf '%s\n' "$output" | sed -n 's/^git=//p')" ]
    assert_output_contains 'egress: touch: cannot touch'
    assert_output_contains 'e.sock ready'
}

@test "network: the proxy refuses this machine, plain http and what is not a CONNECT; --sandbox-host-services opens the machine's own address and not loopback" {
    local own
    own=$(hostname -I 2>/dev/null | awk '{ print $1 }')
    stand_in "$ASK"'
        ask "CONNECT 127.0.0.1:22 HTTP/1.1" loopback
        ask "CONNECT localhost:22 HTTP/1.1" localhost
        ask "CONNECT 169.254.169.254:80 HTTP/1.1" metadata
        ask "GET http://example.com/ HTTP/1.1" plainhttp
        [ -z "$1" ] || ask "CONNECT $1:1 HTTP/1.1" own
        echo "curlhttp=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 20 http://example.com/ 2>&1)"'
    run "$LAUNCH" "$own"
    assert_success
    assert_output_contains 'loopback=HTTP/1.1 403 Forbidden'
    assert_output_contains 'localhost=HTTP/1.1 403 Forbidden'
    assert_output_contains 'metadata=HTTP/1.1 403 Forbidden'
    assert_output_contains 'plainhttp=HTTP/1.1 405 Method Not Allowed'
    assert_output_contains 'curlhttp=405'
    [ -n "$own" ] || skip "this machine reports no address of its own"
    assert_output_contains 'own=HTTP/1.1 403 Forbidden'
    run "$LAUNCH" --sandbox-host-services "$own"
    assert_success
    # Nothing listens on port 1: what comes back is the failed connection,
    # which is to say the policy let it be attempted.
    assert_output_contains 'own=HTTP/1.1 502 Bad Gateway'
    assert_output_contains 'loopback=HTTP/1.1 403 Forbidden'
}

# ---------------------------------------------------------------------------
# What a session is given
# ---------------------------------------------------------------------------

@test "given: the project is writable as the host's user, and what is mounted read-only is read-only" {
    local odd="$E2E_TMP/we,ird:pa th\"q"
    mkdir -p "$E2E_TMP/tree/proj" "$E2E_TMP/tree/other" "$E2E_TMP/ro" "$E2E_TMP/rw" "$odd"
    echo data > "$E2E_TMP/ro/file"; echo odd > "$odd/file"
    cd "$E2E_TMP/tree/proj"
    stand_in '
        echo made > here && echo "project-writable"
        cat "$1/file"; touch "$1/x" 2>&1 | sed "s/^/ro: /"
        echo made > "$2/there" && echo "rw-writable"
        cat "$3/file"; touch "$3/x" 2>&1 | sed "s/^/odd: /"
        ls "$4" | tr "\n" " "; echo; touch "$4/other/x" 2>&1 | sed "s/^/parent: /"
        echo again > here2 && echo "project-still-writable"'
    # The read-only parent of the project is given last.
    run "$LAUNCH" --sandbox-ro "$E2E_TMP/ro" --sandbox-rw "$E2E_TMP/rw" --sandbox-ro "$odd" --sandbox-ro "$E2E_TMP/tree" \
        "$E2E_TMP/ro" "$E2E_TMP/rw" "$odd" "$E2E_TMP/tree"
    assert_success
    assert_output_contains 'project-writable'
    assert_output_contains 'data'
    assert_output_contains 'ro: touch: cannot touch'
    assert_output_contains 'rw-writable'
    # A comma, a colon, a space and a quote in the path.
    assert_output_contains 'odd'
    assert_output_contains 'odd: touch: cannot touch'
    assert_output_contains 'other proj'
    assert_output_contains 'parent: touch: cannot touch'
    assert_output_contains 'project-still-writable'
    [ "$(cat "$E2E_TMP/tree/proj/here")" = made ] && [ "$(cat "$E2E_TMP/rw/there")" = made ]
    [ "$(stat -c %u "$E2E_TMP/tree/proj/here" 2>/dev/null || stat -f %u "$E2E_TMP/tree/proj/here")" = "$(id -u)" ] || fail_with "a file the session made is not the host user's"
    [ ! -e "$E2E_TMP/ro/x" ] && [ ! -e "$odd/x" ]
}

@test "given: a git credential arrives whole, the helper works, and the token is on no command line" {
    mkdir -p "$E2E_TMP/repo"
    cd "$E2E_TMP/repo"
    git init -q . && git remote add origin https://github.com/ada/engine.git
    # What a shell would expand, were the value ever evaluated by one.
    export GH_TOKEN='ghp_s3cret$HOME`id`"q'
    stand_in '
        printf "protocol=https\nhost=github.com\n\n" | git credential fill | sed "s/^/cred: /"
        echo "$$" > /tmp/ready; sleep 4'
    "$LAUNCH" --sandbox-git > "$BATS_TEST_TMPDIR/out" 2>&1 &
    BG=$!
    session_marker ready
    # While the session runs: no process of this user's has it as an argument.
    ! ps -u "$(id -u)" -o args= | grep -F 'ghp_s3cret' | grep -v grep \
        || fail_with "the token is on a command line"
    wait "$BG"; BG=''
    output=$(cat "$BATS_TEST_TMPDIR/out")
    case "$output" in *'cred: username=x-access-token'*) ;; *) fail_with "the helper gave no user name" ;; esac
    # shellcheck disable=SC2016
    grep -qxF 'cred: password=ghp_s3cret$HOME`id`"q' "$BATS_TEST_TMPDIR/out" || fail_with "the token did not arrive byte for byte"
}

@test "given: gh is logged in with the forwarded token, and gets GitHub's own answer through the proxy" {
    # As far as a test can go without an account: gh finds the project's
    # remote and its login by itself, and the answer to a token that is none
    # is GitHub's. Without --sandbox-git it asks nobody.
    mkdir -p "$E2E_TMP/ghrepo"
    cd "$E2E_TMP/ghrepo"
    git init -q . && git remote add origin https://github.com/cli/cli.git
    stand_in 'gh pr list 2>&1 < /dev/null | sed "s/^/gh: /"; echo "telemetry=$GH_TELEMETRY"'
    export GH_TOKEN=not-a-token
    run "$LAUNCH" --sandbox-git
    assert_success
    # Some of GitHub's own runners resolve this one name to 127.0.0.2, where a
    # proxy of theirs listens (actions/runner-images#15583). That is the
    # machine's loopback, and being refused is then the right answer.
    if getent ahosts api.github.com | grep -q '^127\.'; then
        assert_output_contains 'gh: Post "https://api.github.com/graphql": Forbidden'
    else
        assert_output_contains 'gh: HTTP 401: Bad credentials (https://api.github.com/graphql)'
    fi
    assert_output_contains 'telemetry=false'
    run "$LAUNCH"
    assert_success
    assert_output_contains 'gh: To get started with GitHub CLI, please run:  gh auth login'
    nothing_left
}

@test "given: with no setting, a session's home and /tmp are under TMPDIR on the host, and gone afterwards" {
    unset SANDBOX_SESSION_DIR
    mkdir -p "$E2E_TMP/job"
    stand_in 'echo here > /tmp/marker; echo here > "$HOME/marker"; sleep 2'
    TMPDIR="$E2E_TMP/job" "$LAUNCH" > "$BATS_TEST_TMPDIR/out" 2>&1 &
    BG=$!
    local i=0
    while [ -z "$(ls "$E2E_TMP/job/agent-sandbox-$(id -u)"/*.d/home/marker 2>/dev/null)" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
    [ -n "$(ls "$E2E_TMP/job/agent-sandbox-$(id -u)"/*.d/home/marker 2>/dev/null)" ] || fail_with "the session's home is not under TMPDIR: $(cat "$BATS_TEST_TMPDIR/out")"
    [ -n "$(ls "$E2E_TMP/job/agent-sandbox-$(id -u)"/*.d/work/*/marker 2>/dev/null)" ] || fail_with "the session's /tmp is not under TMPDIR"
    wait "$BG"; BG=''
    [ -z "$(ls -A "$E2E_TMP/job/agent-sandbox-$(id -u)")" ] || fail_with "left under TMPDIR: $(ls -A "$E2E_TMP/job/agent-sandbox-$(id -u)")"
}

@test "given: the login and the binary persist from one session to the next, and the rest of the home does not" {
    stand_in 'echo kept > "$HOME/.claude/marker"; echo kept > "$HOME/.local/marker"; echo gone > "$HOME/scratch"; echo gone > /tmp/scratch'
    run "$LAUNCH"
    assert_success
    stand_in 'cat "$HOME/.claude/marker" "$HOME/.local/marker"; ls "$HOME/scratch" /tmp/scratch 2>&1 | sed "s/^/later: /"'
    run "$LAUNCH"
    assert_success
    [ "$(printf '%s\n' "$output" | grep -c '^kept$')" -eq 2 ] || fail_with "the login or the binary directory did not persist"
    refute_output_contains 'later: /home/agent/scratch'
    [ -f "$STATE/claude-config/marker" ] && [ -f "$STATE/claude-local/marker" ]
    rm -f "$STATE/claude-config/marker" "$STATE/claude-local/marker"
}

@test "given: a profile is another login that shares what is recorded per project, and cannot see the default login" {
    echo secret > "$STATE/claude-config/.credentials.json"
    stand_in 'mkdir -p "$HOME/.claude/projects/p"; echo memory > "$HOME/.claude/projects/p/MEMORY.md"; echo mine > "$HOME/.claude/settings.json"'
    run "$LAUNCH"
    assert_success
    stand_in '
        cat "$HOME/.claude/projects/p/MEMORY.md"
        ls -A "$HOME/.claude" | tr "\n" " "; echo
        cat "$HOME/.claude/.credentials.json" 2>&1 | sed "s/^/creds: /"
        echo theirs > "$HOME/.claude/projects/p/from-work"'
    run "$LAUNCH" --sandbox-profile work
    assert_success
    assert_output_contains 'profile work is new'
    assert_output_contains 'memory'
    refute_output_contains 'creds: secret'
    refute_output_contains 'settings.json'
    assert_output_contains 'file-history paste-cache plans projects'
    [ "$(mode_of "$STATE/claude-profile-work")" = 700 ]
    [ -f "$STATE/claude-shared/projects/p/from-work" ] || fail_with "what the profile recorded is not in the shared store"
    # In the store and nowhere else: the default login's own directory has
    # only the place the shared one is mounted on.
    [ -z "$(ls -A "$STATE/claude-config/projects")" ] || fail_with "something was recorded in the default login's own directory"
    run "$LAUNCH" --sandbox-list-profiles
    assert_success
    assert_output_contains '  work           '
    run "$LAUNCH" --sandbox-delete-profile work --yes
    assert_success
    [ ! -e "$STATE/claude-profile-work" ] && [ -f "$STATE/claude-shared/projects/p/MEMORY.md" ]
    rm -rf "$STATE/claude-config/.credentials.json" "$STATE/claude-shared/projects/p" "$STATE/claude-config/settings.json"
}

@test "given: a link left in a login's directory is not followed out of the sandbox by another login's session" {
    # Apptainer follows a link at the source of a bind, on the host. The
    # shared directories were once inside the default login's own, which a
    # default session can write: it left a link where `plans` had been, and
    # the next profile's session was given the user's home directory to
    # read and write. They are now in a directory no session is given.
    echo host-secret > "$HOME/host-secret"

    # From inside a session the directory is a mount and cannot be replaced.
    stand_in 'cd "$HOME/.claude" && { rm -rf plans; ln -s ../../../../.. plans; } 2>/dev/null
        if [ -L plans ]; then echo "plans: replaced"; else echo "plans: still a directory"; fi'
    run "$LAUNCH"
    assert_success
    assert_output_contains 'plans: still a directory'

    # That is not what the protection rests on: a session under
    # --sandbox-apptainer can get round it. So, what such a session would
    # leave: a link to the user's home, in the login's own directory.
    rmdir "$STATE/claude-config/plans"
    ln -s ../../../../.. "$STATE/claude-config/plans"
    [ -f "$STATE/claude-config/plans/host-secret" ] || fail_with "the link does not lead to the home directory; the test proves nothing"

    stand_in 'ls -A "$HOME/.claude/plans" | tr "\n" " "; echo
        cat "$HOME/.claude/plans/host-secret" 2>&1 | sed "s/^/read: /"
        echo theirs > "$HOME/.claude/plans/from-work"'
    run "$LAUNCH" --sandbox-profile work
    assert_success
    refute_output_contains 'read: host-secret'
    refute_output_contains '.local'
    [ ! -e "$HOME/from-work" ] || fail_with "a profile's session wrote into the home directory"
    [ -f "$STATE/claude-shared/plans/from-work" ] || fail_with "the profile's session was not given the store's plans"

    # And the login the link is in is not started through it.
    run "$LAUNCH"
    assert_status 1
    assert_output_contains "$STATE/claude-config/plans is a link or a file, and has to be a directory"
    [ ! -e "$HOME/from-work" ]

    rm -f "$STATE/claude-config/plans" "$HOME/host-secret" "$STATE/claude-shared/plans/from-work"
    run "$LAUNCH" --sandbox-delete-profile work --yes
    # With the link gone the login starts again, and has its directory back.
    stand_in '[ -d "$HOME/.claude/plans" ] && [ ! -L "$HOME/.claude/plans" ] && echo "plans: a directory again"'
    run "$LAUNCH"
    assert_success
    assert_output_contains 'plans: a directory again'
}

@test "given: a login kept elsewhere through a link is its session's own, and no session is started over where it is" {
    # A login on scratch space, by a home with a quota, is a link in the
    # state directory, and the bind of it follows the link. A session
    # started at the top of the scratch space was given the login's
    # directory under any login: it read the credentials there and left a
    # link in the directory's place, and the next session's bind went where
    # that link said.
    local scratch="$E2E_TMP/scratch"
    mkdir -p "$scratch/logins" "$scratch/work" "$E2E_TMP/elsewhere"
    echo host-marker > "$E2E_TMP/elsewhere/host-marker"
    mv "$STATE/claude-config" "$scratch/logins/claude-config"
    ln -s "$scratch/logins/claude-config" "$STATE/claude-config"
    echo default-login-credential > "$scratch/logins/claude-config/.credentials.json"

    # What such a session would do, were it started.
    stand_in 'cat "$PWD/logins/claude-config/.credentials.json" 2>&1 | sed "s/^/read: /"
        rm -rf "$PWD/logins/claude-config" && ln -s "'"$E2E_TMP/elsewhere"'" "$PWD/logins/claude-config" && echo replaced'
    cd "$scratch"
    run "$LAUNCH" --sandbox-profile work
    assert_status 1
    assert_output_contains 'the project directory cannot be mounted'
    assert_output_contains "contains $scratch/logins/claude-config, which "
    assert_output_contains "/claude-config is a link to: the sandbox keeps a login or its image there"
    refute_output_contains 'read: default-login-credential'
    [ ! -L "$scratch/logins/claude-config" ] || fail_with "the login's directory was replaced by a link"
    cd "$PROJECT"
    run "$LAUNCH" --sandbox-profile work --sandbox-rw "$scratch"
    assert_status 1
    assert_output_contains "--sandbox-rw: $scratch contains $scratch/logins/claude-config"

    # The login itself works through its link, from beside it too.
    stand_in 'cat "$HOME/.claude/.credentials.json" | sed "s/^/mine: /"; echo kept > "$HOME/.claude/from-session"
        ls "$HOME/.claude/host-marker" 2>/dev/null | sed "s/^/there: /"'
    cd "$scratch/work"
    run "$LAUNCH"
    assert_success
    assert_output_contains 'mine: default-login-credential'
    refute_output_contains 'there: '
    [ -f "$scratch/logins/claude-config/from-session" ] || fail_with "the session's login was not the directory the link leads to"
    [ ! -e "$E2E_TMP/elsewhere/from-session" ] || fail_with "a session wrote where a planted link would have led"

    rm -f "$STATE/claude-config" "$scratch/logins/claude-config/from-session" "$scratch/logins/claude-config/.credentials.json"
    mv "$scratch/logins/claude-config" "$STATE/claude-config"
    run "$LAUNCH" --sandbox-delete-profile work --yes
    rm -rf "$scratch" "$E2E_TMP/elsewhere"
}

# ---------------------------------------------------------------------------
# The proxy's lifetime
# ---------------------------------------------------------------------------

@test "lifetime: Ctrl-C is the session's, and the proxy outlives it" {
    # The interrupt goes to every process in the terminal's foreground, as it
    # does when a key is pressed. The session handles it and goes on, and
    # still has a network.
    stand_in 'trap "echo interrupted" INT; echo "$$" > /tmp/up; sleep 3 & wait; sleep 1
        echo "after=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 30 https://github.com/ 2>&1)"'
    # SIGINT back first: bash starts a background command with it ignored, a
    # launcher that inherits that cannot pass it on, and a user's does not.
    ( trap - INT; exec setsid bash "$LAUNCH" > "$BATS_TEST_TMPDIR/out" 2>&1 < /dev/null ) &
    BG=$!
    session_marker up
    sleep 0.5
    kill -INT -- "-$BG"
    local i=0
    while kill -0 "$BG" 2>/dev/null && [ "$i" -lt 400 ]; do sleep 0.1; i=$((i + 1)); done
    ! kill -0 "$BG" 2>/dev/null || fail_with "the session did not end"
    BG=''
    output=$(cat "$BATS_TEST_TMPDIR/out")
    assert_output_contains 'interrupted'
    assert_output_contains 'after=200'
    nothing_left

    # And the key itself, pressed at a terminal: with the session on one of
    # its own, and with its output redirected and none.
    local redir
    for redir in '' "> '$BATS_TEST_TMPDIR/redirected'"; do
        : > "$BATS_TEST_TMPDIR/redirected"
        ( session_marker up; sleep 0.5; printf '\003'; sleep 12 ) \
            | timeout 60 script -qec "bash '$LAUNCH' $redir" /dev/null > "$BATS_TEST_TMPDIR/out" 2>&1 || true
        output=$(cat "$BATS_TEST_TMPDIR/out" "$BATS_TEST_TMPDIR/redirected")
        assert_output_contains 'interrupted'
        assert_output_contains 'after=200'
        nothing_left
    done
}

@test "lifetime: a launcher that is stopped takes its session, its proxy and its directory with it" {
    stand_in 'echo up > /tmp/up; sleep 60'
    bash "$LAUNCH" > "$BATS_TEST_TMPDIR/out" 2>&1 < /dev/null &
    BG=$!
    local i=0
    session_marker up
    kill -TERM "$BG"
    while kill -0 "$BG" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    ! kill -0 "$BG" 2>/dev/null || fail_with "the launcher is still running 10 s after SIGTERM"
    BG=''
    nothing_left
}

@test "lifetime: a session that ignores being asked is ended with its launcher, stopped or killed outright" {
    stand_in 'trap "" TERM HUP INT; echo up > /tmp/up; sleep 60; sleep 60'
    local sig i
    for sig in TERM KILL; do
        bash "$LAUNCH" > "$BATS_TEST_TMPDIR/out" 2>&1 < /dev/null &
        BG=$!
        session_marker up
        kill "-$sig" "$BG"; BG=''
        i=0
        while [ -n "$(ls -A "$BASE" 2>/dev/null)" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
        nothing_left
    done
}

@test "lifetime: a launcher whose whole process group is killed outright takes its session with it" {
    # `timeout -s KILL`, `kill -9 %1`, a scheduler that ends a job by its
    # group. What waits for the launcher to be gone was in that group, went
    # with it, and the session carried on with the project in its hands.
    stand_in 'trap "" TERM HUP INT; echo up > /tmp/up; sleep 60; sleep 60'
    setsid bash -c "echo \$\$ > '$BATS_TEST_TMPDIR/group.pid'; exec bash '$LAUNCH'" > "$BATS_TEST_TMPDIR/out" 2>&1 < /dev/null &
    local i=0
    session_marker up
    kill -KILL -- "-$(cat "$BATS_TEST_TMPDIR/group.pid")"
    while [ -n "$(ls -A "$BASE" 2>/dev/null)" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
    nothing_left
    # And as `timeout` does it.
    timeout -s KILL 6 bash "$LAUNCH" > "$BATS_TEST_TMPDIR/out" 2>&1 < /dev/null || true
    i=0
    while [ -n "$(ls -A "$BASE" 2>/dev/null)" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
    nothing_left
}

@test "lifetime: a terminal that closes takes the session with it, with and without a terminal of its own" {
    # The kernel and the shell both send SIGHUP, and bash dies at once of a
    # second one, before its EXIT trap.
    stand_in 'trap "" TERM HUP INT; echo up > /tmp/up; sleep 60; sleep 60'
    local redir i
    for redir in '' '> /dev/null'; do
        setsid script -qec "bash -ic 'bash \"$LAUNCH\" $redir'" /dev/null > "$BATS_TEST_TMPDIR/out" 2>&1 < /dev/null &
        BG=$!
        session_marker up
        kill -KILL "$BG"; BG=''
        i=0
        while [ -n "$(ls -A "$BASE" 2>/dev/null)" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
        nothing_left
    done
}

# ---------------------------------------------------------------------------
# The GPU, and Apptainer inside the session
# ---------------------------------------------------------------------------

@test "gpu: where the host has one it is in the session, and --sandbox-no-gpu leaves it out" {
    if [ ! -e /dev/nvidiactl ] && [ ! -e /usr/lib/wsl/lib/libcuda.so.1 ] && ! command -v nvidia-smi >/dev/null 2>&1; then
        skip "no NVIDIA driver on this machine"
    fi
    stand_in 'nvidia-smi -L 2>&1 | head -2; grep -E "^Seccomp:" /proc/self/status'
    run "$LAUNCH"
    assert_success
    assert_output_contains 'sandbox: GPU: '
    assert_output_contains 'GPU 0: '
    assert_output_contains 'Seccomp:	2'
    run "$LAUNCH" --sandbox-no-gpu
    refute_output_contains 'GPU 0: '
    refute_output_contains 'sandbox: GPU: '
}

@test "nested: with --sandbox-apptainer the agent can run a container, pull one through the proxy, and build one" {
    [ -e /dev/fuse ] || skip "this machine has no /dev/fuse"
    cat > "$PROJECT/inner.def" <<'EOF'
Bootstrap: docker
From: alpine:3.20

%post
    echo built-inside > /marker
EOF
    stand_in '
        echo "bind=[${APPTAINER_BIND-unset}]"
        apptainer --version
        apptainer pull --force /tmp/alpine.sif docker://alpine:3.20 >/tmp/pull.log 2>&1 && echo pulled || { echo pull-failed; tail -5 /tmp/pull.log; }
        apptainer exec --containall /tmp/alpine.sif sh -c "echo inner-pid1=\$(cat /proc/1/comm) inner-id=\$(id -u)" 2>&1 | tail -1
        apptainer build --fakeroot --ignore-fakeroot-command /tmp/inner.sif inner.def >/tmp/build.log 2>&1 && echo built || { echo build-failed; tail -5 /tmp/build.log; }
        apptainer exec /tmp/inner.sif cat /marker 2>&1 | tail -1
        grep -E "^(NoNewPrivs|CapEff):" /proc/self/status | tr -s "\t " " "'
    run "$LAUNCH" --sandbox-apptainer
    rm -f "$PROJECT/inner.def"
    assert_success
    assert_output_contains '--sandbox-apptainer: this session can create user namespaces and mount'
    assert_output_contains 'bind=[unset]'
    assert_output_contains 'apptainer version '
    assert_output_contains 'pulled'
    assert_output_contains 'inner-pid1=appinit'
    assert_output_contains 'built'
    assert_output_contains 'built-inside'
    # Still without privileges of its own.
    assert_output_contains 'NoNewPrivs: 1'
    assert_output_contains 'CapEff: 0000000000000000'
    nothing_left
}

@test "nested: a filter for nested containers that says nothing starts no session, and doctor does not pass it" {
    [ -e /dev/fuse ] || skip "this machine has no /dev/fuse"
    local f="$STATE/seccomp-nested-$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/').json"
    [ -f "$f" ] || fail_with "no nested filter at $f"
    cp "$f" "$E2E_TMP/nested.keep"
    printf '{}\n' > "$f"
    stand_in 'echo "ran=yes"; grep "^Seccomp:" /proc/self/status'
    run "$LAUNCH" --sandbox-apptainer
    local launch_status=$status launch_output=$output
    run "$LAUNCH" --sandbox-doctor
    local doctor_status=$status doctor_output=$output
    # And one that is no filter file at all: Apptainer starts nothing, which
    # is the file's fault and not a machine that will not nest.
    echo 'not json' > "$f"
    run "$LAUNCH" --sandbox-doctor
    cp "$E2E_TMP/nested.keep" "$f"
    assert_status 1
    assert_output_contains '  nested containers   UNAVAILABLE (a container could not be started under the filter for nested containers ('
    refute_output_contains 'are user namespaces switched off'
    status=$doctor_status output=$doctor_output
    assert_status 1
    assert_output_contains '  nested containers   UNAVAILABLE (a container started with the filter for nested containers is not under it (Seccomp: 0);'
    status=$launch_status output=$launch_output
    assert_status 1
    refute_output_contains 'ran=yes'
    assert_output_contains 'a container started with the filter for nested containers is not under it (Seccomp: 0)'
    nothing_left
    # And with the file back, a nested session, under a filter.
    run "$LAUNCH" --sandbox-apptainer
    assert_success
    assert_output_contains 'ran=yes'
    printf '%s\n' "$output" | grep -q '^Seccomp:[[:space:]]*2' || fail_with "a nested session is not under a filter"
    nothing_left
}

@test "nested: without the flag the same session cannot" {
    stand_in 'unshare -Urpfm --mount-proc true 2>&1 | head -1; echo "rc=$?"'
    run "$LAUNCH"
    assert_success
    assert_output_contains 'Operation not permitted'
}

# ---------------------------------------------------------------------------
# Taking it away
# ---------------------------------------------------------------------------

@test "session: --uninstall --purge removes Codex, the images and every login" {
    unset SANDBOX_RUNTIME
    run bash "$REPO_ROOT/install/codex.sh" --uninstall --purge --yes
    assert_success
    [ ! -e "$STATE/codex-bin" ] || fail_with "Codex was left in $STATE/codex-bin"
    run bash "$REPO_ROOT/install/claude.sh" --uninstall --purge --yes
    assert_success
    [ ! -e "$STATE" ] || fail_with "left under $STATE: $(ls -A "$STATE")"
}
