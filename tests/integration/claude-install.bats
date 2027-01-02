#!/usr/bin/env bats
# The built Claude installer, exercised end to end against a fake docker.

load '../helper'

setup() { common_setup; }
teardown() { common_teardown; }

DF() { printf '%s/claude-sandbox/Dockerfile' "$HOME"; }
LAUNCHER() { printf '%s/.local/bin/claude-sandbox' "$HOME"; }
MANIFEST() { printf '%s/.local/share/agent-sandbox/claude.manifest' "$HOME"; }

# --- a clean install -------------------------------------------------------

@test "fresh install writes the Dockerfile, launcher and manifest" {
    run_install claude
    assert_success
    assert_file_exists "$(DF)"
    assert_file_mode 644 "$(DF)"
    assert_executable "$(LAUNCHER)"
    assert_file_mode 755 "$(LAUNCHER)"
    assert_file_exists "$(MANIFEST)"
    assert_file_contains "$(DF)" 'FROM node:24-slim'
    assert_file_contains "$(LAUNCHER)" 'claude-sandbox — run Claude Code sandboxed'
}

@test "fresh install builds the image with the host UID and the freshness labels" {
    run_install claude
    assert_success
    assert_docker_ran '--build-arg UID=4242'
    assert_docker_ran '--build-arg GID=4343'
    assert_docker_ran '--label sandbox.agent_uid=4242'
    assert_docker_ran '-t claude-sandbox-testuser'
    assert_docker_ran 'sandbox.dockerfile_sha='
    assert_docker_ran 'sandbox.installer_version='
}

@test "fresh install creates both named volumes, namespaced per user" {
    run_install claude
    assert_success
    assert_docker_ran 'volume create claude-config-testuser'
    assert_docker_ran 'volume create claude-local-testuser'
}

@test "fresh install records hashes that match what is on disk" {
    run_install claude
    assert_success
    grep -q "dockerfile_sha=$(file_sha "$(DF)")" "$(MANIFEST)"
    grep -q "launcher_sha=$(file_sha "$(LAUNCHER)")" "$(MANIFEST)"
    grep -q "image_uid=4242" "$(MANIFEST)"
}

@test "fresh install adds the bin directory to PATH exactly once" {
    run_install claude
    assert_success
    assert_file_contains "$HOME/.bashrc" 'export PATH="$HOME/.local/bin:$PATH"'
    [ "$(grep -c 'agent-sandbox installer' "$HOME/.bashrc")" -eq 1 ]
}

# What the user does next has to work without opening a new terminal — the
# installer cannot change its parent shell's PATH, so it has to say how.
@test "a fresh install says how to make the launcher runnable right now" {
    PATH=$(path_excluding "$HOME/.local/bin")
    run_install claude
    assert_success
    assert_output_contains 'Make claude-sandbox runnable in this terminal'
    assert_output_contains 'export PATH="$HOME/.local/bin:$PATH"'
}

# Nothing but the PATH command may reach stdout — every diagnostic, the docker
# build stream included, belongs on stderr. This is what makes the eval form
# below safe rather than a mouthful of shell being handed to the caller.
@test "stdout carries the PATH command and nothing else" {
    PATH=$(path_excluding "$HOME/.local/bin")
    local out
    out=$(bash "$(installer claude)" 2>/dev/null)
    [ "$out" = 'export PATH="$HOME/.local/bin:$PATH"' ] \
        || fail_with "unexpected stdout: [$out]"
}

@test "eval-ing the installer makes the launcher runnable in the same shell" {
    PATH=$(path_excluding "$HOME/.local/bin")
    eval "$(bash "$(installer claude)" 2>/dev/null)"
    run command -v claude-sandbox
    assert_success
    [ "$output" = "$HOME/.local/bin/claude-sandbox" ] \
        || fail_with "expected the installed launcher, got: $output"
}

@test "an already-current PATH means nothing on stdout to eval" {
    run_install claude
    assert_success
    local out
    out=$(PATH="$HOME/.local/bin:$PATH" bash "$(installer claude)" 2>/dev/null)
    [ -z "$out" ] || fail_with "expected empty stdout, got: [$out]"
}

# ~/.bashrc is not read by a login shell — which is what a fresh Terminal
# window on macOS and every ssh session into a shared box gives you.
@test "a login shell that never reads .bashrc still finds the launcher" {
    PATH=$(path_excluding "$HOME/.local/bin")
    printf '# my bash_profile\n' > "$HOME/.bash_profile"
    run_install claude
    assert_success
    run env -i HOME="$HOME" PATH="$PATH" bash -lc 'command -v claude-sandbox'
    assert_success
    assert_output_contains "$HOME/.local/bin/claude-sandbox"
}

@test "fresh install prints the login and bypass-dialog next steps" {
    run_install claude
    assert_output_contains 'Log in once'
    assert_output_contains '--dangerously-skip-permissions'
    assert_output_contains '--sandbox-tmux'
}

# --- idempotence -----------------------------------------------------------

@test "re-running changes nothing and does not rebuild" {
    run_install claude
    assert_success
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    assert_success
    assert_output_contains 'is already current'
    assert_output_contains 'is up to date'
    refute_docker_ran 'docker build'
}

@test "re-running does not append a second PATH block" {
    run_install claude
    run_install claude
    run_install claude
    [ "$(grep -c 'agent-sandbox installer' "$HOME/.bashrc")" -eq 1 ]
}

@test "re-running leaves the volumes alone" {
    run_install claude
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    refute_docker_ran 'volume rm'
}

@test "--force rebuilds even when everything is current" {
    run_install claude
    : > "$FAKE_DOCKER_LOG"
    run_install claude --force
    assert_success
    assert_docker_ran 'docker build'
}

# --- upgrade ---------------------------------------------------------------

# A newer release, simulated the way one actually arrives: a new installer
# whose embedded Dockerfile differs.
make_v2_installer() {
    sed -e 's/^INSTALLER_VERSION="[^"]*"/INSTALLER_VERSION="9.9.9"/' \
        -e 's/    jq ripgrep procps/    jq ripgrep procps fd-find/' \
        "$REPO_ROOT/install/claude.sh" > "$TESTDIR/claude-v2.sh"
    grep -q 'fd-find' "$TESTDIR/claude-v2.sh" || fail_with "v2 fixture did not change the Dockerfile"
}

@test "upgrade rewrites the Dockerfile and rebuilds the image" {
    run_install claude
    assert_success
    make_v2_installer
    : > "$FAKE_DOCKER_LOG"
    run bash "$TESTDIR/claude-v2.sh"
    assert_success
    assert_output_contains 'upgrading from v'
    assert_output_contains 'the Dockerfile changed'
    assert_file_contains "$(DF)" 'fd-find'
    assert_docker_ran 'docker build'
    grep -q 'installer_version=9.9.9' "$(MANIFEST)"
}

@test "upgrade updates the launcher when only the launcher changed" {
    run_install claude
    sed -e 's/^INSTALLER_VERSION="[^"]*"/INSTALLER_VERSION="9.9.9"/' \
        -e 's/^SANDBOX_VERSION="[^"]*"/SANDBOX_VERSION="9.9.9"/' \
        "$REPO_ROOT/install/claude.sh" > "$TESTDIR/v2.sh"
    : > "$FAKE_DOCKER_LOG"
    run bash "$TESTDIR/v2.sh"
    assert_success
    assert_file_contains "$(LAUNCHER)" 'SANDBOX_VERSION="9.9.9"'
    refute_docker_ran 'docker build'
}

@test "upgrade never deletes the volumes that hold your login" {
    run_install claude
    make_v2_installer
    : > "$FAKE_DOCKER_LOG"
    run bash "$TESTDIR/claude-v2.sh"
    assert_success
    refute_docker_ran 'volume rm'
}

@test "a hand-edited Dockerfile is backed up, never silently discarded" {
    run_install claude
    printf 'FROM my-own-base\n# my careful edits\n' > "$(DF)"
    make_v2_installer
    run bash "$TESTDIR/claude-v2.sh"
    assert_success
    assert_output_contains 'was modified locally'
    assert_file_contains "$(DF)" 'fd-find'
    [ "$(cat "$HOME"/claude-sandbox/Dockerfile.bak.*)" = "$(printf 'FROM my-own-base\n# my careful edits')" ]
}

# --- the repo's own historical footguns ------------------------------------

@test "a volume owned by the wrong UID is repaired in place" {
    FAKE_DOCKER_NEW_VOL_UID=1001 run_install claude
    assert_success
    assert_output_contains 'owned by UID 1001'
    assert_output_contains 'chowned'
    [ "$(cat "$FAKE_DOCKER_STATE/volumes/claude-config-testuser.owner")" = 4242 ]
    [ "$(cat "$FAKE_DOCKER_STATE/volumes/claude-local-testuser.owner")" = 4242 ]
}

@test "an image whose agent UID does not match the host is rebuilt" {
    run_install claude
    printf 'sandbox.dockerfile_sha=%s\nsandbox.agent_uid=1001\n' \
        "$(file_sha "$(DF)")" \
        > "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    assert_success
    assert_output_contains 'does not match yours'
    assert_docker_ran 'docker build'
}

# --- Apptainer in the image (opt-in) ----------------------------------------
# About 200 MB that most sessions never use, so it is built in only on request
# — and the request has to outlive the run that made it, because upgrading is
# re-running the installer with no flags at all.

@test "a plain install builds no Apptainer into the image" {
    run_install claude
    assert_success
    refute_docker_ran 'WITH_APPTAINER'
    refute_docker_ran 'sandbox.apptainer'
    assert_file_contains "$(MANIFEST)" 'apptainer='
    refute_file_contains "$(MANIFEST)" 'apptainer=1'
}

@test "--with-apptainer builds it in, labels the image, and records the choice" {
    run_install claude --with-apptainer
    assert_success
    assert_docker_ran '--build-arg WITH_APPTAINER=1'
    assert_docker_ran '--label sandbox.apptainer=1'
    assert_file_contains "$(MANIFEST)" 'apptainer=1'
}

@test "--with-apptainer on an existing install rebuilds, and says why" {
    run_install claude
    : > "$FAKE_DOCKER_LOG"
    run_install claude --with-apptainer
    assert_success
    assert_output_contains 'adding Apptainer'
    assert_docker_ran '--build-arg WITH_APPTAINER=1'
}

@test "re-running with no flags keeps Apptainer, and rebuilds nothing" {
    run_install claude --with-apptainer
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    assert_success
    assert_output_contains 'is up to date'
    refute_docker_ran 'docker build'
    assert_file_contains "$(MANIFEST)" 'apptainer=1'
}

@test "a forced rebuild with no flags still builds Apptainer in" {
    run_install claude --with-apptainer
    : > "$FAKE_DOCKER_LOG"
    run_install claude --force
    assert_success
    assert_docker_ran '--build-arg WITH_APPTAINER=1'
    assert_docker_ran '--label sandbox.apptainer=1'
}

@test "--without-apptainer takes it back out, and that is remembered too" {
    run_install claude --with-apptainer
    : > "$FAKE_DOCKER_LOG"
    run_install claude --without-apptainer
    assert_success
    assert_output_contains 'removing Apptainer'
    assert_docker_ran 'docker build'
    refute_docker_ran 'WITH_APPTAINER'
    refute_file_contains "$(MANIFEST)" 'apptainer=1'
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    assert_success
    refute_docker_ran 'docker build'
}

@test "--check says whether Apptainer is in the image" {
    run_install claude
    PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    assert_output_contains 'Apptainer           not in the image (--with-apptainer adds it)'
    run_install claude --with-apptainer
    # Still healthy: the image carrying Apptainer is the image that was asked for.
    PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    assert_output_contains 'image               current'
    assert_output_contains 'Apptainer           in the image'
}

@test "--help documents the Apptainer options" {
    run_install claude --help
    assert_output_contains '--with-apptainer'
    assert_output_contains '--without-apptainer'
}

# --- preflight failures ----------------------------------------------------

@test "docker missing on Debian gives apt instructions and exit 10" {
    SANDBOX_FAKE_UNAME_S=Linux \
      SANDBOX_OS_RELEASE="$REPO_ROOT/tests/fixtures/osrelease/ubuntu" \
      PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'Docker is not installed'
    assert_output_contains 'apt-get install -y docker.io'
    assert_output_contains 'usermod -aG docker'
    # It was recommended here, and no session there can change a project.
    refute_output_contains 'rootless'
}

@test "docker missing on Fedora gives dnf instructions" {
    SANDBOX_FAKE_UNAME_S=Linux \
      SANDBOX_OS_RELEASE="$REPO_ROOT/tests/fixtures/osrelease/fedora" \
      PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'dnf install -y docker'
}

@test "docker missing on Arch gives pacman instructions" {
    SANDBOX_FAKE_UNAME_S=Linux \
      SANDBOX_OS_RELEASE="$REPO_ROOT/tests/fixtures/osrelease/arch" \
      PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'pacman -S --needed docker'
}

@test "docker missing on an unknown distro falls back to the generic guide" {
    SANDBOX_FAKE_UNAME_S=Linux \
      SANDBOX_OS_RELEASE="$REPO_ROOT/tests/fixtures/osrelease/weirdos" \
      PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'docs.docker.com/engine/install'
}

@test "docker missing inside WSL points at Docker Desktop integration" {
    printf 'Linux version 5.15-microsoft-standard-WSL2\n' > "$TESTDIR/pv"
    SANDBOX_PROC_VERSION="$TESTDIR/pv" PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'WSL integration'
    assert_output_contains 'WINDOWS.md'
}

@test "docker missing on macOS points at Docker Desktop, colima and OrbStack" {
    SANDBOX_FAKE_UNAME_S=Darwin PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'brew install --cask docker'
    assert_output_contains 'colima'
}

@test "a stopped daemon is distinguished from a missing docker" {
    # systemctl advice is Linux-only; on Darwin the installer says "start
    # Docker Desktop" instead, which the macOS-specific test below covers.
    SANDBOX_FAKE_UNAME_S=Linux FAKE_DOCKER_INFO_RC=1 run_install claude
    assert_status 11
    assert_output_contains 'daemon is not running'
    assert_output_contains 'systemctl start docker'
}

@test "a permission-denied socket gives docker-group instructions" {
    FAKE_DOCKER_INFO_RC=1 \
    FAKE_DOCKER_INFO_OUT='Got permission denied while trying to connect to the Docker daemon socket' \
      run_install claude
    assert_status 11
    assert_output_contains 'cannot talk to the daemon'
    assert_output_contains 'newgrp docker'
}

@test "Docker Desktop without WSL integration is named exactly" {
    FAKE_DOCKER_INFO_RC=1 \
    FAKE_DOCKER_INFO_OUT="The command 'docker' could not be found in this WSL 2 distro." \
      run_install claude
    assert_status 11
    assert_output_contains 'not exposed to this WSL distro'
    assert_output_contains 'Apply & Restart'
}

@test "an unsupported platform refuses with the PowerShell pointer" {
    SANDBOX_FAKE_UNAME_S=SunOS run_install claude
    assert_status 78
    assert_output_contains 'Unsupported platform'
    assert_output_contains 'install/claude.ps1'
}

@test "running as root is refused with an explanation" {
    SANDBOX_FAKE_EUID=0 run_install claude
    assert_status 77
    assert_output_contains 'Refusing to run as root'
    assert_output_contains '--allow-root'
}

@test "--allow-root overrides the root refusal" {
    SANDBOX_FAKE_EUID=0 run_install claude --allow-root
    assert_success
}

@test "an unknown flag exits 64 without touching anything" {
    run_install claude --frobnicate
    assert_status 64
    assert_output_contains 'unknown option'
    assert_file_missing "$(DF)"
}

# --- build failure ---------------------------------------------------------

@test "a failed build exits non-zero, shows the log tail, and records no install" {
    FAKE_DOCKER_BUILD_RC=3 FAKE_DOCKER_BUILD_OUT='E: Unable to fetch some archives' \
      run_install claude
    assert_failure
    assert_output_contains 'docker build failed'
    assert_output_contains 'Unable to fetch some archives'
    assert_file_missing "$(MANIFEST)"
}

@test "a failed build still leaves the files it wrote, so a retry is cheap" {
    FAKE_DOCKER_BUILD_RC=3 run_install claude
    assert_file_exists "$(DF)"
    FAKE_DOCKER_BUILD_RC=0 run_install claude
    assert_success
    assert_file_exists "$(MANIFEST)"
}

# --- --check ---------------------------------------------------------------

@test "--check on a clean machine reports not installed and exits 1" {
    run_install claude --check
    assert_status 1
    assert_output_contains 'not installed'
    assert_file_missing "$(DF)"
}

@test "--check after a good install reports everything current and exits 0" {
    run_install claude
    PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    assert_output_contains 'Dockerfile          current'
    assert_output_contains 'launcher            current'
    assert_output_contains 'image               current'
}

@test "--check notices a locally modified Dockerfile" {
    run_install claude
    printf 'FROM something-else\n' > "$(DF)"
    run_install claude --check
    assert_failure
    assert_output_contains 'locally modified'
}

@test "--check notices a missing image" {
    run_install claude
    rm -f "$FAKE_DOCKER_STATE/images/claude-sandbox-testuser.labels"
    run_install claude --check
    assert_failure
    assert_output_contains 'image               missing'
}

@test "--check reports an available upgrade" {
    run_install claude
    SANDBOX_NO_UPDATE_CHECK= FAKE_UPSTREAM_VERSION=99.0.0 run_install claude --check
    assert_failure
    assert_output_contains 'v99.0.0 available'
}

# --- uninstall -------------------------------------------------------------

@test "--uninstall removes the files and image but keeps the volumes" {
    run_install claude
    run_install claude --uninstall
    assert_success
    assert_file_missing "$(DF)"
    assert_file_missing "$(LAUNCHER)"
    assert_file_missing "$(MANIFEST)"
    assert_docker_ran 'image rm claude-sandbox-testuser'
    refute_docker_ran 'volume rm'
    assert_output_contains 'volumes kept'
    [ -f "$FAKE_DOCKER_STATE/volumes/claude-config-testuser.owner" ]
}

@test "--uninstall --purge --yes deletes the volumes too" {
    run_install claude
    run_install claude --uninstall --purge --yes
    assert_success
    assert_docker_ran 'volume rm claude-config-testuser'
    assert_docker_ran 'volume rm claude-local-testuser'
}

@test "--purge without a tty and without --yes keeps the volumes" {
    run_install claude
    run no_terminal bash "$(installer claude)" --uninstall --purge
    refute_docker_ran 'volume rm'
    assert_output_contains 'Volumes kept'
}

@test "--uninstall on a clean machine is a harmless no-op" {
    run_install claude --uninstall
    assert_success
    assert_output_contains 'not installed'
}

# --- placement options -----------------------------------------------------

@test "--prefix and --src-dir are honoured everywhere" {
    run_install claude --prefix "$TESTDIR/bin" --src-dir "$TESTDIR/src"
    assert_success
    assert_executable "$TESTDIR/bin/claude-sandbox"
    assert_file_exists "$TESTDIR/src/Dockerfile"
    assert_file_missing "$(DF)"
    grep -q "bin_dir=$TESTDIR/bin" "$(MANIFEST)"
    assert_docker_ran "$TESTDIR/src"
}

@test "an upgrade goes where the install went: --prefix and --src-dir are remembered" {
    # The upgrade is the plain install command, which --sandbox-upgrade runs
    # too. It wrote the new launcher to the default place and left the old
    # one where PATH might find it first.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh"
    run bash "$old" --prefix "$TESTDIR/bin" --src-dir "$TESTDIR/src"
    assert_success
    ! grep -q 'git_host_fill' "$TESTDIR/bin/claude-sandbox" || fail_with "the fixture's launcher is not v1.8.1's; the test proves nothing"
    run_install claude
    assert_success
    grep -q 'git_host_fill' "$TESTDIR/bin/claude-sandbox" || fail_with "the launcher at the prefix it was installed with is still the old one"
    assert_file_missing "$(LAUNCHER)"
    assert_file_missing "$(DF)"
    [ ! -e "$HOME/claude-sandbox" ] || fail_with "the default source directory was made"
    cmp -s "$TESTDIR/src/Dockerfile" <(sed -n '/^__asset_ASSET_DOCKERFILE() {$/,/^__SANDBOX_ASSET_EOF__$/p' "$(installer claude)" | sed '1,2d;$d') \
        || fail_with "the Dockerfile in the remembered source directory is not this release's"
    grep -qx "bin_dir=$TESTDIR/bin" "$(MANIFEST)" && grep -qx "src_dir=$TESTDIR/src" "$(MANIFEST)" \
        && grep -qx "launcher=$TESTDIR/bin/claude-sandbox" "$(MANIFEST)" || fail_with "the manifest: $(grep -e _dir= -e launcher= "$(MANIFEST)")"
    assert_docker_ran "$TESTDIR/src"
    # --check looks there, and --uninstall removes from there.
    run bash "$(installer claude)" --check
    assert_output_contains "launcher            current ($TESTDIR/bin/claude-sandbox)"
    assert_output_contains "Dockerfile          current ($TESTDIR/src/Dockerfile)"
    run bash "$(installer claude)" --uninstall
    assert_success
    assert_file_missing "$TESTDIR/bin/claude-sandbox"
    assert_file_missing "$TESTDIR/src/Dockerfile"
    [ ! -e "$TESTDIR/src" ] || fail_with "the source directory is still there: $(ls -A "$TESTDIR/src")"
}

@test "an older launcher that PATH finds first is named, by the install and by --check" {
    # Installed with --prefix under a release that forgot it, then upgraded
    # once by the plain command: two launchers, the manifest naming the new
    # one and PATH finding the old one. Every upgrade since said "Done".
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" b
    mkdir -p "$TESTDIR/b"
    b=$(cd "$TESTDIR/b" && pwd -P)
    run bash "$old" --prefix "$b"
    assert_success
    export PATH="$b:$PATH"
    run bash "$old"
    assert_success
    grep -qx "bin_dir=$HOME/.local/bin" "$(MANIFEST)" || fail_with "v1.8.1 did not move the manifest; the test proves nothing"
    export PATH="$PATH:$HOME/.local/bin"
    bash "$(installer claude)" > "$TESTDIR/out" 2> "$TESTDIR/err"
    [ ! -s "$TESTDIR/out" ] || fail_with "stdout is not empty: $(cat "$TESTDIR/out")"
    grep -q 'git_host_fill' "$(LAUNCHER)" || fail_with "the new launcher is not where the manifest says"
    ! grep -q 'git_host_fill' "$b/claude-sandbox" || fail_with "the old launcher was replaced; the test proves nothing"
    grep -qF "\`claude-sandbox\` typed in this shell runs $b/claude-sandbox," "$TESTDIR/err" || fail_with "not said: $(cat "$TESTDIR/err")"
    grep -qF "re-run this installer with --prefix $b" "$TESTDIR/err"
    run bash "$(installer claude)" --check
    assert_status 1
    assert_output_contains "launcher            current ($HOME/.local/bin/claude-sandbox)"
    assert_output_contains "  runs when typed     $b/claude-sandbox — another file, which comes first on PATH"
    # Put right the way it says: one launcher, the new one, where PATH looks.
    run bash "$(installer claude)" --prefix "$b"
    assert_success
    refute_output_contains 'typed in this shell runs'
    grep -q 'git_host_fill' "$b/claude-sandbox"
}

@test "a launcher reached by a link that comes first on PATH is the launcher, and nothing is said" {
    run_install claude
    assert_success
    mkdir -p "$TESTDIR/links"
    ln -s "$(LAUNCHER)" "$TESTDIR/links/claude-sandbox"
    PATH="$TESTDIR/links:$HOME/.local/bin:$PATH" run bash "$(installer claude)"
    assert_success
    refute_output_contains 'typed in this shell runs'
    PATH="$TESTDIR/links:$HOME/.local/bin:$PATH" run bash "$(installer claude)" --check
    assert_success
    refute_output_contains 'runs when typed'
    # And with none on PATH at all, only what was always said of PATH.
    run bash "$(installer claude)" --check
    refute_output_contains 'runs when typed'
}

@test "the caller's own BIN_DIR and SRC_DIR come before what the manifest remembers" {
    # v1.8.1 read them, so they are still read: after the flag, before the
    # manifest.
    run_install claude --prefix "$TESTDIR/bin" --src-dir "$TESTDIR/src"
    assert_success
    BIN_DIR="$TESTDIR/bin2" SRC_DIR="$TESTDIR/src2" run_install claude
    assert_success
    assert_executable "$TESTDIR/bin2/claude-sandbox"
    assert_file_exists "$TESTDIR/src2/Dockerfile"
    grep -qx "bin_dir=$TESTDIR/bin2" "$(MANIFEST)" || fail_with "the manifest: $(grep _dir= "$(MANIFEST)")"
    BIN_DIR="$TESTDIR/bin2" run_install claude --prefix "$TESTDIR/bin3"
    assert_executable "$TESTDIR/bin3/claude-sandbox"
}

@test "a directory given by a relative name is recorded from the root, and a run from elsewhere goes to the same place" {
    # It was recorded as typed, and the next run reads it back: started in
    # another directory, it would have installed into a `bin` there.
    mkdir -p "$TESTDIR/here" "$TESTDIR/elsewhere"
    cd "$TESTDIR/here"
    local here; here=$(pwd -P)
    run_install claude --prefix bin --src-dir=src
    assert_success
    assert_executable "$here/bin/claude-sandbox"
    grep -qx "bin_dir=$here/bin" "$(MANIFEST)" || fail_with "the manifest: $(grep _dir= "$(MANIFEST)")"
    grep -qx "src_dir=$here/src" "$(MANIFEST)" || fail_with "the manifest: $(grep _dir= "$(MANIFEST)")"
    cd "$TESTDIR/elsewhere"
    echo '# changed' >> "$here/bin/claude-sandbox"
    run_install claude
    assert_success
    [ ! -e "$TESTDIR/elsewhere/bin" ] || fail_with "a second install was made where the re-run was started"
    ! grep -q '^# changed$' "$here/bin/claude-sandbox" || fail_with "the launcher at the recorded place was not rewritten"
}

@test "a directory named again wins over the one remembered, and is what is remembered next" {
    run_install claude --prefix "$TESTDIR/bin" --src-dir "$TESTDIR/src"
    assert_success
    run_install claude --prefix "$TESTDIR/bin2" --src-dir="$TESTDIR/src2"
    assert_success
    assert_executable "$TESTDIR/bin2/claude-sandbox"
    assert_file_exists "$TESTDIR/src2/Dockerfile"
    grep -qx "bin_dir=$TESTDIR/bin2" "$(MANIFEST)" && grep -qx "src_dir=$TESTDIR/src2" "$(MANIFEST)"
    run_install claude
    assert_success
    grep -qx "bin_dir=$TESTDIR/bin2" "$(MANIFEST)"
    assert_file_missing "$(LAUNCHER)"
    # With nothing installed and nothing named, the defaults, as ever.
    run bash "$(installer claude)" --uninstall
    run_install claude
    assert_success
    assert_executable "$(LAUNCHER)"
    assert_file_exists "$(DF)"
}

@test "a remembered directory that is gone is not gone back to: the default is used, and said" {
    # v1.8.1 wrote both paths into every manifest, a default install's too,
    # and never read them back. After a home directory had moved, the plain
    # upgrade wrote the launcher and the Dockerfile under the old path.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" was="$TESTDIR/home-before"
    mkdir -p "$was"
    HOME="$was" XDG_DATA_HOME="$was/.local/share" XDG_CACHE_HOME="$was/.cache" run bash "$old" --no-path-edit
    assert_success
    grep -qx "bin_dir=$was/.local/bin" "$was/.local/share/agent-sandbox/claude.manifest" || fail_with "v1.8.1 did not record the directory; the test proves nothing"
    # The home moves: everything in it, to where HOME is now.
    cp -R "$was/." "$HOME/" && rm -rf "$was"
    ! grep -q 'git_host_fill' "$(LAUNCHER)" || fail_with "the launcher that moved is not v1.8.1's"
    run bash "$(installer claude)" --no-path-edit
    assert_success
    assert_output_contains "warning: the directory the last install put the launcher in is gone ($was/.local/bin); using $HOME/.local/bin"
    assert_output_contains "warning: the directory the last install kept its files in is gone ($was/claude-sandbox); using $HOME/claude-sandbox"
    grep -q 'git_host_fill' "$(LAUNCHER)" || fail_with "the launcher in the home directory as it is now was not replaced"
    [ ! -e "$was" ] || fail_with "the old home directory was made again: $(find "$was" | head -5)"
    grep -qx "bin_dir=$HOME/.local/bin" "$(MANIFEST)" && grep -qx "src_dir=$HOME/claude-sandbox" "$(MANIFEST)" \
        || fail_with "the manifest: $(grep _dir= "$(MANIFEST)")"
    # Said once: the manifest names what is there now.
    run bash "$(installer claude)" --check
    refute_output_contains 'is gone'
    assert_output_contains "launcher            current ($HOME/.local/bin/claude-sandbox)"
}

@test "a directory v1.8.1 recorded by a relative name is not read back against the directory this run is started in" {
    # v1.8.1 wrote --prefix and --src-dir into the manifest as typed and never
    # read them. Read back from another directory, `src` and `tools` were
    # that directory's own: its src/Dockerfile was overwritten, and a
    # launcher written into its tools/.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh"
    mkdir -p "$TESTDIR/first" "$TESTDIR/other/src" "$TESTDIR/other/tools"
    cd "$TESTDIR/first"
    run bash "$old" --no-path-edit --prefix tools --src-dir src
    assert_success
    grep -qx 'bin_dir=tools' "$(MANIFEST)" && grep -qx 'src_dir=src' "$(MANIFEST)" \
        || fail_with "v1.8.1 did not record the names as typed; the test proves nothing: $(grep _dir= "$(MANIFEST)")"
    # Somebody's own project, with a src/ and a tools/ of its own.
    cd "$TESTDIR/other"
    printf 'FROM scratch\n' > src/Dockerfile
    printf 'mine\n' > tools/claude-sandbox
    run bash "$(installer claude)" --no-path-edit
    assert_success
    [ "$(cat src/Dockerfile)" = 'FROM scratch' ] || fail_with "the project's own Dockerfile was overwritten"
    [ "$(cat tools/claude-sandbox)" = mine ] || fail_with "the project's own tools/ was written into"
    [ "$(ls -A src)" = Dockerfile ] && [ "$(ls -A tools)" = claude-sandbox ] || fail_with "something was left in the project: $(ls -A src tools)"
    assert_output_contains "warning: the last install recorded where it put the launcher by a relative name (tools), which names no place from here; using $HOME/.local/bin."
    assert_output_contains "warning: the last install recorded where it kept its files by a relative name (src), which names no place from here; using $HOME/claude-sandbox."
    grep -q 'git_host_fill' "$HOME/.local/bin/claude-sandbox" || fail_with "no launcher of this release in the usual place"
    grep -qx "bin_dir=$HOME/.local/bin" "$(MANIFEST)" && grep -qx "src_dir=$HOME/claude-sandbox" "$(MANIFEST)" \
        || fail_with "the manifest: $(grep _dir= "$(MANIFEST)")"
    # Said once.
    run bash "$(installer claude)" --check
    refute_output_contains 'relative name'
}

@test "--uninstall does not remove what a relative name in v1.8.1's manifest names from here" {
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh"
    mkdir -p "$TESTDIR/first" "$TESTDIR/other/src" "$TESTDIR/other/tools"
    cd "$TESTDIR/first"
    run bash "$old" --no-path-edit --prefix tools --src-dir src
    assert_success
    grep -qx 'launcher=tools/claude-sandbox' "$(MANIFEST)" && grep -qx 'dockerfile=src/Dockerfile' "$(MANIFEST)" \
        || fail_with "v1.8.1 did not record the names as typed; the test proves nothing: $(cat "$(MANIFEST)")"
    cd "$TESTDIR/other"
    printf 'FROM scratch\n' > src/Dockerfile
    printf 'mine\n' > tools/claude-sandbox
    run bash "$(installer claude)" --uninstall
    assert_success
    [ -f src/Dockerfile ] || fail_with "the project's own Dockerfile was removed"
    [ -f tools/claude-sandbox ] || fail_with "the project's own tools/claude-sandbox was removed"
    assert_output_contains 'by a relative name (tools)'
    assert_file_missing "$(MANIFEST)"
}

@test "a directory that is given is not said to have been recorded by a relative name" {
    # The same command again, from the same place: the note said the name
    # "names no place from here" and that the old place "is left", directly
    # above the line that updated the launcher there.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh"
    mkdir -p "$TESTDIR/first"
    cd "$TESTDIR/first"
    run bash "$old" --no-path-edit --prefix tools --src-dir src
    assert_success
    run bash "$(installer claude)" --no-path-edit --prefix tools --src-dir src
    assert_success
    refute_output_contains 'relative name'
    grep -q 'git_host_fill' "$TESTDIR/first/tools/claude-sandbox" || fail_with "the launcher where it was asked for was not replaced"
    run bash "$(installer claude)" --uninstall --prefix tools --src-dir src
    assert_success
    refute_output_contains 'relative name'
    assert_file_missing "$TESTDIR/first/tools/claude-sandbox"
}

@test "--uninstall of an install recorded by a relative name removes nothing from the usual places either" {
    # Nothing of that install is in them: a Dockerfile somebody wrote there,
    # and a program of that name, are theirs. v1.8.1 left both.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh"
    mkdir -p "$TESTDIR/first" "$TESTDIR/other" "$HOME/claude-sandbox" "$HOME/.local/bin"
    cd "$TESTDIR/first"
    run bash "$old" --no-path-edit --prefix tools --src-dir src
    assert_success
    printf 'FROM mine\n' > "$HOME/claude-sandbox/Dockerfile"
    printf 'mine\n' > "$HOME/.local/bin/claude-sandbox"
    cd "$TESTDIR/other"
    run bash "$(installer claude)" --uninstall
    assert_success
    [ "$(cat "$HOME/claude-sandbox/Dockerfile")" = 'FROM mine' ] || fail_with "a Dockerfile that is not the installer's was removed"
    [ "$(cat "$HOME/.local/bin/claude-sandbox")" = mine ] || fail_with "a program that is not the installer's was removed"
}

@test "a remembered directory that can no longer be written is not gone back to: the default is used, and said" {
    [ "$(id -u)" -ne 0 ] || skip "root writes everywhere"
    # A home directory copied to a new place, with the old one still mounted
    # and read-only for a while: v1.8.1's manifest names the old one, it is a
    # directory, and the plain upgrade stopped at "directory is not writable"
    # where v1.8.1's own went into the home as it is now.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" was="$TESTDIR/home-before"
    mkdir -p "$was"
    HOME="$was" XDG_DATA_HOME="$was/.local/share" XDG_CACHE_HOME="$was/.cache" run bash "$old" --no-path-edit
    assert_success
    grep -qx "bin_dir=$was/.local/bin" "$was/.local/share/agent-sandbox/claude.manifest" || fail_with "v1.8.1 did not record the directory; the test proves nothing"
    cp -R "$was/." "$HOME/"
    chmod 555 "$was/.local/bin" "$was/claude-sandbox"
    run bash "$(installer claude)" --no-path-edit
    chmod 755 "$was/.local/bin" "$was/claude-sandbox"
    assert_success
    assert_output_contains "warning: the directory the last install put the launcher in cannot be written to now ($was/.local/bin); using $HOME/.local/bin"
    assert_output_contains "warning: the directory the last install kept its files in cannot be written to now ($was/claude-sandbox); using $HOME/claude-sandbox"
    grep -q 'git_host_fill' "$(LAUNCHER)" || fail_with "the launcher in the home directory as it is now was not replaced"
    ! grep -q 'git_host_fill' "$was/.local/bin/claude-sandbox" || fail_with "the old home's launcher was written"
    grep -qx "bin_dir=$HOME/.local/bin" "$(MANIFEST)" && grep -qx "src_dir=$HOME/claude-sandbox" "$(MANIFEST)" \
        || fail_with "the manifest: $(grep _dir= "$(MANIFEST)")"
    # A directory the caller names is used as named, writable or not: the
    # run stops there, and names it.
    chmod 555 "$was/.local/bin"
    run bash "$(installer claude)" --no-path-edit --prefix "$was/.local/bin"
    chmod 755 "$was/.local/bin"
    assert_failure
    assert_output_contains "error: could not back up $was/.local/bin/claude-sandbox"
    refute_output_contains 'cannot be written to now'
}

@test "a directory that is named is not said to be the fall-back for a remembered one that cannot be written" {
    [ "$(id -u)" -ne 0 ] || skip "root writes everywhere"
    # --prefix and --src-dir are read after the manifest: what was found out
    # about the remembered directories is nothing to a run that names its own.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" was="$TESTDIR/home-before"
    mkdir -p "$was"
    HOME="$was" XDG_DATA_HOME="$was/.local/share" XDG_CACHE_HOME="$was/.cache" run bash "$old" --no-path-edit
    assert_success
    cp -R "$was/." "$HOME/"
    chmod 555 "$was/.local/bin" "$was/claude-sandbox"
    cp "$(MANIFEST)" "$TESTDIR/manifest.v181"
    run bash "$(installer claude)" --no-path-edit --prefix "$TESTDIR/own/bin" --src-dir "$TESTDIR/own/src"
    assert_success
    refute_output_contains 'cannot be written to now'
    # And in the other spelling, from the same beginning.
    cp "$TESTDIR/manifest.v181" "$(MANIFEST)"
    run bash "$(installer claude)" --no-path-edit --prefix="$TESTDIR/own2/bin" --src-dir="$TESTDIR/own2/src"
    chmod 755 "$was/.local/bin" "$was/claude-sandbox"
    assert_success
    refute_output_contains 'cannot be written to now'
    assert_executable "$TESTDIR/own2/bin/claude-sandbox"
}

@test "--uninstall removes the launcher of the home as it is now when the old one can no longer be written" {
    [ "$(id -u)" -ne 0 ] || skip "root writes everywhere"
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" was="$TESTDIR/home-before"
    mkdir -p "$was"
    HOME="$was" XDG_DATA_HOME="$was/.local/share" XDG_CACHE_HOME="$was/.cache" run bash "$old" --no-path-edit
    assert_success
    cp -R "$was/." "$HOME/"
    chmod 555 "$was/.local/bin" "$was/claude-sandbox"
    run bash "$(installer claude)" --uninstall
    chmod 755 "$was/.local/bin" "$was/claude-sandbox"
    assert_success
    assert_output_contains "cannot be written to now ($was/.local/bin); using $HOME/.local/bin"
    assert_file_missing "$(LAUNCHER)"
    assert_file_missing "$(DF)"
    # What is in the old place stays, and that is said in the installer's own
    # words, not in rm's.
    assert_output_contains "warning: could not remove $was/.local/bin/claude-sandbox"
    assert_output_contains "warning: could not remove $was/claude-sandbox/Dockerfile"
    refute_output_contains 'rm: '
}

@test "--check and --uninstall find what is in a home directory that has moved" {
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" was="$TESTDIR/home-before"
    mkdir -p "$was"
    HOME="$was" XDG_DATA_HOME="$was/.local/share" XDG_CACHE_HOME="$was/.cache" run bash "$old" --no-path-edit
    assert_success
    cp -R "$was/." "$HOME/" && rm -rf "$was"
    run bash "$(installer claude)" --check
    assert_output_contains "is gone ($was/.local/bin); using $HOME/.local/bin"
    assert_output_contains "($HOME/.local/bin/claude-sandbox)"
    refute_output_contains 'launcher            missing'
    run bash "$(installer claude)" --uninstall
    assert_success
    assert_file_missing "$(LAUNCHER)"
    assert_file_missing "$(DF)"
    [ ! -e "$was" ] || fail_with "the old home directory was made again"
}

@test "--uninstall after a home directory has moved takes the installer's own launcher, and not a program of that name" {
    # The manifest names the old place, so the one in the usual place is
    # known for the installer's by its header alone.
    local old="$REPO_ROOT/tests/fixtures/v1.8.1/claude.sh" was="$TESTDIR/home-before"
    mkdir -p "$was"
    HOME="$was" XDG_DATA_HOME="$was/.local/share" XDG_CACHE_HOME="$was/.cache" run bash "$old" --no-path-edit
    assert_success
    cp -R "$was/." "$HOME/" && rm -rf "$was"
    printf '#!/bin/sh\necho mine\n' > "$(LAUNCHER)"
    run bash "$(installer claude)" --uninstall
    assert_success
    [ "$(sed -n 2p "$(LAUNCHER)")" = 'echo mine' ] || fail_with "a program that is not the installer's was removed"
    refute_output_contains "removed $(LAUNCHER)"
}

@test "a remembered directory that is there is used, and nothing is said of it" {
    run_install claude --prefix "$TESTDIR/bin" --src-dir "$TESTDIR/src"
    assert_success
    run_install claude
    assert_success
    refute_output_contains 'is gone'
    assert_file_exists "$TESTDIR/bin/claude-sandbox"
    # A directory that is named is used as it is named, gone or not.
    rm -rf "$TESTDIR/bin"
    run_install claude --prefix "$TESTDIR/bin"
    assert_success
    refute_output_contains 'is gone'
    assert_file_exists "$TESTDIR/bin/claude-sandbox"
    # And the default itself, removed by hand, is where a run goes anyway:
    # "gone; using" the same path would say nothing.
    run_install claude --prefix "$HOME/.local/bin" --src-dir "$HOME/claude-sandbox"
    assert_success
    rm -rf "$HOME/claude-sandbox"
    run bash "$(installer claude)" --check
    refute_output_contains 'is gone'
    run_install claude
    assert_success
    refute_output_contains 'is gone'
    assert_file_exists "$(DF)"
}

@test "BIN_DIR and SRC_DIR given by a relative name in the environment are recorded from the root" {
    # The relative --prefix by the other door: recorded as typed, it was read
    # back by the next run from wherever that run happened to be.
    mkdir -p "$TESTDIR/here" "$TESTDIR/elsewhere"
    local here; here=$(cd "$TESTDIR/here" && pwd -P)
    ( cd "$TESTDIR/here" && BIN_DIR=bin SRC_DIR=src bash "$(installer claude)" --no-path-edit ) > "$TESTDIR/out" 2>&1 \
        || fail_with "the install failed: $(cat "$TESTDIR/out")"
    grep -qx "bin_dir=$here/bin" "$(MANIFEST)" && grep -qx "src_dir=$here/src" "$(MANIFEST)" \
        || fail_with "the manifest: $(grep _dir= "$(MANIFEST)")"
    ( cd "$TESTDIR/elsewhere" && bash "$(installer claude)" --no-path-edit ) > "$TESTDIR/out" 2>&1
    [ ! -e "$TESTDIR/elsewhere/bin" ] && [ ! -e "$TESTDIR/elsewhere/src" ] || fail_with "a run from elsewhere installed there"
    assert_file_exists "$here/bin/claude-sandbox"
}

@test "--quiet keeps the whole of the warning about another launcher on PATH" {
    # Cut after its first line it named a file, and said neither what was
    # wrong with it nor what to do.
    mkdir -p "$TESTDIR/b"
    local b; b=$(cd "$TESTDIR/b" && pwd -P)
    printf '#!/bin/sh\necho older\n' > "$b/claude-sandbox"; chmod 755 "$b/claude-sandbox"
    export PATH="$b:$PATH:$HOME/.local/bin"
    bash "$(installer claude)" --quiet > "$TESTDIR/out" 2> "$TESTDIR/err"
    grep -qF "\`claude-sandbox\` typed in this shell runs $b/claude-sandbox," "$TESTDIR/err" || fail_with "not said: $(cat "$TESTDIR/err")"
    grep -qF "which is not the launcher this installer keeps up to date ($HOME/.local/bin/claude-sandbox)." "$TESTDIR/err" || fail_with "cut short: $(cat "$TESTDIR/err")"
    grep -qF "re-run this installer with --prefix $b" "$TESTDIR/err" || fail_with "no remedy: $(cat "$TESTDIR/err")"
    ! grep -q 'Next steps' "$TESTDIR/err" || fail_with "--quiet was not quiet"
}

@test "no cut of the installer's last line runs anything, with or without arguments" {
    # A download that ended after `main` ran a plain install with the
    # caller's arguments dropped: --uninstall became an install.
    local agent last n i
    for agent in claude codex; do
        last=$(tail -n 1 "$(installer "$agent")")
        n=${#last}
        [ "$n" -gt 4 ] || fail_with "the last line of $agent.sh is \"$last\""
        i=1
        while [ "$i" -lt "$n" ]; do
            rm -rf "$HOME" "$FAKE_DOCKER_STATE"; mkdir -p "$HOME" "$FAKE_DOCKER_STATE"
            : > "$FAKE_DOCKER_LOG"
            { sed '$d' "$(installer "$agent")"; printf '%s' "${last:0:$i}"; } > "$TESTDIR/cut.sh"
            run bash "$TESTDIR/cut.sh" --no-path-edit
            [ ! -e "$HOME/.local/bin/$agent-sandbox" ] && [ ! -e "$HOME/.local/share/agent-sandbox/$agent.manifest" ] \
                || fail_with "$agent.sh cut to end in \"${last:0:$i}\" installed"
            refute_docker_ran 'docker build'
            run bash -c "cat '$TESTDIR/cut.sh' | bash -s -- --uninstall"
            [ ! -e "$HOME/.local/bin/$agent-sandbox" ] || fail_with "$agent.sh cut to end in \"${last:0:$i}\", piped, installed"
            i=$((i + 1))
        done
    done
    # Whole, it runs, and is given its arguments.
    run bash -c "cat '$(installer claude)' | bash -s -- --version"
    assert_success
    [ "$output" = "$(cat "$REPO_ROOT/VERSION")" ] || fail_with "got: $output"
}

@test "--no-build installs the files but skips docker build" {
    run_install claude --no-build
    assert_success
    assert_file_exists "$(DF)"
    refute_docker_ran 'docker build'
    assert_output_contains 'skipping docker build'
}

@test "--no-path-edit leaves the rc file untouched" {
    run_install claude --no-path-edit
    assert_success
    assert_file_missing "$HOME/.bashrc"
}

@test "a non-writable bin directory fails cleanly instead of half-installing" {
    mkdir -p "$TESTDIR/ro"
    chmod 500 "$TESTDIR/ro"
    run_install claude --prefix "$TESTDIR/ro/bin"
    assert_failure
    assert_output_contains 'cannot create'
    assert_file_missing "$(MANIFEST)"
    chmod 700 "$TESTDIR/ro"
}

# --- delivery safety -------------------------------------------------------

@test "a truncated download never installs anything, at any cut point" {
    # The reason the script ends with `main "$@"` and defines only functions
    # before it: a connection that drops mid-transfer must leave the machine
    # untouched. It may fail loudly — it may not half-install.
    local total pct
    total=$(wc -l < "$(installer claude)")
    for pct in 10 25 50 75 90 99; do
        rm -rf "$HOME" "$FAKE_DOCKER_STATE"; mkdir -p "$HOME" "$FAKE_DOCKER_STATE"
        : > "$FAKE_DOCKER_LOG"
        head -n $(( total * pct / 100 )) "$(installer claude)" > "$TESTDIR/truncated.sh"
        run bash "$TESTDIR/truncated.sh"
        assert_file_missing "$(DF)"
        assert_file_missing "$(LAUNCHER)"
        assert_file_missing "$(MANIFEST)"
        refute_docker_ran 'docker build'
        refute_docker_ran 'volume create'
    done
}

@test "a truncated download piped to bash also installs nothing" {
    local total
    total=$(wc -l < "$(installer claude)")
    head -n $(( total / 2 )) "$(installer claude)" > "$TESTDIR/truncated.sh"
    run bash -c "cat '$TESTDIR/truncated.sh' | bash"
    assert_file_missing "$(DF)"
    assert_file_missing "$(MANIFEST)"
    refute_docker_ran 'docker build'
}

@test "--help and --version work over a pipe and touch nothing" {
    run bash -c "cat '$(installer claude)' | bash -s -- --help"
    assert_success
    assert_output_contains 'sandbox installer'
    run bash -c "cat '$(installer claude)' | bash -s -- --version"
    assert_success
    [ "$output" = "$(cat "$REPO_ROOT/VERSION")" ]
    assert_file_missing "$(DF)"
}

@test "first-run instructions appear on a first run and not on a re-run" {
    run_install claude
    assert_output_contains 'Log in once'
    run_install claude
    assert_success
    refute_output_contains 'Log in once'
    assert_output_contains '--sandbox-doctor'
}

# --- login profiles --------------------------------------------------------
# The launcher's --sandbox-profile creates these volumes; the installer never
# does. It still has to repair them and, on --purge, to delete them: a login
# left behind in a volume that nothing lists any more is the worst outcome.

profile_fixture() {
    docker volume create claude-profile-work-testuser >/dev/null
    docker volume create claude-profile-personal-testuser >/dev/null
    # Not Claude profiles of testuser: profile "a" of the user work-testuser,
    # a Codex profile, and somebody else's volume altogether.
    docker volume create claude-profile-a-work-testuser >/dev/null
    docker volume create codex-profile-work-testuser >/dev/null
    docker volume create claude-profile-work-someoneelse >/dev/null
}

@test "--uninstall --purge --yes deletes every login profile, and only this user's" {
    run_install claude
    profile_fixture
    run_install claude --uninstall --purge --yes
    assert_success
    assert_output_contains '    claude-profile-work-testuser'
    assert_output_contains '    claude-profile-personal-testuser'
    assert_docker_ran 'volume rm claude-config-testuser'
    assert_docker_ran 'volume rm claude-profile-work-testuser'
    assert_docker_ran 'volume rm claude-profile-personal-testuser'
    refute_docker_ran 'volume rm claude-profile-a-work-testuser'
    refute_docker_ran 'volume rm codex-profile-work-testuser'
    refute_docker_ran 'volume rm claude-profile-work-someoneelse'
    [ -f "$FAKE_DOCKER_STATE/volumes/claude-profile-a-work-testuser.owner" ]
}

@test "--uninstall without --purge keeps the login profiles" {
    run_install claude
    profile_fixture
    run_install claude --uninstall
    assert_success
    refute_docker_ran 'volume rm'
    [ -f "$FAKE_DOCKER_STATE/volumes/claude-profile-work-testuser.owner" ]
}

@test "a login profile owned by the wrong UID is repaired like the default login" {
    run_install claude
    FAKE_DOCKER_NEW_VOL_UID=1001 profile_fixture
    run_install claude
    assert_success
    assert_output_contains 'volume claude-profile-work-testuser is owned by UID 1001'
    [ "$(cat "$FAKE_DOCKER_STATE/volumes/claude-profile-work-testuser.owner")" = 4242 ]
    [ "$(cat "$FAKE_DOCKER_STATE/volumes/claude-profile-personal-testuser.owner")" = 4242 ]
    # Another user's volume is not this installer's to chown.
    [ "$(cat "$FAKE_DOCKER_STATE/volumes/claude-profile-a-work-testuser.owner")" = 1001 ]
    [ "$(cat "$FAKE_DOCKER_STATE/volumes/claude-profile-work-someoneelse.owner")" = 1001 ]
}

@test "--check lists the login profiles without failing over them" {
    run_install claude
    PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    refute_output_contains 'login profile'
    profile_fixture
    PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    assert_output_contains 'login profile       claude-profile-work-testuser'
    assert_output_contains 'login profile       claude-profile-personal-testuser'
    refute_output_contains 'claude-profile-a-work-testuser'
    refute_output_contains 'codex-profile'
}

# --- what Docker cannot do ---------------------------------------------------

@test "rootless Docker: the installer says that a session cannot change the project, and goes on" {
    FAKE_DOCKER_ROOTLESS=1 run_install claude --quiet
    assert_success
    assert_output_contains 'this is a rootless Docker'
    assert_output_contains '--runtime apptainer'
    run_install claude
    refute_output_contains 'this is a rootless Docker'
}

@test "nothing we print or write recommends rootless Docker" {
    local f
    for f in "$REPO_ROOT"/install/*.sh "$REPO_ROOT"/docs/*.md "$REPO_ROOT"/docs/*/*.md "$REPO_ROOT"/MANUAL.md; do
        if grep -qiE '(prefer|use|or) \[?rootless docker' "$f"; then
            fail_with "$f: $(grep -niE '(prefer|use|or) \[?rootless docker' "$f")"
        fi
    done
}

@test "an account name that Docker does not take stops the install, with the reason, before anything is made" {
    local u
    for u in Bob 'jdoe@example.com' 'CORP\jdoe' 'John Smith' 'a..b' 'bob-'; do
        : > "$FAKE_DOCKER_LOG"
        SANDBOX_FAKE_USER="$u" run_install claude --quiet
        assert_failure
        assert_output_contains "Docker cannot use your account name, \"$u\""
        assert_output_contains 'only lowercase letters'
        refute_docker_ran 'docker build'
        [ ! -e "$HOME/claude-sandbox" ] || fail_with "$u: files were written"
    done
}

@test "an account name that Docker takes is no matter" {
    local u
    for u in bob a1 jane.doe j_doe j__doe a--b -a 1000; do
        SANDBOX_FAKE_USER="$u" run_install claude --no-build
        assert_success
    done
}

# --- a newer system for the image ------------------------------------------------

LABELS() { printf '%s/images/claude-sandbox-testuser.labels' "$FAKE_DOCKER_STATE"; }
# The image's system was fetched $1 days ago.
aged() {
    sed "s/^sandbox.base_fetched=.*/sandbox.base_fetched=$(($(date +%s) - $1 * 86400 - 60))/" "$(LABELS)" > "$TESTDIR/l"
    mv "$TESTDIR/l" "$(LABELS)"
}
fetched() { sed -n 's/^sandbox.base_fetched=//p' "$(LABELS)"; }

@test "the first build asks for the newest base, and the image says when" {
    run_install claude
    assert_success
    assert_docker_ran 'docker build --pull --build-arg'
    [ "$(($(date +%s) - $(fetched)))" -lt 600 ] || fail_with "fetched at: $(fetched)"
}

@test "a build is on the images the registry names now, and the next one on the same until the system is old" {
    images() { sed -n 's/^sandbox.base_images=//p' "$(LABELS)"; }
    local first='node:24-slim@sha256:1111 docker:29-cli@sha256:3333'
    local on='--build-context node:24-slim=docker-image://node:24-slim@sha256:1111 --build-context docker:29-cli=docker-image://docker:29-cli@sha256:3333'
    run_install claude
    assert_success
    [ "$(images)" = "$first" ] || fail_with "built on: $(images)"
    assert_docker_ran "$on"
    # Others have been published since. Nothing of the user's own is fetched.
    export FAKE_DOCKER_DIGEST=sha256:2222
    : > "$FAKE_DOCKER_LOG"
    run_install claude --with-apptainer
    assert_success
    [ "$(images)" = "$first" ] || fail_with "built on: $(images)"
    assert_docker_ran "$on"
    refute_docker_ran 'docker pull'
    aged 31
    run_install claude
    assert_success
    [ "$(images)" = 'node:24-slim@sha256:2222 docker:29-cli@sha256:2222' ] || fail_with "built on: $(images)"
}

@test "where the registry cannot be asked, the image is built by the names" {
    export FAKE_DOCKER_DIGEST=''
    run_install claude
    assert_success
    assert_docker_ran 'docker build --pull'
    refute_docker_ran '--build-context'
}

@test "the images asked about are the ones the Dockerfiles are built on" {
    local agent
    for agent in claude codex; do
        [ "$(sed -n -e 's/^FROM //p' -e 's/^COPY --from=\([^ ]*\) .*/\1/p' "$REPO_ROOT/src/assets/$agent.Dockerfile" | sort -u | tr '\n' ' ')" = 'docker:29-cli node:24-slim ' ] \
            || fail_with "$agent.Dockerfile is built on others"
    done
    assert_file_contains "$REPO_ROOT/src/lib/common.sh" "BASE_IMAGES='node:24-slim docker:29-cli'"
    assert_file_contains "$REPO_ROOT/src/ps/lib.ps1" "@('node:24-slim', 'docker:29-cli')"
}

@test "a run over an image of 30 days leaves it, and over an older one fetches its system again" {
    run_install claude
    aged 30
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    assert_output_contains 'is up to date'
    refute_docker_ran 'docker build'
    aged 31
    run_install claude
    assert_success
    assert_output_contains 'for a newer system (the one in it: fetched 31 days ago)'
    assert_docker_ran 'docker build --pull --build-arg'
    [ "$(($(date +%s) - $(fetched)))" -lt 600 ] || fail_with "fetched at: $(fetched)"
}

@test "an image that does not say how old it is has its system fetched again" {
    run_install claude
    sed '/^sandbox.base_fetched=/d' "$(LABELS)" > "$TESTDIR/l" && mv "$TESTDIR/l" "$(LABELS)"
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    assert_success
    assert_output_contains 'of unknown age'
    assert_docker_ran 'docker build --pull'
}

@test "a build for another reason, over a system that is not old, leaves it and its date" {
    run_install claude
    aged 5
    local was; was=$(fetched)
    : > "$FAKE_DOCKER_LOG"
    run_install claude --with-apptainer
    assert_success
    assert_docker_ran 'docker build'
    refute_docker_ran '--pull'
    [ "$(fetched)" = "$was" ] || fail_with "the date was $was and is $(fetched)"
}

@test "--force builds from nothing that docker kept" {
    run_install claude
    : > "$FAKE_DOCKER_LOG"
    run_install claude --force
    assert_success
    assert_docker_ran 'docker build --pull --no-cache --build-arg'
}

@test "a refresh that fails leaves the image there is, and the run goes on" {
    run_install claude
    aged 90
    local was; was=$(cat "$(LABELS)")
    FAKE_DOCKER_BUILD_RC=1 run_install claude
    assert_success
    assert_output_contains 'the one you have is kept, and works as before'
    [ "$(cat "$(LABELS)")" = "$was" ] || fail_with "the image was touched"
    # Not so for one that is needed.
    FAKE_DOCKER_BUILD_RC=1 run_install claude --with-apptainer
    assert_failure
}

@test "the image that was replaced is removed, and one that somebody gave a name is not" {
    run_install claude
    aged 90
    : > "$FAKE_DOCKER_LOG"
    run_install claude
    assert_docker_ran 'docker image rm sha256:1'
    aged 90
    : > "$FAKE_DOCKER_LOG"
    FAKE_DOCKER_OLD_IMAGE_TAGS=1 run_install claude
    assert_success
    refute_docker_ran 'docker image rm'
}

@test "--check says how old the system is, and does not count it as a fault" {
    run_install claude
    aged 90
    run_install claude --check
    assert_output_contains 'image               current'
    assert_output_contains 'image system        fetched 90 days ago (an update fetches it again)'
}
