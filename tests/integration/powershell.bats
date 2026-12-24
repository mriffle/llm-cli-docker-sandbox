#!/usr/bin/env bats
# The generated PowerShell installers and launchers, driven under pwsh with
# the same fake docker the shell suite uses. Runs on Linux and on Windows.

load '../helper'

setup() {
    common_setup
    if [ -x "$REPO_ROOT/.bin/pwsh" ]; then PWSH="$REPO_ROOT/.bin/pwsh"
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
}

# For the log of a machine where the test below fails and this one does not:
# the same questions, asked by this shell and by pwsh, with every byte shown.
what_git_told_pwsh() {
    {
        git --version
        printf 'shell: pwd %s, PWD %s\n' "$(pwd -P)" "$PWD"
        git config --show-scope -z --get-regexp '^credential\.' | od -c | head -20
        # shellcheck disable=SC2016  # pwsh's variables
        "$PWSH" -NoProfile -Command '
            "pwsh $($PSVersionTable.PSVersion): location $((Get-Location).ProviderPath), git $((Get-Command git).Source)"
            foreach ($a in @(@("config"), @("-C", ".", "config"))) {
                $r = @(& git @a --show-scope -z --get-regexp "^credential\." 2>&1)
                "git $a : exit $LASTEXITCODE, $($r.Count) lines"
                foreach ($l in $r) { "  [" + (("$l".ToCharArray() | ForEach-Object { if ([int]$_ -lt 32) { "<$([int]$_)>" } else { $_ } }) -join "") + "]" }
            }
            "git dir: $(& git rev-parse --absolute-git-dir 2>&1)"
            $env:GIT_CONFIG_PARAMETERS = "'\''credential.helper='\'' '\''credential.helper=!f(){ echo username=u; echo password=handed; }; f'\''"
            $o = @("protocol=https`nhost=example.invalid`n`n" | & git -C / credential fill 2>&1)
            "handed over: exit $LASTEXITCODE, $o"'
    } >&2 2>&1 || true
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
    grep -qxF "SANDBOX_GIT_TOKEN=work" "$FAKE_DOCKER_ENV" || what_git_told_pwsh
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
    refute_output_contains 's3cret'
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
