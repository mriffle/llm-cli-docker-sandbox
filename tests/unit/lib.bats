#!/usr/bin/env bats
# Unit tests for src/lib/common.sh, sourced directly.

load '../helper'

setup() {
    common_setup
    AGENT=claude
    INSTALLER_VERSION=9.9.9
    RAW_BASE=https://example.invalid
    REPO_URL=https://example.invalid/repo
    SRC_DIR_DEFAULT="$HOME/claude-sandbox"
    IMAGE_BASENAME=claude-sandbox
    LAUNCHER_NAME=claude-sandbox
    VOLUME_BASENAMES="claude-config claude-local"
    STORE_BASENAMES="claude-shared"
    BIN_DIR="$HOME/.local/bin"
    SRC_DIR="$SRC_DIR_DEFAULT"
    IMAGE="claude-sandbox-testuser"
    # What the installer and the launcher share, which the build splices
    # into common.sh, and common.sh itself.
    # shellcheck source=/dev/null
    source "$REPO_ROOT/src/lib/shared.sh"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/src/lib/common.sh"
}
teardown() { common_teardown; }

@test "no_login_dir: the root, the home directory and anything above it are no login, whatever links to them" {
    # The guard on what --purge deletes through a login's link. A purge of a
    # link to / is not something to try: the guard is asked by itself.
    apptainer_state_dir() { printf '%s/.local/share/agent-sandbox/apptainer' "$HOME"; }
    mkdir -p "$HOME/.local/share/agent-sandbox/apptainer" "$TESTDIR/scratch/login"
    local home; home=$(cd "$HOME" && pwd -P)
    no_login_dir / || fail_with "the root is not known for what it is"
    # A link to `//` is read back as `//`: `pwd -P` keeps two leading slashes.
    no_login_dir // || fail_with "the root, spelled with two slashes, is not known for what it is"
    no_login_dir "$home" || fail_with "the home directory"
    no_login_dir "${home%/*}" || fail_with "the directory the home directory is in"
    no_login_dir "$home/.local/share/agent-sandbox/apptainer" || fail_with "the directory the logins are kept in"
    no_login_dir "$home/.local" || fail_with "a directory above the one the logins are kept in"
    ! no_login_dir "$(cd "$TESTDIR/scratch/login" && pwd -P)" || fail_with "a login kept elsewhere is taken for no login"
    ! no_login_dir "$home/.local/share/agent-sandbox/apptainer/claude-config" || fail_with "a login in its usual place"
}

@test "own_dir: a directory of one's own and no link to one, by one question of the file system" {
    mkdir -p "$TESTDIR/mine"
    : > "$TESTDIR/file"
    ln -s "$TESTDIR/mine" "$TESTDIR/link"
    ln -s "$TESTDIR/nothing" "$TESTDIR/dangling"
    own_dir "$TESTDIR/mine" || fail_with "a directory of one's own"
    ! own_dir "$TESTDIR/link" || fail_with "a link to a directory of one's own was taken for one"
    ! own_dir "$TESTDIR/file" || fail_with "a file"
    ! own_dir "$TESTDIR/dangling" || fail_with "a link to nothing"
    ! own_dir "$TESTDIR/nothing" || fail_with "nothing at all"
    # Somebody else's: the root directory is root's.
    [ "$(id -u)" -eq 0 ] || ! own_dir / || fail_with "a directory of root's was taken for one's own"
    # GNU stat names the kind of file in the user's language.
    LC_ALL=fr_FR.UTF-8 LANG=fr_FR.UTF-8 LANGUAGE=fr own_dir "$TESTDIR/mine" || fail_with "in another language"
    # And where no such language is installed, which is most machines that run
    # this, a stat that has one all the same.
    (
        # shellcheck disable=SC2317  # own_dir calls it
        stat() {
            [ "$1" = -c ] || return 1
            if [ "${LC_ALL:-}" = C ]; then printf '%s directory\n' "$(id -u)"; else printf '%s répertoire\n' "$(id -u)"; fi
        }
        LC_ALL=fr_FR.UTF-8
        own_dir "$TESTDIR/mine"
    ) || fail_with "own_dir reads what stat says in the user's language"

    # One question. Asked as three (`-L`, then `-d`, then `-O`), somebody
    # else's directory at a name in /tmp can be a link to one of ours by the
    # third, and no test can stage that moment: what can be held is that the
    # function asks once, and that nothing asks the old way.
    local body
    body=$(declare -f own_dir)
    [ "$(printf '%s\n' "$body" | grep -c 'stat ')" -eq 1 ] || fail_with "own_dir looks more than once: $body"
    case "$body" in
        *'[ -'[A-Za-z]' '*|*'[ ! -'[A-Za-z]' '*|*'test -'*) fail_with "own_dir asks the file system a second question: $body" ;;
    esac
    ! grep -n -e '\[ ! -O ' -e '\[ -O ' "$REPO_ROOT/src/lib/common.sh" "$REPO_ROOT/src/assets/launcher-apptainer.sh" \
        || fail_with "a directory's owner is asked apart from its kind"
    grep -q 'own_dir "\$base" \\$' "$REPO_ROOT/src/assets/launcher-apptainer.sh" || fail_with "the session directory is not asked through own_dir"
    grep -q 'own_dir "\$dir" \\$' "$REPO_ROOT/src/lib/common.sh" || fail_with "the build directory is not asked through own_dir"
}

@test "version_gt: basic ordering" {
    version_gt 1.2.0 1.1.9
    version_gt 2.0.0 1.99.99
    ! version_gt 1.0.0 1.0.0 || false
    ! version_gt 1.0.0 1.0.1
}

@test "version_gt: tolerates short versions and a v prefix" {
    version_gt 1.2 1.1.9
    ! version_gt v1.0 v1.0.0 || false
    version_gt v1.0.1 v1.0
}

@test "version_gt: what follows the number does not count, on either side" {
    version_gt 1.2.3-rc1 1.2.2
    ! version_gt 1.2.3-rc1 1.2.3 || false
    ! version_gt 1.2.3 1.2.3-rc1 || false
    version_gt 1.2.3 1.2.2-rc1
}

@test "version_gt: an empty or junk version never wins" {
    ! version_gt "" 1.0.0 || false
    version_gt 1.0.0 ""
    ! version_gt "not-a-version" 1.0.0
}

@test "sha256_string and sha256_file agree on identical bytes" {
    printf 'hello' > "$TESTDIR/f"
    [ "$(sha256_string 'hello')" = "$(sha256_file "$TESTDIR/f")" ]
}

@test "asset_sha matches what atomic_write actually puts on disk" {
    # The bug this guards: hashing the raw string while writing string+newline
    # makes every re-run look like a change, so nothing is ever 'unchanged'.
    printf '%s\n' "FROM scratch" | atomic_write "$TESTDIR/df" 644
    [ "$(asset_sha 'FROM scratch')" = "$(sha256_file "$TESTDIR/df")" ]
}

@test "sha256_file reports 'missing' rather than failing" {
    [ "$(sha256_file "$TESTDIR/nope")" = "missing" ]
}

@test "atomic_write creates the file with the requested mode" {
    printf 'content\n' | atomic_write "$TESTDIR/sub/dir/file" 755
    assert_file_exists "$TESTDIR/sub/dir/file"
    assert_file_mode 755 "$TESTDIR/sub/dir/file"
    [ "$(cat "$TESTDIR/sub/dir/file")" = "content" ]
}

@test "atomic_write leaves no temp files behind" {
    printf 'x' | atomic_write "$TESTDIR/f" 644
    [ "$(find "$TESTDIR" -name 'f.tmp.*' | wc -l)" -eq 0 ]
}

@test "backup_file preserves the original contents" {
    printf 'original\n' > "$TESTDIR/f"
    bak=$(backup_file "$TESTDIR/f")
    [ "$(cat "$bak")" = "original" ]
    assert_file_exists "$TESTDIR/f"
}

@test "os_kind maps uname output" {
    [ "$(SANDBOX_FAKE_UNAME_S=Linux  os_kind)" = linux ]
    [ "$(SANDBOX_FAKE_UNAME_S=Darwin os_kind)" = darwin ]
    [ "$(SANDBOX_FAKE_UNAME_S=SunOS  os_kind)" = unknown ]
}

@test "distro_family reads ID and ID_LIKE from os-release fixtures" {
    for pair in "ubuntu debian" "debian debian" "fedora fedora" "rhel fedora" "arch arch" "opensuse suse" "alpine alpine" "weirdos unknown"; do
        set -- $pair
        SANDBOX_OS_RELEASE="$REPO_ROOT/tests/fixtures/osrelease/$1"
        export SANDBOX_OS_RELEASE
        got=$(distro_family)
        [ "$got" = "$2" ] || fail_with "os-release '$1': expected $2, got $got"
    done
}

@test "distro_family is 'unknown' when os-release is absent" {
    SANDBOX_OS_RELEASE="$TESTDIR/nonexistent"
    [ "$(distro_family)" = "unknown" ]
}

@test "is_wsl detects the microsoft marker" {
    printf 'Linux version 5.15.0-microsoft-standard-WSL2\n' > "$TESTDIR/pv"
    SANDBOX_PROC_VERSION="$TESTDIR/pv" is_wsl
    printf 'Linux version 6.1.0-generic\n' > "$TESTDIR/pv2"
    ! SANDBOX_PROC_VERSION="$TESTDIR/pv2" is_wsl
}

@test "manifest round-trips values with slashes and spaces" {
    mkdir -p "$SRC_DIR" "$BIN_DIR"
    printf 'FROM scratch\n' > "$SRC_DIR/Dockerfile"
    printf '#!/bin/sh\n' > "$BIN_DIR/claude-sandbox"
    SRC_DIR="$TESTDIR/dir with spaces"
    mkdir -p "$SRC_DIR"; printf 'FROM scratch\n' > "$SRC_DIR/Dockerfile"
    manifest_write
    [ "$(manifest_get src_dir)" = "$TESTDIR/dir with spaces" ]
    [ "$(manifest_get agent)" = "claude" ]
    [ "$(manifest_get installer_version)" = "9.9.9" ]
}

@test "manifest_get fails cleanly for a missing key and a missing file" {
    run manifest_get anything
    [ "$status" -ne 0 ]
    mkdir -p "$(manifest_dir)"
    printf 'a=1\n' > "$(manifest_path)"
    run manifest_get b
    [ "$status" -ne 0 ]
    [ "$(manifest_get_or b fallback)" = "fallback" ]
}

@test "is_installed reflects the manifest" {
    ! is_installed || false
    mkdir -p "$(manifest_dir)"; printf 'schema=1\n' > "$(manifest_path)"
    is_installed
}

@test "ensure_on_path appends exactly one guarded block, and only once" {
    PATH=$(path_excluding "$HOME/.local/bin")
    ensure_on_path "$HOME/.local/bin"
    assert_file_contains "$HOME/.bashrc" 'export PATH="$HOME/.local/bin:$PATH"'
    ensure_on_path "$HOME/.local/bin"
    [ "$(grep -c 'agent-sandbox installer' "$HOME/.bashrc")" -eq 1 ]
}

@test "ensure_on_path picks the rc file from \$SHELL" {
    PATH=$(path_excluding "$HOME/.local/bin")
    SHELL=/usr/bin/zsh ensure_on_path "$HOME/.local/bin"
    assert_file_exists "$HOME/.zshrc"
    assert_file_missing "$HOME/.bashrc"
}

@test "ensure_on_path does nothing when the directory is already on PATH" {
    PATH="$HOME/.local/bin:$PATH"
    ensure_on_path "$HOME/.local/bin"
    assert_file_missing "$HOME/.bashrc"
}

@test "ensure_on_path honours --no-path-edit" {
    PATH=$(path_excluding "$HOME/.local/bin")
    NO_PATH_EDIT=1 ensure_on_path "$HOME/.local/bin"
    assert_file_missing "$HOME/.bashrc"
}

# The launcher being un-runnable in this shell, and an rc file needing an edit,
# are different conditions. Installing the second agent is the case where they
# diverge: the marker is already there, nothing is written, and the caller still
# cannot type the launcher's name.
@test "ensure_on_path reports a stale shell PATH even when the rc file is already set up" {
    PATH=$(path_excluding "$HOME/.local/bin")
    ensure_on_path "$HOME/.local/bin"
    [ -n "$PATH_NEEDS_RELOAD" ]

    PATH_NEEDS_RELOAD=''; PATH_EXPORT_LINE=''
    ensure_on_path "$HOME/.local/bin"
    [ -n "$PATH_NEEDS_RELOAD" ] \
        || fail_with "second install said nothing, leaving the launcher un-runnable"
    [ "$PATH_EXPORT_LINE" = 'export PATH="$HOME/.local/bin:$PATH"' ] \
        || fail_with "unexpected export line: $PATH_EXPORT_LINE"
}

@test "--no-path-edit still yields a command the user can run by hand" {
    PATH=$(path_excluding "$HOME/.local/bin")
    NO_PATH_EDIT=1 ensure_on_path "$HOME/.local/bin"
    assert_file_missing "$HOME/.bashrc"
    [ "$PATH_EXPORT_LINE" = 'export PATH="$HOME/.local/bin:$PATH"' ]
}

# The line re-checks $PATH at shell start, which is what makes it safe to have
# in two rc files at once — and stops it stacking on the copy Debian's stock
# ~/.profile adds by itself once ~/.local/bin exists.
@test "the PATH line it writes never stacks a second copy" {
    PATH=$(path_excluding "$HOME/.local/bin")
    ensure_on_path "$HOME/.local/bin"
    cat > "$TESTDIR/count.sh" <<'SH'
. "$HOME/.bashrc"
. "$HOME/.bashrc"
printf '%s' "$PATH" | tr ':' '\n' | grep -cxF "$HOME/.local/bin"
SH
    run bash "$TESTDIR/count.sh"
    assert_success
    [ "$output" = 1 ] || fail_with "expected 1 PATH entry after sourcing twice, got $output"
}

# A bash login shell — every new Terminal window on macOS, every ssh session —
# reads ~/.bash_profile and never ~/.bashrc unless that file sources it. The
# fixture mentions .bashrc in a comment on purpose: a bare mention is not a
# source, and reading it as one is how this silently regresses.
@test "a bash login file that never sources .bashrc gets the block too" {
    PATH=$(path_excluding "$HOME/.local/bin")
    printf '# mine, and it does not source .bashrc\n' > "$HOME/.bash_profile"
    SHELL=/bin/bash ensure_on_path "$HOME/.local/bin"
    assert_file_contains "$HOME/.bashrc" 'agent-sandbox installer'
    assert_file_contains "$HOME/.bash_profile" 'agent-sandbox installer'
}

@test "a login file that already sources .bashrc is left alone" {
    PATH=$(path_excluding "$HOME/.local/bin")
    printf 'if [ -f "$HOME/.bashrc" ]; then\n    . "$HOME/.bashrc"\nfi\n' > "$HOME/.profile"
    SHELL=/bin/bash ensure_on_path "$HOME/.local/bin"
    assert_file_contains "$HOME/.bashrc" 'agent-sandbox installer'
    refute_file_contains "$HOME/.profile" 'agent-sandbox installer'
}

@test "the RHEL one-liner form counts as sourcing .bashrc" {
    PATH=$(path_excluding "$HOME/.local/bin")
    printf '[ -f ~/.bashrc ] && . ~/.bashrc\n' > "$HOME/.bash_profile"
    SHELL=/bin/bash ensure_on_path "$HOME/.local/bin"
    refute_file_contains "$HOME/.bash_profile" 'agent-sandbox installer'
}

# No dotfiles at all: a login shell would read none of the three, so one has
# to be created or the PATH entry is never picked up.
@test "with no dotfiles at all, a login-shell rc file is created" {
    PATH=$(path_excluding "$HOME/.local/bin")
    SHELL=/bin/bash ensure_on_path "$HOME/.local/bin"
    assert_file_contains "$HOME/.profile" 'agent-sandbox installer'
    assert_file_contains "$HOME/.bashrc" 'agent-sandbox installer'
}

@test "install_asset creates, then reports unchanged, then updates" {
    mkdir -p "$SRC_DIR"
    install_asset "$SRC_DIR/Dockerfile" 644 "FROM one" dockerfile_sha
    [ "$FILE_ACTION" = created ]
    install_asset "$SRC_DIR/Dockerfile" 644 "FROM one" dockerfile_sha
    [ "$FILE_ACTION" = unchanged ]
    install_asset "$SRC_DIR/Dockerfile" 644 "FROM two" dockerfile_sha
    [ "$FILE_ACTION" = updated ]
    [ "$(cat "$SRC_DIR/Dockerfile")" = "FROM two" ]
}

@test "install_asset backs up a locally modified file instead of losing it" {
    mkdir -p "$SRC_DIR" "$BIN_DIR"
    install_asset "$SRC_DIR/Dockerfile" 644 "FROM one" dockerfile_sha
    printf '#!/bin/sh\n' > "$BIN_DIR/claude-sandbox"
    manifest_write
    printf 'FROM hand-edited\n' > "$SRC_DIR/Dockerfile"
    install_asset "$SRC_DIR/Dockerfile" 644 "FROM two" dockerfile_sha
    [ "$FILE_ACTION" = replaced ]
    [ "$(cat "$SRC_DIR/Dockerfile")" = "FROM two" ]
    [ "$(cat "$SRC_DIR"/Dockerfile.bak.*)" = "FROM hand-edited" ]
}

@test "install_asset_if_absent never overwrites without --force" {
    mkdir -p "$SRC_DIR"
    install_asset_if_absent "$SRC_DIR/config.toml" 644 "first = true"
    printf 'user = "edited"\n' > "$SRC_DIR/config.toml"
    install_asset_if_absent "$SRC_DIR/config.toml" 644 "first = true"
    [ "$FILE_ACTION" = kept ]
    assert_file_contains "$SRC_DIR/config.toml" 'user = "edited"'
    FORCE=1 install_asset_if_absent "$SRC_DIR/config.toml" 644 "first = true"
    assert_file_contains "$SRC_DIR/config.toml" 'first = true'
}

@test "free_space_gb returns a number for an existing and a missing path" {
    [ -n "$(free_space_gb "$HOME")" ]
    [ -n "$(free_space_gb "$HOME/does/not/exist/yet")" ]
}

@test "sandbox_user prefers the override, then \$USER" {
    [ "$(sandbox_user)" = testuser ]
    unset SANDBOX_FAKE_USER
    USER=realuser
    [ "$(sandbox_user)" = realuser ]
}

# --- the Apptainer runtime -------------------------------------------------

# A stand-in `apptainer` that prints one line and exits as told, ahead of the
# fake on PATH.
apptainer_says() {
    mkdir -p "$TESTDIR/bin"
    printf '#!/bin/sh\nprintf "%%s\\n" "%s"\nexit %s\n' "$1" "${2:-0}" > "$TESTDIR/bin/apptainer"
    chmod +x "$TESTDIR/bin/apptainer"
    PATH="$TESTDIR/bin:$PATH"
}

@test "no runtime named is Docker, and only Docker" {
    unset RUNTIME
    wants_docker; ! wants_apptainer
    RUNTIME=docker;    wants_docker;   ! wants_apptainer
    RUNTIME=apptainer; ! wants_docker; wants_apptainer
    RUNTIME=all;       wants_docker;   wants_apptainer
}

@test "apptainer_version reads the number however the package writes it" {
    apptainer_says 'apptainer version 1.4.5'
    [ "$(apptainer_version)" = 1.4.5 ]
    apptainer_says 'apptainer version 1.6.1-1.el9'
    [ "$(apptainer_version)" = 1.6.1 ]
    apptainer_says 'apptainer version 1.3.0-rc.2'
    [ "$(apptainer_version)" = 1.3.0 ]
    apptainer_says '1.2.5'
    [ "$(apptainer_version)" = 1.2.5 ]
    # And not for another program under the name: a link to SingularityCE.
    apptainer_says 'singularity-ce version 4.1.0'
    ! apptainer_version
}

@test "apptainer_version fails for a command that does not run, or says nothing with a number in it" {
    # The fake on PATH is a file, and is not an Apptainer: having the name
    # on PATH proves nothing.
    command -v apptainer >/dev/null
    ! apptainer_version || false
    apptainer_says 'apptainer version 1.4.5' 1
    ! apptainer_version || false
    apptainer_says 'command not found'
    ! apptainer_version
}

@test "the oldest usable Apptainer is 1.2" {
    ! version_gt "$APPTAINER_MIN" 1.2 || false
    ! version_gt "$APPTAINER_MIN" 1.2.0 || false
    ! version_gt "$APPTAINER_MIN" 1.10.0 || false
    version_gt "$APPTAINER_MIN" 1.1.9
    version_gt "$APPTAINER_MIN" 1.0.3
}

@test "host_arch knows the two architectures a profile exists for" {
    [ "$(SANDBOX_FAKE_UNAME_M=x86_64 host_arch)" = amd64 ]
    [ "$(SANDBOX_FAKE_UNAME_M=aarch64 host_arch)" = arm64 ]
    [ "$(SANDBOX_FAKE_UNAME_M=arm64 host_arch)" = arm64 ]
    [ -z "$(SANDBOX_FAKE_UNAME_M=riscv64 host_arch)" ]
    [ -z "$(SANDBOX_FAKE_UNAME_M=i686 host_arch)" ]
}

@test "a manifest with no runtimes line is a Docker install; no manifest is no install" {
    [ -z "$(manifest_runtimes)" ]
    ! manifest_has_runtime docker || false
    mkdir -p "$(manifest_dir)"
    printf 'schema=1\nagent=claude\n' > "$(manifest_path)"
    [ "$(manifest_runtimes)" = docker ]
    manifest_has_runtime docker
    ! manifest_has_runtime apptainer || false
    printf 'schema=1\nruntimes=docker apptainer\n' > "$(manifest_path)"
    manifest_has_runtime docker
    manifest_has_runtime apptainer
    printf 'schema=1\nruntimes=apptainer\n' > "$(manifest_path)"
    ! manifest_has_runtime docker
}

@test "the definition file is the shipped one, with one line different when Apptainer goes in" {
    ASSET_DEF=$(cat "$REPO_ROOT/install/claude.def")
    SIF_NESTED=''
    [ "$(def_content)" = "$ASSET_DEF" ]
    SIF_NESTED=1
    def_content > "$TESTDIR/nested.def"; printf '\n' >> "$TESTDIR/nested.def"
    [ "$(diff "$REPO_ROOT/install/claude.def" "$TESTDIR/nested.def" | grep -c '^[<>]')" -eq 2 ]
    grep -q -x '    export WITH_APPTAINER="1"' "$TESTDIR/nested.def"
    [ "$(def_base_image)" = 'node:24-slim' ]
    # Not by a pattern substitution on the whole text: bash 3.2 needs most of
    # a minute for one in a text this size, which is what macOS's CI job ran.
    ! grep -v -h '^[[:space:]]*#' "$REPO_ROOT/src/lib/common.sh" "$REPO_ROOT/src/claude.sh" "$REPO_ROOT/src/codex.sh" \
        | grep -n -E '\$\{ASSET_[A-Z_]+/' \
        || fail_with "a pattern substitution over a whole embedded asset"
    # A definition with no such line is a broken installer, said as one, and
    # never an image quietly built without what was asked for.
    ASSET_DEF='Bootstrap: docker'
    run def_content
    assert_failure
    assert_output_contains 'no WITH_APPTAINER line'
}

@test "others_can_write reads the group's and everyone's write bits, and nothing else" {
    : > "$TESTDIR/f"
    local mode
    for mode in 600 644 755 700 444 4755; do
        chmod "$mode" "$TESTDIR/f"
        ! others_can_write "$TESTDIR/f" || fail_with "mode $mode was called writable by others"
    done
    for mode in 664 646 666 777 620 602; do
        chmod "$mode" "$TESTDIR/f"
        others_can_write "$TESTDIR/f" || fail_with "mode $mode was not called writable by others"
    done
}

@test "private_dir makes a directory nobody else can read, and closes one that was opened" {
    run private_dir "$TESTDIR/state/claude-config"
    assert_success
    assert_file_mode 700 "$TESTDIR/state/claude-config"
    chmod 755 "$TESTDIR/state/claude-config"
    run private_dir "$TESTDIR/state/claude-config"
    assert_success
    assert_output_contains 'was open to other users (mode 755)'
    assert_file_mode 700 "$TESTDIR/state/claude-config"
    run private_dir "$TESTDIR/state/claude-config"
    [ -z "$output" ]
}

@test "profile_dirs lists this agent's login profiles, by the launcher's naming rule" {
    local state
    state=$(apptainer_state_dir)
    mkdir -p "$state/claude-profile-work" "$state/claude-profile-a_1" "$state/claude-profile-bad-name" \
        "$state/claude-profile-_x" "$state/claude-profile-Caps" "$state/codex-profile-work" \
        "$state/claude-config" "$state/claude-profile-$(printf 'x%.0s' 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3)"
    : > "$state/claude-profile-file"
    [ "$(profile_dirs | sort | tr '\n' ' ')" = 'claude-profile-a_1 claude-profile-work ' ] \
        || fail_with "listed: $(profile_dirs | tr '\n' ' ')"
    AGENT=codex
    [ "$(profile_dirs)" = 'codex-profile-work' ]
}

@test "the sidecar beside an image is read as plain key=value, and a missing one is empty" {
    [ -z "$(sidecar_get def_sha)" ]
    ! sif_is_current abc || false
    mkdir -p "$(apptainer_state_dir)"
    printf 'def_sha=abc\ninstaller_version=9.9.9\napptainer=1\n' > "$(sif_path).labels"
    [ "$(sidecar_get def_sha)" = abc ]
    [ "$(sidecar_get apptainer)" = 1 ]
    [ -z "$(sidecar_get nothing)" ]
    # The record alone is not an image.
    ! sif_is_current abc || false
    : > "$(sif_path)"
    sif_is_current abc
    ! sif_is_current abd
}

@test "the manifest carries a runtime's lines over when a run was for the other one" {
    mkdir -p "$SRC_DIR" "$BIN_DIR"
    printf 'FROM scratch\n' > "$SRC_DIR/Dockerfile"
    printf 'Bootstrap: docker\n' > "$SRC_DIR/claude.def"
    printf '#!/bin/sh\n' > "$BIN_DIR/claude-sandbox"
    WITH_APPTAINER=1 RUNTIME='' manifest_write
    [ "$(manifest_get runtimes)" = docker ]
    [ "$(manifest_get apptainer)" = 1 ]
    local df_sha
    df_sha=$(manifest_get dockerfile_sha)
    # A run for Apptainer: Docker's lines are as they were.
    printf 'FROM changed\n' > "$SRC_DIR/Dockerfile"
    WITH_APPTAINER='' SIF_NESTED='' RUNTIME=apptainer manifest_write
    [ "$(manifest_get runtimes)" = 'docker apptainer' ]
    [ "$(manifest_get dockerfile_sha)" = "$df_sha" ]
    [ "$(manifest_get apptainer)" = 1 ]
    [ "$(manifest_get def)" = "$SRC_DIR/claude.def" ]
    local def_sha
    def_sha=$(manifest_get def_sha)
    # And a plain run afterwards: Apptainer's are.
    printf 'Bootstrap: changed\n' > "$SRC_DIR/claude.def"
    WITH_APPTAINER='' RUNTIME='' manifest_write
    [ "$(manifest_get runtimes)" = 'docker apptainer' ]
    [ "$(manifest_get def_sha)" = "$def_sha" ]
    [ "$(manifest_get apptainer)" = '' ]
    [ "$(manifest_get dockerfile_sha)" != "$df_sha" ]
}

# What a purge was shown, something else there by the time of the yes, and the
# purge. Each login has a file in it that says whose it is.
purge_after() {
    purge_find_dirs
    purge_show_dirs 2> "$TESTDIR/list"
    "$@"
    run purge_delete
    assert_success
    assert_output_contains 'left every directory as it is: what is there is not what you were shown'
}
login() { mkdir -p "$1"; echo token > "$1/.credentials.json"; }
kept() { [ -f "$1/.credentials.json" ] || fail_with "the login in $1 went"; }

@test "purge: what is there is deleted, where it is what was shown" {
    local state; state=$(apptainer_state_dir)
    login "$state/claude-local"; login "$TESTDIR/far"
    ln -s "$TESTDIR/far" "$state/claude-config"
    purge_find_dirs
    purge_show_dirs 2> "$TESTDIR/list"
    assert_file_contains "$TESTDIR/list" "a link to $(cd "$TESTDIR/far" && pwd -P), which is deleted with it"
    run purge_delete
    assert_success
    [ ! -e "$TESTDIR/far" ] && [ ! -L "$state/claude-config" ] && [ ! -e "$state/claude-local" ] || fail_with "something is left: $output"
}

@test "purge: nothing is deleted when a login's link leads elsewhere by then" {
    local state; state=$(apptainer_state_dir)
    login "$state/claude-local"; login "$TESTDIR/shown"; login "$TESTDIR/other"
    ln -s "$TESTDIR/shown" "$state/claude-config"
    turn() { rm "$state/claude-config"; ln -s "$TESTDIR/other" "$state/claude-config"; }
    purge_after turn
    kept "$TESTDIR/shown"; kept "$TESTDIR/other"; kept "$state/claude-local"
}

@test "purge: nothing is deleted when what the list said is left would not be any more" {
    local state; state=$(apptainer_state_dir)
    # Left because another is kept in the same place.
    login "$TESTDIR/shared"; login "$TESTDIR/other"; mkdir -p "$state"
    ln -s "$TESTDIR/shared" "$state/claude-config"
    ln -s "$TESTDIR/shared" "$state/codex-config"
    turn() { rm "$state/codex-config"; ln -s "$TESTDIR/other" "$state/codex-config"; }
    purge_after turn
    assert_file_contains "$TESTDIR/list" 'is kept in the same place'
    kept "$TESTDIR/shared"
    # Left because it is the home directory.
    rm "$state/claude-config" "$state/codex-config"
    login "$TESTDIR/home-was"; mkdir -p "$TESTDIR/home-now"
    export SANDBOX_STATE_DIR="$TESTDIR/apart"; state=$(apptainer_state_dir); mkdir -p "$state"
    ln -s "$TESTDIR/home-was" "$TESTDIR/home-link"; HOME="$TESTDIR/home-link"
    ln -s "$TESTDIR/home-was" "$state/claude-config"
    turn() { rm "$TESTDIR/home-link"; ln -s "$TESTDIR/home-now" "$TESTDIR/home-link"; }
    purge_after turn
    assert_file_contains "$TESTDIR/list" 'which is no login'
    kept "$TESTDIR/home-was"
    # Left because it could not be followed.
    rm "$state/claude-config"; ln -s "$TESTDIR/nowhere" "$state/claude-config"
    turn() { login "$TESTDIR/nowhere"; }
    purge_after turn
    assert_file_contains "$TESTDIR/list" 'cannot be followed'
    kept "$TESTDIR/nowhere"
}

@test "purge: nothing is deleted when the directory of all the logins is another by then" {
    local state; state=$(apptainer_state_dir)
    login "$TESTDIR/one/claude-config"; login "$TESTDIR/two/claude-config"
    mkdir -p "${state%/*}"; ln -s "$TESTDIR/one" "$state"
    turn() { rm "$state"; ln -s "$TESTDIR/two" "$state"; }
    purge_after turn
    kept "$TESTDIR/one/claude-config"; kept "$TESTDIR/two/claude-config"
}

@test "purge: nothing is deleted when there is a login more, or one less, than was shown" {
    local state; state=$(apptainer_state_dir)
    login "$state/claude-config"; login "$state/claude-local"
    turn() { login "$state/claude-profile-new"; }
    purge_after turn
    kept "$state/claude-config"; kept "$state/claude-profile-new"
    turn() { mv "$state/claude-local" "$state/put-away"; }
    purge_after turn
    kept "$state/claude-config"; kept "$state/put-away"
}

@test "purge: where no directory was shown, not a word about directories" {
    # Claude under Docker, on a machine that has Codex under Apptainer.
    local state; state=$(apptainer_state_dir)
    login "$state/codex-config"
    purge_find_dirs
    [ -z "$PURGE_DIRS" ] || fail_with "Codex's login is not Claude's to purge: $PURGE_DIRS"
    run purge_delete
    assert_success
    refute_output_contains 'director'
    kept "$state/codex-config"
}

@test "remove_through: a path that leads elsewhere than the caller found is left" {
    login "$TESTDIR/found"; login "$TESTDIR/other"
    ln -s "$TESTDIR/other" "$TESTDIR/link"
    ! remove_through "$TESTDIR/link" "$(cd "$TESTDIR/found" && pwd -P)" || fail_with "said to be deleted"
    ! remove_through "$TESTDIR/link" '' || fail_with "a link was taken for a directory"
    kept "$TESTDIR/found"; kept "$TESTDIR/other"
    remove_through "$TESTDIR/link" "$(cd "$TESTDIR/other" && pwd -P)"
    [ ! -e "$TESTDIR/other" ] && [ ! -L "$TESTDIR/link" ]
}
