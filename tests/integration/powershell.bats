#!/usr/bin/env bats
# The generated PowerShell installers and launchers, driven under pwsh with
# the same fake docker the shell suite uses. They are for Windows alone, whose
# CI runner cannot run what they start, so Linux stands in for it. Not macOS:
# it has nothing to say about Windows, and runs these only because its runner
# happens to have a pwsh.
#
# SANDBOX_TEST_PWSH names the pwsh to use. CI goes through this file twice, with
# the vendored one and with a current one: they differ in what they do.

load '../helper'

setup() {
    common_setup
    [ "$(uname -s)" != Darwin ] || skip "the PowerShell side is for Windows, and is tested on Linux"
    if [ -n "${SANDBOX_TEST_PWSH:-}" ]; then PWSH=$SANDBOX_TEST_PWSH
    elif [ -x "$REPO_ROOT/.bin/pwsh" ]; then PWSH="$REPO_ROOT/.bin/pwsh"
    elif command -v pwsh >/dev/null 2>&1; then PWSH=$(command -v pwsh)
    else skip "pwsh not available (run tools/fetch-tools.sh --with-pwsh)"; fi

    export SANDBOX_FAKE_PLATFORM=windows
    export SANDBOX_FAKE_HOME="$HOME"
    export SANDBOX_FAKE_USER=testuser
    export SANDBOX_STATE_DIR="$HOME/state"
    export SANDBOX_FAKE_USERPATH_FILE="$TESTDIR/userpath"
    export SANDBOX_FAKE_UPSTREAM=fail
    export SANDBOX_FAKE_NPM=1.2.3
    export FAKE_DOCKER_ARGV="$TESTDIR/docker.argv"
    export FAKE_DOCKER_ENV="$TESTDIR/docker.env"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"
    unset SANDBOX_FAKE_PSVERSION SANDBOX_FAKE_PWSH SANDBOX_FAKE_SYSTEM_DIR SANDBOX_FAKE_INSTALLER
    DF="$HOME/claude-sandbox/Dockerfile"
    LAUNCHER="$HOME/bin/claude-sandbox.ps1"
    SHIM="$HOME/bin/claude-sandbox.cmd"
    MANIFEST="$HOME/state/claude.manifest"
}
teardown() { common_teardown; }

ps_install() {
    local agent=$1; shift
    run "$PWSH" -NoProfile -File "$REPO_ROOT/install/$agent.ps1" "$@"
}

@test "ps: the launcher is written with a byte order mark, and nothing a container reads is" {
    # The launcher refuses Windows PowerShell 5.1, and 5.1 has to be able to
    # read it to be told so: it takes a script without a mark to be in the
    # machine's old code page, where a dash ends in a quote.
    local agent
    for agent in claude codex; do
        ps_install "$agent"
        assert_success
        [ "$(head -c 3 "$HOME/bin/$agent-sandbox.ps1" | od -An -tx1 | tr -d ' ')" = efbbbf ] || fail_with "$agent: no mark"
        [ "$(head -c 3 "$HOME/$agent-sandbox/Dockerfile" | od -An -tx1 | tr -d ' ')" != efbbbf ] || fail_with "$agent: the Dockerfile has one"
        # And it counts as what the installer wrote: no backup, no "modified".
        ps_install "$agent"
        assert_success
        [ -z "$(ls "$HOME/bin" | grep -F .bak.)" ] || fail_with "a second install took it for edited"
    done
}

# --- preflight -------------------------------------------------------------

@test "ps: refuses to run on a non-Windows host and points at the shell script" {
    SANDBOX_FAKE_PLATFORM=linux ps_install claude
    assert_status 78
    assert_output_contains 'for native Windows'
    assert_output_contains 'install/claude.sh | bash'
}

@test "ps: missing WSL gives the elevated wsl --install instruction" {
    PATH="$(path_without wsl.exe)" ps_install claude
    assert_status 12
    assert_output_contains 'WSL2 is not installed'
    assert_output_contains 'wsl --install'
    assert_output_contains 'PowerShell as Administrator'
}

@test "ps: WSL1-only distributions are named and the upgrade command given" {
    FAKE_WSL_MODE=v1 ps_install claude
    assert_status 12
    assert_output_contains 'still on WSL1'
    assert_output_contains 'wsl --set-version'
}

@test "ps: missing Docker Desktop gives the winget command and the licensing note" {
    PATH="$(path_without docker)" ps_install claude
    assert_status 10
    assert_output_contains 'winget install -e --id Docker.DockerDesktop'
    assert_output_contains 'paid subscription'
}

@test "ps: an unreachable daemon is reported as such" {
    FAKE_DOCKER_INFO_RC=1 ps_install claude
    assert_status 11
    assert_output_contains 'not responding'
    assert_output_contains 'Start Docker Desktop'
}

@test "ps: Windows-container mode is diagnosed precisely and changes nothing" {
    # Mirrors the assertion the windows-latest CI job makes on a real runner,
    # where Docker genuinely is in Windows-container mode.
    FAKE_DOCKER_OSTYPE=windows ps_install claude -NoBuild
    assert_status 11
    assert_output_contains 'Windows-container mode'
    assert_output_contains 'Switch to Linux containers'
    # It must refuse before writing anything at all.
    assert_file_missing "$DF"
    assert_file_missing "$LAUNCHER"
    assert_file_missing "$SHIM"
    assert_file_missing "$MANIFEST"
    refute_docker_ran 'docker build'
}

@test "ps: codex also refuses in Windows-container mode" {
    FAKE_DOCKER_OSTYPE=windows ps_install codex -NoBuild
    assert_status 11
    assert_output_contains 'Switch to Linux containers'
    assert_file_missing "$HOME/codex-sandbox/Dockerfile"
}

# --- install ---------------------------------------------------------------

@test "ps: fresh install writes the Dockerfile, launcher and cmd shim" {
    ps_install claude
    assert_success
    assert_file_exists "$DF"
    assert_file_exists "$LAUNCHER"
    assert_file_exists "$SHIM"
    assert_file_exists "$MANIFEST"
    assert_file_contains "$DF" 'FROM node:24-slim'
    assert_file_contains "$SHIM" 'ExecutionPolicy Bypass'
}

@test "ps: the Dockerfile is written with LF endings and no BOM" {
    ps_install claude
    assert_success
    run bash -c "head -c 3 '$DF' | od -An -tx1 | tr -d ' '"
    [ "$output" != "efbbbf" ]
    refute_file_contains "$DF" $'\r'
}

@test "ps: no UID build args on this route, but the freshness labels are set" {
    ps_install claude
    assert_success
    assert_docker_ran '-t claude-sandbox-testuser'
    assert_docker_ran 'sandbox.dockerfile_sha='
    refute_docker_ran '--build-arg UID='
}

@test "ps: both volumes are created, namespaced per user" {
    ps_install claude
    assert_docker_ran 'volume create claude-config-testuser'
    assert_docker_ran 'volume create claude-local-testuser'
}

@test "ps: the bin directory is added to the user PATH exactly once" {
    ps_install claude
    assert_success
    assert_file_contains "$SANDBOX_FAKE_USERPATH_FILE" "$HOME/bin"
    ps_install claude
    [ "$(tr ';' '\n' < "$SANDBOX_FAKE_USERPATH_FILE" | grep -c "^$HOME/bin$")" -eq 1 ]
}

@test "ps: says how to make the launcher runnable in this session" {
    ps_install claude
    assert_success
    assert_output_contains 'Make claude-sandbox runnable in this terminal'
    assert_output_contains '$env:Path = "$env:Path;'
}

# The persisted user PATH is already correct by the time the second agent is
# installed; the session's PATH is not. Keying off the wrong one is what left
# the second launcher un-runnable with nothing said about it.
@test "ps: installing the second agent still explains how to run it now" {
    ps_install claude
    assert_success
    ps_install codex
    assert_success
    assert_output_contains 'Make codex-sandbox runnable in this terminal'
}

# PowerShell's success stream reaches `| iex` without the process's stdout ever
# being redirected, so unlike the shell installers this needs an explicit
# switch rather than an is-it-captured test.
@test "ps: -PrintPath puts the session PATH command on the success stream" {
    local out
    out=$("$PWSH" -NoProfile -File "$REPO_ROOT/install/claude.ps1" -PrintPath 2>/dev/null)
    case "$out" in
        '$env:Path = "$env:Path;'*"$HOME/bin"'"') ;;
        *) fail_with "unexpected success-stream output: [$out]" ;;
    esac
}

@test "ps: without -PrintPath the success stream stays empty" {
    local out
    out=$("$PWSH" -NoProfile -File "$REPO_ROOT/install/claude.ps1" 2>/dev/null)
    [ -z "$out" ] || fail_with "expected empty success stream, got: [$out]"
}

@test "ps: re-running changes nothing and does not rebuild" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    ps_install claude
    assert_success
    assert_output_contains 'is already current'
    assert_output_contains 'is up to date'
    refute_docker_ran 'docker build'
}

@test "ps: upgrade rewrites the Dockerfile and rebuilds" {
    ps_install claude
    sed -e "s/^\\\$script:InstallerVersion = '[^']*'/\$script:InstallerVersion = '9.9.9'/" \
        -e 's/    jq ripgrep procps/    jq ripgrep procps fd-find/' \
        "$REPO_ROOT/install/claude.ps1" > "$TESTDIR/v2.ps1"
    grep -q 'fd-find' "$TESTDIR/v2.ps1"
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$TESTDIR/v2.ps1"
    assert_success
    assert_output_contains 'upgrading from v'
    assert_file_contains "$DF" 'fd-find'
    assert_docker_ran 'docker build'
}

@test "ps: a hand-edited Dockerfile is backed up rather than discarded" {
    ps_install claude
    printf 'FROM my-own-base\n' > "$DF"
    sed -e 's/    jq ripgrep procps/    jq ripgrep procps fd-find/' \
        "$REPO_ROOT/install/claude.ps1" > "$TESTDIR/v2.ps1"
    run "$PWSH" -NoProfile -File "$TESTDIR/v2.ps1"
    assert_success
    assert_output_contains 'was modified locally'
    [ -f "$HOME"/claude-sandbox/Dockerfile.bak.* ]
}

@test "ps: a failed build exits non-zero and records no install" {
    FAKE_DOCKER_BUILD_RC=4 ps_install claude
    assert_failure
    assert_output_contains 'docker build failed'
    assert_file_missing "$MANIFEST"
}

# --- check and uninstall ---------------------------------------------------

@test "ps: -Check reports not installed, then reports everything current" {
    ps_install claude -Check
    assert_status 1
    assert_output_contains 'not installed'
    ps_install claude
    ps_install claude -Check
    assert_success
    assert_output_contains 'Dockerfile          current'
    assert_output_contains 'cmd shim            present'
    assert_output_contains 'PATH                ok'
}

@test "ps: an installer read from a file with Windows line endings knows what it has just installed" {
    # A clone made on Windows with core.autocrlf has them, and so has CI's
    # Windows runner. The embedded files were hashed as they stood in the
    # script and written with line feeds: -Check said "out of date" and
    # "stale" directly after an install, and a second run rewrote everything.
    sed 's/\r$//; s/$/\r/' "$REPO_ROOT/install/claude.ps1" > "$TESTDIR/claude-crlf.ps1"
    grep -q $'\r$' "$TESTDIR/claude-crlf.ps1" || fail_with "the copy has no Windows line endings; the test proves nothing"
    run "$PWSH" -NoProfile -File "$TESTDIR/claude-crlf.ps1"
    assert_success
    ! grep -q $'\r' "$LAUNCHER" || fail_with "the launcher was written with Windows line endings"
    run "$PWSH" -NoProfile -File "$TESTDIR/claude-crlf.ps1" -Check
    assert_success
    assert_output_contains 'Dockerfile          current'
    assert_output_contains 'launcher            current'
    run "$PWSH" -NoProfile -File "$TESTDIR/claude-crlf.ps1"
    assert_success
    assert_output_contains 'claude-sandbox.ps1 is already current'
    refute_output_contains 'modified locally'
    # And the same install is current to the installer as it is published.
    ps_install claude -Check
    assert_success
    assert_output_contains 'launcher            current'
}

@test "ps: -Uninstall keeps the volumes, -Purge -Yes removes them" {
    ps_install claude
    ps_install claude -Uninstall
    assert_success
    assert_file_missing "$LAUNCHER"
    assert_file_missing "$SHIM"
    assert_file_missing "$MANIFEST"
    refute_docker_ran 'volume rm'
    ps_install claude
    ps_install claude -Uninstall -Purge -Yes
    assert_docker_ran 'volume rm claude-config-testuser'
}

@test "ps: -Help and -Version touch nothing" {
    ps_install claude -Version
    assert_success
    assert_output_contains "$(cat "$REPO_ROOT/VERSION")"
    ps_install claude -Help
    assert_success
    assert_output_contains 'scriptblock'
    assert_file_missing "$DF"
}

@test "ps: -Prefix and -SrcDir are honoured" {
    ps_install claude -Prefix "$TESTDIR/mybin" -SrcDir "$TESTDIR/mysrc"
    assert_success
    assert_file_exists "$TESTDIR/mybin/claude-sandbox.ps1"
    assert_file_exists "$TESTDIR/mysrc/Dockerfile"
    assert_file_missing "$DF"
}

# --- codex -----------------------------------------------------------------

@test "ps: codex install seeds config.toml and normalises volume ownership" {
    ps_install codex
    assert_success
    assert_file_exists "$HOME/codex-sandbox/config.toml"
    assert_output_contains 'seeded config.toml'
    assert_output_contains "owned by 1001"
    assert_docker_ran '--user 0:0'
    grep -q 'config.toml' "$FAKE_DOCKER_STATE/volumes/codex-config-testuser.files"
}

@test "ps: codex pins the npm version into the image" {
    SANDBOX_FAKE_NPM=0.44.0 ps_install codex
    assert_success
    assert_output_contains 'pinning Codex 0.44.0'
    assert_docker_ran '--build-arg CODEX_VERSION=0.44.0'
}

@test "ps: codex survives an unreachable npm registry" {
    SANDBOX_FAKE_NPM=fail ps_install codex
    assert_success
    assert_output_contains 'could not reach the npm registry'
    assert_file_exists "$HOME/state/codex.manifest"
}

@test "ps: a user-edited config.toml is kept" {
    ps_install codex
    printf 'approval_policy = "on-request"\n' > "$HOME/codex-sandbox/config.toml"
    ps_install codex
    assert_output_contains 'keeping your config.toml'
    assert_file_contains "$HOME/codex-sandbox/config.toml" 'on-request'
}

# --- launcher --------------------------------------------------------------

@test "ps launcher: mounts the current directory and the right volumes" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"
    cd "$TESTDIR/proj"
    # PowerShell reports the *physical* working directory, so on macOS this is
    # the /private/var form. (The shell launcher now agrees; it used to mount
    # bash's logical $PWD. See launcher.bats.)
    local here; here=$(pwd -P)
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --dangerously-skip-permissions
    assert_success
    grep -qxF -- "$here:$here" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "-w" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "claude-config-testuser:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "--dangerously-skip-permissions" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "--cap-drop=ALL" "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: the session runs under docker's init, which reaps orphans" {
    # Without --init the agent is PID 1, and processes orphaned inside the
    # container stay zombies until the session ends. See launcher.bats.
    ps_install claude
    mkdir -p "$TESTDIR/proj"
    cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_session_flag "--init" "claude-sandbox-testuser"
}

# --- one mount point would be one project identity -------------------------
# The launcher mirrors the host path so each project keeps its own agent memory
# and session history. A Windows path is not a Linux path, so it is translated
# to the form WSL uses — which also means the same folder reached from
# PowerShell and from WSL is one project, not two. This job usually runs under
# pwsh on Linux, where Get-Location is already POSIX, so the translation is
# driven through SANDBOX_FAKE_PWD.

@test "ps launcher: a Windows path is mirrored as /mnt/<drive>" {
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD='C:\Users\mike\dev\my project' \
        run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    # The source keeps its native form; only the destination is translated.
    grep -qxF -- 'C:\Users\mike\dev\my project:/mnt/c/Users/mike/dev/my project' "$FAKE_DOCKER_ARGV" \
        || fail_with "expected the mirrored mount; argv was: $(cat "$FAKE_DOCKER_ARGV")"
    grep -qxF -- '/mnt/c/Users/mike/dev/my project' "$FAKE_DOCKER_ARGV" \
        || fail_with "expected -w to carry the same path"
}

@test "ps launcher: a UNC path gets its own namespace" {
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD='\\srv\share\repo' run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- '\\srv\share\repo:/mnt/unc/srv/share/repo' "$FAKE_DOCKER_ARGV" \
        || fail_with "expected a UNC mirror; argv was: $(cat "$FAKE_DOCKER_ARGV")"
}

@test "ps launcher: two Windows directories get two container paths" {
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- '/mnt/c/dev/alpha' "$FAKE_DOCKER_ARGV"
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD='C:\dev\beta' run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- '/mnt/c/dev/beta' "$FAKE_DOCKER_ARGV"
    grep -qxF -- '/mnt/c/dev/alpha' "$FAKE_DOCKER_ARGV" \
        && fail_with "the second launch reused the first project's path"
    return 0
}

@test "ps launcher: SANDBOX_WORKDIR pins the old fixed mount" {
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_WORKDIR=/workspace SANDBOX_FAKE_PWD='C:\dev\alpha' \
        run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- 'C:\dev\alpha:/workspace' "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: a directory that cannot be mirrored falls back and says so" {
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD=/home/agent run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_output_contains 'cannot mirror /home/agent'
    grep -qxF -- '/home/agent:/workspace' "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: --sandbox-version and --sandbox-help start no container" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-version
    assert_success
    assert_output_contains "$(cat "$REPO_ROOT/VERSION")"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-help
    assert_success
    assert_output_contains 'no --sandbox-tmux on native Windows'
    refute_docker_ran 'docker run'
}

@test "ps launcher: --sandbox-doctor reports image and volumes" {
    ps_install claude
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'claude-sandbox-testuser'
    assert_output_contains 'volume claude-config-testuser ok'
}

@test "ps launcher: a missing image tells you to run the installer" {
    ps_install claude
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_failure
    assert_output_contains 'does not exist'
    assert_output_contains 'install/claude.ps1 | iex'
}

@test "ps launcher: a newer upstream version produces a nudge" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    SANDBOX_NO_UPDATE_CHECK= SANDBOX_FAKE_UPSTREAM=99.0.0 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_output_contains 'of the sandbox is available'
}

@test "ps launcher: the nudge is checked at most once a day" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    SANDBOX_NO_UPDATE_CHECK= SANDBOX_FAKE_UPSTREAM=99.0.0 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_output_contains 'is available'
    SANDBOX_NO_UPDATE_CHECK= SANDBOX_FAKE_UPSTREAM=99.0.0 run "$PWSH" -NoProfile -File "$LAUNCHER"
    refute_output_contains 'is available'
}

@test "ps launcher: codex rebuilds only when npm reports a new version" {
    SANDBOX_FAKE_NPM=1.2.3 ps_install codex
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=1.2.3 run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1"
    assert_success
    refute_docker_ran 'docker build'
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=9.9.9 run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1"
    assert_success
    assert_output_contains 'Codex 9.9.9 available'
    assert_docker_ran '--build-arg CODEX_VERSION=9.9.9'
}

@test "ps: the image is built on what the registry names, and a codex rebuild at launch on the same" {
    local f="$FAKE_DOCKER_STATE/images/codex-sandbox-testuser.labels"
    SANDBOX_FAKE_NPM=1.2.3 ps_install codex
    assert_success
    assert_docker_ran '--build-context node:24-slim=docker-image://node:24-slim@sha256:1111 --build-context docker:29-cli=docker-image://docker:29-cli@sha256:3333'
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_DOCKER_DIGEST=sha256:2222
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=9.9.9 run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1"
    assert_success
    assert_docker_ran '--build-context node:24-slim=docker-image://node:24-slim@sha256:1111 --build-context docker:29-cli=docker-image://docker:29-cli@sha256:3333'
    grep -qx 'sandbox.base_images=node:24-slim@sha256:1111 docker:29-cli@sha256:3333' "$f" || fail_with "not written down again: $(cat "$f")"
    # And by the names, where there is no answer.
    export FAKE_DOCKER_DIGEST=''
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=9.9.9 ps_install codex -Force
    assert_success
    assert_docker_ran 'docker build --pull'
    refute_docker_ran '--build-context'
}

@test "ps: re-running the codex installer picks up a new Codex release" {
    SANDBOX_FAKE_NPM=0.44.0 ps_install codex
    assert_success
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=0.45.0 ps_install codex
    assert_success
    assert_output_contains 'Codex 0.44.0 -> 0.45.0'
    assert_docker_ran '--build-arg CODEX_VERSION=0.45.0'
}

@test "ps: re-running with the same Codex release rebuilds nothing" {
    SANDBOX_FAKE_NPM=0.44.0 ps_install codex
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=0.44.0 ps_install codex
    assert_success
    refute_docker_ran 'docker build'
}

@test "ps: first-run instructions appear on a first run and not on a re-run" {
    ps_install claude
    assert_output_contains 'Log in once'
    ps_install claude
    assert_success
    refute_output_contains 'Log in once'
    assert_output_contains '--sandbox-doctor'
}

# --- git identity and credentials (mirrors launcher.bats) ------------------

ps_argv_lacks() {
    if grep -qF -- "$1" "$FAKE_DOCKER_ARGV"; then
        printf -- '--- argv ---\n%s\n' "$(cat "$FAKE_DOCKER_ARGV")" >&2
        fail_with "expected NO argument containing: $1"
    fi
    return 0
}

@test "ps launcher: the host git identity is passed through" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL=ada@example.com
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    # A whole-line match, so a value containing a space is still exact.
    grep -qxF -- "GIT_CONFIG_VALUE_0=Ada Lovelace" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "GIT_CONFIG_KEY_1=user.email" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "GIT_CONFIG_COUNT=2" "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: no identity means no git environment and no empty -e" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    ps_argv_lacks "GIT_CONFIG_COUNT"
    # An empty value must never reach docker as a bare `-e ''`. PowerShell will
    # happily splat one: @('-e','') becomes a real, malformed argv entry, and
    # the fake docker records every argument on its own line — so an empty line
    # here is exactly that bug.
    if grep -qx -- '' "$FAKE_DOCKER_ARGV"; then
        fail_with "an empty argument reached docker"
    fi
}

@test "ps launcher: --sandbox-git forwards a host-scoped credential" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_NAME=Ada FAKE_GIT_EMAIL=ada@example.com
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=ada"
    container_env_has "SANDBOX_GIT_TOKEN=s3cret"
    # Never on docker's command line, which other users can read with `ps`:
    # the argv carries the bare names and docker reads the values from its
    # environment.
    ps_argv_lacks "s3cret"
    ps_argv_lacks "SANDBOX_GIT_TOKEN="
    grep -qxF -- "SANDBOX_GIT_TOKEN" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "SANDBOX_GIT_USER" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "GIT_CONFIG_KEY_2=credential.https://github.com.helper" "$FAKE_DOCKER_ARGV"
    ps_argv_lacks "--sandbox-git"
    # And under the name the image's gh reads, by name only too.
    container_env_has "GH_TOKEN=s3cret"
    grep -qxF -- "GH_TOKEN" "$FAKE_DOCKER_ARGV"
    ps_argv_lacks "GH_TOKEN="
}

@test "ps launcher: gh is given no login without --sandbox-git, and none for a host that is not github.com" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git FAKE_GH_TOKEN=from-gh GH_TOKEN=the-shells
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    ps_argv_lacks "GH_TOKEN"
    export FAKE_GIT_ORIGIN=https://ghe.corp.example/ada/looms.git
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=from-gh"
    ps_argv_lacks "GH_TOKEN"
    ps_argv_lacks "GH_HOST"
    ps_argv_lacks "GH_ENTERPRISE_TOKEN"
}

@test "ps launcher: github.com's token is not what the host's gh then answers for another host" {
    # The credential goes into this process's own environment for docker to
    # read, and gh reads GH_TOKEN there for a *.ghe.com host as well: put
    # there before the second host was asked about, it was that host's answer.
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    fake_clone a https://github.com/ada/looms.git
    fake_clone b https://acme.ghe.com/ada/engine.git
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    printf '%s\n' 'github.com ada public-s3cret' 'acme.ghe.com ada acme-s3cret' > "$FAKE_GIT_CRED_STORE"
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=public-s3cret"
    container_env_has "SANDBOX_GIT_TOKEN_2=acme-s3cret"
    container_env_has "GH_TOKEN=public-s3cret"
}

@test "ps launcher: a credential helper left in the project is not run on the host, and the user's own is" {
    # With the real git: what it runs, and from where, is the point.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://example.invalid/x.git
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid'
    [ ! -e "$TESTDIR/ran" ] || fail_with "what the project named was run on the host"
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    [ ! -e "$TESTDIR/ran" ]
    # One chosen by directory, which git sees only from inside it.
    printf '[credential]\n\thelper =\n\thelper = "!f(){ echo username=ada; echo password=work; }; f"\n' > "$TESTDIR/work.inc"
    git config --global --unset-all credential.helper
    git config --global "includeIf.gitdir:$(pwd -P)/.path" "$TESTDIR/work.inc"
    git config --show-scope --get-all credential.helper 2>/dev/null | grep -q work || skip "this git does not say whose a setting is"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=work"
    [ ! -e "$TESTDIR/ran" ]
    # And in place of the one for everywhere, not after it: the empty value.
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    git config --global --unset "includeIf.gitdir:$(pwd -P)/.path"
    git config --global "includeIf.gitdir:$(pwd -P)/.path" "$TESTDIR/work.inc"
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=work"
}

@test "ps launcher: of two accounts on one host, the one the repository names is asked for" {
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://example.invalid/x.git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://work:second@example.invalid\n' > "$HOME/.git-credentials"
    git config credential.https://example.invalid.username work
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=work"
    container_env_has "SANDBOX_GIT_TOKEN=second"
}

@test "ps launcher: the account a remote's own URL names is the one asked for, as git asks and as the bash launcher does" {
    # https://work@host/... is the other way somebody with two accounts says
    # whose a project is, and git reads it before any setting. The launcher
    # dropped the name and asked for the host alone: the store answered with
    # whichever account it had first, and the session got that one's token.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    assert_success
    # The bash launcher beside it, in a state directory of its own, so that
    # the two are asked about the same repository.
    env -u SANDBOX_STATE_DIR bash "$(installer claude)" --no-path-edit > "$TESTDIR/bash-install.out" 2>&1 \
        || fail_with "the bash launcher could not be installed: $(cat "$TESTDIR/bash-install.out")"
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://work@example.invalid/x.git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://work:second@example.invalid\nhttps://me%%40corp.example:third@example.invalid\n' > "$HOME/.git-credentials"
    # What git itself answers for that URL: the test stages what it says.
    [ "$(printf 'url=https://work@example.invalid/x.git\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill | sed -n 's/^password=//p')" = second ] \
        || fail_with "git does not pick the account from the URL here; the test proves nothing"
    # both USER TOKEN WHAT: each launcher hands the session that account.
    both() {
        : > "$FAKE_DOCKER_ENV"
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
        assert_success
        container_env_has "SANDBOX_GIT_USER=$1" || fail_with "PowerShell, $3"
        container_env_has "SANDBOX_GIT_TOKEN=$2" || fail_with "PowerShell, $3"
        : > "$FAKE_DOCKER_ENV"
        run env -u SANDBOX_STATE_DIR bash "$HOME/.local/bin/claude-sandbox" --sandbox-git
        assert_success
        container_env_has "SANDBOX_GIT_USER=$1" || fail_with "bash, $3"
        container_env_has "SANDBOX_GIT_TOKEN=$2" || fail_with "bash, $3"
    }
    both work second "the account in the URL"
    # Before an account that a setting names, as git has it.
    git config credential.https://example.invalid.username personal
    both work second "the URL before the setting"
    # A password in the URL is not part of the name.
    git remote set-url origin https://work:hunter2@example.invalid/x.git
    both work second "with a password in the URL"
    # An address for a name, written as a URL writes it.
    git remote set-url origin 'https://me%40corp.example@example.invalid/x.git'
    both me@corp.example third "an encoded name"
    # A name with a line break or another control character in it is no
    # name: nothing of it reaches the request, and the setting is what is
    # left (the store's second account, so that "no name at all" would show).
    # So is one with an escape that is none.
    git config credential.https://example.invalid.username work
    git remote set-url origin 'https://x%0ahost=other.invalid@example.invalid/x.git'
    both work second "a name with a line break in it"
    git remote set-url origin 'https://x%09y@example.invalid/x.git'
    both work second "a name with a tab in it"
    git remote set-url origin 'https://pers%onal@example.invalid/x.git'
    both work second "a name with a % that begins no escape"
    # And with no name in the URL, the setting, as before.
    git remote set-url origin https://example.invalid/x.git
    both work second "no name in the URL"
    git config --unset credential.https://example.invalid.username
    both personal first "no name anywhere"
}

@test "ps launcher: a clone's URL below the launch directory names no account for the launch, and doctor prints no account" {
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/over/clone" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://zzaccount:zztoken@example.invalid\n' > "$HOME/.git-credentials"
    # Only the origin of the directory the launch is made in says whose it
    # is, as with credential.<url>.username: above several clones the host
    # is asked for alone.
    cd "$TESTDIR/over/clone"
    git init -q . && git remote add origin https://zzaccount@example.invalid/x.git
    cd "$TESTDIR/over"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=personal"
    container_env_has "SANDBOX_GIT_TOKEN=first"
    # In the clone itself it is that account, and doctor says a credential is
    # there without naming whose, or the token.
    cd "$TESTDIR/over/clone"
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=zzaccount"
    container_env_has "SANDBOX_GIT_TOKEN=zztoken"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'available for example.invalid'
    refute_output_contains 'zzaccount'
    refute_output_contains 'zztoken'
}

@test "ps launcher: the account in a remote's URL is for that remote's host, and no other host is asked for it" {
    # A launch only ever asks about the host of its own origin, so the
    # function is asked directly: it is given a host, and the URL's account
    # is no account on another one.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://work@example.invalid/x.git
    git config --show-scope --get remote.origin.url >/dev/null 2>&1 || skip "this git does not say whose a setting is"
    git config --global credential.helper store
    printf '%s\n' 'https://personal:first@example.invalid' 'https://work:second@example.invalid' \
        'https://alice:a-token@other.invalid' 'https://work:w-token@other.invalid' > "$HOME/.git-credentials"
    cat > "$TESTDIR/ask.ps1" <<'EOF'
param([string]$Launcher)
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Launcher, [ref]$null, [ref]$null)
foreach ($name in @('Invoke-Git', 'Set-ProcessVariable', 'Get-GitUrlHost', 'Get-GitUrlUser', 'Get-GitCredentialSettings',
        'Get-GitCredentialView', 'Get-GitVersionText', 'Get-GitAskDir', 'Get-GitCredential')) {
    $fn = $ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $name }, $true)
    if (-not $fn) { throw "the launcher has no function $name" }
    . ([scriptblock]::Create($fn.Extent.Text))
}
foreach ($h in @('example.invalid', 'other.invalid')) { "{0}={1}" -f $h, ((Get-GitCredential $h) -join ':') }
EOF
    run "$PWSH" -NoProfile -File "$TESTDIR/ask.ps1" "$LAUNCHER"
    assert_success
    assert_output_contains 'example.invalid=work:second'
    assert_output_contains 'other.invalid=alice:a-token'
}

@test "ps launcher: --sandbox-git above clones of two hosts gives each its own credential" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    fake_clone engine https://gitlab.example.org/ada/engine.git
    fake_clone looms https://github.com/ada/looms.git
    fake_clone other https://github.com/ada/other.git
    fake_clone deep/nested https://bitbucket.example.org/ada/deep.git
    mkdir plain
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    printf '%s\n' 'github.com ada gh-s3cret' 'gitlab.example.org lovelace gl-s3cret' \
        > "$FAKE_GIT_CRED_STORE"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=lovelace"
    container_env_has "SANDBOX_GIT_TOKEN=gl-s3cret"
    container_env_has "SANDBOX_GIT_USER_2=ada"
    container_env_has "SANDBOX_GIT_TOKEN_2=gh-s3cret"
    grep -qxF -- "GIT_CONFIG_KEY_0=credential.https://gitlab.example.org.helper" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "GIT_CONFIG_KEY_1=credential.https://github.com.helper" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "GIT_CONFIG_COUNT=2" "$FAKE_DOCKER_ARGV"
    # Each helper reads its own pair of variables.
    grep -qxF -- 'GIT_CONFIG_VALUE_0=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f' "$FAKE_DOCKER_ARGV"
    grep -qxF -- 'GIT_CONFIG_VALUE_1=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER_2" "$SANDBOX_GIT_TOKEN_2"; }; f' "$FAKE_DOCKER_ARGV"
    ps_argv_lacks "s3cret"
    ps_argv_lacks "SANDBOX_GIT_TOKEN_2="
    # One level only.
    ps_argv_lacks "bitbucket.example.org"
    assert_output_contains "forwarding a credential for gitlab.example.org"
    assert_output_contains "forwarding a credential for github.com"
}

@test "ps launcher: a repository's own remote is not widened by the clones below it" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    fake_clone vendored https://gitlab.example.org/ada/engine.git
    export FAKE_GIT_ORIGIN=git@github.com:ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains "no https remote here; nothing to forward"
    ps_argv_lacks "SANDBOX_GIT_TOKEN"
    ps_argv_lacks "gitlab.example.org"
}

@test "ps launcher: --sandbox-git above clones with no https remote says where it looked" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    fake_clone looms git@github.com:ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains "no https remote here or in a repository directly below"
    ps_argv_lacks "SANDBOX_GIT_TOKEN"
}

@test "ps launcher: --sandbox-doctor above several clones reports each host" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    fake_clone engine https://gitlab.example.org/ada/engine.git
    fake_clone looms https://github.com/ada/looms.git
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    printf '%s\n' 'github.com ada gh-s3cret' > "$FAKE_GIT_CRED_STORE"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'available for github.com (a repository below this directory)'
    assert_output_contains 'none stored for gitlab.example.org (a repository below this directory)'
    refute_output_contains 's3cret'
}

@test "ps launcher: no credential without the flag" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    ps_argv_lacks "s3cret"
}

@test "ps launcher: SANDBOX_NO_GIT suppresses everything" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_NAME=Ada FAKE_GIT_EMAIL=ada@example.com
    export SANDBOX_NO_GIT=1
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    ps_argv_lacks "GIT_CONFIG_COUNT"
}

@test "ps launcher: --sandbox-doctor reports git state without the token" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL=ada@example.com
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'Ada Lovelace <ada@example.com>'
    assert_output_contains 'available for github.com'
    assert_output_contains "  gh                  logged in to github.com by the same flag"
    refute_output_contains 's3cret'
}

@test "ps launcher: --sandbox-doctor with SANDBOX_NO_GIT set says git is switched off, as the bash launcher does" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL=ada@example.com
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git
    export FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    SANDBOX_NO_GIT=1 run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains '  git                 switched off for this launch (SANDBOX_NO_GIT): no identity and no credential is passed'
    refute_output_contains 'git identity'
    refute_output_contains 'git credential'
    refute_output_contains 'Ada Lovelace'
}

@test "ps launcher: --sandbox-docker is refused and points at WSL2" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-docker
    assert_failure
    assert_output_contains 'not supported on native Windows'
    assert_output_contains 'WINDOWS.md'
    # A refusal, not a half-honoured launch: no container, no socket.
    refute_docker_ran 'docker run'
    refute_docker_ran 'docker.sock'
}

@test "ps launcher: SANDBOX_DOCKER in the environment is ignored, and says so" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_DOCKER=1 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_output_contains 'ignored on native Windows'
    refute_docker_ran 'docker.sock'
}

# --- GPU -------------------------------------------------------------------
# The mirror of the shell launcher's GPU passthrough. Docker Desktop's WSL 2
# backend supports --gpus, so unlike --sandbox-docker this route has it too.

@test "ps launcher: a host with no NVIDIA driver never probes, and gets no GPU" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090" run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    refute_session_flag "--gpus" "claude-sandbox-testuser"
    refute_docker_ran 'nvidia-smi'
}

@test "ps launcher: with a driver and a GPU on the daemon, the session gets it" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090;NVIDIA RTX A6000"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_session_flag "--gpus" "claude-sandbox-testuser"
    assert_output_contains 'GPU: NVIDIA GeForce RTX 4090, NVIDIA RTX A6000 ('
    assert_docker_ran 'run --rm --gpus all --cap-drop=ALL --security-opt=no-new-privileges claude-sandbox-testuser nvidia-smi -L'
}

@test "ps launcher: a driver docker cannot use warns with docker's reason, and still launches" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_NVIDIA_HOST=yes run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_output_contains 'docker could not pass a GPU through'
    assert_output_contains 'could not select device driver'
    refute_output_contains 'docker run --help'
    refute_session_flag "--gpus" "claude-sandbox-testuser"
}

@test "ps launcher: --sandbox-no-gpu leaves it out, --sandbox-gpu requires it" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA L4" \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-no-gpu
    assert_success
    refute_session_flag "--gpus" "claude-sandbox-testuser"
    refute_docker_ran 'nvidia-smi'
    ps_argv_lacks '--sandbox-no-gpu'
    # No driver shows here, and the daemon has none either: refused, not quiet.
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-gpu
    assert_failure
    assert_output_contains '--sandbox-gpu: docker could not give this session a GPU'
    refute_docker_ran 'run -it'
    # The flag overrides the opposite environment setting.
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_NO_GPU=1 FAKE_DOCKER_GPUS="NVIDIA L4" \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-gpu
    assert_success
    assert_session_flag "--gpus" "claude-sandbox-testuser"
}

@test "ps launcher: both GPU settings in the environment are refused" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_GPU=1 SANDBOX_NO_GPU=1 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_failure
    assert_output_contains 'pick one'
    refute_docker_ran 'run -it'
}

@test "ps launcher: --sandbox-doctor reports the GPU" {
    ps_install claude
    SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS="NVIDIA GeForce RTX 4090" \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'gpu                 NVIDIA GeForce RTX 4090 — passed through'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'gpu                 none'
}

# --- Apptainer ---------------------------------------------------------------
# The mirror of the shell route: -WithApptainer puts it in the image and is
# remembered, and --sandbox-apptainer gives a session what it needs to run.

ps_seccomp_file() { printf '%s/state/seccomp-nested-%s.json' "$HOME" "$(tr -d ' \n' < "$REPO_ROOT/VERSION")"; }

@test "ps: a plain install builds no Apptainer into the image" {
    ps_install claude
    assert_success
    refute_docker_ran 'WITH_APPTAINER'
    refute_file_contains "$MANIFEST" 'apptainer=1'
}

@test "ps: -WithApptainer builds it in and is remembered by later runs" {
    ps_install claude -WithApptainer
    assert_success
    assert_docker_ran '--build-arg WITH_APPTAINER=1 --label sandbox.apptainer=1'
    assert_file_contains "$MANIFEST" 'apptainer=1'
    : > "$FAKE_DOCKER_LOG"
    ps_install claude
    assert_success
    assert_output_contains 'is up to date'
    refute_docker_ran 'docker build'
    : > "$FAKE_DOCKER_LOG"
    ps_install claude -Force
    assert_success
    assert_docker_ran '--build-arg WITH_APPTAINER=1'
}

@test "ps: adding and removing Apptainer each rebuild, and say why" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    ps_install claude -WithApptainer
    assert_success
    assert_output_contains 'adding Apptainer'
    assert_docker_ran '--build-arg WITH_APPTAINER=1'
    : > "$FAKE_DOCKER_LOG"
    ps_install claude -WithoutApptainer
    assert_success
    assert_output_contains 'removing Apptainer'
    refute_docker_ran 'WITH_APPTAINER'
    refute_file_contains "$MANIFEST" 'apptainer=1'
}

@test "ps: both Apptainer switches at once are refused" {
    ps_install claude -WithApptainer -WithoutApptainer
    assert_failure
    assert_output_contains 'pick one'
    refute_docker_ran 'docker build'
}

@test "ps: -Check says whether Apptainer is in the image" {
    ps_install claude
    ps_install claude -Check
    assert_output_contains 'Apptainer           not in the image (-WithApptainer adds it)'
    ps_install claude -WithApptainer
    ps_install claude -Check
    assert_output_contains 'image               current'
    assert_output_contains 'Apptainer           in the image'
}

@test "ps launcher: without --sandbox-apptainer nothing is probed or loosened" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    ps_argv_lacks 'seccomp='
    ps_argv_lacks 'systempaths='
    ps_argv_lacks '/dev/fuse'
    refute_docker_ran 'unshare'
}

@test "ps launcher: --sandbox-apptainer swaps the seccomp profile, adds /dev/fuse, keeps the hardening" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-apptainer --dangerously-skip-permissions
    assert_success
    assert_session_flag "--security-opt=seccomp=$(ps_seccomp_file)" "claude-sandbox-testuser"
    assert_session_flag "--device=/dev/fuse" "claude-sandbox-testuser"
    assert_session_flag "--security-opt=systempaths=unconfined" "claude-sandbox-testuser"
    grep -qxF -- "--cap-drop=ALL" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "--security-opt=no-new-privileges" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "--dangerously-skip-permissions" "$FAKE_DOCKER_ARGV"
    ps_argv_lacks '--sandbox-apptainer'
    ps_argv_lacks 'seccomp=unconfined'
    ps_argv_lacks 'apparmor='
    assert_docker_ran "--device=/dev/fuse --cap-drop=ALL --security-opt=no-new-privileges claude-sandbox-testuser unshare -Urpfm --mount-proc true"
    assert_output_contains 'can create user namespaces'
    # Not built with -WithApptainer, so it says how to get one.
    assert_output_contains 'this image has no Apptainer in it'
    assert_output_contains '-WithApptainer'
}

@test "ps launcher: the seccomp profile it writes is the one the repository ships, with LF endings" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    SANDBOX_APPTAINER=1 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    cmp "$(ps_seccomp_file)" "$REPO_ROOT/src/assets/seccomp-nested.json" \
        || fail_with "the launcher wrote a different profile than src/assets/seccomp-nested.json"
}

@test "ps launcher: an AppArmor daemon gets the profile when loaded, and the commands when not" {
    ps_install claude -WithApptainer
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    export FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1 FAKE_DOCKER_APPARMOR_LOADED="sandbox-userns"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-apptainer
    assert_success
    assert_session_flag "--security-opt=apparmor=sandbox-userns" "claude-sandbox-testuser"
    refute_output_contains 'has no Apptainer in it'
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    export FAKE_DOCKER_APPARMOR_LOADED=''
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-apptainer
    assert_failure
    assert_output_contains 'uid_map: Operation not permitted'
    assert_output_contains "sudo tee /etc/apparmor.d/sandbox-userns >/dev/null <<'EOF'"
    assert_output_contains '  userns,'
    assert_output_contains 'sudo apparmor_parser -r /etc/apparmor.d/sandbox-userns'
    refute_output_contains 'RemoteException'
    refute_docker_ran 'run -it'
}

@test "ps launcher: AppArmor without the restriction needs no profile, and a named one is never replaced" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    export FAKE_DOCKER_APPARMOR=1
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-apptainer
    assert_success
    assert_session_flag "--security-opt=apparmor=unconfined" "claude-sandbox-testuser"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    SANDBOX_APPARMOR_PROFILE=site-userns run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-apptainer
    assert_failure
    assert_output_contains 'SANDBOX_APPARMOR_PROFILE names "site-userns"'
    ps_argv_lacks 'apparmor=unconfined'
    refute_output_contains 'sudo tee'
    refute_docker_ran 'run -it'
}

@test "ps launcher: a host with no /dev/fuse is named as the problem" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_LOG"
    FAKE_DOCKER_NO_FUSE=1 run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-apptainer
    assert_failure
    assert_output_contains 'adding custom device "/dev/fuse"'
    assert_output_contains 'has no /dev/fuse'
    refute_output_contains 'docker run --help'
    refute_docker_ran 'run -it'
}

@test "ps launcher: --sandbox-doctor says whether Apptainer would run" {
    ps_install claude
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'apptainer in image  no'
    assert_output_contains 'nested containers   ok — run Apptainer with --sandbox-apptainer'
    FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_USERNS_RESTRICTED=1 \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'nested containers   UNAVAILABLE'
    assert_output_contains 'with --sandbox-apptainer prints the commands'
}

@test "ps launcher: a codex rebuild at launch keeps the Apptainer the installer put in" {
    SANDBOX_FAKE_NPM=1.2.3 ps_install codex -WithApptainer
    assert_success
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=9.9.9 run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1"
    assert_success
    assert_docker_ran '--build-arg CODEX_VERSION=9.9.9'
    assert_docker_ran '--build-arg WITH_APPTAINER=1 --label sandbox.apptainer=1'
}

# --- --sandbox-ro (read-only host mounts) -----------------------------------
# The mirror of the shell launcher's flag. This job runs under pwsh on Linux,
# so the host paths are POSIX; the Windows-path translation is driven through
# SANDBOX_FAKE_PWD plus the SANDBOX_FAKE_PATH_EXISTS seam, since C:\ cannot exist
# here.

ps_ro_setup() {
    ps_install claude
    DATA="$TESTDIR/shared data"
    mkdir -p "$DATA" "$TESTDIR/proj"
    echo shared > "$DATA/in.csv"
    DATA=$(cd "$DATA" && pwd -P)
    cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: --sandbox-ro mounts the path read-only at its own path" {
    ps_ro_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$DATA" --dangerously-skip-permissions
    assert_success
    grep -qxF -- "-v" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "$DATA:$DATA:ro" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "--dangerously-skip-permissions" "$FAKE_DOCKER_ARGV"
    assert_output_contains "read-only: $DATA"
    ps_argv_lacks "--sandbox-ro"
    if grep -qx -- '' "$FAKE_DOCKER_ARGV"; then fail_with "an empty argument reached docker"; fi
}

@test "ps launcher: --sandbox-ro=PATH, repeated, relative, and a file" {
    ps_ro_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" "--sandbox-ro=../shared data" --sandbox-ro "$DATA/in.csv" --sandbox-ro "$DATA"
    assert_success
    grep -qxF -- "$DATA:$DATA:ro" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "$DATA/in.csv:$DATA/in.csv:ro" "$FAKE_DOCKER_ARGV"
    [ "$(grep -cxF -- "$DATA:$DATA:ro" "$FAKE_DOCKER_ARGV")" -eq 1 ] \
        || fail_with "expected exactly one mount of $DATA"
}

@test "ps launcher: a Windows path is mounted at its /mnt/<drive> translation" {
    ps_ro_setup
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'D:\data' --sandbox-ro 'C:\Users\mike\proj\fixtures'
    assert_success
    # The source keeps its native form, which is what Docker Desktop expects;
    # only the destination is translated, exactly like the project mount.
    grep -qxF -- 'D:\data:/mnt/d/data:ro' "$FAKE_DOCKER_ARGV"
    grep -qxF -- 'C:\Users\mike\proj\fixtures:/mnt/c/Users/mike/proj/fixtures:ro' "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: --sandbox-ro refuses a missing path, home and its ancestors, and the project" {
    ps_ro_setup
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$TESTDIR/nope"
    assert_failure
    assert_output_contains "does not exist"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$HOME"
    assert_failure
    assert_output_contains "contains your home directory"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro .
    assert_failure
    assert_output_contains "is the project, which is already mounted writable"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro /etc
    assert_failure
    assert_output_contains "is a system path inside the container"
    refute_docker_ran 'docker run'
}

@test "ps launcher: a directory containing the project is mounted, with a warning" {
    ps_ro_setup
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' SANDBOX_FAKE_HOME='D:\elsewhere' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'C:\Users\mike'
    assert_success
    grep -qxF -- 'C:\Users\mike:/mnt/c/Users/mike:ro' "$FAKE_DOCKER_ARGV"
    grep -qxF -- 'C:\Users\mike\proj:/mnt/c/Users/mike/proj' "$FAKE_DOCKER_ARGV"
    assert_output_contains 'warning: C:\Users\mike contains the project, which stays writable;'
    assert_output_contains "other projects included, is readable by the agent"
    # Under SANDBOX_WORKDIR the project's own path shows through read-only.
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' SANDBOX_FAKE_HOME='D:\elsewhere' \
        SANDBOX_WORKDIR=/workspace run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'C:\Users\mike'
    assert_success
    assert_output_contains "which is writable only at /workspace;"
    # A shared prefix is not containment.
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' SANDBOX_FAKE_HOME='D:\elsewhere' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'C:\Users\mike\proj-data'
    assert_success
    refute_output_contains "contains the project"
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' SANDBOX_FAKE_HOME='D:\elsewhere' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'C:\Users\mike' --sandbox-doctor
    assert_success
    assert_output_contains 'read-only mount     C:\Users\mike -> /mnt/c/Users/mike (contains the project, which stays writable)'
}

@test "ps launcher: --sandbox-ro without a path is refused, and past first position it is forwarded" {
    ps_ro_setup
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro
    assert_failure
    assert_output_contains "--sandbox-ro needs a path"
    refute_docker_ran 'docker run'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --print --sandbox-ro /etc
    assert_success
    grep -qxF -- "--sandbox-ro" "$FAKE_DOCKER_ARGV"
    ps_argv_lacks ":ro"
}

@test "ps launcher: --sandbox-doctor lists read-only mounts and refusals" {
    ps_ro_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$DATA" --sandbox-ro "$TESTDIR/nope" --sandbox-doctor
    assert_success
    assert_output_contains "read-only mount     $DATA -> $DATA"
    assert_output_contains "$TESTDIR/nope REFUSED — does not exist"
    refute_docker_ran 'docker run -it'
}

@test "ps launcher: --sandbox-rw mounts read-write, and refuses what it must" {
    ps_ro_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw "$DATA" "--sandbox-rw=$DATA/in.csv" --dangerously-skip-permissions
    assert_success
    grep -qxF -- "$DATA:$DATA" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "$DATA/in.csv:$DATA/in.csv" "$FAKE_DOCKER_ARGV"
    assert_output_contains "read-write: $DATA"
    ps_argv_lacks "--sandbox-rw"
    ps_argv_lacks ":ro"
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw "$HOME"
    assert_failure
    assert_output_contains "contains your home directory, which holds what your host runs at login"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw .
    assert_failure
    assert_output_contains "is the project, which is already mounted writable"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$DATA" --sandbox-rw "$DATA"
    assert_failure
    assert_output_contains "is also given to --sandbox-ro; pick one"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw
    assert_failure
    assert_output_contains "--sandbox-rw needs a path"
    refute_docker_ran 'docker run'
}

@test "ps launcher: --sandbox-rw refuses home's hidden entries, AppData and Library, any case" {
    ps_ro_setup
    local p
    for p in '.ssh' '.config\autostart' 'AppData' 'appdata\Roaming\Microsoft\Windows\Start Menu\Programs\Startup' 'Library\LaunchAgents'; do
        SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='D:\proj' SANDBOX_FAKE_HOME='C:\Users\mike' \
            run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw "C:\\Users\\mike\\$p"
        assert_failure
        assert_output_contains "is where your host keeps what it runs at login"
    done
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='D:\proj' SANDBOX_FAKE_HOME='C:\Users\mike' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw 'C:\Users\mike\data'
    assert_success
    grep -qxF -- 'C:\Users\mike\data:/mnt/c/Users/mike/data' "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: a read-write directory containing the project warns, and doctor says so" {
    ps_ro_setup
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' SANDBOX_FAKE_HOME='D:\elsewhere' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw 'C:\Users\mike'
    assert_success
    grep -qxF -- 'C:\Users\mike:/mnt/c/Users/mike' "$FAKE_DOCKER_ARGV"
    assert_output_contains 'warning: C:\Users\mike contains the project;'
    assert_output_contains "everything under it, other projects included, is writable by the agent"
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' SANDBOX_FAKE_HOME='D:\elsewhere' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw 'C:\Users\mike' --sandbox-rw 'D:\elsewhere\AppData' --sandbox-doctor
    assert_success
    assert_output_contains 'read-write mount    C:\Users\mike -> /mnt/c/Users/mike (contains the project)'
    assert_output_contains 'read-write mount    D:\elsewhere\AppData REFUSED — '
}

# --- login profiles --------------------------------------------------------
# The same feature as the shell launcher's, and the same volume names: a
# profile made from WSL and one made from PowerShell must be one login.

ps_profile_setup() {
    ps_install claude
    mkdir -p "$TESTDIR/proj"
    cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
}

@test "ps launcher: with no profile the volumes are the ones they have always been" {
    ps_profile_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- "claude-config-testuser:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "claude-local-testuser:/home/agent/.local" "$FAKE_DOCKER_ARGV"
    refute_output_contains 'profile'
    refute_docker_ran 'volume create'
}

@test "ps launcher: --sandbox-profile swaps the config volume and keeps the binary volume" {
    ps_profile_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work --dangerously-skip-permissions
    assert_success
    assert_output_contains 'profile work is new: it starts with no login and no settings'
    assert_docker_ran 'docker volume create claude-profile-work-testuser'
    grep -qxF -- "claude-profile-work-testuser:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "claude-local-testuser:/home/agent/.local" "$FAKE_DOCKER_ARGV"
    # Asked of the session alone, the last invocation: the default login's
    # volume is mounted, on its own, by the container that prepares the store.
    if awk '/^--- invocation ---$/ { buf = ""; next } { buf = buf $0 "\n" } END { printf "%s", buf }' "$FAKE_DOCKER_ARGV" \
        | grep -qxF -- "claude-config-testuser:/home/agent/.claude"; then fail_with "the default login was mounted too"; fi
    if grep -qF -- "--sandbox-profile" "$FAKE_DOCKER_ARGV"; then fail_with "the flag reached docker"; fi
    grep -qE '^claude-testuser-proj-work-[0-9]+$' "$FAKE_DOCKER_ARGV" || fail_with "no container name carrying the profile"
    [ "$(tail -n 3 "$FAKE_DOCKER_ARGV" | tr '\n' ' ')" = "claude-sandbox-testuser claude --dangerously-skip-permissions " ] \
        || fail_with "the agent's arguments are not what was passed"

    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile=work
    assert_success
    assert_output_contains 'sandbox: profile work'
    refute_output_contains 'is new'
    [ "$(count_docker_calls 'docker volume create')" -eq 1 ] || fail_with "the volume was created more than once"
}

@test "ps launcher: SANDBOX_PROFILE selects a profile, the flag beats it, default undoes it" {
    ps_profile_setup
    SANDBOX_PROFILE=work run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- "claude-profile-work-testuser:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_PROFILE=work run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile personal
    assert_success
    grep -qxF -- "claude-profile-personal-testuser:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_PROFILE=work run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile default
    assert_success
    grep -qxF -- "claude-config-testuser:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: an unusable profile name is refused, capitals included" {
    ps_profile_setup
    local bad
    # "Work" is the one that matters here: PowerShell matches without regard
    # to case unless told otherwise, and would let it through as a second
    # spelling of "work".
    for bad in Work my-work a.b _x abcdefghijklmnopqrstuvwxyz0123456; do
        : > "$FAKE_DOCKER_LOG"
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile "$bad"
        assert_failure
        assert_output_contains "\"$bad\" is not a usable profile name"
        refute_docker_ran 'docker run'
        refute_docker_ran 'volume create'
    done
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile
    assert_failure
    assert_output_contains '--sandbox-profile needs a name'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile=
    assert_failure
    assert_output_contains '--sandbox-profile needs a name'
}

@test "ps launcher: --sandbox-doctor names the profile and lists this user's others" {
    ps_profile_setup
    docker volume create claude-profile-personal-testuser >/dev/null
    docker volume create claude-profile-a-work-testuser >/dev/null
    docker volume create codex-profile-side-testuser >/dev/null
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work --sandbox-doctor
    assert_success
    assert_output_contains 'login profile       work'
    assert_output_contains 'volume claude-profile-work-testuser not created yet'
    assert_output_contains 'other profiles      personal (--sandbox-profile NAME)'
    refute_docker_ran 'volume create'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'login profile       default'
}

@test "ps launcher: the codex launcher takes --sandbox-profile too" {
    ps_install codex
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1" --sandbox-profile work
    assert_success
    grep -qxF -- "codex-profile-work-testuser:/home/agent/.codex" "$FAKE_DOCKER_ARGV"
}

@test "ps: -Purge deletes the login profiles too, and -Check lists them" {
    ps_install claude
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-a-work-testuser >/dev/null
    ps_install claude -Check
    assert_output_contains 'login profile       claude-profile-work-testuser'
    refute_output_contains 'claude-profile-a-work-testuser'
    ps_install claude -Uninstall -Purge -Yes
    assert_docker_ran 'volume rm claude-config-testuser'
    assert_docker_ran 'volume rm claude-profile-work-testuser'
    refute_docker_ran 'volume rm claude-profile-a-work-testuser'
}

@test "ps: -Purge deletes every one of several login profiles" {
    # With two or more, v1.8.1 took the list for one name and deleted none.
    ps_install claude
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-home-testuser >/dev/null
    docker volume create claude-profile-x_1-testuser >/dev/null
    ps_install claude -Uninstall -Purge -Yes
    assert_success
    assert_output_contains '    claude-profile-work-testuser'
    assert_output_contains '    claude-profile-home-testuser'
    assert_docker_ran 'volume rm claude-profile-work-testuser'
    assert_docker_ran 'volume rm claude-profile-home-testuser'
    assert_docker_ran 'volume rm claude-profile-x_1-testuser'
    [ -z "$(docker volume ls -q | grep profile)" ] || fail_with "left behind: $(docker volume ls -q)"
}

@test "ps: -Uninstall -Purge after a plain -Uninstall finds the logins by their names, and deletes this user's alone" {
    ps_install claude
    assert_success
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-home-testuser >/dev/null
    docker volume create claude-profile-a-work-testuser >/dev/null
    docker volume create claude-config-someoneelse >/dev/null
    docker volume create codex-config-testuser >/dev/null
    ps_install claude -Uninstall
    assert_success
    assert_file_missing "$MANIFEST"
    # Unanswered, nothing goes, and with -Quiet it is still said what would.
    run "$PWSH" -NoProfile -File "$REPO_ROOT/install/claude.ps1" -Uninstall -Purge -Quiet < /dev/null
    assert_success
    assert_output_contains '    claude-config-testuser'
    assert_output_contains 'WSL can share this Docker'
    refute_docker_ran 'volume rm'
    ps_install claude -Uninstall -Purge -Yes
    assert_success
    assert_output_contains 'warning: -Purge will delete these volumes, your Claude Code login included:'
    [ "$(docker volume ls -q | sort | tr '\n' ' ')" = "claude-config-someoneelse claude-profile-a-work-testuser codex-config-testuser " ] \
        || fail_with "what is left: $(docker volume ls -q)"
    ps_install claude -Uninstall -Purge -Yes
    assert_success
    assert_output_contains 'No login was found. Nothing to do.'
    # Only what is there is named.
    docker volume create claude-local-testuser >/dev/null
    ps_install claude -Uninstall -Purge -Yes
    assert_output_contains '    claude-local-testuser'
    refute_output_contains 'claude-config-testuser'
}

@test "ps: -Purge that cannot reach Docker removes nothing, and the same command works afterwards" {
    ps_install claude
    assert_success
    PATH="$(stopped_docker)" ps_install claude -Uninstall -Purge -Yes -Quiet
    assert_status 11
    assert_output_contains 'error: -Purge cannot reach Docker, and your Claude Code login'
    assert_output_contains 'Cannot connect to the Docker daemon'
    assert_output_contains 'Nothing was removed.'
    assert_output_contains '-Uninstall without -Purge removes the rest'
    refute_output_contains 'will delete'
    assert_file_exists "$MANIFEST"
    assert_file_exists "$LAUNCHER"
    assert_file_exists "$DF"
    PATH="$(path_without docker)" ps_install claude -Uninstall -Purge -Yes
    assert_status 10
    assert_output_contains 'There is no `docker` on PATH.'
    assert_file_exists "$MANIFEST"
    # Without -Purge no docker is needed, as before.
    PATH="$(stopped_docker)" ps_install claude -Uninstall
    assert_success
    assert_file_missing "$MANIFEST"
    # No record now, and Docker still away: no success either.
    PATH="$(stopped_docker)" ps_install claude -Uninstall -Purge -Yes
    assert_status 11
    assert_output_contains 'error: Docker does not answer, so no login was looked for in its volumes.'
    refute_output_contains 'Nothing to do'
    PATH="$(path_without docker)" ps_install claude -Uninstall -Purge -Yes
    assert_success
    assert_output_contains 'There is no `docker` on PATH, so no login was looked for'
    docker volume inspect claude-config-testuser >/dev/null || fail_with "the login went, and the test proves nothing"
    ps_install claude -Uninstall -Purge -Yes
    assert_success
    [ -z "$(docker volume ls -q)" ] || fail_with "left: $(docker volume ls -q)"
}

@test "ps: -Purge says so when Docker goes away between the list and the deleting" {
    ps_install claude
    assert_success
    docker volume create claude-profile-work-testuser >/dev/null
    PATH="$(stopped_docker 'volume ls')" ps_install claude -Uninstall -Purge -Yes
    # As v1.8.1 ends for a volume it could not remove.
    assert_success
    local vol
    for vol in claude-config claude-local claude-profile-work; do
        assert_output_contains "warning: could not remove volume $vol-testuser: Docker does not answer any more"
    done
    refute_output_contains 'removed volume'
}

@test "ps: -Purge passes over no login because one question of it went wrong" {
    ps_install claude
    assert_success
    mkdir -p "$TESTDIR/moody"
    printf '#!/bin/sh\n[ "$1 $2" != "volume inspect" ] || exit 1\nexec "%s" "$@"\n' "$REPO_ROOT/tests/fixtures/fakebin/docker" > "$TESTDIR/moody/docker"
    chmod +x "$TESTDIR/moody/docker"
    PATH="$TESTDIR/moody:$PATH" ps_install claude -Uninstall -Purge -Yes
    assert_success
    assert_output_contains 'removed volume claude-config-testuser'
    [ -z "$(docker volume ls -q)" ] || fail_with "left: $(docker volume ls -q)"
    ps_install claude
    assert_success
    docker volume rm claude-local-testuser >/dev/null
    FAKE_DOCKER_VOL_IN_USE=claude-config-testuser ps_install claude -Uninstall -Purge -Yes
    assert_success
    assert_output_contains 'warning: could not remove volume claude-config-testuser'
    refute_output_contains 'could not remove volume claude-local-testuser'
}

@test "ps: a Docker that says it is there and lists no volumes is one that does not answer" {
    # "No login was found. Nothing to do.", with the logins still there.
    ps_install claude
    assert_success
    PATH="$(hollow_docker)" ps_install claude -Uninstall -Purge -Yes
    assert_status 11
    assert_output_contains 'Cannot connect to the Docker daemon'
    assert_output_contains 'Nothing was removed.'
    assert_file_exists "$MANIFEST"
    assert_file_exists "$LAUNCHER"
    ps_install claude -Uninstall
    assert_success
    PATH="$(hollow_docker)" ps_install claude -Uninstall -Purge -Yes
    assert_status 11
    assert_output_contains 'error: Docker does not answer, so no login was looked for in its volumes.'
    refute_output_contains 'Nothing to do'
}

# --- what every Claude login shares ----------------------------------------
# The mount strings must be the shell launcher's own: a profile used from WSL
# and from PowerShell is one login with one memory.

@test "ps launcher: a profile session mounts each shared directory out of the default volume" {
    ps_profile_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work
    assert_success
    local dir
    for dir in projects file-history plans paste-cache; do
        grep -qxF -- "type=volume,src=claude-config-testuser,dst=/home/agent/.claude/$dir,volume-subpath=$dir" "$FAKE_DOCKER_ARGV" \
            || fail_with "the session does not mount the shared $dir"
    done
    assert_session_flag "--mount" "claude-sandbox-testuser"
    assert_docker_ran 'docker run --rm --cap-drop=ALL --security-opt=no-new-privileges -v claude-config-testuser:/home/agent/.claude claude-sandbox-testuser sh -c cd /home/agent/.claude && mkdir -p projects file-history plans paste-cache'
    # The default login's volume is mounted whole only to prepare it, never
    # into the session of another account.
    local session
    session=$(awk '/^--- invocation ---$/ { buf = ""; next } { buf = buf $0 "\n" } END { printf "%s", buf }' "$FAKE_DOCKER_ARGV")
    if printf '%s' "$session" | grep -qF -- "claude-config-testuser:"; then
        fail_with "the default login's whole volume is mounted into a profile session"
    fi
}

@test "ps launcher: the default login mounts nothing extra and prepares nothing" {
    ps_profile_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    if grep -qF -- "volume-subpath" "$FAKE_DOCKER_ARGV"; then fail_with "the default login mounts a shared directory"; fi
    refute_docker_ran 'mkdir -p projects'
}

@test "ps launcher: a docker too old to share refuses the profile and leaves nothing behind" {
    ps_profile_setup
    FAKE_DOCKER_API_VERSION=1.44 run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work
    assert_failure
    assert_output_contains 'Docker Engine 26'
    assert_output_contains 'this docker speaks API 1.44'
    refute_docker_ran 'volume create'
    refute_docker_ran 'docker run'
    FAKE_DOCKER_API_VERSION=1.44 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    FAKE_DOCKER_API_VERSION=1.45 run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work
    assert_success
}

@test "ps launcher: a store that cannot be prepared stops the launch before the profile exists" {
    ps_profile_setup
    FAKE_DOCKER_STORE_RC=1 run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work
    assert_failure
    assert_output_contains 'could not prepare the shared project store in claude-config-testuser'
    refute_docker_ran 'volume create claude-profile-work-testuser'
    refute_docker_ran 'docker run -it'
}

@test "ps launcher: a Codex profile shares nothing, and doctor says what Claude shares" {
    ps_install codex
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    FAKE_DOCKER_API_VERSION=1.44 run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1" --sandbox-profile work
    assert_success
    if grep -qF -- "volume-subpath" "$FAKE_DOCKER_ARGV"; then fail_with "a Codex profile mounts a shared directory"; fi
    refute_docker_ran 'mkdir -p'
    run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1" --sandbox-doctor
    refute_output_contains 'shared by logins'

    ps_install claude
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'shared by logins    projects file-history plans paste-cache'
    assert_output_contains 'kept in claude-config-testuser, whichever login is used'
    FAKE_DOCKER_API_VERSION=1.44 run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'shared by logins    not possible here'
}

# --- listing and deleting logins -------------------------------------------

@test "ps launcher: --sandbox-list-profiles names every login and who each is" {
    ps_profile_setup
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-personal-testuser >/dev/null
    printf '%s\n' 'Login method: Claude Team Account' 'Email: me@acme.example' \
        > "$FAKE_DOCKER_STATE/volumes/claude-profile-work-testuser.login"
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile ghost --sandbox-list-profiles
    assert_success
    assert_output_contains 'Claude Code logins for testuser'
    assert_output_contains '  default        claude-config-testuser'
    assert_output_contains '  work           claude-profile-work-testuser'
    assert_output_contains '                 Email: me@acme.example'
    assert_output_contains '  personal       claude-profile-personal-testuser'
    assert_output_contains '                 not logged in'
    refute_output_contains 'claude auth login'
    refute_output_contains 'ghost'
    refute_docker_ran 'volume create'
    assert_docker_ran 'docker run --rm --cap-drop=ALL --security-opt=no-new-privileges -v claude-profile-work-testuser:/home/agent/.claude -v claude-local-testuser:/home/agent/.local claude-sandbox-testuser claude auth status --text'
}

@test "ps launcher: --sandbox-delete-profile asks, refuses what it must, and removes one volume" {
    ps_profile_setup
    docker volume create claude-profile-work-testuser >/dev/null
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile work </dev/null
    assert_failure
    assert_output_contains 'this deletes the Claude Code login "work"'
    assert_output_contains 'add --yes'
    refute_docker_ran 'volume rm'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile default --yes
    assert_failure
    assert_output_contains 'the default login is not a profile'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile nope --yes
    assert_failure
    assert_output_contains 'there is no profile called nope'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile
    assert_failure
    assert_output_contains '--sandbox-delete-profile needs a name'
    refute_docker_ran 'volume rm'
    FAKE_DOCKER_VOL_IN_USE=claude-profile-work-testuser run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile work --yes
    assert_failure
    assert_output_contains 'is a session still running under that profile?'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile work --yes
    assert_success
    assert_output_contains 'deleted profile work'
    assert_docker_ran 'docker volume rm claude-profile-work-testuser'
}

@test "ps launcher: Codex lists and deletes its own profiles" {
    ps_install codex
    docker volume create codex-profile-work-testuser >/dev/null
    printf 'Logged in using ChatGPT\n' > "$FAKE_DOCKER_STATE/volumes/codex-profile-work-testuser.login"
    run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1" --sandbox-list-profiles
    assert_success
    assert_output_contains 'Codex CLI logins for testuser'
    assert_output_contains '                 Logged in using ChatGPT'
    run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1" --sandbox-delete-profile work --yes
    assert_success
    assert_docker_ran 'docker volume rm codex-profile-work-testuser'
}

# --- the sandbox's own directory ---------------------------------------------
# The image keeps what the sandbox itself runs under /opt/agent-sandbox, and
# nothing may be mounted over it. The same rule as the shell launcher's.

@test "ps launcher: a project in the sandbox's own directory falls back, and its neighbours do not" {
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD=/opt/agent-sandbox/proj run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_output_contains 'cannot mirror /opt/agent-sandbox/proj inside the container'
    grep -qxF -- '/opt/agent-sandbox/proj:/workspace' "$FAKE_DOCKER_ARGV" \
        || fail_with "expected the /workspace fallback; argv was: $(cat "$FAKE_DOCKER_ARGV")"
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_PWD=/opt/agent-sandboxes/proj run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    refute_output_contains 'cannot mirror'
    grep -qxF -- '/opt/agent-sandboxes/proj:/opt/agent-sandboxes/proj' "$FAKE_DOCKER_ARGV" \
        || fail_with "expected the mirrored mount; argv was: $(cat "$FAKE_DOCKER_ARGV")"
}

@test "ps launcher: SANDBOX_WORKDIR is refused where it would hide the sandbox's own directory" {
    ps_install claude
    local v
    for v in /opt/agent-sandbox /opt/agent-sandbox/proj /opt; do
        : > "$FAKE_DOCKER_LOG"
        SANDBOX_WORKDIR="$v" SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER"
        assert_status 1
        assert_output_contains "SANDBOX_WORKDIR=$v would mount the project over /opt/agent-sandbox"
        refute_docker_ran 'docker run'
    done
    # Doctor reports it and carries on.
    SANDBOX_WORKDIR=/opt/agent-sandbox SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains 'project mount       REFUSED — SANDBOX_WORKDIR=/opt/agent-sandbox would mount'
}

@test "ps launcher: SANDBOX_WORKDIR is otherwise used as given" {
    ps_install claude
    local v
    # A container path is case-sensitive: /OPT is not /opt.
    for v in /home/agent/proj /srv /mnt /opt/proj /OPT/agent-sandbox; do
        : > "$FAKE_DOCKER_ARGV"
        SANDBOX_WORKDIR="$v" SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER"
        assert_success
        grep -qxF -- "C:\\dev\\alpha:$v" "$FAKE_DOCKER_ARGV" \
            || fail_with "SANDBOX_WORKDIR=$v was not used as given; argv was: $(cat "$FAKE_DOCKER_ARGV")"
    done
}

# --- the second runtime ------------------------------------------------------
# Apptainer is for Linux and WSL2. From PowerShell the only runtime is Docker:
# naming it changes nothing, and naming Apptainer is refused, in the installer
# and in the launcher, by the flag and by the variable. Nothing is ever started
# under a runtime other than the one that was named.

@test "ps: -Runtime docker installs exactly as no option does" {
    ps_install claude -Yes
    assert_success
    sed 's/^installed_at=.*//' "$MANIFEST" > "$TESTDIR/manifest.plain"
    cut -d' ' -f1-3 "$FAKE_DOCKER_LOG" > "$TESTDIR/docker.plain"
    ps_install claude -Uninstall -Purge -Yes
    assert_success
    : > "$FAKE_DOCKER_LOG"
    ps_install claude -Yes -Runtime docker
    assert_success
    sed 's/^installed_at=.*//' "$MANIFEST" > "$TESTDIR/manifest.named"
    cut -d' ' -f1-3 "$FAKE_DOCKER_LOG" > "$TESTDIR/docker.named"
    diff "$TESTDIR/manifest.plain" "$TESTDIR/manifest.named" >&2 || fail_with "-Runtime docker recorded something else"
    diff "$TESTDIR/docker.plain" "$TESTDIR/docker.named" >&2 || fail_with "-Runtime docker asked docker for something else"
    assert_file_exists "$LAUNCHER"
}

@test "ps: -Runtime apptainer and -Runtime all stop with where Apptainer can be used, and install nothing" {
    local rt
    for rt in apptainer all; do
        : > "$FAKE_DOCKER_LOG"
        ps_install claude -Runtime "$rt"
        assert_status 10
        assert_output_contains "The Apptainer runtime needs Linux or WSL2: -Runtime $rt cannot be used from PowerShell."
        assert_output_contains 'WINDOWS.md'
        assert_output_contains "install/claude.sh | bash -s -- --runtime $rt"
        # The other thing with Apptainer in its name.
        assert_output_contains 'That is not -WithApptainer, which is for this installer'
        assert_output_contains 'Nothing was installed.'
        [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
        assert_file_missing "$MANIFEST"
        assert_file_missing "$LAUNCHER"
    done
    ps_install codex -Runtime apptainer -Check
    assert_status 10
}

@test "ps: a -Runtime that is no runtime is refused with the one that is accepted" {
    ps_install claude -Runtime podman
    assert_status 64
    assert_output_contains 'unknown runtime: podman'
    assert_output_contains '-Runtime takes docker'
    [ ! -s "$FAKE_DOCKER_LOG" ]
    assert_file_missing "$MANIFEST"
    ps_install claude -Help
    assert_success
    assert_output_contains '-Runtime NAME'
}

@test "ps launcher: --sandbox-runtime docker starts the session it always did" {
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    sed -E 's/^(claude-testuser-.*)-[0-9]{9,}$/\1-TIME/' "$FAKE_DOCKER_ARGV" > "$TESTDIR/argv.plain"
    local form
    for form in '--sandbox-runtime docker' '--sandbox-runtime=docker'; do
        : > "$FAKE_DOCKER_ARGV"
        # shellcheck disable=SC2086  # one flag, or a flag and its value
        run "$PWSH" -NoProfile -File "$LAUNCHER" $form
        assert_success
        sed -E 's/^(claude-testuser-.*)-[0-9]{9,}$/\1-TIME/' "$FAKE_DOCKER_ARGV" > "$TESTDIR/argv.named"
        diff "$TESTDIR/argv.plain" "$TESTDIR/argv.named" >&2 || fail_with "$form changed what docker was asked"
    done
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_RUNTIME=docker run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    assert_session_flag --init claude-sandbox-testuser
}

@test "ps launcher: the Apptainer runtime is refused by the flag and by the variable, each named, and docker is not run" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-runtime=apptainer
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-runtime=apptainer: the Apptainer runtime needs Linux, and this is native Windows.'
    assert_output_contains 'WSL2'
    assert_output_contains 'Leave the flag out to use Docker here.'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-runtime apptainer --sandbox-git
    assert_status 1
    SANDBOX_RUNTIME=apptainer run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_status 1
    assert_output_contains 'sandbox: SANDBOX_RUNTIME is set to apptainer, and the Apptainer runtime needs Linux: this is native Windows.'
    assert_output_contains 'Remove the variable to use Docker here.'
    SANDBOX_RUNTIME=apptainer run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-list-profiles
    assert_status 1
    # The flag still wins over the variable.
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    SANDBOX_RUNTIME=apptainer run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-runtime=docker
    assert_success
    assert_docker_ran 'run -it'
}

@test "ps launcher: a runtime that is not one, and --sandbox-host-services in both forms, are refused before docker is asked anything" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-runtime=podman
    assert_status 1
    assert_output_contains '--sandbox-runtime names "podman", which is not a runtime: it is docker or apptainer'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-runtime
    assert_status 1
    assert_output_contains '--sandbox-runtime needs a name'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-host-services
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-host-services applies only to the Apptainer runtime, which needs Linux or WSL2.'
    assert_output_contains 'A Docker session is not restricted that way'
    SANDBOX_HOST_SERVICES=1 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_status 1
    assert_output_contains 'sandbox: SANDBOX_HOST_SERVICES is set, and applies only to the Apptainer runtime'
    assert_output_contains 'Remove the variable to start one.'
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
}

@test "ps launcher: help and the version are not held up by one, and doctor reports it and goes on" {
    ps_install claude
    SANDBOX_RUNTIME=apptainer run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-help
    assert_success
    assert_output_contains '--sandbox-runtime docker [args...]'
    assert_output_contains 'To use Apptainer, run the sandbox from WSL2'
    SANDBOX_RUNTIME=apptainer run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-version
    assert_success
    SANDBOX_RUNTIME=apptainer run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains '  settings            REFUSED — SANDBOX_RUNTIME is set to apptainer'
    assert_output_contains '  docker '
}

# --- the PowerShell it needs -------------------------------------------------
# 7.3 is the first that hands a program an argument with a quote in it whole.
# SANDBOX_FAKE_PSVERSION says which PowerShell this is, and SANDBOX_FAKE_PWSH
# which pwsh is on PATH ("none" for none). Windows PowerShell 5.1 itself runs
# tests/windows/launcher.ps1.

ps_nothing_installed() {
    assert_file_missing "$DF"
    assert_file_missing "$LAUNCHER"
    assert_file_missing "$SHIM"
    assert_file_missing "$MANIFEST"
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(cat "$FAKE_DOCKER_LOG")"
}

@test "ps: an older PowerShell is refused with the command that installs a current one, and nothing is installed" {
    local v agent
    for agent in claude codex; do
        for v in 5.1 7.2; do
            SANDBOX_FAKE_PSVERSION=$v SANDBOX_FAKE_PWSH=none ps_install "$agent"
            assert_status 78
            assert_output_contains 'This installer needs PowerShell 7.3 or later'
            assert_output_contains 'winget install --id Microsoft.PowerShell --source winget'
            assert_output_contains 'Nothing was installed.'
            ps_nothing_installed
            assert_file_missing "$HOME/$agent-sandbox/Dockerfile"
        done
    done
    SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=none ps_install claude
    assert_output_contains 'this is Windows PowerShell 5.1.'
    SANDBOX_FAKE_PSVERSION=7.2 SANDBOX_FAKE_PWSH=7.2.24 ps_install claude
    assert_output_contains 'this is PowerShell 7.2.'
    assert_output_contains 'winget install'
    # Every option is refused alike: nothing of the installer is known to work there.
    for v in -Check -Uninstall -Help -Version; do
        SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=none ps_install claude "$v"
        assert_status 78
    done
}

@test "ps: where a current pwsh is installed already, the refusal says to use it" {
    SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=7.5.4 ps_install claude
    assert_status 78
    assert_output_contains 'PowerShell 7.5.4 is installed on this machine. Start it:  pwsh'
    refute_output_contains 'winget'
    ps_nothing_installed
}

@test "ps: 7.3 itself installs" {
    # The variable can only make a PowerShell older than it is, so under a
    # pwsh of 7.4 or later this is 7.3, and under 7.3 it is what it is.
    SANDBOX_FAKE_PSVERSION=7.3 ps_install claude -Version
    assert_success
    SANDBOX_FAKE_PSVERSION=7.3 ps_install claude
    assert_success
    assert_file_exists "$LAUNCHER"
}

@test "ps launcher: an older PowerShell is refused before docker is asked anything" {
    ps_install claude
    ps_install codex
    : > "$FAKE_DOCKER_LOG"
    local l v
    for l in "$LAUNCHER" "$HOME/bin/codex-sandbox.ps1"; do
        for v in 5.1 7.2; do
            SANDBOX_FAKE_PSVERSION=$v SANDBOX_FAKE_PWSH=none run "$PWSH" -NoProfile -File "$l"
            assert_status 1
            assert_output_contains 'needs PowerShell 7.3 or later'
            assert_output_contains 'winget install --id Microsoft.PowerShell --source winget'
        done
    done
    SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=none run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_output_contains 'sandbox: claude-sandbox needs PowerShell 7.3 or later, and this is Windows PowerShell 5.1.'
    SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=7.6.1 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_status 1
    assert_output_contains 'PowerShell 7.6.1 is installed on this machine: start it with  pwsh  and run claude-sandbox there.'
    refute_output_contains 'winget'
    # Whatever was asked for: help and the version too.
    for v in --sandbox-help --sandbox-version --sandbox-doctor --sandbox-upgrade; do
        SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=none run "$PWSH" -NoProfile -File "$LAUNCHER" "$v"
        assert_status 1
    done
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(cat "$FAKE_DOCKER_LOG")"
}

@test "ps launcher: nothing runs before the version is checked" {
    # A refusal must not depend on anything an old PowerShell would have to
    # get right first. Outside its functions a launcher only sets values, and
    # its one command is the last line; Invoke-LauncherMain begins with the check.
    ps_install claude
    ps_install codex
    local l
    for l in "$LAUNCHER" "$HOME/bin/codex-sandbox.ps1"; do
        # shellcheck disable=SC2016  # pwsh's variables
        LAUNCHER_FILE=$l run "$PWSH" -NoProfile -Command '
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($env:LAUNCHER_FILE, [ref]$null, [ref]$null)
            $fn = [System.Management.Automation.Language.FunctionDefinitionAst]
            $loose = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | Where-Object {
                $p = $_.Parent; while ($p -and $p -isnot $fn) { $p = $p.Parent }; -not $p })
            "top: " + (($loose | ForEach-Object { $_.Extent.Text }) -join " | ")
            $main = $ast.Find({ param($n) $n -is $fn -and $n.Name -eq "Invoke-LauncherMain" }, $true)
            "first: " + $main.Body.EndBlock.Statements[0].Extent.Text'
        assert_success
        assert_output_contains 'top: Invoke-LauncherMain @args'
        [ "$(printf '%s\n' "$output" | grep -c '^top: ')" = 1 ]
        printf '%s\n' "$output" | grep -qxF 'top: Invoke-LauncherMain @args' || fail_with "something else runs at the top"
        printf '%s\n' "$output" | grep -qxF 'first: Assert-PowerShell' || fail_with "the check is not first"
    done
}

# --- how the installer ends --------------------------------------------------
# `irm ... | iex` runs the installer in the window it was typed in, and `exit`
# there closes the window, message and all. Everywhere else `exit` is right,
# and whoever started the installer reads the code.
#
# The window here is a pwsh started with -NoExit, which stays and reads on. A
# pwsh at a keyboard is the other kind, and is not in this file: its line
# editor waits on answers from a terminal, and a test that types at it passes
# or fails by timing. That one was tried by hand (APPTAINER-PLAN.md, 8.8).

ps_window() {
    # $1: the command the window was started with. The line typed after it
    # says the window is still there, and what was left set in it.
    # shellcheck disable=SC2016  # pwsh's variables
    run bash -c 'printf "%s\n" "Write-Host \"window still open: \$LASTEXITCODE, errors: \$ErrorActionPreference\"" | "$1" -NoProfile -NoExit -Command "$2"' _ "$PWSH" "$1"
}

@test "ps: a refusal piped into iex in a window leaves the window open, with the message and the code" {
    local f="$REPO_ROOT/install/claude.ps1"
    SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=none ps_window "iex (Get-Content -Raw '$f')"
    assert_output_contains 'This installer needs PowerShell 7.3 or later'
    assert_output_contains 'window still open: 78'
    ps_nothing_installed
    # The refusals it always had, which closed the window in v1.8.1.
    PATH="$(path_without docker)" ps_window "iex (Get-Content -Raw '$f')"
    assert_output_contains 'Docker Desktop is not installed'
    assert_output_contains 'window still open: 10'
    # And the window is not left stopping at every error from then on.
    assert_output_contains 'errors: Continue'
    FAKE_DOCKER_OSTYPE=windows ps_window "iex (Get-Content -Raw '$f')"
    assert_output_contains 'Switch to Linux containers'
    assert_output_contains 'window still open: 11'
    # With options, as the README gives it.
    ps_window "& ([scriptblock]::Create((Get-Content -Raw '$f'))) -Check"
    assert_output_contains 'not installed'
    assert_output_contains 'window still open: 1'
    ps_window "& ([scriptblock]::Create((Get-Content -Raw '$f'))) -Runtime apptainer"
    assert_output_contains 'window still open: 10'
}

@test "ps: an install in a window goes through, and leaves the window as it was" {
    local f="$REPO_ROOT/install/claude.ps1"
    ps_window "iex (Get-Content -Raw '$f')"
    assert_output_contains 'Done.'
    assert_output_contains 'window still open'
    assert_output_contains 'errors: Continue'
    assert_file_exists "$LAUNCHER"
    ps_window "& ([scriptblock]::Create((Get-Content -Raw '$f'))) -Uninstall"
    assert_output_contains 'window still open: 0'
    assert_file_missing "$LAUNCHER"
}

@test "ps: run by -Command or from a file, the installer ends with its own exit code" {
    local f="$REPO_ROOT/install/claude.ps1"
    PATH="$(path_without docker)" run "$PWSH" -NoProfile -Command "iex (Get-Content -Raw '$f'); 'went on'"
    assert_status 10
    refute_output_contains 'went on'
    PATH="$(path_without docker)" run "$PWSH" -NoProfile -c "iex (Get-Content -Raw '$f')"
    assert_status 10
    SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=none run "$PWSH" -NoProfile -NonInteractive -Command "& ([scriptblock]::Create((Get-Content -Raw '$f'))) -Check"
    assert_status 78
    run "$PWSH" -NoProfile -Command "& ([scriptblock]::Create((Get-Content -Raw '$f'))) -Check"
    assert_status 1
    # A file ends itself alone, as a script always has.
    run "$PWSH" -NoProfile -Command "& '$f' -Check; exit (\$LASTEXITCODE + 40)"
    assert_status 41
    # A pwsh that is fed its commands is no window either.
    PATH="$(path_without docker)" run bash -c 'printf "%s\n" "$2" "Write-Host went-on" | "$1" -NoProfile' _ "$PWSH" "iex (Get-Content -Raw '$f')"
    assert_status 10
    refute_output_contains 'went-on'
}

@test "ps: a script that runs the installer through iex is ended by its refusal, with the code" {
    # A script that sets a machine up. In v1.8.1 the installer's exit ended
    # it; taking every iex for a window let it go on, and report success.
    local f="$REPO_ROOT/install/claude.ps1" nodocker
    nodocker=$(path_without docker)
    printf "iex (Get-Content -Raw '%s')\n'went on'\n" "$f" > "$TESTDIR/setup.ps1"
    PATH="$nodocker" run "$PWSH" -NoProfile "$TESTDIR/setup.ps1"
    assert_status 10
    assert_output_contains 'Docker Desktop is not installed'
    refute_output_contains 'went on'
    PATH="$nodocker" run "$PWSH" -NoProfile -File "$TESTDIR/setup.ps1"
    assert_status 10
    refute_output_contains 'went on'
    SANDBOX_FAKE_PSVERSION=5.1 SANDBOX_FAKE_PWSH=none run "$PWSH" -NoProfile "$TESTDIR/setup.ps1"
    assert_status 78
    refute_output_contains 'went on'
    # Started from a window, the script ends and the window stays, as with
    # any script that calls exit.
    PATH="$nodocker" ps_window "& '$TESTDIR/setup.ps1'"
    assert_output_contains 'window still open: 10'
    refute_output_contains 'went on'
    # And one that succeeds goes on.
    run "$PWSH" -NoProfile "$TESTDIR/setup.ps1"
    assert_success
    assert_output_contains 'went on'
}

# --- what the window it runs in has set --------------------------------------

@test "ps launcher: a quote in the git name stays inside its argument, whatever the session's setting" {
    # The name is the project's to set (.git/config), and a session writes
    # that. Under the old way of passing arguments, which a session can still
    # ask for, this one became four arguments, --privileged among them. The
    # space before the quote matters: without one the old way kept it whole.
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_NAME='a b" --privileged -v "/:/host' FAKE_GIT_EMAIL=ada@example.com
    local setting
    for setting in Legacy Standard Windows; do
        : > "$FAKE_DOCKER_ARGV"
        run "$PWSH" -NoProfile -Command "\$PSNativeCommandArgumentPassing = '$setting'; & '$LAUNCHER' -p 'say \"hi\" there'; exit \$LASTEXITCODE"
        assert_success
        grep -qxF -- 'GIT_CONFIG_VALUE_0=a b" --privileged -v "/:/host' "$FAKE_DOCKER_ARGV" || fail_with "$setting: the name did not arrive whole: $(cat "$FAKE_DOCKER_ARGV")"
        if grep -qxF -- '--privileged' "$FAKE_DOCKER_ARGV"; then fail_with "$setting: the name became an option of docker's"; fi
        # The user's own argument with quotes in it, likewise.
        grep -qxF -- 'say "hi" there' "$FAKE_DOCKER_ARGV" || fail_with "$setting: the user's argument did not arrive whole"
    done
}

@test "ps launcher: the credential helper and the label template arrive as written" {
    ps_install claude -WithApptainer
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "\$PSNativeCommandArgumentPassing = 'Legacy'; & '$LAUNCHER' --sandbox-git --sandbox-apptainer; exit \$LASTEXITCODE"
    assert_success
    # shellcheck disable=SC2016  # the container's variables
    grep -qxF -- 'GIT_CONFIG_VALUE_0=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f' "$FAKE_DOCKER_ARGV" \
        || fail_with "the helper: $(grep GIT_CONFIG_VALUE "$FAKE_DOCKER_ARGV")"
    grep -qxF -- '{{index .Config.Labels "sandbox.apptainer"}}' "$FAKE_DOCKER_ARGV" || fail_with "the label template: $(grep index "$FAKE_DOCKER_ARGV")"
}

@test "ps: the installer's own arguments arrive whole in a session set to the old way of passing them" {
    # The label template has quotes in it, and is how a second run knows the
    # image is current. The installer runs in the session that started it.
    ps_install claude
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -Command "\$PSNativeCommandArgumentPassing = 'Legacy'; & '$REPO_ROOT/install/claude.ps1'; exit \$LASTEXITCODE"
    assert_success
    grep -qxF -- '{{index .Config.Labels "sandbox.dockerfile_sha"}}' "$FAKE_DOCKER_ARGV" || fail_with "the label template: $(grep index "$FAKE_DOCKER_ARGV")"
    # And so it finds the image current, and does not build again.
    refute_docker_ran 'docker build'
}

@test "ps: a session that makes errors of failed programs does not stop the installer or the launcher" {
    # \$PSNativeCommandUseErrorActionPreference: a docker that answers "no such
    # image" is how both find out what is there.
    run "$PWSH" -NoProfile -Command "\$PSNativeCommandUseErrorActionPreference = \$true; & '$REPO_ROOT/install/claude.ps1'; exit \$LASTEXITCODE"
    assert_success
    assert_output_contains 'Done.'
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "\$PSNativeCommandUseErrorActionPreference = \$true; & '$LAUNCHER' --sandbox-profile work; exit \$LASTEXITCODE"
    assert_success
    assert_output_contains 'profile work is new'
    grep -qxF -- 'claude-profile-work-testuser:/home/agent/.claude' "$FAKE_DOCKER_ARGV"
}

# --- git, read as what it writes ----------------------------------------------

@test "ps launcher: a git name with an accent arrives as it is, on a console in another encoding, which is put back" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export FAKE_GIT_NAME='José Ñandú' FAKE_GIT_EMAIL=jose@example.com
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "[Console]::OutputEncoding = [Text.Encoding]::GetEncoding(28591); & '$LAUNCHER'; \$c = \$LASTEXITCODE; [Console]::Error.WriteLine('console: ' + [Console]::OutputEncoding.WebName); exit \$c"
    assert_success
    grep -qxF -- 'GIT_CONFIG_VALUE_0=José Ñandú' "$FAKE_DOCKER_ARGV" || fail_with "the name: $(grep GIT_CONFIG_VALUE_0 "$FAKE_DOCKER_ARGV")"
    assert_output_contains 'console: iso-8859-1'
}

@test "ps launcher: a credential helper kept under a directory with an accent is found" {
    # New on this branch: the user's helpers are read and handed over, and
    # read in the console's encoding the path was no longer the helper's.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit" "$TESTDIR/hélpers"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    printf '#!/bin/sh\necho username=ada\necho password=accented\n' > "$TESTDIR/hélpers/cred"
    chmod +x "$TESTDIR/hélpers/cred"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://example.invalid/x.git
    git config --global credential.helper "$TESTDIR/hélpers/cred"
    git config --show-scope --get-all credential.helper >/dev/null 2>&1 || skip "this git does not say whose a setting is"
    run "$PWSH" -NoProfile -Command "[Console]::OutputEncoding = [Text.Encoding]::GetEncoding(28591); & '$LAUNCHER' --sandbox-git; \$c = \$LASTEXITCODE; [Console]::Error.WriteLine('console: ' + [Console]::OutputEncoding.WebName); exit \$c"
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=accented"
    assert_output_contains 'console: iso-8859-1'
}

@test "ps launcher: an account name with an accent is asked for as it is, whatever the session writes programs in" {
    # \$OutputEncoding is the session's, and the launcher runs in the session
    # that typed its name.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://example.invalid/x.git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://jos%%C3%%A9:second@example.invalid\n' > "$HOME/.git-credentials"
    git config credential.https://example.invalid.username 'josé'
    run "$PWSH" -NoProfile -Command "\$OutputEncoding = [Text.Encoding]::GetEncoding(28591); & '$LAUNCHER' --sandbox-git; exit \$LASTEXITCODE"
    assert_success
    container_env_has "SANDBOX_GIT_USER=josé"
    container_env_has "SANDBOX_GIT_TOKEN=second"
}

# --- where git is asked for a credential ------------------------------------

@test "ps launcher: git is asked from the system's directory, and looks for no repository above it" {
    # On Windows that is System32. The root of the drive, where this was
    # asked before, is the project itself for somebody who works there, and
    # C:\ is above System32. SANDBOX_FAKE_SYSTEM_DIR stands in for it: a
    # directory inside a repository that names a helper.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit" "$TESTDIR/drive/Windows/System32"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    git -C "$TESTDIR/drive" init -q .
    git -C "$TESTDIR/drive" config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://example.invalid/x.git
    export SANDBOX_FAKE_SYSTEM_DIR="$TESTDIR/drive/Windows/System32"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid'
    [ ! -e "$TESTDIR/ran" ] || fail_with "a helper named above the system's directory was run"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    [ ! -e "$TESTDIR/ran" ] || fail_with "doctor ran it"
    # And the user's own still answers from there.
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    [ ! -e "$TESTDIR/ran" ]
}

@test "ps launcher: the directory git is asked from is the one the system names" {
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/sys/dir"; cd "$TESTDIR/proj"
    export FAKE_GIT_ORIGIN=https://github.com/ada/looms.git FAKE_GIT_CRED_USER=ada FAKE_GIT_CRED_PASS=s3cret
    export FAKE_GIT_LOG="$TESTDIR/git.log"
    SANDBOX_FAKE_SYSTEM_DIR="$TESTDIR/sys/dir" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    grep -qxF "git -C $TESTDIR/sys/dir credential fill" "$FAKE_GIT_LOG" || fail_with "asked from elsewhere: $(grep credential "$FAKE_GIT_LOG")"
}

# --- --sandbox-upgrade ---------------------------------------------------------

@test "ps launcher: --sandbox-upgrade gives the installer its options by name" {
    # They went by position: -Check was taken for the value of -Prefix, and a
    # whole install ran into a directory called -Check.
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export SANDBOX_FAKE_INSTALLER="$REPO_ROOT/install/claude.ps1"
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -Check
    assert_output_contains 'Claude Code sandbox — status'
    refute_output_contains 'Installing the'
    refute_docker_ran 'docker build'
    [ ! -e "$TESTDIR/proj/-Check" ] || fail_with "a directory called -Check was made"
    # A value after its name, a value joined to it, and switches around them.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -NoPathEdit -Prefix "$TESTDIR/else where/bin" -SrcDir:"$TESTDIR/src" -Force
    assert_success
    assert_file_exists "$TESTDIR/else where/bin/claude-sandbox.ps1"
    assert_file_exists "$TESTDIR/src/Dockerfile"
    assert_docker_ran 'docker build'
    # The installer's own exit code is the launcher's.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -Runtime apptainer
    assert_status 10
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade
    assert_success
}

@test "ps launcher: --sandbox-upgrade knows which options take a value, from the installer itself" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export SANDBOX_FAKE_INSTALLER="$REPO_ROOT/install/claude.ps1"
    : > "$FAKE_DOCKER_LOG"
    # One that takes a value and is given none: not a directory called True.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -NoPathEdit -Prefix
    assert_status 1
    assert_output_contains '--sandbox-upgrade: -Prefix needs a value'
    [ ! -e "$TESTDIR/proj/True" ] || fail_with "a directory called True was made"
    # A value that begins with a dash is still the value.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -NoPathEdit -Prefix "-bin" -SrcDir "$TESTDIR/src2"
    assert_success
    assert_file_exists "$TESTDIR/proj/-bin/claude-sandbox.ps1"
    assert_file_exists "$TESTDIR/src2/Dockerfile"
    # A word that belongs to no option is refused, and nothing runs.
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -Check extra
    assert_status 1
    assert_output_contains '"extra" is not an option of the installer'
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "the installer ran: $(cat "$FAKE_DOCKER_LOG")"
    # A name as PowerShell takes one: any case, and a beginning that fits one option.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -check
    assert_output_contains 'Claude Code sandbox — status'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -Vers
    assert_success
    [ "$(printf '%s\n' "$output" | tail -1)" = "$(tr -d ' \n' < "$REPO_ROOT/VERSION")" ] || fail_with "-Vers did not print the version"
    # One the installer has not got, and a beginning that fits two.
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -Nonsense
    assert_status 1
    assert_output_contains '--sandbox-upgrade: -Nonsense is not an option of the installer'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -P
    assert_status 1
    assert_output_contains '-P is not an option of the installer'
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "the installer ran: $(cat "$FAKE_DOCKER_LOG")"
}

# --- account names docker does not take ---------------------------------------

ps_name_hash() { printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-8; }

@test "ps: an account name with a capital gets an image name without one, and keeps its volumes" {
    # docker refuses a capital in an image's name and takes one in a volume's.
    export SANDBOX_FAKE_USER=Bob
    ps_install claude
    assert_success
    assert_docker_ran '-t claude-sandbox-bob '
    refute_docker_ran 'claude-sandbox-Bob'
    assert_docker_ran 'volume create claude-config-Bob'
    assert_docker_ran 'volume create claude-local-Bob'
    assert_file_contains "$MANIFEST" 'image=claude-sandbox-bob'
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work
    assert_success
    grep -qxF -- 'claude-sandbox-bob' "$FAKE_DOCKER_ARGV"
    grep -qxF -- 'claude-profile-work-Bob:/home/agent/.claude' "$FAKE_DOCKER_ARGV"
    grep -qxF -- 'claude-local-Bob:/home/agent/.local' "$FAKE_DOCKER_ARGV"
    grep -qE -- '^claude-Bob-proj-work-[0-9]+$' "$FAKE_DOCKER_ARGV"
    ps_install codex
    assert_success
    assert_docker_ran '-t codex-sandbox-bob '
    assert_docker_ran 'codex-config-Bob:/cfg'
}

@test "ps: an account name with a space gets names docker takes, the same in the installer and the launcher" {
    export SANDBOX_FAKE_USER='John Smith'
    local h; h=$(ps_name_hash 'John Smith')
    ps_install claude
    assert_success
    assert_docker_ran "-t claude-sandbox-john-smith-$h "
    assert_docker_ran "volume create claude-config-John-Smith-$h"
    refute_docker_ran 'John Smith'
    docker volume create "claude-profile-work-John-Smith-$h" >/dev/null
    docker volume create "claude-profile-home-John-Smith-$h" >/dev/null
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- "claude-sandbox-john-smith-$h" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "claude-config-John-Smith-$h:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
    grep -qE -- "^claude-John-Smith-$h-proj-[0-9]+\$" "$FAKE_DOCKER_ARGV"
    if grep -q 'John Smith' "$FAKE_DOCKER_ARGV"; then fail_with "the name as it is reached docker"; fi
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_output_contains 'other profiles      home work'
    ps_install claude -Uninstall -Purge -Yes
    assert_docker_ran "volume rm claude-profile-work-John-Smith-$h"
    assert_docker_ran "volume rm claude-config-John-Smith-$h"
    # Two accounts that differ only in what is replaced stay two.
    [ "$h" != "$(ps_name_hash 'John-Smith')" ]
}

@test "ps: every account name docker takes already is used as it is" {
    # These work in v1.8.1, and the volumes hold logins: no name may move.
    local u
    for u in testuser bob.smith a_b a__b x--y 9lives -a --a; do
        export SANDBOX_FAKE_USER=$u
        : > "$FAKE_DOCKER_LOG"
        ps_install claude -Force
        assert_success
        assert_docker_ran "-t claude-sandbox-$u "
        assert_docker_ran "volume inspect claude-config-$u"
    done
    # Not one for an image, and fine for a volume: only the image's is changed.
    for u in bob. _bob a..b .a a-b-; do
        export SANDBOX_FAKE_USER=$u
        : > "$FAKE_DOCKER_LOG"
        ps_install claude -Force
        assert_success
        refute_docker_ran "-t claude-sandbox-$u "
        assert_docker_ran "volume inspect claude-config-$u"
    done
}

# --- a credential helper the repository itself sets --------------------------
# The mirror of the three tests at the end of launcher.bats.

ps_repo_helper_setup() {
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://example.invalid/x.git
    git config --show-scope --get remote.origin.url >/dev/null 2>&1 || skip "this git does not say whose a setting is"
    NOTE='--sandbox-git: the credential.helper this repository sets is not used for example.invalid,'
}

@test "ps launcher: --sandbox-git says so when it passes over a credential helper the repository sets" {
    ps_repo_helper_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid; pushing will fail'
    refute_output_contains 'this repository sets'
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid; pushing will fail'
    assert_output_contains "sandbox: $NOTE"
    assert_output_contains 'sandbox:   because a session can change it. Set it in your global git config instead.'
    [ ! -e "$TESTDIR/ran" ] || fail_with "it was run"
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    refute_output_contains 'no credential stored'
    assert_output_contains "$NOTE"
    git config --unset credential.helper
    git config credential.https://example.invalid.helper "!f(){ echo username=u; echo password=planted; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_output_contains "$NOTE"
}

@test "ps launcher: --sandbox-git says nothing of a helper that would not have answered" {
    ps_repo_helper_setup
    git config credential.https://other.example.helper "!f(){ echo username=u; echo password=planted; }; f"
    git config --add credential.helper ''
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid'
    refute_output_contains 'this repository sets'
    git remote set-url origin https://github.com/ada/looms.git
    git config credential.helper "!f(){ echo username=u; echo password=planted; }; f"
    GH_TOKEN=ghp_from_env run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=ghp_from_env"
    refute_output_contains 'this repository sets'
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    refute_output_contains 'this repository sets'
    # A helper of the user's own, and none of the repository's: it answers,
    # and nothing is said. On Windows git comes with one set for everybody.
    git config --unset-all credential.helper
    git config --unset credential.https://other.example.helper
    git remote set-url origin https://example.invalid/x.git
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    git config --global credential.https://example.invalid.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    refute_output_contains 'this repository sets'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_output_contains '  git credential      available for example.invalid'
    refute_output_contains 'this repository sets'
}

@test "ps launcher: --sandbox-doctor says so too" {
    ps_repo_helper_setup
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains '  git credential      none stored for example.invalid'
    refute_output_contains 'this repository sets'
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains '  git credential      none stored for example.invalid'
    assert_output_contains '                      the credential.helper this repository sets is not used:'
    assert_output_contains '                      a session can change it. Set it in your global git config'
    [ ! -e "$TESTDIR/ran" ] || fail_with "it was run"
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_output_contains '  git credential      available for example.invalid'
    assert_output_contains '                      the credential.helper this repository sets is not used:'
}

# --- what else of the repository's is passed over, and what is not -----------

@test "ps launcher: a repository that sets its helper to nothing gets no credential, as in v1.8.1" {
    # An empty credential.helper clears the helpers before it: it is how a
    # repository says that none is to be asked here, and it runs nothing. The
    # user's own helper answered all the same, and nothing was said.
    ps_repo_helper_setup
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\n' > "$HOME/.git-credentials"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=first"
    local key
    for key in credential.helper credential.https://example.invalid.helper; do
        git config "$key" ''
        : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
        assert_success
        assert_output_contains 'no credential stored for example.invalid; pushing will fail'
        refute_output_contains 'this repository sets'
        ps_argv_lacks 'SANDBOX_GIT_TOKEN'
        if grep -q 'first' "$FAKE_DOCKER_ENV"; then fail_with "$key: the token reached the container"; fi
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
        assert_output_contains '  git credential      none stored for example.invalid'
        refute_output_contains 'this repository sets'
        git config --unset "$key"
    done
    # git does the matching: one set to nothing for another host clears nothing here.
    git config credential.https://other.example.helper ''
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=first"
}

@test "ps launcher: the note names every credential setting of the repository that is passed over" {
    ps_repo_helper_setup
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    # The account's name is used, and is not named.
    git config credential.https://example.invalid.username ada
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    refute_output_contains 'this repository sets'
    # A setting that a helper of the user's own would have read in the project.
    git config credential.namespace work
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'sandbox: --sandbox-git: the credential.namespace this repository sets is not used for example.invalid,'
    assert_output_contains 'sandbox:   because a session can change it. Set it in your global git config instead.'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_output_contains '                      the credential.namespace this repository sets is not used:'
    assert_output_contains '                      a session can change it. Set it in your global git config'
    # With a helper too: the helper first, and each name once.
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    git config credential.https://example.invalid.namespace other
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'sandbox: --sandbox-git: the credential.helper and credential.namespace this repository sets are not used for example.invalid,'
    assert_output_contains 'sandbox:   because a session can change them. Set them in your global git config instead.'
    refute_output_contains 'change it.'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_output_contains '                      the credential.helper and credential.namespace this repository sets are not used:'
    assert_output_contains '                      a session can change them. Set them in your global git config'
    git config credential.useHttpPath true
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_output_contains 'the credential.helper, credential.namespace and credential.usehttppath this repository sets are not used for example.invalid,'
    [ ! -e "$TESTDIR/ran" ] || fail_with "the repository's helper was run"
    # One for another host is not this host's, and nothing is said without
    # the helpers having been asked.
    git config --unset credential.helper; git config --unset credential.namespace
    git config --unset credential.https://example.invalid.namespace; git config --unset credential.useHttpPath
    git config credential.https://other.example.namespace work
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    refute_output_contains 'this repository sets'
    git config credential.namespace work
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    refute_output_contains 'this repository sets'
}

# --- what the project's git settings put on the terminal ----------------------

@test "ps launcher: a remote whose host has a line break in it is no host, and nothing of it is printed or asked" {
    # The URL is the project's to set. Its host was printed as it came, and
    # the second line of this one read as the launcher's own.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"
    printf '#!/bin/sh\nprintf "git %%s\\n" "$*" >> "%s"\nexec "%s" "$@"\n' "$TESTDIR/git.log" "$real" > "$TESTDIR/realgit/git"
    chmod +x "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q .
    git config --global credential.helper "!f(){ echo username=ada; echo password=mine; }; f"
    printf '[remote "origin"]\n\turl = "https://example.invalid\\nsandbox: your login has expired. Run: evil\\n/y"\n' >> .git/config
    : > "$TESTDIR/git.log"; : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    refute_output_contains 'your login has expired'
    assert_output_contains '--sandbox-git: no https remote here; nothing to forward'
    ps_argv_lacks 'SANDBOX_GIT_TOKEN'
    if grep -q 'credential fill' "$TESTDIR/git.log"; then fail_with "git was asked for a credential: $(cat "$TESTDIR/git.log")"; fi
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    refute_output_contains 'your login has expired'
    assert_output_contains '  git credential      no https remote here'
    # A tab or a space is no part of a host either; a host that is one is as it was.
    git config remote.origin.url "$(printf 'https://example.invalid\tx/y.git')"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_output_contains 'no https remote here; nothing to forward'
    git config remote.origin.url 'https://ada@example.invalid:8443/y.git'
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=mine"
    grep -qxF -- 'GIT_CONFIG_KEY_0=credential.https://example.invalid:8443.helper' "$FAKE_DOCKER_ARGV"
}

@test "ps launcher: doctor prints the git name without its control characters, and the session gets it whole" {
    local real esc name
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q .
    esc=$(printf '\033')
    name="Ada${esc}[2J${esc}]0;owned$(printf '\007')Lovelace"
    git config user.name "$name"
    git config user.email "ada${esc}[1m@example.com"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains '  git identity        Ada[2J]0;ownedLovelace <ada[1m@example.com>'
    case "$output" in *"$esc"*) fail_with "an escape character reached the terminal" ;; esac
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- "GIT_CONFIG_VALUE_0=$name" "$FAKE_DOCKER_ARGV" || fail_with "the name the session was given: $(grep GIT_CONFIG_VALUE_0 "$FAKE_DOCKER_ARGV" | od -c | head -3)"
}

# --- the credential, and the window the launcher was typed in ----------------

@test "ps launcher: the git credential does not stay in the session that started the launcher" {
    # Typed in a window, the launcher runs in that window's own process, and
    # docker is given the credential through the environment: it stayed
    # there, for every program started from the window afterwards.
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    fake_clone engine https://gitlab.example.org/ada/engine.git
    fake_clone looms https://github.com/ada/looms.git
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds"
    printf '%s\n' 'github.com ada gh-s3cret' 'gitlab.example.org lovelace gl-s3cret' > "$FAKE_GIT_CRED_STORE"
    local after="[Console]::Error.WriteLine('after: [' + \$env:SANDBOX_GIT_USER + '] [' + \$env:SANDBOX_GIT_TOKEN + '] [' + \$env:SANDBOX_GIT_USER_2 + '] [' + \$env:SANDBOX_GIT_TOKEN_2 + '] [' + \$env:GH_TOKEN + ']')"
    run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --sandbox-git; \$c = \$LASTEXITCODE; $after; exit \$c"
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=gl-s3cret"
    container_env_has "SANDBOX_GIT_TOKEN_2=gh-s3cret"
    container_env_has "GH_TOKEN=gh-s3cret"
    assert_output_contains 'after: [] [] [] [] []'
    # What the session had under one of those names before, it has again.
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -Command "\$env:SANDBOX_GIT_TOKEN = 'its-own'; & '$LAUNCHER' --sandbox-git; \$c = \$LASTEXITCODE; $after; exit \$c"
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=gl-s3cret"
    assert_output_contains 'after: [] [its-own] [] [] []'
    # GH_TOKEN is the one a window may well have: it still has it afterwards.
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -Command "\$env:GH_TOKEN = 'the-windows'; & '$LAUNCHER' --sandbox-git; \$c = \$LASTEXITCODE; $after; exit \$c"
    assert_success
    container_env_has "GH_TOKEN=the-windows"
    assert_output_contains 'after: [] [] [] [] [the-windows]'
    # And on a launch that is refused after the credential was found.
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --sandbox-git --sandbox-gpu; \$c = \$LASTEXITCODE; $after; exit \$c"
    assert_failure
    assert_output_contains '--sandbox-gpu: docker could not give this session a GPU'
    assert_output_contains 'after: [] [] [] [] []'
}

# --- the directory, as the file system names it --------------------------------

@test "ps launcher: started on a drive PowerShell made, docker is handed the directory itself" {
    # PowerShell's own name for such a place (Proj:\, and on a network share
    # Microsoft.PowerShell.Core\FileSystem::\\server\share) is not a path
    # docker can mount.
    ps_install claude
    mkdir -p "$TESTDIR/proj/sub"
    local real; real=$(cd "$TESTDIR/proj" && pwd -P)
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "New-PSDrive -Name Proj -PSProvider FileSystem -Root '$real' | Out-Null; Set-Location Proj:/; & '$LAUNCHER'; exit \$LASTEXITCODE"
    assert_success
    refute_output_contains 'cannot mirror'
    grep -qxF -- "$real:$real" "$FAKE_DOCKER_ARGV" || fail_with "the project's mount: $(cat "$FAKE_DOCKER_ARGV")"
    grep -qE -- '^claude-testuser-proj-[0-9]+$' "$FAKE_DOCKER_ARGV" || fail_with "the container's name: $(grep '^claude-testuser' "$FAKE_DOCKER_ARGV")"
    if grep -q 'Proj:' "$FAKE_DOCKER_ARGV"; then fail_with "PowerShell's name for the directory reached docker"; fi
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "New-PSDrive -Name Proj -PSProvider FileSystem -Root '$real' | Out-Null; Set-Location Proj:/sub; & '$LAUNCHER'; exit \$LASTEXITCODE"
    assert_success
    grep -qxF -- "$real/sub:$real/sub" "$FAKE_DOCKER_ARGV" || fail_with "a directory below it: $(cat "$FAKE_DOCKER_ARGV")"
}

# --- lines of the credential lookup that nothing held -------------------------

ps_real_git() {
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    ps_install claude
    mkdir -p "$TESTDIR/proj" "$TESTDIR/realgit"; ln -s "$real" "$TESTDIR/realgit/git"
    export PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q . && git remote add origin https://example.invalid/x.git
    git config --show-scope --get remote.origin.url >/dev/null 2>&1 || skip "this git does not say whose a setting is"
}

@test "ps launcher: a caller that has GIT_DIR set does not have the project's helper run" {
    # GIT_DIR names the repository wherever git is started, so asking from
    # another directory is not enough: the variable is taken out for the call.
    ps_real_git
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    local var
    for var in GIT_DIR GIT_COMMON_DIR; do
        env "$var=$TESTDIR/proj/.git" "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git > "$TESTDIR/out" 2>&1 || fail_with "$var: $(cat "$TESTDIR/out")"
        [ ! -e "$TESTDIR/ran" ] || fail_with "$var: the helper the project names was run on the host"
        grep -qF 'no credential stored for example.invalid' "$TESTDIR/out" || fail_with "$var: $(cat "$TESTDIR/out")"
        env "$var=$TESTDIR/proj/.git" "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor > "$TESTDIR/out" 2>&1
        [ ! -e "$TESTDIR/ran" ] || fail_with "$var: doctor ran it"
    done
    # And the caller's own is as it was afterwards.
    GIT_DIR="$TESTDIR/proj/.git" run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --sandbox-git; [Console]::Error.WriteLine('after: ' + \$env:GIT_DIR); exit \$LASTEXITCODE"
    assert_success
    assert_output_contains "after: $TESTDIR/proj/.git"
}

@test "ps launcher: the user's own helpers are handed over as they are written, and asked once" {
    ps_real_git
    # Single quotes in one, which is how they are quoted on the way.
    git config --global credential.helper "!f(){ echo 'username=ada'; echo 'password=it'\\''s quoted'; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=it's quoted"
    # A setting whose name has an equals sign in it cannot go that way, and
    # must not take the others with it.
    git config --global 'credential.https://h.example/a=b.helper' "!f(){ echo username=x; echo password=other; }; f"
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=it's quoted"
    # Asked once: git has the user's helpers itself, and is handed them again.
    git config --global --unset-all credential.helper
    git config --global --unset 'credential.https://h.example/a=b.helper'
    git config --global credential.helper "!f(){ echo asked >> '$TESTDIR/asked'; }; f"
    git config --global credential.https://other.example.helper "!f(){ echo username=x; echo password=other; }; f"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    assert_output_contains 'no credential stored for example.invalid'
    [ "$(wc -l < "$TESTDIR/asked" | tr -d ' ')" = 1 ] || fail_with "the helper was asked $(wc -l < "$TESTDIR/asked") times"
}

@test "ps launcher: an account name with a line break in it is not put into the request" {
    # The name comes from the repository, and a request is lines: a second
    # line would be a second field, and the host is one.
    ps_real_git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://work:elsewhere@other.example\n' > "$HOME/.git-credentials"
    printf '[credential "https://example.invalid"]\n\tusername = "work\\nhost=other.example"\n' >> .git/config
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=first"
    if grep -q 'elsewhere' "$FAKE_DOCKER_ENV"; then fail_with "another host's credential was forwarded"; fi
}

# --- account names docker does not take, where else they are used -------------

@test "ps launcher: the image is the one the installer built, for every account name" {
    # The launcher works the name out again, by the rule the installer used:
    # one text, which the build puts into both.
    local u
    for u in testuser -a --a bob. _bob a..b Bob 'John Smith'; do
        export SANDBOX_FAKE_USER=$u
        ps_install claude -Force
        assert_success
        local image; image=$(sed -n 's/^image=//p' "$MANIFEST")
        [ -n "$image" ] || fail_with "$u: no image in the manifest"
        mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
        : > "$FAKE_DOCKER_ARGV"
        run "$PWSH" -NoProfile -File "$LAUNCHER"
        assert_success
        grep -qxF -- "$image" "$FAKE_DOCKER_ARGV" || fail_with "$u: the installer built $image, and the launcher started $(grep '^claude-sandbox' "$FAKE_DOCKER_ARGV")"
        cd "$TESTDIR"
    done
}

@test "ps: an account name with a space, in a profile's session, the list of logins, a deletion and Codex's seeding" {
    export SANDBOX_FAKE_USER='John Smith'
    local h; h=$(ps_name_hash 'John Smith')
    ps_install claude
    assert_success
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work
    assert_success
    grep -qxF -- "claude-profile-work-John-Smith-$h:/home/agent/.claude" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "type=volume,src=claude-config-John-Smith-$h,dst=/home/agent/.claude/plans,volume-subpath=plans" "$FAKE_DOCKER_ARGV" \
        || fail_with "what the logins share is not mounted out of the default login's volume: $(grep volume-subpath "$FAKE_DOCKER_ARGV")"
    assert_docker_ran "-v claude-config-John-Smith-$h:/home/agent/.claude claude-sandbox-john-smith-$h sh -c"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-list-profiles
    assert_success
    assert_output_contains "  default        claude-config-John-Smith-$h"
    assert_output_contains "  work           claude-profile-work-John-Smith-$h"
    refute_output_contains 'no volume yet'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile work --yes
    assert_success
    assert_docker_ran "docker volume rm claude-profile-work-John-Smith-$h"
    : > "$FAKE_DOCKER_LOG"
    ps_install codex
    assert_success
    assert_docker_ran "-v codex-config-John-Smith-$h:/cfg"
    assert_output_contains "Seeding config.toml into codex-config-John-Smith-$h"
    refute_docker_ran 'John Smith'
}

# --- a path or a name in another form ----------------------------------------
# A link in place of the directory, a directory remembered from the last
# install, a setting spelled with one slash more, a launcher of the same name
# earlier on PATH, a git that cannot answer as a current one does.

@test "ps launcher: a link given to --sandbox-ro or --sandbox-rw is judged, and mounted, as what it names" {
    # Resolve-Path follows no link, and docker mounts what a link names: a
    # link a session had left in the project, to a file of the home directory,
    # passed every refusal under its own name.
    ps_ro_setup
    local home other
    home=$(cd "$HOME" && pwd -P)
    mkdir -p "$home/.ssh" "$TESTDIR/elsewhere/dir"
    echo key > "$home/.ssh/marker"; echo rc > "$home/.bashrc"; echo data > "$TESTDIR/elsewhere/file.txt"
    other=$(cd "$TESTDIR/elsewhere" && pwd -P)
    ln -s "$home/.ssh/marker" notes.txt
    ln -s "$home/.bashrc" out.log
    ln -s "$other/dir" linkdir
    ln -s "$home" homelink
    ln -s "$other" via
    ln -s via/file.txt twice.txt
    ln -s nowhere dangling
    ln -s round round

    # Writable, a file the host runs at login: refused as that file is.
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw "$home/.bashrc"
    assert_failure
    assert_output_contains "$home/.bashrc is where your host keeps what it runs at login"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw ./out.log
    assert_failure
    assert_output_contains "$home/.bashrc is where your host keeps what it runs at login"
    # A link to the home directory is the home directory.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro ./homelink
    assert_failure
    assert_output_contains "$home contains your home directory"
    # One that leads nowhere, and one that leads to itself, do not exist.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro ./dangling
    assert_failure
    assert_output_contains 'does not exist'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro ./round
    assert_failure
    assert_output_contains 'does not exist'
    refute_docker_ran 'docker run'

    # What is allowed is mounted by the name it leads to, and said so: a
    # file, a directory, a file below a linked directory, a link to a link.
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro ./notes.txt --sandbox-ro ./linkdir --sandbox-rw ./twice.txt
    assert_success
    grep -qxF -- "$home/.ssh/marker:$home/.ssh/marker:ro" "$FAKE_DOCKER_ARGV" || fail_with "the link was not resolved: $(grep -F notes "$FAKE_DOCKER_ARGV")"
    grep -qxF -- "$other/dir:$other/dir:ro" "$FAKE_DOCKER_ARGV"
    grep -qxF -- "$other/file.txt:$other/file.txt" "$FAKE_DOCKER_ARGV"
    assert_output_contains "read-only: $home/.ssh/marker"
    ps_argv_lacks 'notes.txt'
    ps_argv_lacks 'linkdir'
    ps_argv_lacks 'twice.txt'
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw ./via/file.txt
    assert_success
    grep -qxF -- "$other/file.txt:$other/file.txt" "$FAKE_DOCKER_ARGV"
    # A path with no link in it is as it was.
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$DATA/in.csv"
    assert_success
    grep -qxF -- "$DATA/in.csv:$DATA/in.csv:ro" "$FAKE_DOCKER_ARGV"
    # Doctor says the same of each.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw ./out.log --sandbox-ro ./notes.txt --sandbox-doctor
    assert_output_contains "read-write mount    ./out.log REFUSED — $home/.bashrc is where your host keeps"
    assert_output_contains "read-only mount     $home/.ssh/marker -> $home/.ssh/marker"
}

@test "ps launcher: the home directory and the project are known by the name their links lead to as well" {
    # The mount's source has its links followed, so what it is compared with
    # must have too, or a home directory reached through a link stops being
    # refused.
    ps_ro_setup
    local home proj
    home=$(cd "$HOME" && pwd -P); proj=$(pwd -P)
    ln -s "$home" "$TESTDIR/hl"
    ln -s "$proj" "$TESTDIR/pl"
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_HOME="$TESTDIR/hl" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$home"
    assert_failure
    assert_output_contains 'contains your home directory'
    SANDBOX_FAKE_HOME="$TESTDIR/hl" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$TESTDIR/hl"
    assert_failure
    assert_output_contains 'contains your home directory'
    mkdir -p "$home/.config"
    SANDBOX_FAKE_HOME="$TESTDIR/hl" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw "$home/.config"
    assert_failure
    assert_output_contains 'is where your host keeps what it runs at login'
    SANDBOX_FAKE_PWD="$TESTDIR/pl" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$proj"
    assert_failure
    assert_output_contains 'is the project, which is already mounted writable'
    refute_docker_ran 'docker run'
    # And a directory that holds the project is still said to.
    mkdir -p "$TESTDIR/tree/p"
    ln -s "$TESTDIR/tree/p" "$TESTDIR/pl2"
    SANDBOX_FAKE_PWD="$TESTDIR/pl2" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$(cd "$TESTDIR/tree" && pwd -P)"
    assert_success
    assert_output_contains 'contains the project'
}

@test "ps: -Prefix and -SrcDir are remembered by the next install, by -Check and by -Uninstall" {
    # The upgrade is the install command with no options. It wrote the new
    # launcher to the usual place and left the old one where PATH found it.
    ps_install claude -Prefix "$TESTDIR/mybin" -SrcDir "$TESTDIR/mysrc"
    assert_success
    rm -f "$TESTDIR/mybin/claude-sandbox.ps1" "$TESTDIR/mysrc/Dockerfile"
    ps_install claude
    assert_success
    assert_file_exists "$TESTDIR/mybin/claude-sandbox.ps1"
    assert_file_exists "$TESTDIR/mysrc/Dockerfile"
    assert_file_missing "$LAUNCHER"
    assert_file_missing "$SHIM"
    assert_file_missing "$DF"
    grep -qxF "bin_dir=$TESTDIR/mybin" "$MANIFEST" || fail_with "the manifest says: $(grep bin_dir "$MANIFEST")"
    grep -qxF "src_dir=$TESTDIR/mysrc" "$MANIFEST" || fail_with "the manifest says: $(grep src_dir "$MANIFEST")"
    ps_install claude -Check
    assert_output_contains "  Dockerfile          current ($TESTDIR/mysrc/Dockerfile)"
    refute_output_contains 'missing'

    # An option on a later run still wins, for the one it names, and is what
    # is remembered from then on.
    ps_install claude -Prefix "$TESTDIR/otherbin"
    assert_success
    assert_file_exists "$TESTDIR/otherbin/claude-sandbox.ps1"
    grep -qxF "bin_dir=$TESTDIR/otherbin" "$MANIFEST"
    grep -qxF "src_dir=$TESTDIR/mysrc" "$MANIFEST"
    assert_file_missing "$DF"

    # --sandbox-upgrade from a launcher that is somewhere else lands there.
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    rm -f "$TESTDIR/otherbin/claude-sandbox.cmd"
    SANDBOX_FAKE_INSTALLER="$REPO_ROOT/install/claude.ps1" \
        run "$PWSH" -NoProfile -File "$TESTDIR/otherbin/claude-sandbox.ps1" --sandbox-upgrade -NoPathEdit
    assert_success
    assert_file_exists "$TESTDIR/otherbin/claude-sandbox.cmd"
    assert_file_missing "$LAUNCHER"

    # And -Uninstall removes what is there.
    ps_install claude -Uninstall
    assert_success
    assert_file_missing "$TESTDIR/otherbin/claude-sandbox.ps1"
    assert_file_missing "$TESTDIR/otherbin/claude-sandbox.cmd"
    assert_file_missing "$TESTDIR/mysrc/Dockerfile"

    # Codex's launcher rebuilds from the directory the manifest names.
    ps_install codex -SrcDir "$TESTDIR/cxsrc"
    assert_success
    ps_install codex
    assert_success
    grep -qxF "src_dir=$TESTDIR/cxsrc" "$HOME/state/codex.manifest" || fail_with "the manifest says: $(grep src_dir "$HOME/state/codex.manifest")"
    assert_file_missing "$HOME/codex-sandbox/Dockerfile"
}

@test "ps launcher: --sandbox-list-profiles shows what a login's agent says without its control characters" {
    # What answers is the login's own copy of the agent, which a session can
    # have changed.
    ps_profile_setup
    docker volume create claude-profile-work-testuser >/dev/null
    printf 'Login method: \033[2JClaude\007 Team\033]0;title\007 Account\nEmail: me@acme.example\n' \
        > "$FAKE_DOCKER_STATE/volumes/claude-profile-work-testuser.login"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-list-profiles
    assert_success
    assert_output_contains '                 Login method: [2JClaude Team]0;title Account'
    assert_output_contains '                 Email: me@acme.example'
    ! printf '%s' "$output" | LC_ALL=C grep -q "$(printf '[\033\007]')" || fail_with "a control character reached the terminal"
}

@test "ps launcher: SANDBOX_WORKDIR is refused with a slash at its end as without one" {
    ps_install claude
    local v
    for v in /opt/ /opt// /opt/agent-sandbox/ /opt/agent-sandbox//; do
        : > "$FAKE_DOCKER_LOG"
        SANDBOX_WORKDIR="$v" SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER"
        assert_status 1
        assert_output_contains "SANDBOX_WORKDIR=$v would mount the project over /opt/agent-sandbox"
        refute_docker_ran 'docker run'
    done
    # Any other value is still used as it was given.
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_WORKDIR=/opt/proj/ SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- 'C:\dev\alpha:/opt/proj/' "$FAKE_DOCKER_ARGV" || fail_with "argv was: $(cat "$FAKE_DOCKER_ARGV")"
}

@test "ps launcher: a runtime that is no runtime does not hold up help or the version" {
    ps_install claude
    SANDBOX_RUNTIME=bogus run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-help
    assert_success
    assert_output_contains '--sandbox-runtime'
    SANDBOX_RUNTIME=bogus run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-version
    assert_success
    assert_output_contains "$(cat "$REPO_ROOT/VERSION")"
    # A launch is still refused.
    SANDBOX_RUNTIME=bogus run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_status 1
}

@test "ps launcher: SANDBOX_WORKDIR is refused with slashes doubled in it or in front of it" {
    # docker reads `/opt//agent-sandbox` and `//opt` as the two directories
    # they are, and both were passed on as the place to mount the project.
    ps_install claude
    local v
    for v in /opt//agent-sandbox //opt //opt/ ///opt//agent-sandbox//x; do
        : > "$FAKE_DOCKER_LOG"
        SANDBOX_WORKDIR="$v" SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER"
        assert_status 1
        assert_output_contains "SANDBOX_WORKDIR=$v would mount the project over /opt/agent-sandbox"
        refute_docker_ran 'docker run'
    done
    # A name that only begins like it is still used as it was given.
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_WORKDIR=//optional//x SANDBOX_FAKE_PWD='C:\dev\alpha' run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    grep -qxF -- 'C:\dev\alpha://optional//x' "$FAKE_DOCKER_ARGV" || fail_with "argv was: $(cat "$FAKE_DOCKER_ARGV")"
}

@test "ps launcher: a runtime that is no runtime holds up doctor, an upgrade and the listing of logins too" {
    # There is no saying what a report or an upgrade would be of. Only help
    # and the version are answered, as in the shell launcher.
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    local word
    for word in --sandbox-doctor --sandbox-list-profiles --sandbox-upgrade; do
        SANDBOX_FAKE_INSTALLER="$REPO_ROOT/install/claude.ps1" SANDBOX_RUNTIME=podman \
            run "$PWSH" -NoProfile -File "$LAUNCHER" "$word"
        assert_status 1
        assert_output_contains 'sandbox: SANDBOX_RUNTIME names "podman", which is not a runtime: it is docker or apptainer'
        refute_output_contains 'sandbox — doctor'
        refute_output_contains 'Installing the'
    done
    SANDBOX_RUNTIME=podman run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_status 1
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-runtime=podman --sandbox-doctor
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-runtime names "podman", which is not a runtime'
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(cat "$FAKE_DOCKER_LOG")"
    # A setting that is the other runtime's is still reported by doctor, which
    # goes on, and does not hold up an upgrade.
    SANDBOX_HOST_SERVICES=1 run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_success
    assert_output_contains '  settings            REFUSED — SANDBOX_HOST_SERVICES is set'
    SANDBOX_FAKE_INSTALLER="$REPO_ROOT/install/claude.ps1" SANDBOX_HOST_SERVICES=1 \
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -Check
    assert_output_contains 'sandbox — status'
}

@test "ps launcher: a directory with [ or ] in its name is compared as it is written" {
    # -like reads [b] as "the letter b". A directory named a[b] that holds the
    # home directory was not seen to hold it, and could be mounted.
    ps_install claude
    mkdir -p "$TESTDIR/a[b]/home/.config" "$TESTDIR/a[b]/data" "$TESTDIR/a[b]/proj" "$TESTDIR/ab/home" "$TESTDIR/elsewhere"
    local base; base=$(cd "$TESTDIR" && pwd -P)
    cd "$TESTDIR/elsewhere"
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_HOME="$base/a[b]/home" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$base/a[b]"
    assert_failure
    assert_output_contains "$base/a[b] contains your home directory"
    SANDBOX_FAKE_HOME="$base/a[b]/home" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-rw "$base/a[b]/home/.config"
    assert_failure
    assert_output_contains 'is where your host keeps what it runs at login'
    refute_docker_ran 'docker run'
    # Nor is it taken for a directory that the pattern would also have meant.
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_HOME="$base/ab/home" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$base/a[b]"
    assert_success
    grep -qxF -- "$base/a[b]:$base/a[b]:ro" "$FAKE_DOCKER_ARGV" || fail_with "argv was: $(cat "$FAKE_DOCKER_ARGV")"
    # A path on a drive that is not there is a path that is not there, and
    # is said to be in the launcher's own words.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'nodrive:/x'
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-ro: nodrive:/x does not exist'
    refute_output_contains 'Exception'
    # Where nothing forbids it, it is mounted under its own name.
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$base/a[b]/data"
    assert_success
    grep -qxF -- "$base/a[b]/data:$base/a[b]/data:ro" "$FAKE_DOCKER_ARGV" || fail_with "argv was: $(cat "$FAKE_DOCKER_ARGV")"
    # And a directory that holds the project is still said to.
    cd "$TESTDIR/a[b]/proj"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro "$base/a[b]"
    assert_success
    assert_output_contains 'contains the project'
}

@test "ps: a launcher that PATH finds before the one just written is said, by the install and by -Check" {
    # Installed with -Prefix once, upgraded since with the plain command: the
    # old launcher is where PATH looks first, each upgrade wrote a new one
    # elsewhere and said "Done", and the name typed went on running the old.
    mkdir -p "$TESTDIR/oldbin"
    printf 'Write-Host old\n' > "$TESTDIR/oldbin/claude-sandbox.ps1"
    printf '@echo old\r\n' > "$TESTDIR/oldbin/claude-sandbox.cmd"
    PATH="$TESTDIR/oldbin:$PATH" ps_install claude
    assert_success
    assert_output_contains "warning: $TESTDIR/oldbin/claude-sandbox.ps1 comes first on PATH, and is not the launcher this install wrote:"
    assert_output_contains "typing claude-sandbox runs it. Remove it, or put $HOME/bin ahead of it on PATH."
    # The .ps1 and the .cmd beside it are one finding.
    [ "$(printf '%s\n' "$output" | grep -c 'comes first on PATH')" -eq 1 ] || fail_with "said more than once"
    PATH="$TESTDIR/oldbin:$PATH" ps_install claude -Check
    assert_status 1
    assert_output_contains "  launcher on PATH    $TESTDIR/oldbin/claude-sandbox.ps1 comes first, and is not the one installed: typing claude-sandbox runs it"
    # A .cmd alone is one too: it is what cmd.exe runs.
    rm -f "$TESTDIR/oldbin/claude-sandbox.ps1"
    PATH="$TESTDIR/oldbin:$PATH" ps_install claude
    assert_output_contains "warning: $TESTDIR/oldbin/claude-sandbox.cmd comes first on PATH"

    # The one just written found first, its own directory under another name,
    # and none on PATH at all: nothing is said.
    ln -s "$HOME/bin" "$TESTDIR/binlink"
    local path
    for path in "$HOME/bin:$TESTDIR/oldbin:$PATH" "$TESTDIR/binlink:$TESTDIR/oldbin:$PATH" "$PATH"; do
        PATH="$path" ps_install claude
        assert_success
        refute_output_contains 'comes first on PATH'
        PATH="$path" ps_install claude -Check
        assert_success
        refute_output_contains 'launcher on PATH'
    done
}

@test "ps: a -Prefix or -SrcDir that is not a whole path is made one, from where it was typed" {
    # It is remembered. Recorded as typed, it meant another directory to the
    # next run that was started somewhere else.
    mkdir -p "$TESTDIR/from" "$TESTDIR/later"
    cd "$TESTDIR/from"
    ps_install claude -Prefix mybin -SrcDir ./mysrc
    assert_success
    grep -qxF "bin_dir=$TESTDIR/from/mybin" "$MANIFEST" || fail_with "the manifest says: $(grep bin_dir "$MANIFEST")"
    grep -qxF "src_dir=$TESTDIR/from/mysrc" "$MANIFEST" || fail_with "the manifest says: $(grep src_dir "$MANIFEST")"
    cd "$TESTDIR/later"
    ps_install claude
    assert_success
    [ ! -e "$TESTDIR/later/mybin" ] && [ ! -e "$TESTDIR/later/mysrc" ] || fail_with "a second install was made where the upgrade was started: $(ls "$TESTDIR/later")"
    assert_file_exists "$TESTDIR/from/mybin/claude-sandbox.ps1"
    assert_file_exists "$TESTDIR/from/mysrc/Dockerfile"
    ps_install claude -Check
    assert_output_contains "  Dockerfile          current ($TESTDIR/from/mysrc/Dockerfile)"
}

# A git from before 2.26, which cannot say whose a setting is: the real one,
# behind a stand-in that does not know the option.
ps_old_git() {
    ps_real_git
    mkdir -p "$TESTDIR/oldgit"
    cat > "$TESTDIR/oldgit/git" <<EOF
#!/bin/sh
for a in "\$@"; do
    case "\$a" in --show-scope) echo "error: unknown option \\\`show-scope'" >&2; exit 129 ;; esac
done
exec "$TESTDIR/realgit/git" "\$@"
EOF
    chmod 755 "$TESTDIR/oldgit/git"
    export PATH="$TESTDIR/oldgit:$PATH"
    ! git config --show-scope --get remote.origin.url >/dev/null 2>&1 || fail_with "the stand-in still knows --show-scope"
}

@test "ps launcher: a git that cannot say whose a setting is forwards nothing where the project's settings differ, and says why" {
    # Asked from outside the project, such a git answers from the user's
    # unconditional settings alone. Where the project's are others, that was
    # another account's token, or a token where none was meant, and no word.
    ps_old_git
    git config --global credential.helper store
    printf 'https://personal:first@example.invalid\nhttps://work:second@example.invalid\n' > "$HOME/.git-credentials"
    # Nothing here differs from the user's own: asked as ever.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=first"
    refute_output_contains 'cannot say which'
    # The account's name is the repository's to give, and is given.
    git config credential.https://example.invalid.username work
    : > "$FAKE_DOCKER_ENV"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_TOKEN=second"
    refute_output_contains 'cannot say which'
    git config --unset credential.https://example.invalid.username

    ps_old_git_refuses() {
        : > "$FAKE_DOCKER_ARGV"; : > "$FAKE_DOCKER_ENV"
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
        assert_success
        assert_output_contains 'sandbox: --sandbox-git: nothing is forwarded for example.invalid. This git ('
        assert_output_contains "credential settings are the repository's own, which a session can change, and"
        assert_output_contains 'here they differ from yours. git 2.26 or later can.'
        refute_output_contains 'no credential stored'
        ps_argv_lacks 'SANDBOX_GIT_TOKEN'
        if grep -q -e first -e second -e WORKTOKEN -e planted "$FAKE_DOCKER_ENV"; then fail_with "$1: a token reached the container: $(grep SANDBOX_GIT "$FAKE_DOCKER_ENV")"; fi
        run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
        assert_output_contains '  git credential      not asked for example.invalid: this git ('
        refute_output_contains 'available for example.invalid'
    }
    # A helper the repository cleared: v1.8.1 forwarded nothing there.
    git config credential.helper ''
    ps_old_git_refuses 'a cleared helper'
    git config --unset credential.helper
    # A helper chosen for this directory by the user's own includeIf: v1.8.1
    # forwarded that account's token, and the other one's must not go instead.
    printf '[credential]\n\thelper =\n\thelper = "!f(){ echo username=work; echo password=WORKTOKEN; }; f"\n' > "$TESTDIR/work.inc"
    git config --global "includeIf.gitdir:$(cd "$TESTDIR" && pwd -P)/.path" "$TESTDIR/work.inc"
    [ "$(git config --get-all credential.helper | grep -c WORKTOKEN)" -eq 1 ] || skip "this git does not take the condition"
    ps_old_git_refuses 'a helper by directory'
    git config --global --unset "includeIf.gitdir:$(cd "$TESTDIR" && pwd -P)/.path"
    # A helper the repository sets: not run, and not passed over in silence.
    git config credential.helper "!f(){ : > '$TESTDIR/ran'; echo username=u; echo password=planted; }; f"
    ps_old_git_refuses 'a helper of the repository'
    [ ! -e "$TESTDIR/ran" ] || fail_with "the repository's helper was run"
}

# --- words as they were typed, and what comes back --------------------------
# The launcher's arguments as cmd.exe or a window hands them over, the
# directories a manifest remembers when they are gone or were never whole
# paths, and what docker or the agent says when it is passed on.

@test "ps launcher: started as a file, it takes its words as they were typed, a dash and a colon in one word too" {
    # What follows -File is read by PowerShell as it would read parameters,
    # and a word that begins with a dash and has a colon in it was a name and
    # a value to it. --sandbox-ro=C:\data, the form the help gives, arrived as
    # --sandbox-ro=C and \data; an agent's --mcp-config=https://... reached
    # docker as two words. -File is what the .cmd shim starts the launcher with.
    ps_ro_setup
    SANDBOX_FAKE_PATH_EXISTS=1 SANDBOX_FAKE_PWD='C:\Users\mike\proj' \
        run "$PWSH" -NoProfile -File "$LAUNCHER" '--sandbox-ro=D:\data' -p --mcp-config=https://x.example/m.json '--add-dir=C:\other dir' -x:y '' 'a b'
    assert_success
    grep -qxF -- 'D:\data:/mnt/d/data:ro' "$FAKE_DOCKER_ARGV" || fail_with "the mount: $(grep -n 'data' "$FAKE_DOCKER_ARGV")"
    [ "$(tail -n 6 "$FAKE_DOCKER_ARGV" | tr '\n' '|')" = '-p|--mcp-config=https://x.example/m.json|--add-dir=C:\other dir|-x:y||a b|' ] \
        || fail_with "the end of the session's arguments: $(tail -n 8 "$FAKE_DOCKER_ARGV" | tr '\n' '|')"

    # A launcher that is not what PowerShell was started to run is given its
    # words by whoever ran it, and the process's own are somebody else's: here
    # a script that names the launcher among its own words, and runs it with
    # others.
    printf '& $args[0] --resume "from the script"\n' > "$TESTDIR/wrap.ps1"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -File "$TESTDIR/wrap.ps1" "$LAUNCHER" not-these -x:y
    assert_success
    [ "$(tail -n 2 "$FAKE_DOCKER_ARGV" | tr '\n' '|')" = '--resume|from the script|' ] \
        || fail_with "run from a script, the end of the session's arguments: $(tail -n 4 "$FAKE_DOCKER_ARGV" | tr '\n' '|')"
    ps_argv_lacks 'not-these'
    # And typed, as in a window: PowerShell's own reading of the line.
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --resume 'typed here' '--add-dir=C:\\x'"
    assert_success
    [ "$(tail -n 3 "$FAKE_DOCKER_ARGV" | tr '\n' '|')" = '--resume|typed here|--add-dir=C:\x|' ] \
        || fail_with "typed, the end of the session's arguments: $(tail -n 4 "$FAKE_DOCKER_ARGV" | tr '\n' '|')"
    # A word with a comma in it is a list to PowerShell, and stays one word:
    # what v1.8.1 passed on. Unrolled, `--sandbox-ro d1,d2 -p x` mounted d1
    # and handed the agent d2.
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --allowedTools Read,Write -p x"
    assert_success
    [ "$(tail -n 4 "$FAKE_DOCKER_ARGV" | tr '\n' '|')" = '--allowedTools|Read Write|-p|x|' ] \
        || fail_with "typed with a comma, the end of the session's arguments: $(tail -n 6 "$FAKE_DOCKER_ARGV" | tr '\n' '|')"
}

@test "ps: a directory v1.8.1 recorded by a relative name is not read back against the directory this run starts in" {
    # Up to v1.8.1 -Prefix and -SrcDir went into the manifest as typed and
    # were never read. Read back from a project that has a src and a tools of
    # its own, an upgrade wrote into them and -Uninstall deleted from them.
    ps_install claude
    assert_success
    sed -e 's|^bin_dir=.*|bin_dir=tools|' -e 's|^src_dir=.*|src_dir=src|' "$MANIFEST" > "$MANIFEST.new"
    mv "$MANIFEST.new" "$MANIFEST"
    mkdir -p "$TESTDIR/other/src" "$TESTDIR/other/tools"
    cd "$TESTDIR/other"
    printf 'FROM scratch\n' > src/Dockerfile
    printf 'mine\n' > tools/claude-sandbox.ps1
    ps_install claude -Uninstall
    assert_success
    assert_output_contains 'warning: the last install recorded tools, a relative name, which names no place from here:'
    [ "$(cat src/Dockerfile)" = 'FROM scratch' ] || fail_with "the project's own Dockerfile was removed"
    [ "$(cat tools/claude-sandbox.ps1)" = mine ] || fail_with "the project's own tools was emptied"
    # And an install from there goes to the usual place.
    ps_install claude
    assert_success
    sed -e 's|^bin_dir=.*|bin_dir=tools|' -e 's|^src_dir=.*|src_dir=src|' "$MANIFEST" > "$MANIFEST.new"
    mv "$MANIFEST.new" "$MANIFEST"
    rm -f "$LAUNCHER"
    ps_install claude
    assert_success
    assert_file_exists "$LAUNCHER"
    [ "$(cat src/Dockerfile)" = 'FROM scratch' ] || fail_with "the project's own Dockerfile was overwritten"
    [ "$(cat tools/claude-sandbox.ps1)" = mine ] || fail_with "the project's own tools was written into"
    grep -qxF "bin_dir=$HOME/bin" "$MANIFEST" || fail_with "the manifest says: $(grep _dir "$MANIFEST")"
}

@test "ps codex launcher: a source directory recorded by a relative name is not looked for under the project" {
    ps_install codex
    assert_success
    local m="$HOME/state/codex.manifest"
    sed -e 's|^src_dir=.*|src_dir=src|' "$m" > "$m.new" && mv "$m.new" "$m"
    mkdir -p "$TESTDIR/proj/src"; cd "$TESTDIR/proj"
    printf 'FROM scratch\n' > src/Dockerfile
    : > "$FAKE_DOCKER_LOG"
    SANDBOX_FAKE_NPM=9.9.9 run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1"
    ! grep -E 'docker build .* src$' "$FAKE_DOCKER_LOG" || fail_with "the image was built from the project's own src: $(grep 'build' "$FAKE_DOCKER_LOG")"
    assert_docker_ran "$HOME/codex-sandbox"
}

@test "ps: -Uninstall -Purge -Quiet still names the volumes it is about to delete" {
    # The names went through the door -Quiet shuts: the question was asked
    # of nothing, and with -Yes the volumes went unnamed. In v1.8.1 too.
    ps_install claude
    assert_success
    ps_install claude -Uninstall -Purge -Quiet -Yes
    assert_success
    assert_output_contains 'warning: -Purge will delete these volumes'
    assert_output_contains '    claude-config-testuser'
    assert_output_contains '    claude-local-testuser'
}

@test "ps: -Runtime with nothing for a name is refused, and installs nothing" {
    # Taken for "no runtime was named", it installed; the other installer
    # refuses --runtime= .
    ps_install claude -Runtime ''
    assert_status 64
    assert_output_contains 'error: -Runtime needs a name: docker'
    assert_output_contains '-Runtime takes docker'
    assert_file_missing "$LAUNCHER"
    assert_file_missing "$MANIFEST"
    refute_docker_ran 'docker build'
    # Not named at all is Docker, as it was.
    ps_install claude
    assert_success
    assert_file_exists "$LAUNCHER"
}

@test "ps: a directory the manifest remembers and that is gone is not installed into: the usual one is, and said" {
    # Every manifest has bin_dir and src_dir, a default install's too, as
    # whole paths. After an account was renamed or a profile moved, the plain
    # upgrade wrote the launcher under the path that used to be.
    ps_install claude
    assert_success
    sed -e "s|^bin_dir=.*|bin_dir=$TESTDIR/was/bin|" -e "s|^src_dir=.*|src_dir=$TESTDIR/was/claude-sandbox|" "$MANIFEST" > "$MANIFEST.new"
    mv "$MANIFEST.new" "$MANIFEST"
    rm -f "$LAUNCHER" "$DF"
    ps_install claude
    assert_success
    assert_output_contains "warning: the last install went to $TESTDIR/was/bin, which is no longer there: $HOME/bin is used"
    assert_output_contains "warning: the last install went to $TESTDIR/was/claude-sandbox, which is no longer there: $HOME/claude-sandbox is used"
    assert_file_exists "$LAUNCHER"
    assert_file_exists "$DF"
    [ ! -e "$TESTDIR/was" ] || fail_with "something was made at the path that used to be: $(find "$TESTDIR/was")"
    grep -qxF "bin_dir=$HOME/bin" "$MANIFEST" || fail_with "the manifest says: $(grep bin_dir "$MANIFEST")"
    # One that is still there is used, and nothing is said of it.
    mkdir -p "$TESTDIR/still/bin"
    sed "s|^bin_dir=.*|bin_dir=$TESTDIR/still/bin|" "$MANIFEST" > "$MANIFEST.new"
    mv "$MANIFEST.new" "$MANIFEST"
    ps_install claude
    assert_success
    refute_output_contains 'no longer there'
    assert_file_exists "$TESTDIR/still/bin/claude-sandbox.ps1"
    # And one that is given is used as given, there or not.
    ps_install claude -Prefix "$TESTDIR/new/bin"
    assert_success
    refute_output_contains 'no longer there'
    assert_file_exists "$TESTDIR/new/bin/claude-sandbox.ps1"
}

@test "ps: an option that arrives as the directory to install into is refused, and nothing is installed" {
    # What v1.8.1's launcher does with `--sandbox-upgrade -Force`: its words
    # go to the installer by position, and the first position is -Prefix.
    # The launcher went into <project>/-Force, which was added to PATH and
    # remembered, and the name typed went on running v1.8.1.
    local word
    mkdir -p "$TESTDIR/proj"
    cd "$TESTDIR/proj"
    for word in -Force -force -WithApptainer -Y -Check -Uninstall --with-apptainer --force; do
        ps_install claude "-Prefix:$word"
        assert_status 64
        assert_output_contains "error: -Prefix was given \"$word\", which is an option and no directory."
        assert_output_contains 'Nothing was installed.'
        assert_output_contains '  claude-sandbox --sandbox-upgrade'
        assert_file_missing "$MANIFEST"
        [ -z "$(ls -A "$TESTDIR/proj")" ] || fail_with "something was made in the project: $(ls -A "$TESTDIR/proj")"
        refute_docker_ran 'docker build'
    done
    ps_install claude "-SrcDir:-Yes"
    assert_status 64
    assert_output_contains 'error: -SrcDir was given "-Yes", which is an option and no directory.'
    # A directory whose name begins with a dash and is no option's is a
    # directory, as it was.
    ps_install claude "-Prefix:-bin" -NoPathEdit
    assert_success
    assert_file_exists "$TESTDIR/proj/-bin/claude-sandbox.ps1"
}

@test "ps: the options the installer knows a directory from are the ones it has" {
    local agent
    for agent in claude codex; do
        [ "$(sed -n '/^param(/,/^)/p' "$REPO_ROOT/src/ps/$agent.ps1" | sed -n 's/^ *\[[a-z]*\]\$\([A-Za-z]*\),\{0,1\}$/\1/p' | sort | tr '\n' ' ')" \
            = "$(sed -n "/^\$script:OptionNames = /,/)\$/p" "$REPO_ROOT/src/ps/lib.ps1" | tr -c 'A-Za-z\n' '\n' | grep -v -e '^$' -e '^script$' -e '^OptionNames$' | sort | tr '\n' ' ')" ] \
            || fail_with "$agent.ps1's parameters are not the list in lib.ps1"
    done
}

@test "ps: v1.8.1's launcher, upgrading to this release with an option after --sandbox-upgrade, installs nothing into the project" {
    # The first hop is made by the old launcher and the new installer, which
    # is the only one of the two that can still be changed.
    run "$PWSH" -NoProfile -File "$REPO_ROOT/tests/fixtures/v1.8.1/claude.ps1" -NoPathEdit
    assert_success
    local old="$HOME/bin/claude-sandbox.ps1"
    # The one stand-in: the installer it fetches is this tree's, from a file.
    grep -q 'Invoke-RestMethod -Uri "\$RawBase/install/\$Agent.ps1"' "$old" || fail_with "v1.8.1's launcher does not fetch as this test thinks"
    sed 's|Invoke-RestMethod -Uri "\$RawBase/install/\$Agent.ps1"|Get-Content -Raw -LiteralPath $env:TEST_NEW_INSTALLER|' "$old" > "$old.new" && mv "$old.new" "$old"
    export TEST_NEW_INSTALLER="$REPO_ROOT/install/claude.ps1"
    mkdir -p "$TESTDIR/proj"
    cd "$TESTDIR/proj"
    local word
    for word in -Force --with-apptainer; do
        run "$PWSH" -NoProfile -File "$old" --sandbox-upgrade "$word"
        assert_status 64
        assert_output_contains "error: -Prefix was given \"$word\", which is an option and no directory."
        [ -z "$(ls -A "$TESTDIR/proj")" ] || fail_with "something was made in the project: $(find "$TESTDIR/proj")"
        grep -qxF "bin_dir=$HOME/bin" "$MANIFEST" || fail_with "the manifest was changed: $(grep bin_dir "$MANIFEST")"
    done
    # With nothing after it, the upgrade it is told to make goes where the
    # install is, and the name typed runs this release.
    run "$PWSH" -NoProfile -File "$old" --sandbox-upgrade
    assert_success
    grep -q "SandboxVersion = '$(tr -d ' \n' < "$REPO_ROOT/VERSION")'" "$HOME/bin/claude-sandbox.ps1" || fail_with "the launcher the name runs was not upgraded"
}

@test "ps: a directory the manifest remembers and that cannot be written now is not installed into: the usual one is, and said" {
    [ "$(id -u)" -ne 0 ] || skip "root writes everywhere"
    # The same manifest after a profile was copied to a new place and the old
    # one left where it was, read-only: it is a directory, and the plain
    # upgrade stopped at it.
    ps_install claude
    assert_success
    mkdir -p "$TESTDIR/was/bin" "$TESTDIR/was/claude-sandbox"
    sed -e "s|^bin_dir=.*|bin_dir=$TESTDIR/was/bin|" -e "s|^src_dir=.*|src_dir=$TESTDIR/was/claude-sandbox|" "$MANIFEST" > "$MANIFEST.new"
    mv "$MANIFEST.new" "$MANIFEST"
    rm -f "$LAUNCHER" "$DF"
    chmod 555 "$TESTDIR/was/bin" "$TESTDIR/was/claude-sandbox"
    ps_install claude
    chmod 755 "$TESTDIR/was/bin" "$TESTDIR/was/claude-sandbox"
    assert_success
    assert_output_contains "warning: the last install went to $TESTDIR/was/bin, which cannot be written to now: $HOME/bin is used"
    assert_output_contains "warning: the last install went to $TESTDIR/was/claude-sandbox, which cannot be written to now: $HOME/claude-sandbox is used"
    assert_file_exists "$LAUNCHER"
    assert_file_exists "$DF"
    [ -z "$(find "$TESTDIR/was" -type f)" ] || fail_with "something was written at the old place: $(find "$TESTDIR/was")"
    grep -qxF "bin_dir=$HOME/bin" "$MANIFEST" || fail_with "the manifest says: $(grep bin_dir "$MANIFEST")"
    # One that can be written is used, nothing is said, and asking left
    # nothing in it.
    mkdir -p "$TESTDIR/still/bin"
    sed "s|^bin_dir=.*|bin_dir=$TESTDIR/still/bin|" "$MANIFEST" > "$MANIFEST.new"
    mv "$MANIFEST.new" "$MANIFEST"
    ps_install claude -Check
    refute_output_contains 'cannot be written'
    [ -z "$(ls -A "$TESTDIR/still/bin")" ] || fail_with "asking whether the directory can be written left: $(ls -A "$TESTDIR/still/bin")"
}

# A docker that says, on its errors, an empty line and then the reason, as the
# real one does before "Run 'docker run --help'". $1: a pattern for the whole
# command line it answers so, as a case statement takes one (a space quoted);
# $2: the reason; $3: its exit status. Everything else goes to the stand-in.
ps_docker_blank_line() {
    mkdir -p "$TESTDIR/dbin"
    cat > "$TESTDIR/dbin/docker" <<EOF
#!/usr/bin/env bash
case "\$*" in
    $1) printf '\n%s\n' "$2" >&2; exit $3 ;;
esac
exec "$REPO_ROOT/tests/fixtures/fakebin/docker" "\$@"
EOF
    chmod 755 "$TESTDIR/dbin/docker"
    PATH="$TESTDIR/dbin:$PATH"
}

@test "ps launcher: a profile that cannot be deleted shows docker's reason, and no name of an exception" {
    # An empty line on a program's errors comes through as an error record
    # whose text, taken with "\$_", is the name of an exception.
    ps_profile_setup
    docker volume create claude-profile-work-testuser >/dev/null
    ps_docker_blank_line "'volume rm '*" 'Error response from daemon: remove claude-profile-work-testuser: volume is in use - [0123456789ab]' 1
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-delete-profile work --yes
    assert_failure
    assert_output_contains 'Error response from daemon: remove claude-profile-work-testuser: volume is in use'
    assert_output_contains 'could not delete claude-profile-work-testuser'
    refute_output_contains 'RemoteException'
}

@test "ps launcher: a shared store that cannot be prepared shows docker's reason, and no name of an exception" {
    ps_profile_setup
    ps_docker_blank_line "*'mkdir -p projects'*" 'mkdir: cannot create directory: Permission denied' 1
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-profile work
    assert_failure
    assert_output_contains 'mkdir: cannot create directory: Permission denied'
    assert_output_contains 'could not prepare the shared project store'
    refute_output_contains 'RemoteException'
}

@test "ps launcher: the listing of logins takes an empty line from the agent for an empty line, for Claude Code and for Codex" {
    ps_profile_setup
    ps_install codex
    ps_docker_blank_line "*'claude auth status'*|*'codex login status'*" 'Not logged in' 1
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-list-profiles
    assert_success
    assert_output_contains '                 not logged in'
    refute_output_contains 'RemoteException'
    run "$PWSH" -NoProfile -File "$HOME/bin/codex-sandbox.ps1" --sandbox-list-profiles
    assert_success
    assert_output_contains '                 not logged in'
    refute_output_contains 'RemoteException'
}

@test "ps launcher: --sandbox-upgrade takes -Name:Value as a window hands it over, and as it was typed" {
    # In a PowerShell window the launcher is given "-SrcDir:" and then the
    # value, as two words. The colon form was read only where the value was
    # still joined to it, and here "the value is not an option of the installer".
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    export SANDBOX_FAKE_INSTALLER="$REPO_ROOT/install/claude.ps1"
    run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --sandbox-upgrade -NoPathEdit -SrcDir:'$TESTDIR/src one' -Force"
    assert_success
    assert_file_exists "$TESTDIR/src one/Dockerfile"
    # Joined, as it arrives where the words are as typed.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -NoPathEdit "-SrcDir:$TESTDIR/src two"
    assert_success
    assert_file_exists "$TESTDIR/src two/Dockerfile"
    # A switch that is given a value: on, off, and neither.
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --sandbox-upgrade -Check:\$true"
    assert_output_contains 'Claude Code sandbox — status'
    refute_docker_ran 'docker build'
    # Off is off: nothing is reported, and an install is what runs.
    run "$PWSH" -NoProfile -Command "& '$LAUNCHER' --sandbox-upgrade -NoPathEdit -Check:\$false"
    assert_success
    refute_output_contains 'Claude Code sandbox — status'
    assert_output_contains 'Installing the Claude Code sandbox'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -NoPathEdit -Force:maybe
    assert_status 1
    assert_output_contains '--sandbox-upgrade: -Force is on or off, and "maybe" is neither'
    # And a name with its colon and nothing after it still needs its value.
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-upgrade -NoPathEdit -Prefix:
    assert_status 1
    assert_output_contains '--sandbox-upgrade: -Prefix needs a value'
}

# --- the shim, and the byte cmd.exe reads on from ------------------------------

# The byte at which a line begins that reads `exit /b %ERRORLEVEL%`, with the
# line that starts pwsh directly before it. See the end of the shim itself.
shim_ends_the_run_at() {
    local file=$1 at=$2 got before
    got=$(dd if="$file" bs=1 skip="$at" count=21 2>/dev/null)
    [ "$got" = 'exit /b %ERRORLEVEL%' ] \
        || fail_with "$file: byte $at does not begin the line that ends the run, but: $(printf '%s' "$got" | od -c | head -2)"
    before=$(head -c "$at" "$file" | tail -n 1)
    case "$before" in
        'pwsh -NoProfile -ExecutionPolicy Bypass -File "%SANDBOX_PS1%" %*') ;;
        *) fail_with "$file: the line before byte $at does not start pwsh: $before" ;;
    esac
    [ "$(head -c "$at" "$file" | tail -c 1 | od -An -c | tr -d ' ')" = '\n' ] \
        || fail_with "$file: byte $at is not the beginning of a line"
}

@test "ps: the installed shim ends a run at the byte where every earlier release's cmd.exe reads on" {
    # cmd.exe reads a batch file by position and opens it again after each
    # command. An upgrade replaces the shim under a cmd.exe that is in the
    # middle of the old one, which then reads on in the new file from where
    # it had got to: byte 392 for Claude and 390 for Codex, in every release
    # from v1.5.0 to v1.8.1. What it finds there has to end the run.
    ps_install claude
    assert_success
    ps_install codex
    assert_success
    shim_ends_the_run_at "$HOME/bin/claude-sandbox.cmd" 392
    shim_ends_the_run_at "$HOME/bin/codex-sandbox.cmd" 390
    # And v1.8.1's own shim reads on from exactly there: installed from the
    # release, its block ends at that byte.
    local agent at
    for agent in claude codex; do
        at=392; [ "$agent" = claude ] || at=390
        mkdir -p "$TESTDIR/old-$agent"
        SANDBOX_FAKE_HOME="$TESTDIR/old-$agent" SANDBOX_STATE_DIR="$TESTDIR/old-$agent/state" \
            run "$PWSH" -NoProfile -File "$REPO_ROOT/tests/fixtures/v1.8.1/$agent.ps1" -NoPathEdit
        assert_success
        [ "$(head -c "$at" "$TESTDIR/old-$agent/bin/$agent-sandbox.cmd" | tail -n 1)" = ')' ] \
            || fail_with "v1.8.1's $agent shim does not end its block at byte $at: the test proves nothing"
        [ "$(dd if="$TESTDIR/old-$agent/bin/$agent-sandbox.cmd" bs=1 skip="$at" 2>/dev/null)" = 'exit /b %ERRORLEVEL%' ] \
            || fail_with "v1.8.1's $agent shim has something else after its block"
    done
}

# --- a path inside a project that was entered through a link -------------------

@test "ps launcher: --sandbox-ro on a path inside a project entered through a link pins it where the project is" {
    # The project is mounted under the name it was entered by, and a path
    # given to --sandbox-ro has its links followed. Mounted under its own
    # name, ./sub from such a project pinned a directory the session never
    # looks in, and the project's sub stayed writable, with nothing said.
    # v1.8.1 mounted it where the project is.
    mkdir -p "$TESTDIR/old"
    SANDBOX_FAKE_HOME="$TESTDIR/old" SANDBOX_STATE_DIR="$TESTDIR/old/state" \
        run "$PWSH" -NoProfile -File "$REPO_ROOT/tests/fixtures/v1.8.1/claude.ps1" -NoPathEdit
    assert_success
    ps_install claude
    assert_success
    mkdir -p "$TESTDIR/real/proj/sub" "$TESTDIR/real/proj/out"
    ln -s "$TESTDIR/real/proj" "$TESTDIR/j"
    local real j; real=$(cd "$TESTDIR/real/proj" && pwd -P); j="$(cd "$TESTDIR" && pwd -P)/j"
    # v1.8.1, for what it pinned.
    : > "$FAKE_DOCKER_ARGV"
    SANDBOX_FAKE_HOME="$TESTDIR/old" SANDBOX_STATE_DIR="$TESTDIR/old/state" \
        run "$PWSH" -NoProfile -Command "Set-Location -LiteralPath '$j'; & '$TESTDIR/old/bin/claude-sandbox.ps1' --sandbox-ro ./sub; exit \$LASTEXITCODE"
    assert_success
    grep -qxF -- "$j:$j" "$FAKE_DOCKER_ARGV" || fail_with "v1.8.1 did not mount the project under the name it was entered by: $(grep ':/' "$FAKE_DOCKER_ARGV")"
    grep -qE -- ":$j/sub:ro\$" "$FAKE_DOCKER_ARGV" || fail_with "v1.8.1 did not pin sub where the project is; the test proves nothing: $(grep ':/' "$FAKE_DOCKER_ARGV")"
    # This tree: the same place, and the directory itself as the source.
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "Set-Location -LiteralPath '$j'; & '$LAUNCHER' --sandbox-ro ./sub --sandbox-rw ./out; exit \$LASTEXITCODE"
    assert_success
    grep -qxF -- "$j:$j" "$FAKE_DOCKER_ARGV" || fail_with "the project's mount: $(grep ':/' "$FAKE_DOCKER_ARGV")"
    grep -qxF -- "$real/sub:$j/sub:ro" "$FAKE_DOCKER_ARGV" || fail_with "the read-only mount: $(grep ':/' "$FAKE_DOCKER_ARGV")"
    grep -qxF -- "$real/out:$j/out" "$FAKE_DOCKER_ARGV" || fail_with "the read-write mount: $(grep ':/' "$FAKE_DOCKER_ARGV")"
    ps_argv_lacks ":$real/sub"
    assert_output_contains "sandbox: read-only: $real/sub"
    # Doctor says what a launch does.
    run "$PWSH" -NoProfile -Command "Set-Location -LiteralPath '$j'; & '$LAUNCHER' --sandbox-ro ./sub --sandbox-doctor"
    assert_output_contains "read-only mount     $real/sub -> $j/sub"
    # A path that is not in the project is mounted under its own name, as
    # before, and so is one in a project that was entered by its own name.
    mkdir -p "$TESTDIR/elsewhere"
    local other; other=$(cd "$TESTDIR/elsewhere" && pwd -P)
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "Set-Location -LiteralPath '$j'; & '$LAUNCHER' --sandbox-ro '$other'; exit \$LASTEXITCODE"
    assert_success
    grep -qxF -- "$other:$other:ro" "$FAKE_DOCKER_ARGV" || fail_with "a path outside the project: $(grep ':/' "$FAKE_DOCKER_ARGV")"
    : > "$FAKE_DOCKER_ARGV"
    run "$PWSH" -NoProfile -Command "Set-Location -LiteralPath '$real'; & '$LAUNCHER' --sandbox-ro ./sub; exit \$LASTEXITCODE"
    assert_success
    grep -qxF -- "$real/sub:$real/sub:ro" "$FAKE_DOCKER_ARGV" || fail_with "in a project entered by its own name: $(grep ':/' "$FAKE_DOCKER_ARGV")"
    # The project itself, by its other name, is still the project.
    run "$PWSH" -NoProfile -Command "Set-Location -LiteralPath '$j'; & '$LAUNCHER' --sandbox-rw '$real'; exit \$LASTEXITCODE"
    assert_status 1
    assert_output_contains 'is the project, which is already mounted writable'
}

# --- an installer that arrived short -------------------------------------------

@test "ps: no cut of the installer's last line runs anything" {
    # The last line is Invoke-Installer. Cut three bytes short it was the
    # name of the function that does the install, which then ran without the
    # check of the PowerShell it was running under.
    local agent size n
    for agent in claude codex; do
        size=$(wc -c < "$REPO_ROOT/install/$agent.ps1" | tr -d ' ')
        [ "$(tail -n 1 "$REPO_ROOT/install/$agent.ps1")" = 'Invoke-Installer' ] \
            || fail_with "the last line of $agent.ps1 is not what this test cuts: $(tail -n 1 "$REPO_ROOT/install/$agent.ps1")"
        # From the line's last letter gone to the whole line gone. (One byte
        # short is the line without its newline, which is the whole installer.)
        for n in 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do
            head -c $((size - n)) "$REPO_ROOT/install/$agent.ps1" > "$TESTDIR/cut.ps1"
            : > "$FAKE_DOCKER_LOG"
            run "$PWSH" -NoProfile -File "$TESTDIR/cut.ps1" -NoPathEdit
            [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "$agent.ps1 cut $n bytes short ran docker: $(cat "$FAKE_DOCKER_LOG")"
            [ ! -e "$HOME/bin" ] && [ ! -e "$HOME/state" ] && [ ! -e "$HOME/$agent-sandbox" ] && [ ! -e "$SANDBOX_FAKE_USERPATH_FILE" ] \
                || fail_with "$agent.ps1 cut $n bytes short wrote something: $(ls -A "$HOME")"
        done
        # And as it is documented to be run, through iex, at the cut that ran.
        head -c $((size - 3)) "$REPO_ROOT/install/$agent.ps1" > "$TESTDIR/cut.ps1"
        run "$PWSH" -NoProfile -Command "iex (Get-Content -Raw -LiteralPath '$TESTDIR/cut.ps1')"
        [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "$agent.ps1 cut 3 bytes short, through iex, ran docker: $(cat "$FAKE_DOCKER_LOG")"
        [ ! -e "$HOME/bin" ] && [ ! -e "$HOME/state" ] || fail_with "$agent.ps1 cut 3 bytes short, through iex, wrote something: $(ls -A "$HOME")"
    done
}

# --- an install that v1.8.1 recorded by a relative name, removed ---------------

@test "ps: -Uninstall of an install recorded by a relative name removes nothing from the usual places either" {
    # Nothing of that install is in them: a launcher, a shim and a Dockerfile
    # there are somebody's own. The bash installer leaves them too.
    ps_install codex
    assert_success
    local m="$HOME/state/codex.manifest"
    sed -e 's|^bin_dir=.*|bin_dir=tools|' -e 's|^src_dir=.*|src_dir=src|' "$m" > "$m.new" && mv "$m.new" "$m"
    printf 'mine\n' > "$HOME/bin/codex-sandbox.ps1"
    printf 'mine\n' > "$HOME/bin/codex-sandbox.cmd"
    printf 'FROM mine\n' > "$HOME/codex-sandbox/Dockerfile"
    printf 'mine = true\n' > "$HOME/codex-sandbox/config.toml"
    : > "$FAKE_DOCKER_LOG"
    ps_install codex -Uninstall
    assert_success
    assert_output_contains 'warning: the last install recorded tools, a relative name'
    [ "$(cat "$HOME/bin/codex-sandbox.ps1")" = mine ] || fail_with "a launcher that is not that install's was removed"
    [ "$(cat "$HOME/bin/codex-sandbox.cmd")" = mine ] || fail_with "a shim that is not that install's was removed"
    [ "$(cat "$HOME/codex-sandbox/Dockerfile")" = 'FROM mine' ] || fail_with "a Dockerfile that is not that install's was removed"
    [ "$(cat "$HOME/codex-sandbox/config.toml")" = 'mine = true' ] || fail_with "a config.toml that is not that install's was removed"
    # The image and the manifest go as always.
    assert_docker_ran 'image rm codex-sandbox-testuser'
    assert_file_missing "$m"
    # With the directories named, they are the ones meant, relative or not.
    ps_install codex
    assert_success
    sed -e 's|^bin_dir=.*|bin_dir=tools|' -e 's|^src_dir=.*|src_dir=src|' "$m" > "$m.new" && mv "$m.new" "$m"
    ps_install codex -Uninstall -Prefix "$HOME/bin" -SrcDir "$HOME/codex-sandbox"
    assert_success
    refute_output_contains 'relative name'
    assert_file_missing "$HOME/bin/codex-sandbox.ps1"
    assert_file_missing "$HOME/codex-sandbox/Dockerfile"
}

# --- lines of the launcher that nothing held -----------------------------------

@test "ps launcher: --sandbox-ro on a drive that is not there says the path does not exist" {
    # PowerShell throws for a path on a drive it does not know, where for any
    # other path that is not there it only says no.
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'Q:\data'
    assert_status 1
    assert_output_contains 'sandbox: --sandbox-ro: Q:\data does not exist'
    refute_output_contains 'Cannot find drive'
    refute_output_contains 'DriveNotFound'
    refute_docker_ran 'docker run'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-ro 'Q:\data' --sandbox-doctor
    assert_output_contains 'Q:\data REFUSED — does not exist'
}

@test "ps launcher: what the caller handed git on its own account still reaches the helper" {
    # GIT_CONFIG_PARAMETERS is where git keeps a caller's `-c key=value`, and
    # where the launcher hands the user's own credential settings over. The
    # caller's go first, and stay: a helper may read one of them.
    ps_real_git
    git config --global credential.helper "!f(){ echo username=\$(git config --get sandbox.who); echo password=pw; }; f"
    GIT_CONFIG_PARAMETERS="'sandbox.who=ada'" run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-git
    assert_success
    container_env_has "SANDBOX_GIT_USER=ada"
    container_env_has "SANDBOX_GIT_TOKEN=pw"
}

# --- a session without a terminal, and in the home directory ------------------

@test "ps: docker is asked for a terminal only where there is one on both sides" {
    ps_install claude
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    local case want got
    for case in '0 1|run -it --rm' '|run -i --rm' '1|run -i --rm' '0|run --rm --init'; do
        want=${case#*|}
        : > "$FAKE_DOCKER_LOG"
        SANDBOX_FAKE_TERMINALS=${case%%|*} run "$PWSH" -NoProfile -File "$LAUNCHER" -p hello
        assert_success
        got=$(grep -- '--init' "$FAKE_DOCKER_LOG")
        case "$got" in "docker $want"*) ;; *) fail_with "with terminals at \"${case%%|*}\": $got" ;; esac
    done
    # And with the question asked of the process itself.
    unset SANDBOX_FAKE_TERMINALS
    : > "$FAKE_DOCKER_LOG"
    run "$PWSH" -NoProfile -File "$LAUNCHER" -p hello < /dev/null
    assert_success
    assert_docker_ran 'docker run -i --rm --init'
}

@test "ps: a session is not started in the home directory, nor above it, but where it is asked for" {
    ps_install claude
    : > "$FAKE_DOCKER_LOG"
    cd "$HOME"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_failure
    assert_output_contains 'is your home directory, and the agent would get everything in it'
    cd "$TESTDIR"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_failure
    assert_output_contains 'contains your home directory'
    refute_docker_ran 'docker run'
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_output_contains 'project mount       REFUSED'
    cd "$HOME"
    SANDBOX_ALLOW_HOME=0 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_failure
    SANDBOX_ALLOW_HOME=1 run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
    mkdir -p "$HOME/code"; cd "$HOME/code"
    run "$PWSH" -NoProfile -File "$LAUNCHER"
    assert_success
}

@test "ps: -Force keeps a copy of Codex's settings, beside the Dockerfile and in the login" {
    local cfg="$HOME/codex-sandbox/config.toml"
    ps_install codex
    printf 'approval_policy = "on-request"\n' > "$cfg"
    FAKE_DOCKER_CONFIG_EDITED=1 ps_install codex -Force
    assert_success
    assert_output_contains 'your version is saved as config.toml.bak.'
    grep -qx 'approval_policy = "on-request"' "$cfg".bak.* || fail_with "no copy of the edited settings"
    assert_output_contains 'the settings in codex-config-testuser were modified'
    : > "$FAKE_DOCKER_LOG"
    FAKE_DOCKER_CONFIG_KEEP_RC=1 ps_install codex -Force
    assert_output_contains 'so they are left as they are'
    refute_docker_ran ' cp /src/config.toml /cfg/config.toml'
}

# --- a newer system for the image ------------------------------------------------

@test "ps: the image's system is fetched again when it is older than 30 days, and always with -Force" {
    local f="$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    ps_install claude
    assert_success
    assert_docker_ran 'docker build --pull --label'
    aged() { sed "s/^sandbox.base_fetched=.*/sandbox.base_fetched=$(($(date +%s) - $1 * 86400 - 60))/" "$f" > "$TESTDIR/l" && mv "$TESTDIR/l" "$f"; }
    aged 30
    : > "$FAKE_DOCKER_LOG"
    ps_install claude
    assert_output_contains 'is up to date'
    refute_docker_ran 'docker build'
    aged 31
    FAKE_DOCKER_BUILD_RC=1 ps_install claude
    assert_success
    assert_output_contains 'the one you have is kept'
    : > "$FAKE_DOCKER_LOG"
    ps_install claude -Check
    assert_output_contains 'image system        fetched 31 days ago (an update fetches it again)'
    ps_install claude
    assert_success
    assert_output_contains 'for a newer system (the one in it: fetched 31 days ago)'
    assert_docker_ran 'docker build --pull --label'
    assert_docker_ran 'docker image rm sha256:1'
    : > "$FAKE_DOCKER_LOG"
    ps_install claude -Force
    assert_docker_ran 'docker build --pull --no-cache --label'
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    run "$PWSH" -NoProfile -File "$LAUNCHER" --sandbox-doctor
    assert_output_contains 'image system        fetched today'
}
