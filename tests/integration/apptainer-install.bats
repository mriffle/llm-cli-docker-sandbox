#!/usr/bin/env bats
# The installers and the Apptainer runtime, against a fake apptainer.
#
# Two things are tested here. The first is the larger one: a Docker user must
# see no change (APPTAINER-PLAN.md, D15 to D17 and section 5.10). No --runtime
# means Docker, on every machine; the installer never sets up Apptainer
# unasked, never rebuilds an Apptainer image on a plain upgrade, and on a
# machine with no Apptainer says exactly what v1.8.1 said. The second is what
# `--runtime apptainer` does: the checks it makes of a machine before it
# installs anything, the image build, the directories that take the place of
# Docker's volumes, the manifest, and --check, --uninstall and --purge.
#
# The fake apptainer is a command that is not there until a test sets
# FAKE_APPTAINER=1, so every other test file runs on a machine without one.

load '../helper'

setup() {
    common_setup
    # Apptainer is refused anywhere but Linux, so these are about Linux
    # wherever the suite runs. The tests of the refusal say Darwin themselves.
    export SANDBOX_FAKE_UNAME_S=Linux
}
teardown() { common_teardown; }

STATE() { printf '%s/.local/share/agent-sandbox/apptainer' "$HOME"; }
SIF() { printf '%s/%s.sif' "$(STATE)" "${1:-claude}"; }
DEF() { printf '%s/%s-sandbox/%s.def' "$HOME" "${1:-claude}" "${1:-claude}"; }
DF() { printf '%s/claude-sandbox/Dockerfile' "$HOME"; }
LAUNCHER() { printf '%s/.local/bin/claude-sandbox' "$HOME"; }
MANIFEST() { printf '%s/.local/share/agent-sandbox/%s.manifest' "$HOME" "${1:-claude}"; }
BUILD_DIR() { printf '%s/agent-sandbox-build-%s-%s' "$SANDBOX_APPTAINER_TMPDIR" "$(id -u)" "${1:-claude}"; }
manifest_value() { sed -n "s/^$1=//p" "$(MANIFEST "${2:-claude}")"; }

# Nothing of an install is on this machine: not for Docker, not for Apptainer.
assert_nothing_installed() {
    assert_file_missing "$(MANIFEST)"
    assert_file_missing "$(LAUNCHER)"
    assert_file_missing "$(DEF)"
    assert_file_missing "$(DF)"
    [ ! -e "$(STATE)" ] || fail_with "the Apptainer state directory was created: $(STATE)"
    [ ! -e "$(BUILD_DIR)" ] || fail_with "the build directory was left behind: $(BUILD_DIR)"
}

# How many images the fake apptainer was asked to build that were not the
# installer's two-line trial.
real_builds() { grep -c "apptainer build .*\.sif\.new\." "$FAKE_APPTAINER_LOG" || true; }
trial_builds() { grep -c "apptainer build .*/trial\.sif " "$FAKE_APPTAINER_LOG" || true; }

# The v1.8.1 installer, as released.
# Through the stand-in docker itself, wherever it keeps them.
docker_volume_exists() { docker volume inspect "$1" >/dev/null 2>&1; }
old_installer() { printf '%s/tests/fixtures/v1.8.1/%s.sh' "$REPO_ROOT" "${1:-claude}"; }

# ---------------------------------------------------------------------------
# No --runtime means Docker, and the installer never turns to Apptainer (D15)
# ---------------------------------------------------------------------------

@test "no flag: with Apptainer here and no docker, the error is Docker's, then a pointer, and nothing else happens" {
    FAKE_APPTAINER=1 PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'Docker is not installed'
    assert_output_contains 'apt-get install -y docker.io'
    # The pointer: the installer command with the runtime in it, the launch
    # flag, the variable, and that it is a separate set of logins.
    assert_output_contains 'Apptainer 1.4.5 is installed on this machine. To use it instead:'
    assert_output_contains '/install/claude.sh | bash -s -- --runtime apptainer'
    assert_output_contains 'claude-sandbox --sandbox-runtime=apptainer'
    assert_output_contains 'export SANDBOX_RUNTIME=apptainer'
    assert_output_contains "It keeps its own logins and memory, separate from Docker's."
    # A cheap look, and no more: nothing was started and nothing was built.
    [ "$(apptainer_log)" = 'apptainer --version' ] || fail_with "apptainer was asked more than its version: $(apptainer_log)"
    assert_nothing_installed
}

# v1.8.1's message without its last two lines, which recommended rootless Docker.
# No session there can change a project, and it is not said any more.
without_rootless() { printf '%s\n' "$1" | grep -v -e 'prefer rootless Docker:' -e 'engine/security/rootless/'; }

@test "no flag: the pointer comes after Docker's own message, which is v1.8.1's word for word" {
    PATH="$(path_without docker)" run bash "$(old_installer)"
    local was; was=$(without_rootless "$output")
    assert_status 10
    FAKE_APPTAINER=1 PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    case "$output" in
        "$was"*) ;;
        *) fail_with "the output does not begin with v1.8.1's message" ;;
    esac
    [ "${output#"$was"}" = '

Apptainer 1.4.5 is installed on this machine. To use it instead:
  curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --runtime apptainer
and then start sessions with
  claude-sandbox --sandbox-runtime=apptainer
or put `export SANDBOX_RUNTIME=apptainer` in your shell profile.
It keeps its own logins and memory, separate from Docker'"'"'s.' ] || fail_with "what follows Docker's message is not the pointer"
}

@test "no flag: with Apptainer here and the docker daemon down, exit 11 and the same pointer" {
    FAKE_APPTAINER=1 FAKE_DOCKER_INFO_RC=1 run_install claude
    assert_status 11
    assert_output_contains 'the daemon is not running'
    assert_output_contains 'Apptainer 1.4.5 is installed on this machine. To use it instead:'
    assert_output_contains '| bash -s -- --runtime apptainer'
    [ "$(apptainer_log)" = 'apptainer --version' ]
    assert_nothing_installed
}

@test "no flag: on a machine with no Apptainer, every Docker failure reads exactly as it did in v1.8.1" {
    # Compared whole, both streams together, for each way Docker fails and on
    # each platform. The fake apptainer is on PATH and is not an Apptainer.
    local kind was
    for kind in Linux Darwin; do
        SANDBOX_FAKE_UNAME_S=$kind PATH="$(path_without docker)" run bash "$(old_installer)"
        was="$status:$(without_rootless "$output")"
        SANDBOX_FAKE_UNAME_S=$kind PATH="$(path_without docker)" run bash "$(installer claude)"
        [ "$status:$output" = "$was" ] || fail_with "docker missing on $kind does not read as in v1.8.1"

        SANDBOX_FAKE_UNAME_S=$kind FAKE_DOCKER_INFO_RC=1 run bash "$(old_installer)"
        was="$status:$output"
        SANDBOX_FAKE_UNAME_S=$kind FAKE_DOCKER_INFO_RC=1 run bash "$(installer claude)"
        [ "$status:$output" = "$was" ] || fail_with "a stopped daemon on $kind does not read as in v1.8.1"

        SANDBOX_FAKE_UNAME_S=$kind FAKE_DOCKER_INFO_RC=1 FAKE_DOCKER_INFO_OUT='permission denied while trying to connect' run bash "$(old_installer)"
        was="$status:$output"
        SANDBOX_FAKE_UNAME_S=$kind FAKE_DOCKER_INFO_RC=1 FAKE_DOCKER_INFO_OUT='permission denied while trying to connect' run bash "$(installer claude)"
        [ "$status:$output" = "$was" ] || fail_with "a refused socket on $kind does not read as in v1.8.1"
    done
    # And with not even the file on PATH.
    PATH="$(path_without docker)" run bash "$(old_installer codex)"
    was="$status:$(without_rootless "$output")"
    PATH="$(path_without docker apptainer singularity)" run bash "$(installer codex)"
    [ "$status:$output" = "$was" ] || fail_with "docker missing, for Codex, does not read as in v1.8.1"
    assert_apptainer_untouched
}

@test "no flag: on macOS there is no pointer, whatever is on PATH" {
    SANDBOX_FAKE_UNAME_S=Darwin PATH="$(path_without docker)" run bash "$(old_installer)"
    local was="$status:$output"
    FAKE_APPTAINER=1 SANDBOX_FAKE_UNAME_S=Darwin PATH="$(path_without docker)" run bash "$(installer claude)"
    [ "$status:$output" = "$was" ] || fail_with "the macOS error changed because an apptainer command exists"
    assert_apptainer_untouched
}

@test "no flag: with Docker and Apptainer both usable, Docker is set up and Apptainer is not so much as asked" {
    FAKE_APPTAINER=1 run_install claude
    assert_success
    assert_docker_ran 'build'
    assert_apptainer_untouched
    refute_output_contains 'Apptainer'
    refute_output_contains 'apptainer'
    assert_file_exists "$(DF)"
    assert_file_missing "$(DEF)"
    [ ! -e "$(STATE)" ]
    [ "$(manifest_value runtimes)" = docker ]
}

@test "no flag: SANDBOX_RUNTIME in the environment is the launcher's, and changes nothing here" {
    FAKE_APPTAINER=1 SANDBOX_RUNTIME=apptainer run_install claude
    assert_success
    assert_docker_ran 'build'
    assert_apptainer_untouched
    [ "$(manifest_value runtimes)" = docker ]
}

@test "no flag: RUNTIME in the environment, some other tool's, chooses nothing either" {
    # The installer keeps the runtime in a variable of this name, and once
    # took whatever the caller had exported under it for a --runtime flag.
    FAKE_APPTAINER=1 RUNTIME=apptainer run_install claude
    assert_success
    assert_docker_ran 'build'
    assert_apptainer_untouched
    [ "$(manifest_value runtimes)" = docker ]

    # A value that is no runtime of ours stopped a Docker user's upgrade
    # with "unknown runtime", exit 64.
    : > "$FAKE_DOCKER_LOG"
    RUNTIME=podman run_install claude
    assert_success
    refute_output_contains 'unknown runtime'
    [ "$(manifest_value runtimes)" = docker ]

    # And any value at all made --uninstall refuse, as if --runtime had
    # been given with it.
    RUNTIME=podman run_install claude --uninstall
    assert_success
    refute_output_contains 'takes no --runtime'
    assert_file_missing "$(LAUNCHER)"
}

@test "--runtime apptainer: a build directory named in the environment is not the installer's to use or to wipe" {
    # Its own note of where it is building, and of the image half made. From
    # the environment, the first was built in and then removed whole, and
    # the second removed.
    local theirs="$TESTDIR/somebody-elses"
    mkdir -p "$theirs"
    : > "$theirs/keep" ; : > "$theirs/image"
    FAKE_APPTAINER=1 SANDBOX_BUILD_DIR="$theirs" SIF_NEW="$theirs/image" run_install claude --runtime apptainer
    assert_success
    assert_file_exists "$(SIF)"
    assert_file_exists "$theirs/keep"
    assert_file_exists "$theirs/image"
    [ -z "$(ls "$theirs" | grep -v -e '^keep$' -e '^image$')" ] \
        || fail_with "the installer wrote into $theirs: $(ls "$theirs")"
}

@test "--runtime apptainer: a half-made image named in the environment is not removed, whichever way the run ends" {
    # `SIF_NEW` is the installer's own note of the image it is building, and
    # what it removes on its way out. A run that builds sets it afresh; one
    # that has nothing to build, or stops before it builds, does not.
    local theirs="$TESTDIR/somebody-elses"
    mkdir -p "$theirs"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    : > "$theirs/image"
    FAKE_APPTAINER=1 SIF_NEW="$theirs/image" run_install claude --runtime apptainer
    assert_success
    assert_output_contains 'is up to date'
    assert_file_exists "$theirs/image"
    # A build that fails.
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_RC=1 SIF_NEW="$theirs/image" run_install claude --runtime apptainer --force
    [ "$status" -ne 0 ] || fail_with "the build did not fail; the test proves nothing"
    assert_file_exists "$theirs/image"
}

@test "no flag: an Apptainer too old to use is named as that, with no commands offered" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_VERSION=1.1.9 PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'Docker is not installed'
    assert_output_contains 'Apptainer 1.1.9 is installed on this machine, but the sandbox needs 1.2 or later'
    refute_output_contains '--runtime apptainer'
    refute_output_contains 'SANDBOX_RUNTIME'
}

@test "no flag: SingularityCE is named as that, with no commands offered" {
    FAKE_SINGULARITY=1 PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_status 10
    assert_output_contains 'Docker is not installed'
    assert_output_contains 'SingularityCE is installed on this machine (singularity-ce version 4.1.0)'
    assert_output_contains 'does not support it'
    refute_output_contains '--runtime apptainer'
    refute_output_contains 'SANDBOX_RUNTIME'
    assert_nothing_installed
}

# ---------------------------------------------------------------------------
# A runtime that was named and cannot be used is an error, never a fallback
# ---------------------------------------------------------------------------

@test "--runtime apptainer: not installed is exit 10, says how to get it, and installs nothing" {
    PATH="$(path_without apptainer singularity)" run bash "$(installer claude)" --runtime apptainer
    assert_status 10
    assert_output_contains 'Apptainer is not installed (no `apptainer` on PATH).'
    assert_output_contains 'module load apptainer'
    assert_output_contains 're-run this installer with --runtime apptainer'
    # Docker works on this machine, and the user is told the plain command
    # uses it. It was not set up: they asked for Apptainer.
    assert_output_contains 'Docker is available on this machine, and the installer uses it when no'
    assert_output_contains '/install/claude.sh | bash'
    refute_docker_ran 'build'
    assert_nothing_installed
}

@test "--runtime apptainer: with no Docker either, the error is about Apptainer alone" {
    PATH="$(path_without docker apptainer singularity)" run bash "$(installer claude)" --runtime apptainer
    assert_status 10
    assert_output_contains 'Apptainer is not installed'
    refute_output_contains 'Docker'
    assert_nothing_installed
}

@test "--runtime apptainer: an apptainer command that does not run is exit 11" {
    # On PATH, and answering nothing: installed, and not usable.
    run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains '`apptainer --version` fails'
    assert_nothing_installed
}

@test "--runtime apptainer: a version below 1.2 is exit 11, and says why that version" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_VERSION=1.1.9 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'Apptainer 1.1.9 is too old: the sandbox needs 1.2 or later.'
    [ "$(apptainer_log)" = 'apptainer --version' ]
    assert_nothing_installed
    # 1.2 itself, and versions written the way packages write them, pass.
    FAKE_APPTAINER=1 FAKE_APPTAINER_VERSION=1.2.0 run_install claude --runtime apptainer --no-build
    assert_success
    FAKE_APPTAINER=1 FAKE_APPTAINER_VERSION=1.10.0-1.el9 run_install claude --runtime apptainer --no-build
    assert_success
}

@test "--runtime apptainer: SingularityCE is refused by name, and nothing is built or run with it" {
    FAKE_SINGULARITY=1 PATH="$(path_without apptainer)" run bash "$(installer claude)" --runtime apptainer
    assert_status 10
    assert_output_contains 'SingularityCE was found here (singularity-ce version 4.1.0), and it is not supported.'
    refute_output_contains 'Apptainer is not installed'
    assert_apptainer_untouched
    assert_nothing_installed
}

@test "--runtime apptainer: SingularityCE under Apptainer's name is refused by what it says it is" {
    # An `apptainer` that is a link to SingularityCE was taken for Apptainer
    # by the first number in its answer.
    FAKE_APPTAINER=1 FAKE_APPTAINER_SAYS='singularity-ce version 4.1.0' PATH="$(path_without singularity)" \
        run bash "$(installer claude)" --runtime apptainer
    assert_status 10
    assert_output_contains 'SingularityCE was found here (singularity-ce version 4.1.0), and it is not supported.'
    refute_output_contains 'Apptainer is not installed'
    assert_nothing_installed
    # With no runtime named and Docker unusable, it is not offered either.
    FAKE_DOCKER_INFO_RC=1 FAKE_APPTAINER=1 FAKE_APPTAINER_SAYS='singularity-ce version 4.1.0' \
        PATH="$(path_without singularity)" run bash "$(installer claude)"
    assert_output_contains 'SingularityCE is installed on this machine (singularity-ce version 4.1.0)'
    refute_output_contains '--runtime apptainer'
}

@test "--runtime apptainer: a machine with both commands is an Apptainer machine" {
    FAKE_APPTAINER=1 FAKE_SINGULARITY=1 run_install claude --runtime apptainer
    assert_success
    refute_output_contains 'SingularityCE'
    assert_file_exists "$(SIF)"
}

@test "--runtime apptainer: refused on macOS, however usable the command looks" {
    FAKE_APPTAINER=1 SANDBOX_FAKE_UNAME_S=Darwin run_install claude --runtime apptainer
    assert_status 10
    assert_output_contains 'The Apptainer runtime needs Linux.'
    assert_output_contains 'Leave --runtime out'
    assert_apptainer_untouched
    assert_nothing_installed
    FAKE_APPTAINER=1 SANDBOX_FAKE_UNAME_S=Darwin run_install claude --runtime all
    assert_status 10
    assert_nothing_installed
}

@test "--runtime apptainer: a machine with no seccomp profile for it is refused" {
    FAKE_APPTAINER=1 SANDBOX_FAKE_UNAME_M=riscv64 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'not available on this kind of machine (riscv64)'
    assert_nothing_installed
}

@test "--runtime docker: is the same as no flag, when Docker works and when it does not" {
    run_install claude --runtime docker
    assert_success
    assert_docker_ran 'build'
    [ "$(manifest_value runtimes)" = docker ]
    assert_file_missing "$(DEF)"
    PATH="$(path_without docker)" run bash "$(installer claude)" --runtime=docker
    assert_status 10
    assert_output_contains 'Docker is not installed'
    FAKE_DOCKER_INFO_RC=1 run_install claude --runtime docker
    assert_status 11
}

@test "--runtime all: both must be usable, and with either one not, nothing is set up for the other" {
    # Docker missing: its message, the pointer to Apptainer alone, exit 10.
    FAKE_APPTAINER=1 PATH="$(path_without docker)" run bash "$(installer claude)" --runtime all
    assert_status 10
    assert_output_contains 'Docker is not installed'
    assert_output_contains '| bash -s -- --runtime apptainer'
    [ "$(real_builds)" -eq 0 ] && [ "$(trial_builds)" -eq 0 ]
    assert_nothing_installed
    # Apptainer missing: its message, and that Docker alone would work.
    run_install claude --runtime all
    assert_status 11
    assert_output_contains '`apptainer --version` fails'
    assert_output_contains 'Docker is usable on this machine: --runtime docker, or no --runtime at all'
    refute_docker_ran 'build'
    assert_nothing_installed
    # Both missing: both said, and neither offered.
    PATH="$(path_without docker apptainer singularity)" run bash "$(installer claude)" --runtime all
    assert_status 10
    assert_output_contains 'Docker is not installed'
    assert_output_contains 'Apptainer is not installed'
    refute_output_contains 'To use it instead'
    refute_output_contains 'Docker is usable'
    # An Apptainer that fails its real test stops Docker being set up too.
    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_SECCOMP=0 run_install claude --runtime all
    assert_status 11
    refute_docker_ran 'build'
    assert_nothing_installed
}

@test "--runtime all: with Docker unusable and Apptainer too, the Apptainer that has just failed is not pointed at" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_VERSION=1.0.0 PATH="$(path_without docker)" run bash "$(installer claude)" --runtime all
    assert_status 10
    assert_output_contains 'Docker is not installed'
    # Its own refusal, said once, and not as somewhere to turn.
    assert_output_contains 'Apptainer 1.0.0 is too old: the sandbox needs'
    refute_output_contains 'Apptainer 1.0.0 is installed on this machine'
    refute_output_contains 'so it cannot be used here instead'
    assert_nothing_installed
    # The check on the check: named alone, Docker's failure does point at it.
    FAKE_APPTAINER=1 FAKE_APPTAINER_VERSION=1.0.0 PATH="$(path_without docker)" run bash "$(installer claude)"
    assert_output_contains 'Apptainer 1.0.0 is installed on this machine'
}

@test "--runtime all: sets up both, and records both" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    assert_success
    assert_docker_ran 'build'
    [ "$(real_builds)" -eq 1 ]
    assert_file_exists "$(DF)"
    assert_file_exists "$(DEF)"
    assert_file_exists "$(SIF)"
    [ "$(manifest_value runtimes)" = 'docker apptainer' ]
    [ "$(manifest_value dockerfile)" = "$(DF)" ]
    [ "$(manifest_value def)" = "$(DEF)" ]
}

@test "--runtime: a value it does not know, or none, changes nothing" {
    run_install claude --runtime podman
    assert_status 64
    assert_output_contains 'unknown runtime: podman'
    assert_output_contains '--runtime takes docker, apptainer or all.'
    # An empty one is an unset variable in somebody's script, not a wish for
    # Docker; and with --uninstall it is a runtime named all the same.
    local flag
    for flag in --runtime= --runtime; do
        run_install claude "$flag"
        assert_failure
        assert_output_contains '--runtime needs docker, apptainer or all'
        assert_file_missing "$(MANIFEST)"
    done
    run_install claude --runtime ''
    assert_failure
    run_install claude
    assert_success
    run_install claude --uninstall --runtime=
    assert_failure
    [ -f "$(MANIFEST)" ] || fail_with "an --uninstall with an empty runtime went ahead"
}

@test "--help documents --runtime, and there is no way to import an image" {
    run_install claude --help
    assert_success
    assert_output_contains '--runtime NAME'
    assert_output_contains 'docker (the default)'
    assert_output_contains '--sandbox-runtime=apptainer'
    # Images are built on the machine that runs them (D10).
    refute_output_contains 'import'
    ! grep -q -e '--import-sif' "$(installer claude)" "$(installer codex)"
}

# ---------------------------------------------------------------------------
# What a machine's Apptainer must be seen to do before anything is installed
# ---------------------------------------------------------------------------

@test "a machine that can run containers and cannot build one is told so, before any real build" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_NO_BUILD=1 run_install claude --runtime apptainer
    assert_status 11
    # Nothing in the machine's settings explains it, so nothing is guessed,
    # not even that it is the account's doing: the trial build is also the
    # first fetch of the base image. The trial is named, where it works is
    # named, and Apptainer's own error is shown.
    assert_output_contains 'Apptainer is installed, but a trial build of an image failed here.'
    refute_output_contains 'this account cannot build'
    assert_output_contains 'A trial build of a two-line image failed.'
    assert_output_contains 'SANDBOX_APPTAINER_TMPDIR names another local'
    assert_output_contains 'mount namespace requires privileges'
    # The real image was never attempted, and no way round is offered (D10).
    [ "$(trial_builds)" -eq 1 ] && [ "$(real_builds)" -eq 0 ]
    refute_output_contains 'import'
    refute_output_contains 'copy'
    assert_nothing_installed
}

@test "cannot build: user namespaces turned off is named, with the setting an administrator would change" {
    printf '0\n' > "$SANDBOX_FAKE_PROC_SYS/user/max_user_namespaces"
    FAKE_APPTAINER=1 FAKE_APPTAINER_NO_BUILD=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'Apptainer is installed, but this account cannot build an image with it.'
    assert_output_contains 'Unprivileged user namespaces are turned off on this machine'
    assert_output_contains 'sysctl -w user.max_user_namespaces=15000'
    refute_output_contains 'A trial build of a two-line image failed.'

    printf '63000\n' > "$SANDBOX_FAKE_PROC_SYS/user/max_user_namespaces"
    printf '0\n' > "$SANDBOX_FAKE_PROC_SYS/kernel/unprivileged_userns_clone"
    FAKE_APPTAINER=1 FAKE_APPTAINER_NO_BUILD=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'sysctl -w kernel.unprivileged_userns_clone=1'
    assert_nothing_installed
}

@test "cannot build: AppArmor restricting user namespaces, with no profile for Apptainer, is named" {
    # Ubuntu 23.10 and later with Ubuntu's own apptainer package.
    printf '1\n' > "$SANDBOX_FAKE_PROC_SYS/kernel/apparmor_restrict_unprivileged_userns"
    FAKE_APPTAINER=1 FAKE_APPTAINER_NO_BUILD=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'kernel.apparmor_restrict_unprivileged_userns is 1'
    assert_output_contains 'there is no profile for Apptainer in /etc/apparmor.d'
    assert_output_contains 'https://apptainer.org/docs/admin/latest/installation.html'
    assert_nothing_installed
    # The owner approved this text as it stands (D34). It is held whole, so
    # that it changes only on purpose.
    [ "$output" = '==> Checking what Apptainer 1.4.5 can do on this machine
error: Apptainer is installed, but this account cannot build an image with it.

This system lets a program create a user namespace only if an AppArmor
profile allows it (kernel.apparmor_restrict_unprivileged_userns is 1), and
there is no profile for Apptainer in /etc/apparmor.d. Apptainer builds and
runs its containers inside one. Ubuntu'"'"'s own `apptainer` package, on
Ubuntu 23.10 and later, is installed without that profile.

How to fix:
  1. Install Apptainer from the Apptainer project'"'"'s own packages, which include
  2.    the profile, where they are available for your release:
  3.    https://apptainer.org/docs/admin/latest/installation.html
  4. Or ask an administrator to load an AppArmor profile that allows Apptainer
  5.    to create user namespaces.
  6. Then re-run this installer with --runtime apptainer.


Docker is available on this machine, and the installer uses it when no
runtime is named:
  curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash' ] \
        || fail_with "the approved message has changed"
}

@test "the machine is read to explain a failure, never to predict one" {
    # The same settings on a machine whose Apptainer builds and runs: nothing
    # is refused. Only a real attempt says whether it works here.
    printf '1\n' > "$SANDBOX_FAKE_PROC_SYS/kernel/apparmor_restrict_unprivileged_userns"
    printf '0\n' > "$SANDBOX_FAKE_PROC_SYS/kernel/unprivileged_userns_clone"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_file_exists "$(SIF)"
    refute_output_contains 'AppArmor'
    refute_output_contains 'user namespaces'
    # And a profile that is there is not blamed for a failure.
    rm -rf "$HOME/claude-sandbox" "$HOME/.local"
    printf '63000\n' > "$SANDBOX_FAKE_PROC_SYS/kernel/unprivileged_userns_clone"
    : > "$SANDBOX_FAKE_APPARMOR_D/apptainer"
    FAKE_APPTAINER=1 FAKE_APPTAINER_NO_BUILD=1 run_install claude --runtime apptainer
    assert_status 11
    refute_output_contains 'there is no profile for Apptainer'
    assert_output_contains 'A trial build of a two-line image failed.'
}

@test "a machine where no container starts is refused, with the reason when one can be read" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_RUN_ERR='container creation failed: Operation not permitted' \
        run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'Apptainer is installed but cannot start a container on this machine.'
    assert_output_contains 'container creation failed: Operation not permitted'
    [ "$(real_builds)" -eq 0 ]
    assert_nothing_installed

    printf '1\n' > "$SANDBOX_FAKE_PROC_SYS/kernel/apparmor_restrict_unprivileged_userns"
    FAKE_APPTAINER=1 FAKE_APPTAINER_RUN_ERR='container creation failed: Operation not permitted' \
        run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'cannot start a container on this machine'
    assert_output_contains 'there is no profile for Apptainer in /etc/apparmor.d'
}

@test "--check and --uninstall find the definition file in a home directory that has moved" {
    # The manifest names the old home's. The Dockerfile was looked for where
    # this run keeps its files, and the definition file by the manifest
    # alone: "missing", an image that "needs a rebuild", and at --uninstall a
    # file left behind with no record of it.
    local was="$TESTDIR/home-before"
    mkdir -p "$was"
    HOME="$was" XDG_DATA_HOME="$was/.local/share" XDG_CACHE_HOME="$was/.cache" FAKE_APPTAINER=1 run_install claude --runtime apptainer --no-path-edit
    assert_success
    grep -qx "def=$was/claude-sandbox/claude.def" "$was/.local/share/agent-sandbox/claude.manifest" || fail_with "the manifest does not name the definition file as this test thinks: $(grep def= "$was/.local/share/agent-sandbox/claude.manifest")"
    cp -R "$was/." "$HOME/" && rm -rf "$was"
    FAKE_APPTAINER=1 run_install claude --check
    assert_output_contains "($HOME/claude-sandbox/claude.def)"
    refute_output_contains 'definition file     missing'
    refute_output_contains 'needs rebuild'
    FAKE_APPTAINER=1 run_install claude --uninstall
    assert_success
    assert_output_contains "removed $HOME/claude-sandbox/claude.def"
    assert_file_missing "$HOME/claude-sandbox/claude.def"
}

@test "an installed image that no longer starts a container is said to be that, with the way to build it again" {
    # The machine is checked with the installed image when its record says it
    # is current. A file that was damaged since was reported as a machine
    # that cannot start a container, with a pointer to Docker, and nothing
    # said how to get out of it.
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    printf 'garbage\n' > "$(STATE)/codex.sif"
    echo '# mine' >> "$HOME/codex-sandbox/config.toml"
    echo '# mine' >> "$(STATE)/codex-config/config.toml"
    # The way out is said under --quiet as well: it is the message.
    FAKE_APPTAINER=1 run_install codex --runtime apptainer --quiet
    assert_status 11
    assert_output_contains "No container starts from the image that is installed here: $(STATE)/codex.sif"
    assert_output_contains "  rm $(STATE)/codex.sif"
    assert_output_contains '| bash -s -- --runtime apptainer'
    refute_output_contains 'cannot start a container on this machine'
    # Not --force, which puts Codex's settings back as they shipped.
    refute_output_contains '--force'
    # And what it says does get out of it, with the settings as they were.
    rm "$(STATE)/codex.sif"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    [ "$(head -1 "$(STATE)/codex.sif")" = fake-sif ] || fail_with "the image was not built again"
    grep -qx '# mine' "$HOME/codex-sandbox/config.toml" || fail_with "the settings beside the image definition were put back as shipped"
    grep -qx '# mine' "$(STATE)/codex-config/config.toml" || fail_with "the login's settings were put back as shipped"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
}

@test "a machine whose Apptainer will not cut a container off from the network is refused" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_NO_NETNS=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains "This machine's Apptainer will not start a container without a network."
    assert_output_contains 'a session is never started without it'
    # It was not tried again without the option.
    [ "$(real_builds)" -eq 0 ]
    assert_nothing_installed
}

@test "a machine whose Apptainer will not apply a system-call filter is refused" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_NO_SECCOMP=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains "This machine's Apptainer will not apply a system-call filter."
    assert_output_contains 'seccomp requested but not enabled'
    [ "$(real_builds)" -eq 0 ]
    assert_nothing_installed
}

@test "a container that comes up without the filter, with a capability, with privileges or with a network is refused by name" {
    # One protection missing at a time. Each is exit 11, says which, and
    # builds and installs nothing.
    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_SECCOMP=0 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'runs without the system-call filter (Seccomp: 0, expected 2)'
    assert_output_contains 'Nothing was installed.'
    [ "$(real_builds)" -eq 0 ]
    assert_nothing_installed

    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_CAPS=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'holds capabilities (CapEff: 000001ffffffffff, expected none)'
    assert_nothing_installed

    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_PRIVS=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'can gain privileges (NoNewPrivs: 0, expected 1)'
    assert_nothing_installed

    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_NET=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'has a network of its own although it was started without one (interfaces: lo eth0 )'
    [ "$(real_builds)" -eq 0 ]
    assert_nothing_installed
}

@test "a machine whose Apptainer gives a container the host's processes, or its IPC, is refused" {
    # A site's apptainer.conf can say `allow pid ns = no`: Apptainer warns and
    # starts the container among the user's own processes.
    [ -r /proc/self/ns/pid ] || skip "no /proc/self/ns here to compare a container's namespaces with"
    FAKE_APPTAINER=1 FAKE_APPTAINER_HOST_PIDNS=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'A container on this machine is not given a process namespace of its own.'
    assert_output_contains 'allow pid ns = no'
    assert_nothing_installed
    FAKE_APPTAINER=1 FAKE_APPTAINER_HOST_IPCNS=1 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'A container on this machine is not given an IPC namespace of its own.'
    assert_nothing_installed
}

@test "a network of its own is a connection or a route, each by itself, and a count that could not be read" {
    # The stand-in used to give all or nothing, so nothing held the
    # questions apart.
    local what
    for what in route v4route v6route unread; do
        FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_NET=$what run_install claude --runtime apptainer
        assert_status 11
        assert_output_contains 'has a network of its own although it was started without one (interfaces: lo '
        assert_nothing_installed
    done
}

@test "idle tunnel devices in a container's network namespace do not make a network of it" {
    # With sit, ipip or ip_gre loaded the kernel puts sit0, tunl0 and the
    # like into every new namespace: down, no address, nothing routed. A
    # machine was refused for them, with no remedy its user could apply.
    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_NET=idle run_install claude --runtime apptainer
    assert_success
    refute_output_contains 'has a network of its own'
    assert_file_exists "$(SIF)"
}

@test "an answer the container could not give is not a pass: its namespaces, its capabilities" {
    [ -r /proc/self/ns/pid ] || skip "no /proc/self/ns here to compare a container's namespaces with"
    FAKE_APPTAINER=1 FAKE_APPTAINER_HOST_PIDNS=unread run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'is not given a process namespace of its own'
    assert_nothing_installed
    FAKE_APPTAINER=1 FAKE_APPTAINER_HOST_IPCNS=unread run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'is not given an IPC namespace of its own'
    assert_nothing_installed
    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_CAPS=unread run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'holds capabilities (CapEff: unknown, expected none)'
    assert_nothing_installed
}

@test "a build directory Apptainer cannot be given is refused before it is made" {
    # --bind splits its value at a comma and a colon. Refused after the
    # directory was made, it was left behind as a lock nobody held.
    mkdir -p "$TESTDIR/a,b"
    FAKE_APPTAINER=1 SANDBOX_APPTAINER_TMPDIR="$TESTDIR/a,b" run_install claude --runtime apptainer
    [ "$status" -ne 0 ] || fail_with "an install went ahead in a directory with a comma in its path"
    assert_output_contains 'Apptainer cannot be given a path with a comma or a colon in it'
    [ -z "$(ls -A "$TESTDIR/a,b")" ] || fail_with "left behind: $(ls -A "$TESTDIR/a,b")"
    assert_nothing_installed
}

@test "an image's record with no image beside it is not an image that is current" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    rm -f "$(SIF)"
    [ -f "$(SIF).labels" ] || fail_with "the record went with the image; the test proves nothing"
    : > "$FAKE_APPTAINER_LOG"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_file_exists "$(SIF)"
    [ "$(real_builds)" -eq 1 ] || fail_with "the image was not built again: $(grep -c ' build ' "$FAKE_APPTAINER_LOG") builds"
}

@test "with all of them in order it goes on to build, having asked under a session's own options" {
    FAKE_APPTAINER_ARGV="$TESTDIR/argv" FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains 'this account can build an image'
    assert_output_contains 'a container gets the system-call filter, no privileges and no network of its own'
    # The container that was asked had the flags a session has: without one
    # of them the answer would be about some other kind of container.
    local probe
    probe=$(grep 'sandbox-probe' "$FAKE_APPTAINER_LOG")
    local flag
    for flag in ' exec --containall --no-eval --no-privs --no-mount bind-paths,hostfs ' ' --net --network=none ' " --security seccomp:$(BUILD_DIR)/seccomp.json "; do
        case "$probe" in *"$flag"*) ;; *) fail_with "the probe container was started without$flag" ;; esac
    done
    # Order: the trial build, the probe, and only then the image.
    [ "$(grep -n -e '/trial.sif ' -e 'sandbox-probe' -e '\.sif\.new\.' "$FAKE_APPTAINER_LOG" | cut -d: -f2 | cut -d' ' -f2 | tr '\n' ' ')" = 'build exec build exec ' ] \
        || fail_with "not: trial build, probe, build, self-test: $(apptainer_log)"
}

# ---------------------------------------------------------------------------
# A fresh install
# ---------------------------------------------------------------------------

@test "fresh install: the definition file, the launcher, the image and its record, and nothing of Docker's" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_file_exists "$(DEF)"
    assert_executable "$(LAUNCHER)"
    assert_file_exists "$(SIF)"
    assert_file_exists "$(MANIFEST)"
    # Docker was not asked anything, and has no Dockerfile here.
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    assert_file_missing "$(DF)"
    # The definition file is the generated one, as shipped.
    cmp -s "$(DEF)" "$REPO_ROOT/install/claude.def" || fail_with "the definition file is not install/claude.def"
    # Beside the image, what it was built from: read without apptainer.
    [ "$(sed -n 's/^def_sha=//p' "$(SIF).labels")" = "$(file_sha "$(DEF)")" ]
    grep -q "^installer_version=$(tr -d ' \r\n' < "$REPO_ROOT/VERSION")\$" "$(SIF).labels"
    grep -q '^apptainer=$' "$(SIF).labels"
    assert_file_mode 644 "$(SIF)"
}

@test "fresh install: the image is built with the two flags, where the installer says, from a clean environment" {
    # What a module system on a cluster leaves in a shell.
    FAKE_APPTAINER_ENV="$TESTDIR/env" FAKE_APPTAINER=1 \
        APPTAINER_BIND=/scratch,/proj APPTAINER_CACHEDIR=/site/cache APPTAINERENV_LEAK=1 SINGULARITY_BINDPATH=/x \
        run_install claude --runtime apptainer
    assert_success
    assert_apptainer_ran "apptainer build --fakeroot --ignore-fakeroot-command --bind "
    grep -q "apptainer build --fakeroot --ignore-fakeroot-command --bind [^ ]*/post/tmp:/tmp --bind [^ ]*/post/var-tmp:/var/tmp $(SIF)\.new\.[0-9]* $(DEF)\$" "$FAKE_APPTAINER_LOG" \
        || fail_with "the image was not built from the installed definition file: $(grep ' build ' "$FAKE_APPTAINER_LOG")"
    # None of the shell's own settings reached a container or a build. (The
    # first invocation is `apptainer --version`, which is only asked a number.)
    awk '/^--- invocation ---$/ { n++ } n > 1' "$TESTDIR/env" > "$TESTDIR/env.rest"
    [ "$(grep -c '^--- invocation ---$' "$TESTDIR/env.rest")" -eq 4 ] || fail_with "expected a trial build, a probe, a build and a self-test"
    ! grep -q -e 'APPTAINER_BIND' -e 'APPTAINERENV_LEAK' -e 'SINGULARITY' -e '/site/cache' "$TESTDIR/env.rest" \
        || fail_with "the caller's APPTAINER*/SINGULARITY* variables reached apptainer: $(sort -u "$TESTDIR/env.rest")"
    # The build unpacks under the build directory, not the home directory,
    # and keeps what it downloads where the next build finds it.
    [ "$(grep -c "^APPTAINER_TMPDIR=$(BUILD_DIR)/tmp\$" "$TESTDIR/env.rest")" -eq 4 ]
    [ "$(grep -c "^APPTAINER_CACHEDIR=$HOME/.cache/agent-sandbox/apptainer\$" "$TESTDIR/env.rest")" -eq 4 ]
    # And the build directory, which is also the lock, is gone afterwards.
    [ ! -e "$(BUILD_DIR)" ] || fail_with "the build directory was left behind"
}

@test "fresh install: the directories that hold logins are private, and so is the one the image is in" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    local d
    # The two logins' directories, and the one for what every login shares.
    for d in "$(STATE)" "$(STATE)/claude-config" "$(STATE)/claude-local" "$(STATE)/claude-shared"; do
        [ -d "$d" ] || fail_with "missing: $d"
        assert_file_mode 700 "$d"
    done
    # Claude's directories, not Codex's.
    [ ! -e "$(STATE)/codex-config" ]
    # No docker volume was made for it.
    refute_docker_ran 'volume create'
}

@test "fresh install: the seccomp profiles are on the host, for this machine's architecture" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    cmp -s "$(STATE)/seccomp-amd64.json" "$REPO_ROOT/src/assets/seccomp-apptainer-amd64.json" \
        || fail_with "the session profile is not the generated one"
    cmp -s "$(STATE)/seccomp-nested-amd64.json" "$REPO_ROOT/src/assets/seccomp-apptainer-nested-amd64.json" \
        || fail_with "the nested profile is not the generated one"
    [ ! -e "$(STATE)/seccomp-arm64.json" ]

    rm -rf "$HOME/claude-sandbox" "$HOME/.local"
    FAKE_APPTAINER=1 SANDBOX_FAKE_UNAME_M=aarch64 run_install claude --runtime apptainer
    assert_success
    cmp -s "$(STATE)/seccomp-arm64.json" "$REPO_ROOT/src/assets/seccomp-apptainer-arm64.json" \
        || fail_with "an arm64 machine did not get the arm64 profile"
    cmp -s "$(STATE)/seccomp-nested-arm64.json" "$REPO_ROOT/src/assets/seccomp-apptainer-nested-arm64.json"
    [ ! -e "$(STATE)/seccomp-amd64.json" ]
}

@test "fresh install: the manifest records Apptainer, and nothing it did not set up" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    [ "$(manifest_value runtimes)" = apptainer ]
    [ "$(manifest_value def)" = "$(DEF)" ]
    [ "$(manifest_value def_sha)" = "$(file_sha "$(DEF)")" ]
    [ "$(manifest_value sif_dir)" = "$(STATE)" ]
    [ "$(manifest_value apptainer_nested)" = '' ]
    [ "$(manifest_value dockerfile)" = '' ]
    [ "$(manifest_value dockerfile_sha)" = '' ]
    [ "$(manifest_value launcher_sha)" = "$(file_sha "$(LAUNCHER)")" ]
}

@test "fresh install: it ends by saying how to start a session under Apptainer, and edits no rc file to do it" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains 'A session uses Docker unless it is told otherwise. To start one under Apptainer:'
    assert_output_contains 'claude-sandbox --sandbox-runtime=apptainer'
    assert_output_contains 'export SANDBOX_RUNTIME=apptainer'
    assert_output_contains "It keeps its own logins and memory, separate from Docker's."
    # Where the login is kept is a directory here, not a volume.
    assert_output_contains "the token persists in $(STATE)/claude-config"
    refute_output_contains 'claude-config-testuser'
    ! grep -q 'SANDBOX_RUNTIME' "$HOME/.bashrc" "$HOME/.profile" 2>/dev/null \
        || fail_with "the installer wrote SANDBOX_RUNTIME into an rc file"
}

@test "fresh install: where Apptainer alone was set up, the next steps are commands that start an Apptainer session" {
    # Printed bare they were Docker's, and failed on the machine they were
    # printed for.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains '       cd ~/some-project && claude-sandbox --sandbox-runtime=apptainer'
    assert_output_contains '       claude-sandbox --sandbox-runtime=apptainer --dangerously-skip-permissions'
    assert_output_contains '       claude-sandbox --sandbox-runtime=apptainer --sandbox-tmux --dangerously-skip-permissions   # survives SSH drops'
    ! printf '%s\n' "$output" | grep -E -q '^ +(cd ~/some-project && )?claude-sandbox( --dangerously| --sandbox-tmux|$)' \
        || fail_with "a step is printed without the runtime: $(printf '%s\n' "$output" | grep -E '^ +(cd .* && )?claude-sandbox')"
    # An upgrade of it points at doctor the same way.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains '  claude-sandbox --sandbox-runtime=apptainer --sandbox-doctor    to confirm the image, the logins and versions'
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    assert_output_contains '       cd ~/some-project && codex-sandbox --sandbox-runtime=apptainer login --device-auth'
    assert_output_contains '       codex-sandbox --sandbox-runtime=apptainer --sandbox-tmux      # survives SSH drops'
}

@test "fresh install: with Docker set up too, the next steps are what they were, and Apptainer's follow" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    assert_success
    assert_output_contains '       cd ~/some-project && claude-sandbox
'
    assert_output_contains '       claude-sandbox --sandbox-tmux --dangerously-skip-permissions   # survives SSH drops'
    refute_output_contains 'claude-sandbox --sandbox-runtime=apptainer --dangerously-skip-permissions'
    assert_output_contains 'Under Apptainer'
    FAKE_APPTAINER=1 run_install claude --runtime all
    assert_output_contains '  claude-sandbox --sandbox-doctor    to confirm image, volumes and versions'
}

@test "--runtime all: when Apptainer's half fails, what Docker has is an install that --check sees and --uninstall removes" {
    # The manifest was written at the very end, so a build that failed left a
    # launcher, an image and both volumes that nothing knew of.
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_RC=1 run_install claude --runtime all
    [ "$status" -ne 0 ] || fail_with "the install succeeded though the Apptainer build failed"
    assert_file_exists "$(MANIFEST)"
    [ "$(manifest_value runtimes)" = docker ] || fail_with "runtimes=$(manifest_value runtimes)"
    [ "$(manifest_value def)" = '' ] && [ "$(manifest_value sif_dir)" = '' ] || fail_with "Apptainer's lines were written for an image that is not there"
    [ "$(manifest_value dockerfile_sha)" = "$(file_sha "$HOME/claude-sandbox/Dockerfile")" ]
    run bash "$(installer claude)" --check
    refute_output_contains 'not installed'
    run bash "$(installer claude)" --uninstall
    assert_success
    assert_output_contains 'Removing the Claude Code sandbox'
    assert_file_missing "$(LAUNCHER)"
    # And an Apptainer that was set up before keeps its lines through it.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --with-apptainer
    assert_success
    local def_sha; def_sha=$(manifest_value def_sha)
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_RC=1 run_install claude --runtime all --force
    [ "$status" -ne 0 ]
    [ "$(manifest_value runtimes)" = 'docker apptainer' ] || fail_with "runtimes=$(manifest_value runtimes)"
    [ "$(manifest_value def_sha)" = "$def_sha" ] && [ "$(manifest_value apptainer_nested)" = 1 ] || fail_with "the earlier Apptainer install was forgotten"
}

@test "--runtime all: after a failed Apptainer build, --uninstall takes away what Apptainer's half had written" {
    # The manifest written after Docker's half names Docker alone, so the
    # definition file and the filters were left, and the directory with them.
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_RC=1 run_install claude --runtime all
    [ "$status" -ne 0 ] || fail_with "the install succeeded though the Apptainer build failed"
    assert_file_exists "$(DEF)"
    [ -n "$(ls "$(STATE)"/seccomp-*.json 2>/dev/null)" ] || fail_with "no filter was written; the test proves nothing"
    [ "$(manifest_value runtimes)" = docker ]
    run bash "$(installer claude)" --uninstall
    assert_success
    assert_file_missing "$(DEF)"
    [ -z "$(ls "$(STATE)"/seccomp-*.json 2>/dev/null)" ] || fail_with "left: $(ls "$(STATE)")"
    [ ! -e "$HOME/claude-sandbox" ] || fail_with "the source directory is still there: $(ls -A "$HOME/claude-sandbox")"
    # A Docker install with nothing of Apptainer's says what v1.8.1 said.
    bash "$(old_installer)" > /dev/null 2>&1
    run bash "$(old_installer)" --uninstall
    local old=$output
    run_install claude
    run bash "$(installer claude)" --uninstall
    [ "$output" = "$old" ] || fail_with "differs from v1.8.1: $(diff <(printf '%s\n' "$old") <(printf '%s\n' "$output"))"
}

@test "a plain run on an install that was Apptainer's alone says that Docker is new here, and what of Apptainer's was left" {
    # No runtime named is Docker (D15), and the Apptainer image is not
    # touched (D17). Both are right, and the run closed as an upgrade
    # without a word of either.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    FAKE_APPTAINER=1 run_install claude
    assert_success
    [ "$(manifest_value runtimes)" = 'docker apptainer' ]
    assert_output_contains 'Docker is set up here now as well: an install that names no runtime is for Docker.'
    # Its definition file is this release's: nothing is behind.
    refute_output_contains "Apptainer's half of it was not touched"
    # A second plain run: Docker is no longer new.
    FAKE_APPTAINER=1 run_install claude
    refute_output_contains 'Docker is set up here now'
    refute_output_contains "Apptainer's half"
    # --with-apptainer on a plain run is Docker's: Apptainer's own image was
    # built without, and is not behind for that.
    FAKE_APPTAINER=1 run_install claude --with-apptainer
    assert_success
    refute_output_contains "Apptainer's half"
    FAKE_APPTAINER=1 run_install claude --without-apptainer
    # When what was last installed for Apptainer is an earlier release's.
    sed 's/^def_sha=.*/def_sha=0000/' "$(MANIFEST)" > "$TESTDIR/m" && cat "$TESTDIR/m" > "$(MANIFEST)"
    FAKE_APPTAINER=1 run_install claude
    assert_output_contains "Apptainer's half of it was not touched: its definition file and image are an earlier release's."
    assert_output_contains '| bash -s -- --runtime apptainer'
    # And a run that is for Apptainer says none of it.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    refute_output_contains "Apptainer's half"
    refute_output_contains 'Docker is set up here now'
}

@test "a run for Docker alone carries Apptainer's own choice of Apptainer in the image over" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --with-apptainer
    assert_success
    [ "$(manifest_value apptainer_nested)" = 1 ]
    run_install claude
    assert_success
    [ "$(manifest_value apptainer_nested)" = 1 ] || fail_with "a Docker run forgot it: apptainer_nested=$(manifest_value apptainer_nested)"
    [ "$(manifest_value apptainer)" = '' ] || fail_with "and took it for Docker's: apptainer=$(manifest_value apptainer)"
}

@test "an install makes a profile's directory private again, as it does the other logins'" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$(STATE)/claude-profile-work"
    chmod 755 "$(STATE)/claude-profile-work" "$(STATE)/claude-config"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_file_mode 700 "$(STATE)/claude-config"
    assert_file_mode 700 "$(STATE)/claude-profile-work"
}

@test "a directory with a set-group-ID bit, or reached through a link, is private and is said to be" {
    # A directory made under a project space inherits the bit (mode 2700),
    # and chmod 700 leaves it there: compared with "700" it was "open to
    # other users" at every run, and --check failed for ever.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    chmod g+s "$(STATE)/claude-config" 2>/dev/null || skip "this filesystem will not set the bit"
    case "$(stat -c '%a' "$(STATE)/claude-config" 2>/dev/null || stat -f '%Mp%Lp' "$(STATE)/claude-config")" in
        2700|02700) ;; *) skip "the bit did not stay" ;;
    esac
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    refute_output_contains 'was open to other users'
    FAKE_APPTAINER=1 run bash "$(installer claude)" --check --runtime apptainer
    assert_output_contains "private ($(STATE)/claude-config)"
    refute_output_contains 'open to other users'
    # And a state directory that is a link to one elsewhere, as on a cluster
    # whose home has a quota: the link's own mode is 777 and says nothing.
    chmod g-s "$(STATE)/claude-config"
    mv "$(STATE)/claude-local" "$TESTDIR/elsewhere-local"
    ln -s "$TESTDIR/elsewhere-local" "$(STATE)/claude-local"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    refute_output_contains 'was open to other users'
    # One that really is open is still closed, and said.
    chmod 750 "$(STATE)/claude-config"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_output_contains "$(STATE)/claude-config was open to other users (mode 750); it is private again"
}

@test "--help says what the options do to Apptainer's files, after everything it said before" {
    run bash "$(installer claude)" --help
    assert_success
    assert_output_contains 'With --runtime apptainer or all, read the above for Apptainer'"'"'s files as well:'
    assert_output_contains '--uninstall takes no --runtime'
    # Every line of v1.8.1's help is still there, in order. But for the one
    # that says which release this is: each side's own number is taken out.
    bash "$(old_installer)" --help 2>&1 | sed '1s/ (v[0-9][0-9.]*)$/ (vN)/' > "$TESTDIR/old" || true
    printf '%s\n' "$output" | sed '1s/ (v[0-9][0-9.]*)$/ (vN)/' > "$TESTDIR/new"
    grep -qx 'Claude Code sandbox installer (vN)' "$TESTDIR/old" || fail_with "v1.8.1's help does not begin as expected: $(head -1 "$TESTDIR/old")"
    [ -z "$(diff "$TESTDIR/old" "$TESTDIR/new" | grep '^<')" ] || fail_with "a line of v1.8.1's help is gone: $(diff "$TESTDIR/old" "$TESTDIR/new" | grep '^<')"
}

@test "fresh install: stdout is still the PATH line and nothing else" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_OUT='a line from the build' \
        bash "$(installer claude)" --runtime apptainer > "$TESTDIR/out" 2> "$TESTDIR/err"
    [ "$(cat "$TESTDIR/out")" = 'export PATH="$HOME/.local/bin:$PATH"' ] \
        || fail_with "stdout carries more than the PATH line: $(cat "$TESTDIR/out")"
    grep -q 'a line from the build' "$TESTDIR/err" || fail_with "the build's output did not go to stderr"
}

@test "--quiet: the build's output is kept out of the terminal, and a failure still shows it" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_OUT='a line from the build' run_install claude --runtime apptainer --quiet
    assert_success
    refute_output_contains 'a line from the build'
    refute_output_contains 'Under Apptainer'
}

@test "--no-build: the files are written, and no image is built and no container started" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --no-build
    assert_success
    assert_output_contains '--no-build given; skipping apptainer build'
    assert_file_exists "$(DEF)"
    assert_executable "$(LAUNCHER)"
    assert_file_missing "$(SIF)"
    [ "$(apptainer_log)" = 'apptainer --version' ]
    [ "$(manifest_value runtimes)" = apptainer ]
    assert_file_mode 700 "$(STATE)/claude-config"
}

# ---------------------------------------------------------------------------
# Running it again
# ---------------------------------------------------------------------------

@test "re-running builds nothing, and checks the machine against the image that is there" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    : > "$FAKE_APPTAINER_LOG"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains "image $(SIF) is up to date"
    [ "$(real_builds)" -eq 0 ] && [ "$(trial_builds)" -eq 0 ]
    # The protections are looked at on every run, from the installed image.
    grep -q "exec .* $(SIF) sh -c echo sandbox-probe" "$FAKE_APPTAINER_LOG" \
        || fail_with "the installed image was not used for the check: $(apptainer_log)"
    refute_output_contains 'Next steps'
}

@test "re-running on a machine that has stopped protecting a session is refused, and the install is left as it was" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    local before
    before=$(file_sha "$(SIF)")
    FAKE_APPTAINER=1 FAKE_APPTAINER_PROBE_SECCOMP=0 run_install claude --runtime apptainer
    assert_status 11
    assert_output_contains 'runs without the system-call filter'
    [ "$(file_sha "$(SIF)")" = "$before" ]
    assert_file_exists "$(MANIFEST)"
}

@test "--force rebuilds, by way of a trial build first" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    : > "$FAKE_APPTAINER_LOG"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --force
    assert_success
    assert_output_contains "rebuilding $(SIF) (--force)"
    [ "$(trial_builds)" -eq 1 ] && [ "$(real_builds)" -eq 1 ]
}

@test "an image built from another definition file is rebuilt, and says why" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    # As an older release left it: the record names a definition that is not
    # the one this installer carries.
    sed 's/^def_sha=.*/def_sha=0000/' "$(SIF).labels" > "$TESTDIR/l" && cp "$TESTDIR/l" "$(SIF).labels"
    : > "$FAKE_APPTAINER_LOG"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains "rebuilding $(SIF): the definition file changed"
    [ "$(real_builds)" -eq 1 ]
    [ "$(sed -n 's/^def_sha=//p' "$(SIF).labels")" = "$(file_sha "$(DEF)")" ]
}

@test "a hand-edited definition file is backed up, never silently discarded" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    printf '\n# my own step\n' >> "$(DEF)"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains 'was modified locally'
    ls "$HOME/claude-sandbox"/claude.def.bak.* >/dev/null 2>&1 || fail_with "no backup of the edited definition file"
    grep -q '# my own step' "$HOME/claude-sandbox"/claude.def.bak.*
    cmp -s "$(DEF)" "$REPO_ROOT/install/claude.def"
}

@test "--with-apptainer turns one line of the definition on, builds it in, and records the choice" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --with-apptainer
    assert_success
    # Exactly the one line differs from the shipped file.
    [ "$(diff "$REPO_ROOT/install/claude.def" "$(DEF)" | grep -c '^[<>]')" -eq 2 ]
    grep -q -x '    export WITH_APPTAINER="1"' "$(DEF)"
    ! grep -q -x '    export WITH_APPTAINER=""' "$(DEF)" || false
    grep -q '^apptainer=1$' "$(SIF).labels"
    [ "$(manifest_value apptainer_nested)" = 1 ]
    # The new image was asked for its Apptainer before it was installed.
    grep -q "exec .* $(SIF)\.new\.[0-9]* apptainer --version" "$FAKE_APPTAINER_LOG" \
        || fail_with "Apptainer was not run from the new image"
}

@test "the choice of Apptainer in the image outlives the run that made it, and can be taken back" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --with-apptainer
    : > "$FAKE_APPTAINER_LOG"
    # No flag: kept, and nothing rebuilt.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    [ "$(real_builds)" -eq 0 ]
    grep -q -x '    export WITH_APPTAINER="1"' "$(DEF)"
    [ "$(manifest_value apptainer_nested)" = 1 ]
    # Taken back out: rebuilt, and that is remembered too.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --without-apptainer
    assert_success
    assert_output_contains "rebuilding $(SIF): removing Apptainer"
    cmp -s "$(DEF)" "$REPO_ROOT/install/claude.def"
    grep -q '^apptainer=$' "$(SIF).labels"
    [ "$(manifest_value apptainer_nested)" = '' ]
    FAKE_APPTAINER=1 run_install claude --runtime apptainer --with-apptainer
    assert_output_contains "rebuilding $(SIF): adding Apptainer"
}

@test "Apptainer in the Docker image and Apptainer in the Apptainer image are two choices" {
    # --with-apptainer goes to the runtime the run is for.
    run_install claude --with-apptainer
    assert_success
    [ "$(manifest_value apptainer)" = 1 ]
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    [ "$(manifest_value apptainer)" = 1 ]
    [ "$(manifest_value apptainer_nested)" = '' ]
    cmp -s "$(DEF)" "$REPO_ROOT/install/claude.def"
    # And a later plain run still builds it into the Docker image.
    : > "$FAKE_DOCKER_LOG"
    run_install claude --force
    assert_docker_ran 'WITH_APPTAINER=1'
}

# ---------------------------------------------------------------------------
# A build that fails, and two installs at once
# ---------------------------------------------------------------------------

@test "a failed build exits 1, shows the log's end, and leaves the old image and no debris" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    local before
    before=$(file_sha "$(SIF)")
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_RC=255 run_install claude --runtime apptainer --force
    assert_status 1
    assert_output_contains 'apptainer build failed (exit 255)'
    assert_output_contains 'last 20 lines of the build log'
    assert_output_contains 'fake build: failing on purpose'
    [ "$(file_sha "$(SIF)")" = "$before" ] || fail_with "the installed image was touched by a failed build"
    ! ls "$(SIF)".new.* >/dev/null 2>&1 || fail_with "a half-made image was left behind"
    [ ! -e "$(BUILD_DIR)" ] || fail_with "the build directory, which is the lock, was left behind"
}

@test "a first build that fails records no install, and leaves its files for a cheap retry" {
    FAKE_APPTAINER=1 FAKE_APPTAINER_BUILD_RC=1 run_install claude --runtime apptainer
    assert_status 1
    assert_file_missing "$(MANIFEST)"
    assert_file_missing "$(SIF)"
    assert_file_exists "$(DEF)"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_file_exists "$(SIF)"
}

@test "an image that builds and does not run is not installed over a good one" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    local before
    before=$(file_sha "$(SIF)")
    FAKE_APPTAINER=1 FAKE_APPTAINER_SELFTEST_RC=127 run_install claude --runtime apptainer --force
    assert_status 1
    assert_output_contains 'The image was built, but `claude --version` does not run from it.'
    assert_output_contains 'claude: not found'
    [ "$(file_sha "$(SIF)")" = "$before" ]
    ! ls "$(SIF)".new.* >/dev/null 2>&1 || fail_with "the image that does not run was left behind"
}

@test "a second install while one is building is turned away, and does not disturb it" {
    mkdir -p "$(BUILD_DIR)/tmp"
    printf '%s\n' "$$" > "$(BUILD_DIR)/pid"     # this test's own shell: alive
    : > "$(BUILD_DIR)/tmp/in-progress"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_status 1
    assert_output_contains "Another install of the Claude Code sandbox is building an image (process $$)."
    [ -f "$(BUILD_DIR)/tmp/in-progress" ] || fail_with "the running build's files were removed"
    [ "$(real_builds)" -eq 0 ]
    # Codex has a directory of its own, and is not held up.
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
}

@test "what a build that was killed left behind is cleared, and the build goes ahead" {
    mkdir -p "$(BUILD_DIR)/tmp/build-temp-123/rootfs"
    printf '999999999\n' > "$(BUILD_DIR)/pid"   # nobody
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains "clearing what an earlier build left in $(BUILD_DIR)"
    assert_file_exists "$(SIF)"
    [ ! -e "$(BUILD_DIR)" ]
}

@test "a build directory that is somebody else's file is not built in" {
    # The name can be guessed by anyone who can write to /tmp.
    mkdir -p "$TESTDIR/elsewhere"
    ln -s "$TESTDIR/elsewhere" "$(BUILD_DIR)"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_status 1
    assert_output_contains 'exists and is not a directory of yours'
    [ -z "$(ls -A "$TESTDIR/elsewhere")" ] || fail_with "something was written through the link"
    assert_file_missing "$(MANIFEST)"
}

# ---------------------------------------------------------------------------
# One machine, both runtimes: an upgrade means Docker (D17)
# ---------------------------------------------------------------------------

@test "a v1.8.1 manifest, which names no runtime, is a Docker install and upgrades as one" {
    run bash "$(old_installer)"
    assert_success
    ! grep -q '^runtimes=' "$(MANIFEST)" || fail_with "the v1.8.1 fixture already writes runtimes="
    : > "$FAKE_DOCKER_LOG"
    FAKE_APPTAINER=1 run_install claude
    assert_success
    assert_docker_ran 'build'
    assert_apptainer_untouched
    [ "$(manifest_value runtimes)" = docker ]
    [ "$(manifest_value def)" = '' ]
    [ ! -e "$(STATE)" ]
    # And --check on it, before the upgrade, reports Docker and no Apptainer.
    rm -rf "$HOME/claude-sandbox" "$HOME/.local" "$FAKE_DOCKER_STATE"; mkdir -p "$FAKE_DOCKER_STATE"
    run bash "$(old_installer)"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_output_contains '  docker              ok'
    refute_output_contains 'definition file'
    refute_output_contains 'Apptainer runtime'
}

@test "adding Apptainer to a Docker install keeps everything recorded about Docker" {
    run_install claude
    local df_sha
    df_sha=$(manifest_value dockerfile_sha)
    : > "$FAKE_DOCKER_LOG"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    [ "$(manifest_value runtimes)" = 'docker apptainer' ]
    [ "$(manifest_value dockerfile)" = "$(DF)" ]
    [ "$(manifest_value dockerfile_sha)" = "$df_sha" ]
    [ "$(manifest_value image_uid)" = 4242 ]
    # Docker's image and volumes were not touched by a run that was for Apptainer.
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    assert_file_exists "$(DF)"
}

@test "a plain upgrade on a machine with both rebuilds Docker's image and never Apptainer's" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    local def_sha sif_sha
    def_sha=$(manifest_value def_sha); sif_sha=$(file_sha "$(SIF)")
    # A release later: the Apptainer image is from the old one.
    sed 's/^def_sha=.*/def_sha=0000/' "$(SIF).labels" > "$TESTDIR/l" && cp "$TESTDIR/l" "$(SIF).labels"
    : > "$FAKE_APPTAINER_LOG"; : > "$FAKE_DOCKER_LOG"
    FAKE_APPTAINER=1 run_install claude --force
    assert_success
    assert_docker_ran 'build'
    # Not built, not probed, not asked its version.
    assert_apptainer_untouched
    refute_output_contains 'apptainer'
    refute_output_contains 'Under Apptainer'
    [ "$(file_sha "$(SIF)")" = "$sif_sha" ]
    # And the manifest still knows there is an Apptainer install, and what
    # it was built from.
    [ "$(manifest_value runtimes)" = 'docker apptainer' ]
    [ "$(manifest_value def_sha)" = "$def_sha" ]
    [ "$(manifest_value sif_dir)" = "$(STATE)" ]
}

# ---------------------------------------------------------------------------
# --check
# ---------------------------------------------------------------------------

@test "--check on an Apptainer install reports the image, the profiles and the directories, and no Docker" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    assert_output_contains "  definition file     current ($(DEF))"
    assert_output_contains '  apptainer           1.4.5'
    assert_output_contains "  image               current ($(SIF))"
    # The command that adds it there: bare, the flag is Docker's.
    assert_output_contains '  Apptainer inside    not in the image (--runtime apptainer --with-apptainer adds it)'
    assert_output_contains "  seccomp profile     current ($(STATE)/seccomp-amd64.json)"
    assert_output_contains "  seccomp profile     current ($(STATE)/seccomp-nested-amd64.json)"
    assert_output_contains "  directory           private ($(STATE))"
    assert_output_contains "  directory           private ($(STATE)/claude-config)"
    assert_output_contains "  directory           private ($(STATE)/claude-local)"
    assert_output_contains "  directory           private ($(STATE)/claude-shared)"
    # Nothing about a runtime that was never set up, and docker never run.
    refute_output_contains 'Dockerfile'
    refute_output_contains '  docker  '
    refute_output_contains 'volume'
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "--check ran docker on an Apptainer-only install"
    # It starts no container and builds nothing.
    : > "$FAKE_APPTAINER_LOG"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    [ "$(sort -u "$FAKE_APPTAINER_LOG")" = 'apptainer --version' ] || fail_with "--check did more than ask the version: $(apptainer_log)"
}

@test "--check on an Apptainer-only install gives Apptainer's command for what both runtimes share" {
    # The launcher is the same file under both runtimes, and the plain install
    # command is Docker's: given that one, somebody on a machine without
    # Docker was sent to an installer that fails there.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    echo '# changed' >> "$(LAUNCHER)"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_status 1
    assert_output_contains "launcher            out of date"
    assert_output_contains '| bash -s -- --runtime apptainer'
    ! printf '%s\n' "$output" | grep -q 'install/claude\.sh | bash$' || fail_with "Docker's command was given: $output"
}

@test "codex: --check of an Apptainer-only install asks docker nothing" {
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    : > "$FAKE_DOCKER_LOG"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install codex --check
    refute_output_contains 'codex in image'
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "--check ran docker on an Apptainer-only install: $(cat "$FAKE_DOCKER_LOG")"
}

@test "--check on a Docker install says nothing of Apptainer, whether or not it is on the machine" {
    run_install claude
    PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    local plain=$output
    : > "$FAKE_APPTAINER_LOG"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    [ "$output" = "$plain" ] || fail_with "--check reads differently when an Apptainer is on the machine"
    assert_apptainer_untouched
    refute_output_contains 'definition file'
    refute_output_contains 'seccomp'
}

@test "--check notices a directory that has been opened to other users, and an image they could replace" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    chmod 755 "$(STATE)/claude-config"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_status 1
    assert_output_contains "  directory           open to other users, mode 755 ($(STATE)/claude-config)"
    assert_output_contains '| bash -s -- --runtime apptainer'
    # Running the installer again closes it.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_output_contains "$(STATE)/claude-config was open to other users (mode 755); it is private again"
    assert_file_mode 700 "$(STATE)/claude-config"

    chmod 666 "$(SIF)"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_status 1
    assert_output_contains "  image               other users can write to it ($(SIF))"
}

@test "--check after a plain upgrade says the Apptainer half is behind, and gives the command that names it" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    # The definition file on disk is no longer this installer's, as after an
    # upgrade that named no runtime; the manifest still has its hash.
    printf '# an older release\n' >> "$(DEF)"
    sed "s/^def_sha=.*/def_sha=$(file_sha "$(DEF)")/" "$(MANIFEST)" > "$TESTDIR/m" && cp "$TESTDIR/m" "$(MANIFEST)"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_status 1
    assert_output_contains '  Dockerfile          current'
    assert_output_contains '  definition file     stale — re-run the installer with --runtime apptainer to upgrade'
    assert_output_contains '  image               needs rebuild'
    # One command, the one with the runtime: Docker's half is current.
    [ "$(printf '%s\n' "$output" | grep -c 'install/claude.sh | bash')" -eq 1 ]
    assert_output_contains '/install/claude.sh | bash -s -- --runtime apptainer'
}

@test "--check with Docker gone still reports the Apptainer half of an install that has both" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    FAKE_APPTAINER=1 FAKE_DOCKER_INFO_RC=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_status 1
    assert_output_contains '  docker              installed but unreachable'
    assert_output_contains "  image               current ($(SIF))"
    # A Docker-only install stops at that line, as it always has.
    rm -rf "$HOME/claude-sandbox" "$HOME/.local"
    run_install claude
    FAKE_DOCKER_INFO_RC=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_status 1
    [ "$(printf '%s\n' "$output" | tail -1)" = '  docker              installed but unreachable' ]
}

@test "--check --runtime apptainer on a Docker install says Apptainer is not set up, and how to" {
    run_install claude
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check --runtime apptainer
    assert_status 1
    assert_output_contains '  Apptainer runtime   not set up'
    assert_output_contains '/install/claude.sh | bash -s -- --runtime apptainer'
    # On a clean machine, the install command is the one for what was asked.
    rm -rf "$HOME/claude-sandbox" "$HOME/.local"
    run_install claude --check --runtime apptainer
    assert_status 1
    assert_output_contains 'not installed'
    assert_output_contains '| bash -s -- --runtime apptainer'
}

@test "--check lists the login profiles kept as directories" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    mkdir -m 700 "$(STATE)/claude-profile-work" "$(STATE)/claude-profile-bad-name" "$(STATE)/codex-profile-work"
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install claude --check
    assert_success
    assert_output_contains '  login profile       claude-profile-work'
    refute_output_contains 'claude-profile-bad-name'
    refute_output_contains 'codex-profile-work'
}

# ---------------------------------------------------------------------------
# --uninstall and --purge
# ---------------------------------------------------------------------------

@test "--uninstall removes the image and the definition file, and keeps the logins" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    : > "$(STATE)/claude-config/.credentials.json"
    mkdir -p "$(STATE)/claude-shared/projects/p" && : > "$(STATE)/claude-shared/projects/p/MEMORY.md"
    FAKE_APPTAINER=1 run_install claude --uninstall
    assert_success
    assert_file_missing "$(SIF)"
    assert_file_missing "$(SIF).labels"
    assert_file_missing "$(DEF)"
    assert_file_missing "$(LAUNCHER)"
    assert_file_missing "$(MANIFEST)"
    assert_file_missing "$(STATE)/seccomp-amd64.json"
    [ ! -d "$HOME/claude-sandbox" ]
    assert_output_contains 'login directories kept (your login survives); pass --purge to delete them'
    assert_file_exists "$(STATE)/claude-config/.credentials.json"
    assert_file_exists "$(STATE)/claude-shared/projects/p/MEMORY.md"
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run to uninstall an Apptainer-only install"
}

@test "--uninstall --purge --yes deletes the login directories, the profiles among them, and the download cache" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    mkdir -m 700 "$(STATE)/claude-profile-work"
    : > "$(STATE)/claude-profile-work/.credentials.json"
    mkdir -p "$HOME/.cache/agent-sandbox/apptainer/blob"
    # Left read-only by a session, as cargo and git leave things.
    mkdir "$(STATE)/claude-local/ro" && : > "$(STATE)/claude-local/ro/f" && chmod 500 "$(STATE)/claude-local/ro"
    # What every login shares is memory and history, not a login, and goes
    # with them all the same: it is in a directory of its own.
    mkdir -p "$(STATE)/claude-shared/projects/p" && : > "$(STATE)/claude-shared/projects/p/MEMORY.md"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    assert_success
    assert_output_contains "--purge will delete these directories, including your Claude Code login under Apptainer:"
    assert_output_contains "    $(STATE)/claude-config"
    assert_output_contains "    $(STATE)/claude-shared"
    assert_output_contains "    $(STATE)/claude-profile-work"
    [ ! -e "$(STATE)" ] || fail_with "something is left under $(STATE): $(ls -A "$(STATE)")"
    [ ! -e "$HOME/.cache/agent-sandbox/apptainer" ]
    refute_output_contains 'volumes'
}

@test "--purge of a login that is a link deletes what the link leads to, and says which" {
    # A login kept on scratch space, by a home with a quota. `rm -rf` of the
    # name took the link away and nothing else: "removed", the manifest gone,
    # and the credentials still at the far end with nothing left to name them.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/scratch"
    mv "$(STATE)/claude-config" "$TESTDIR/scratch/login"
    ln -s "$TESTDIR/scratch/login" "$(STATE)/claude-config"
    echo token > "$TESTDIR/scratch/login/.credentials.json"
    # Left read-only by a session, at the far end too.
    mkdir "$TESTDIR/scratch/login/ro" && : > "$TESTDIR/scratch/login/ro/f" && chmod 500 "$TESTDIR/scratch/login/ro"
    local far; far=$(cd "$TESTDIR/scratch/login" && pwd -P)
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    assert_success
    assert_output_contains "    $(STATE)/claude-config, a link to $far, which is deleted with it"
    assert_output_contains "removed $(STATE)/claude-config, and $far, which it was a link to"
    [ ! -e "$TESTDIR/scratch/login" ] || fail_with "the login is still there: $(ls -A "$TESTDIR/scratch/login")"
    [ ! -L "$(STATE)/claude-config" ] && [ ! -e "$(STATE)" ] || fail_with "left under $(STATE): $(ls -A "$(STATE)" 2>/dev/null)"
    [ -d "$TESTDIR/scratch" ] || fail_with "the directory the login was in went with it"
}

@test "--purge with --quiet still lists what it is about to delete, a link's far end included" {
    # The list went through the same door as progress messages, which
    # --quiet shuts: the question was asked alone, and the directory a link
    # led to was deleted without having been named.
    run_install claude
    assert_success
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/scratch"
    mv "$(STATE)/claude-config" "$TESTDIR/scratch/login"
    ln -s "$TESTDIR/scratch/login" "$(STATE)/claude-config"
    local far; far=$(cd "$TESTDIR/scratch/login" && pwd -P)
    # Asked, with nobody there to answer: nothing goes, and everything was
    # named. (The question goes to the terminal, not to the input.)
    FAKE_APPTAINER=1 run no_terminal bash "$(installer claude)" --uninstall --purge --quiet
    assert_output_contains 'Delete them?'
    assert_output_contains '    claude-config-testuser'
    assert_output_contains "    $(STATE)/claude-config, a link to $far, which is deleted with it"
    [ -d "$TESTDIR/scratch/login" ] || fail_with "deleted after the answer no"
}

@test "--purge leaves a login whose link leads where nobody can read, and does not say removed" {
    [ "$(id -u)" -ne 0 ] || skip "root reads everything"
    # A session can close its own login directory. `cd` into it failed, the
    # link was taken for a plain directory, `rm -rf` took the link, and the
    # login was "removed" and still there.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/scratch"
    mv "$(STATE)/claude-config" "$TESTDIR/scratch/login"
    ln -s "$TESTDIR/scratch/login" "$(STATE)/claude-config"
    echo token > "$TESTDIR/scratch/login/.credentials.json"
    chmod 000 "$TESTDIR/scratch/login"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    chmod 700 "$TESTDIR/scratch/login"
    assert_output_contains "    $(STATE)/claude-config, a link that cannot be followed from here, which is left as it is"
    assert_output_contains "left $(STATE)/claude-config as it is: it is a link that cannot be followed from here"
    refute_output_contains "removed $(STATE)/claude-config"
    [ -L "$(STATE)/claude-config" ] || fail_with "the link went, and with it the only name the login had"
    [ -f "$TESTDIR/scratch/login/.credentials.json" ] || fail_with "the login went"
}

@test "--purge names a login whose link leads nowhere that can be seen from here, and leaves it" {
    [ "$(id -u)" -ne 0 ] || skip "root reads everything"
    # Scratch space that is not mounted on this machine, or a directory below
    # one that is closed: no directory to `-d`, so the name was not in the
    # list and nothing was said of it, while the manifest went.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/closed/login" "$(STATE)"
    echo token > "$TESTDIR/closed/login/.credentials.json"
    rmdir "$(STATE)/claude-config"
    ln -s "$TESTDIR/closed/login" "$(STATE)/claude-config"
    ln -s "$TESTDIR/not-mounted/work" "$(STATE)/claude-profile-work"
    chmod 000 "$TESTDIR/closed"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --quiet --yes
    chmod 700 "$TESTDIR/closed"
    assert_output_contains "    $(STATE)/claude-config, a link that cannot be followed from here, which is left as it is"
    assert_output_contains "    $(STATE)/claude-profile-work, a link that cannot be followed from here, which is left as it is"
    assert_output_contains "left $(STATE)/claude-profile-work as it is: it is a link that cannot be followed from here"
    refute_output_contains "removed $(STATE)/claude-profile-work"
    # The other two forms of the list are shown under --quiet as well.
    assert_output_contains "    $(STATE)/claude-local"
    refute_output_contains "removed $(STATE)/claude-config"
    [ -L "$(STATE)/claude-config" ] && [ -L "$(STATE)/claude-profile-work" ] || fail_with "a link went: $(ls -la "$(STATE)")"
    [ -f "$TESTDIR/closed/login/.credentials.json" ] || fail_with "the login went"
}

@test "--purge with --quiet lists a link that is no login, and volumes an earlier install left" {
    # Docker's volumes from an install that was uninstalled without --purge,
    # then Apptainer set up: the list of them, and of a link to the home
    # directory, went through the door --quiet shuts.
    run_install claude
    assert_success
    run_install claude --uninstall
    assert_success
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    rmdir "$(STATE)/claude-local" 2>/dev/null || rm -rf "$(STATE)/claude-local"
    ln -s "$HOME" "$(STATE)/claude-local"
    FAKE_APPTAINER=1 run no_terminal bash "$(installer claude)" --uninstall --purge --quiet
    assert_output_contains 'Delete them?'
    assert_output_contains '    claude-config-testuser'
    assert_output_contains "    $(STATE)/claude-local, a link to $(cd "$HOME" && pwd -P), which is no login and is left as it is"
    assert_output_contains "    $(STATE)/claude-config"
}

@test "codex: --uninstall leaves Codex's directory when it is a link that cannot be followed, and does not say removed" {
    [ "$(id -u)" -ne 0 ] || skip "root reads everything"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/far/codex" "$(STATE)"
    : > "$TESTDIR/far/codex/keep"
    rm -rf "$(STATE)/codex-bin"
    ln -s "$TESTDIR/far/codex" "$(STATE)/codex-bin"
    chmod 000 "$TESTDIR/far/codex"
    FAKE_APPTAINER=1 run_install codex --uninstall
    chmod 700 "$TESTDIR/far/codex"
    [ -f "$TESTDIR/far/codex/keep" ] || fail_with "what the link led to went"
    [ -L "$(STATE)/codex-bin" ] || fail_with "the link went, and what it led to is still there with nothing to name it"
    refute_output_contains "removed $(STATE)/codex-bin"
}

@test "--purge looks after deleting what a login's link leads to, and says removed only when it is gone" {
    [ "$(id -u)" -ne 0 ] || skip "root removes everything"
    # `rm -rf` answers 0 or not as it likes; what is said goes by what is
    # there afterwards. A far end in a directory that cannot be written
    # stays, and so does the link, the only name it has here.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/scratch"
    mv "$(STATE)/claude-config" "$TESTDIR/scratch/login"
    ln -s "$TESTDIR/scratch/login" "$(STATE)/claude-config"
    local far; far=$(cd "$TESTDIR/scratch/login" && pwd -P)
    chmod 500 "$TESTDIR/scratch"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    chmod 700 "$TESTDIR/scratch"
    assert_output_contains "could not remove $far, which $(STATE)/claude-config is a link to"
    refute_output_contains "removed $(STATE)/claude-config"
    [ -d "$TESTDIR/scratch/login" ] || fail_with "the far end went after all; the test proves nothing"
    [ -L "$(STATE)/claude-config" ] || fail_with "the link went, and what it led to is still there with nothing to name it"
}

@test "--purge does not say a plain login directory is removed when it could not be" {
    [ "$(id -u)" -ne 0 ] || skip "root removes everything"
    # In a directory that cannot be written, `rm -rf` empties the login and
    # cannot take its name away: what is said goes by what is there.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    : > "$(STATE)/claude-config/marker"
    # With the image and what belongs to it gone already, so that the
    # logins are what the run comes to.
    rm -f "$(STATE)"/claude.sif "$(STATE)"/claude.sif.labels "$(STATE)"/seccomp-*.json
    chmod 500 "$(STATE)"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    chmod 700 "$(STATE)"
    assert_output_contains "could not remove $(STATE)/claude-config"
    refute_output_contains "removed $(STATE)/claude-config"
    [ -d "$(STATE)/claude-config" ] || fail_with "the directory went after all; the test proves nothing"
}

@test "--purge does not say a login is removed when what its link leads to could not be" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    # A link to the home directory itself is no login, whatever its name:
    # nothing is taken away, and nothing is said to have been.
    rmdir "$(STATE)/claude-local" 2>/dev/null || rm -rf "$(STATE)/claude-local"
    ln -s "$HOME" "$(STATE)/claude-local"
    : > "$HOME/keep-me"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    assert_output_contains "could not remove $(cd "$HOME" && pwd -P), which $(STATE)/claude-local is a link to"
    refute_output_contains "removed $(STATE)/claude-local"
    [ -e "$HOME/keep-me" ] || fail_with "the home directory was emptied"
}

@test "--purge does not empty the directory the logins are kept in, by a link to it under a login's name" {
    # Kept outside the home directory, as XDG_DATA_HOME allows: the other
    # agent's login is in there.
    export XDG_DATA_HOME="$TESTDIR/data"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    local state="$TESTDIR/data/agent-sandbox/apptainer"
    echo token > "$state/codex-config/auth.json"
    rm -rf "$state/claude-local"
    ln -s "$state" "$state/claude-local"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    assert_output_contains "$state/claude-local, a link to $(cd "$state" && pwd -P), which is no login and is left as it is"
    assert_output_contains "could not remove $(cd "$state" && pwd -P), which $state/claude-local is a link to"
    [ -s "$state/codex-config/auth.json" ] || fail_with "the other agent's login went with it"
}

@test "--purge keeps a login that a session is running under, and what that session shares, and says so" {
    command -v flock >/dev/null 2>&1 || skip "no flock here"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    mkdir -m 700 "$(STATE)/claude-profile-work" "$(STATE)/locks"
    : > "$(STATE)/claude-profile-work/.credentials.json"
    # As a launcher holds it, for as long as its session lasts.
    : > "$(STATE)/locks/claude-config"
    exec 6<> "$(STATE)/locks/claude-profile-work"; flock -s -n 6
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    assert_success
    local d
    for d in claude-profile-work claude-local claude-shared; do
        [ -d "$(STATE)/$d" ] || fail_with "$d was deleted under a running session"
        assert_output_contains "could not remove $(STATE)/$d — a session is still running"
    done
    assert_file_exists "$(STATE)/claude-profile-work/.credentials.json"
    # The default login was in nobody's use.
    [ ! -e "$(STATE)/claude-config" ] || fail_with "a login nobody was using was kept"
    exec 6>&-
}

@test "--purge without a tty and without --yes keeps the login directories" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    : > "$(STATE)/claude-config/.credentials.json"
    FAKE_APPTAINER=1 run no_terminal bash "$(installer claude)" --uninstall --purge
    assert_output_contains 'Directories kept.'
    assert_file_exists "$(STATE)/claude-config/.credentials.json"
}

@test "--purge deletes this agent's logins and leaves the other agent's, and its image, alone" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    mkdir -m 700 "$(STATE)/codex-profile-work"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    assert_success
    assert_file_missing "$(SIF)"
    [ ! -e "$(STATE)/claude-config" ]
    # Codex is still installed and still has what it needs to run.
    assert_file_exists "$(SIF codex)"
    assert_file_exists "$(STATE)/seccomp-amd64.json"
    [ -d "$(STATE)/codex-config" ] && [ -d "$(STATE)/codex-profile-work" ]
    FAKE_APPTAINER=1 PATH="$HOME/.local/bin:$PATH" run_install codex --check
    assert_success
}

@test "--purge finds the logins an earlier install under the other runtime left, whichever runtime is set up now" {
    # Uninstalled without --purge, the logins stay, and the manifest that
    # knew of them goes. Set up under the other runtime afterwards, --purge
    # went by the new manifest alone: a credential nothing would name again.
    run_install claude
    assert_success
    run bash "$(installer claude)" --uninstall
    assert_success
    docker_volume_exists claude-config-testuser || fail_with "the plain uninstall did not keep the volume; the test proves nothing"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    [ "$(manifest_value runtimes)" = apptainer ]
    FAKE_APPTAINER=1 run bash "$(installer claude)" --uninstall --purge --yes
    assert_success
    assert_output_contains "--purge will delete these volumes too, left by an earlier install under Docker, your Claude Code login there included:"
    assert_output_contains '    claude-config-testuser'
    ! docker_volume_exists claude-config-testuser || fail_with "Docker's login volume is still there"
    ! docker_volume_exists claude-local-testuser || fail_with "Docker's other volume is still there"
    [ ! -d "$(STATE)/claude-config" ] || fail_with "Apptainer's login is still there"

    # The other way round.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    echo secret > "$(STATE)/claude-config/.credentials.json"
    FAKE_APPTAINER=1 run bash "$(installer claude)" --uninstall
    assert_success
    [ -f "$(STATE)/claude-config/.credentials.json" ] || fail_with "the plain uninstall did not keep the login; the test proves nothing"
    run_install claude
    assert_success
    [ "$(manifest_value runtimes)" = docker ]
    run bash "$(installer claude)" --uninstall --purge --yes
    assert_success
    assert_output_contains "--purge will delete these directories too, left by an earlier install under Apptainer, your Claude Code login there included:"
    [ ! -e "$(STATE)/claude-config" ] || fail_with "Apptainer's login directory is still there"
    ! docker_volume_exists claude-config-testuser || fail_with "Docker's login volume is still there"
}

@test "--purge of a Docker install says nothing about directories where the other agent has its own under Apptainer" {
    run bash "$REPO_ROOT/install/claude.sh" --no-path-edit
    assert_success
    mkdir -p "$(STATE)/codex-config"
    echo token > "$(STATE)/codex-config/auth.json"
    run bash "$REPO_ROOT/install/claude.sh" --uninstall --purge --yes
    assert_success
    refute_output_contains 'directory as it is'
    refute_output_contains 'Run this again'
    [ -f "$(STATE)/codex-config/auth.json" ] || fail_with "Codex's login went"
}

@test "--purge of a Docker install with nothing of Apptainer's on the machine says what v1.8.1 said" {
    bash "$(old_installer)" > /dev/null 2>&1
    run bash "$(old_installer)" --uninstall --purge --yes
    local old=$output
    run_install claude
    run bash "$(installer claude)" --uninstall --purge --yes
    [ "$(printf '%s\n' "$output" | sed 's/[0-9]\{4\}-[0-9T:-]*Z//g')" = "$(printf '%s\n' "$old" | sed 's/[0-9]\{4\}-[0-9T:-]*Z//g')" ] \
        || fail_with "differs from v1.8.1: $(diff <(printf '%s\n' "$old") <(printf '%s\n' "$output"))"
}

# --- a purge with no record of an install, and one that cannot reach Docker --

@test "--uninstall --purge after a plain --uninstall finds the logins by their names, and deletes this user's alone" {
    run_install claude
    assert_success
    docker volume create claude-profile-work-testuser > /dev/null
    docker volume create claude-profile-a-work-testuser > /dev/null
    docker volume create claude-config-someoneelse > /dev/null
    docker volume create codex-config-testuser > /dev/null
    run_install claude --uninstall
    assert_success
    assert_file_missing "$(MANIFEST)"
    docker_volume_exists claude-config-testuser || fail_with "the plain uninstall did not keep the login; the test proves nothing"
    run_install claude --uninstall --purge --yes
    assert_success
    assert_output_contains "warning: --purge will delete these volumes, your Claude Code login included:"
    assert_output_contains '    claude-config-testuser'
    assert_output_contains '    claude-local-testuser'
    assert_output_contains '    claude-profile-work-testuser'
    local vol
    for vol in claude-config-testuser claude-local-testuser claude-profile-work-testuser; do
        ! docker_volume_exists "$vol" || fail_with "$vol is still there"
    done
    for vol in claude-profile-a-work-testuser claude-config-someoneelse codex-config-testuser; do
        docker_volume_exists "$vol" || fail_with "$vol is not this purge's to delete, and is gone"
        refute_output_contains "$vol"
    done
    # And then there is nothing, and it says so.
    run_install claude --uninstall --purge --yes
    assert_success
    assert_output_contains 'No login was found. Nothing to do.'
    refute_output_contains 'will delete'
}

@test "a purge with no record names only what is there" {
    docker volume create claude-config-testuser > /dev/null
    run_install claude --uninstall --purge --yes
    assert_success
    assert_output_contains '    claude-config-testuser'
    refute_output_contains 'claude-local-testuser'
    refute_output_contains 'under Apptainer'
}

@test "a purge with no record touches nothing but logins" {
    # With no record, whose these are cannot be told.
    run_install claude
    assert_success
    rm "$(MANIFEST)"
    : > "$FAKE_DOCKER_LOG"
    run_install claude --uninstall --purge --yes
    assert_success
    ! docker_volume_exists claude-config-testuser || fail_with "the login is still there"
    assert_file_exists "$(LAUNCHER)"
    assert_file_exists "$(DF)"
    refute_docker_ran 'image rm'
}

@test "a purge with no record asks, and unanswered it deletes nothing; asked again it still finds them" {
    # A record that goes with a question answered no would leave no way back.
    run_install claude
    assert_success
    run no_terminal bash "$(installer claude)" --uninstall --purge
    assert_output_contains 'Volumes kept.'
    assert_file_missing "$(MANIFEST)"
    run no_terminal bash "$(installer claude)" --uninstall --purge --quiet
    assert_success
    assert_output_contains 'Delete them?'
    assert_output_contains '    claude-config-testuser'
    run no_terminal bash "$(installer claude)" --uninstall --purge
    assert_output_contains 'Nothing was deleted.'
    docker_volume_exists claude-config-testuser || fail_with "the login went with the question unanswered"
    run_install claude --uninstall --purge --yes
    ! docker_volume_exists claude-config-testuser || fail_with "the login is still there"
}

@test "a purge with no record deletes login directories under Apptainer, through a link too, and without a docker says volumes were not looked for" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/scratch/login"
    echo secret > "$TESTDIR/scratch/login/.credentials.json"
    rm -rf "$(STATE)/claude-config"
    ln -s "$TESTDIR/scratch/login" "$(STATE)/claude-config"
    local far; far=$(cd "$TESTDIR/scratch/login" && pwd -P)
    FAKE_APPTAINER=1 run_install claude --uninstall
    assert_success
    [ -f "$far/.credentials.json" ] || fail_with "the plain uninstall did not keep the login; the test proves nothing"
    PATH="$(path_without docker)" run bash "$(installer claude)" --uninstall --purge --yes
    assert_success
    assert_output_contains "--purge will delete these directories, your Claude Code login under Apptainer included:"
    assert_output_contains "    $(STATE)/claude-config, a link to $far, which is deleted with it"
    assert_output_contains 'There is no `docker` on PATH, so no login was looked for in Docker'"'"'s volumes.'
    [ ! -e "$far" ] || fail_with "the login is still at the far end of the link"
    [ ! -e "$(STATE)/claude-shared" ] || fail_with "what the logins share is still there"
}

@test "a purge with no record and a Docker that does not answer says so, and is no success" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    assert_success
    FAKE_APPTAINER=1 run_install claude --uninstall
    assert_success
    PATH="$(stopped_docker)" run bash "$(installer claude)" --uninstall --purge --yes
    assert_status 11
    assert_output_contains 'error: Docker does not answer, so no login was looked for in its volumes.'
    assert_output_contains 'Start Docker and run the same command again.'
    # What could be reached is deleted all the same.
    [ ! -e "$(STATE)/claude-config" ] || fail_with "the login under Apptainer is still there"
    # With nothing else to delete, "nothing to do" would be a guess.
    PATH="$(stopped_docker)" run bash "$(installer claude)" --uninstall --purge --yes
    assert_status 11
    refute_output_contains 'Nothing to do'
    # And the same command finishes it once Docker is back.
    run_install claude --uninstall --purge --yes
    assert_success
    ! docker_volume_exists claude-config-testuser || fail_with "the login is still there"
}

@test "--purge of a Docker install that cannot reach Docker removes nothing, and the same command works afterwards" {
    # It listed the volumes, deleted none, said nothing of it, removed the
    # record and ended 0: a purge that read as one that had worked.
    local agent rec
    for agent in claude codex; do
        run_install "$agent"
        assert_success
        rec=$(cat "$(MANIFEST "$agent")")
        PATH="$(stopped_docker)" run bash "$(installer "$agent")" --uninstall --purge --yes --quiet
        assert_status 11
        assert_output_contains 'error: --purge cannot reach Docker, and your'
        assert_output_contains 'Cannot connect to the Docker daemon'
        assert_output_contains 'Nothing was removed.'
        assert_output_contains '--uninstall without --purge removes the rest'
        refute_output_contains 'will delete'
        [ "$(cat "$(MANIFEST "$agent")")" = "$rec" ] || fail_with "$agent: the record changed"
        assert_file_exists "$HOME/.local/bin/$agent-sandbox"
        assert_file_exists "$HOME/$agent-sandbox/Dockerfile"
        PATH="$(path_without docker)" run bash "$(installer "$agent")" --uninstall --purge --yes
        assert_status 10
        assert_output_contains 'There is no `docker` on PATH.'
        assert_file_exists "$(MANIFEST "$agent")"
        run_install "$agent" --uninstall --purge --yes
        assert_success
        ! docker_volume_exists "$agent-config-testuser" || fail_with "$agent: the login is still there"
        assert_file_missing "$(MANIFEST "$agent")"
    done
}

@test "--purge of an install under both runtimes that cannot reach Docker leaves Apptainer's logins too" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    assert_success
    PATH="$(stopped_docker)" run bash "$(installer claude)" --uninstall --purge --yes
    assert_status 11
    assert_file_exists "$(SIF)"
    [ -d "$(STATE)/claude-config" ] || fail_with "Apptainer's login went"
    assert_file_exists "$(MANIFEST)"
}

@test "a plain --uninstall needs no Docker, as before" {
    run_install claude
    assert_success
    PATH="$(stopped_docker)" run bash "$(installer claude)" --uninstall
    assert_success
    assert_file_missing "$(MANIFEST)"
    assert_file_missing "$(LAUNCHER)"
}

@test "--purge of an install that is Apptainer's alone does not need Docker, and says when it could not look there" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    PATH="$(stopped_docker)" FAKE_APPTAINER=1 run bash "$(installer claude)" --uninstall --purge --yes
    assert_success
    assert_output_contains 'warning: Docker does not answer, so a login that an earlier install left in its volumes was not looked for'
    [ ! -e "$(STATE)/claude-config" ] || fail_with "the login is still there"
    assert_file_missing "$(MANIFEST)"
    # With no docker at all there is nothing to say.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    PATH="$(path_without docker)" FAKE_APPTAINER=1 run bash "$(installer claude)" --uninstall --purge --yes
    assert_success
    refute_output_contains 'Docker does not answer'
}

@test "--purge says so when Docker goes away between the list and the deleting" {
    run_install claude
    assert_success
    docker volume create claude-profile-work-testuser > /dev/null
    local vol from
    # Straight after the list, and later, when the image is to go.
    for from in 'volume ls' 'image rm'; do
        PATH="$(stopped_docker "$from")" run bash "$(installer claude)" --uninstall --purge --yes
        # As v1.8.1 ends for a volume it could not remove.
        assert_success
        for vol in claude-config claude-local claude-profile-work; do
            assert_output_contains "warning: could not remove volume $vol-testuser: Docker does not answer any more"
        done
        refute_output_contains 'removed volume'
        run_install claude
        assert_success
    done
    docker_volume_exists claude-config-testuser || fail_with "the test proves nothing"
}

@test "a Docker that says it is there and lists no volumes is one that does not answer" {
    # Asked first whether it was there and then for the list, one that went
    # away in between ended the purge without a word, half done.
    FAKE_APPTAINER=1 run_install claude --runtime all
    assert_success
    local rec; rec=$(cat "$(MANIFEST)")
    PATH="$(hollow_docker)" run bash "$(installer claude)" --uninstall --purge --yes
    assert_status 11
    assert_output_contains 'Nothing was removed.'
    [ "$(cat "$(MANIFEST)")" = "$rec" ] || fail_with "the record changed"
    assert_file_exists "$(LAUNCHER)"
    # With no record: what can be reached is dealt with, and it is said.
    FAKE_APPTAINER=1 run_install claude --uninstall
    assert_success
    PATH="$(hollow_docker)" run bash "$(installer claude)" --uninstall --purge --yes
    assert_status 11
    assert_output_contains 'error: Docker does not answer, so no login was looked for in its volumes.'
    [ ! -e "$(STATE)/claude-config" ] || fail_with "the login under Apptainer is still there"
    # An install that is Apptainer's alone goes on.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    PATH="$(hollow_docker)" FAKE_APPTAINER=1 run bash "$(installer claude)" --uninstall --purge --yes
    assert_success
    assert_output_contains 'warning: Docker does not answer, so a login that an earlier install left'
    assert_file_missing "$(MANIFEST)"
    [ ! -e "$(STATE)/claude-config" ] || fail_with "the login under Apptainer is still there"
}

@test "--purge does not take the other agent's login with the download cache, where the two are one directory" {
    # The cache's directory is the state directory when XDG_CACHE_HOME is
    # XDG_DATA_HOME, or SANDBOX_STATE_DIR is in the cache.
    local how state
    for how in one-xdg state-in-cache; do
        case "$how" in
            one-xdg) export XDG_CACHE_HOME="$XDG_DATA_HOME"; state="$XDG_DATA_HOME/agent-sandbox/apptainer" ;;
            *) export XDG_CACHE_HOME="$HOME/.cache" SANDBOX_STATE_DIR="$HOME/.cache/agent-sandbox"; state="$SANDBOX_STATE_DIR/apptainer" ;;
        esac
        FAKE_APPTAINER=1 run_install claude --runtime apptainer
        assert_success
        FAKE_APPTAINER=1 run_install codex --runtime apptainer
        assert_success
        echo secret > "$state/codex-config/auth.json"
        FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
        assert_success
        [ -f "$state/codex-config/auth.json" ] || fail_with "$how: Codex's login went with Claude's purge"
        [ -f "$state/codex.sif" ] || fail_with "$how: Codex's image went with Claude's purge"
        [ ! -e "$state/claude-config" ] || fail_with "$how: Claude's login is still there"
        assert_output_contains "warning: left the download cache, $state/cache: logins are kept in the same place"
    done
}

# A docker of which `volume inspect` goes wrong, and nothing else does.
moody_docker() {
    mkdir -p "$TESTDIR/moody"
    printf '#!/bin/sh\n[ "$1 $2" != "volume inspect" ] || exit 1\nexec "%s" "$@"\n' "$REPO_ROOT/tests/fixtures/fakebin/docker" > "$TESTDIR/moody/docker"
    chmod +x "$TESTDIR/moody/docker"
    printf '%s:%s' "$TESTDIR/moody" "$PATH"
}

@test "--purge passes over no login because one question of it went wrong" {
    # `docker volume inspect` failed, the list of volumes did not: the login
    # was skipped without a word, and the record removed. In v1.8.1 too.
    run_install claude
    assert_success
    PATH="$(moody_docker)" run bash "$(installer claude)" --uninstall --purge --yes
    assert_success
    assert_output_contains 'removed volume claude-config-testuser'
    ! docker_volume_exists claude-config-testuser || fail_with "the login is still there"
    # One that Docker will not remove is said, and one that is not there is
    # not: the install's own two are named without having been looked for.
    run_install claude
    assert_success
    docker volume rm claude-local-testuser > /dev/null
    FAKE_DOCKER_VOL_IN_USE=claude-config-testuser run_install claude --uninstall --purge --yes
    assert_success
    assert_output_contains 'warning: could not remove volume claude-config-testuser'
    refute_output_contains 'could not remove volume claude-local-testuser'
}

# keep_at NAME DIR: the login NAME is a link to DIR from here on.
keep_at() {
    local at; at="$(STATE)/$1"
    if [ -d "$at" ] && [ ! -L "$at" ]; then mv "$at" "$TESTDIR/was-$1-$RANDOM"; fi
    mkdir -p "$2"
    ln -sfn "$2" "$at"
}

@test "--purge leaves a login that the other agent's is kept in the same place as, and says which" {
    # Both on scratch space, by links, the one inside the other, either way
    # round, or both at one place.
    local how mine other s
    for how in inside around same; do
        s="$TESTDIR/scratch-$how"
        case "$how" in
            inside) mine=$s/all; other=$s/all/codex ;;
            around) mine=$s/all/claude; other=$s/all ;;
            same)   mine=$s/all; other=$s/all ;;
        esac
        FAKE_APPTAINER=1 run_install claude --runtime apptainer
        assert_success
        FAKE_APPTAINER=1 run_install codex --runtime apptainer
        assert_success
        keep_at claude-config "$mine"
        keep_at codex-config "$other"
        echo secret > "$other/auth.json"
        echo secret > "$mine/.credentials.json"
        FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
        assert_success
        assert_output_contains "    $(STATE)/claude-config, a link to $(cd "$mine" && pwd -P), which is left as it is: $(STATE)/codex-config is kept in the same place"
        assert_output_contains "warning: left $(STATE)/claude-config as it is: $(STATE)/codex-config is kept in the same place"
        refute_output_contains "removed $(STATE)/claude-config"
        [ -f "$other/auth.json" ] || fail_with "$how: Codex's login went with Claude's purge"
        [ ! -e "$(STATE)/claude-local" ] || fail_with "$how: what is Claude's alone was left"
    done
}

@test "--purge sees the other agent's login in the same place when a session has closed its directory" {
    [ "$(id -u)" -ne 0 ] || skip "root enters everything"
    local all="$TESTDIR/scratch/all"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    keep_at claude-config "$all"
    keep_at codex-config "$all/codex"
    echo secret > "$all/codex/auth.json"
    chmod 000 "$all/codex"
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    chmod 700 "$all/codex"
    assert_success
    assert_output_contains "warning: left $(STATE)/claude-config as it is: $(STATE)/codex-config is kept in the same place"
    [ -f "$all/codex/auth.json" ] || fail_with "Codex's login went with Claude's purge"
}

@test "a purge with no record leaves the download cache" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    mkdir -p "$HOME/.cache/agent-sandbox/apptainer/cache/blob"
    FAKE_APPTAINER=1 run_install claude --uninstall
    assert_success
    run_install claude --uninstall --purge --yes
    assert_success
    [ ! -e "$(STATE)/claude-config" ] || fail_with "the login is still there"
    [ -d "$HOME/.cache/agent-sandbox/apptainer/cache/blob" ] || fail_with "the cache went, and was not named"
}

@test "a purge with no record under WSL says that Windows can be using the same volumes" {
    docker volume create claude-config-testuser > /dev/null
    run no_terminal bash "$(installer claude)" --uninstall --purge
    refute_output_contains 'Windows can share this Docker'
    SANDBOX_PROC_VERSION="$REPO_ROOT/tests/fixtures/procversion-wsl" run no_terminal bash "$(installer claude)" --uninstall --purge
    assert_output_contains 'Windows can share this Docker'
}

@test "--purge lists the volumes as v1.8.1 did when one of the install's own is not there" {
    local gone old
    for gone in claude-config claude-local; do
        bash "$(old_installer)" > /dev/null 2>&1
        docker volume create claude-profile-work-testuser > /dev/null
        docker volume rm "$gone-testuser" > /dev/null
        run bash "$(old_installer)" --uninstall --purge --yes
        old=$output
        run_install claude
        docker volume create claude-profile-work-testuser > /dev/null
        docker volume rm "$gone-testuser" > /dev/null
        run_install claude --uninstall --purge --yes
        assert_success
        [ "$output" = "$old" ] || fail_with "without $gone it differs from v1.8.1: $(diff <(printf '%s\n' "$old") <(printf '%s\n' "$output"))"
    done
}

@test "codex: --uninstall takes Codex away through a link, where its directory is one" {
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    mkdir -p "$TESTDIR/scratch/codex-programs/1.2.3/bin"
    echo program > "$TESTDIR/scratch/codex-programs/1.2.3/bin/codex"
    rm -rf "$(STATE)/codex-bin"
    ln -s "$TESTDIR/scratch/codex-programs" "$(STATE)/codex-bin"
    local far; far=$(cd "$TESTDIR/scratch/codex-programs" && pwd -P)
    FAKE_APPTAINER=1 run_install codex --uninstall
    assert_success
    assert_output_contains "removed $(STATE)/codex-bin, and $far, which it was a link to"
    [ ! -e "$TESTDIR/scratch/codex-programs" ] || fail_with "Codex is still at the far end of the link"
    [ ! -L "$(STATE)/codex-bin" ] || fail_with "the link is still there"
}

@test "--check --runtime docker on an install that is Apptainer's alone says Docker is not set up" {
    # Section 2.3: the runtime that is named is reported when it is not set
    # up. Apptainer's direction did; Docker's said nothing and ended 0.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    FAKE_APPTAINER=1 run bash "$(installer claude)" --check --runtime docker
    assert_status 1
    assert_output_contains '  Docker runtime      not set up'
    assert_output_contains "install/claude.sh | bash"
    # With no runtime named the report is the install's own, as before.
    FAKE_APPTAINER=1 run bash "$(installer claude)" --check
    refute_output_contains 'Docker runtime'
    FAKE_APPTAINER=1 run bash "$(installer claude)" --check --runtime all
    assert_status 1
    assert_output_contains '  Docker runtime      not set up'
}

@test "--uninstall takes away the Dockerfile that a failed Docker build left on an install that was Apptainer's alone" {
    # A plain run writes the Dockerfile before it builds. The build failed,
    # the manifest stayed as it was, naming no Docker, and --uninstall left
    # the file and the directory it is in.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    FAKE_DOCKER_BUILD_RC=1 run bash "$(installer claude)" --no-path-edit
    [ "$status" -ne 0 ] || fail_with "the Docker build did not fail; the test proves nothing"
    assert_file_exists "$(DF)"
    [ "$(manifest_value runtimes)" = apptainer ] || fail_with "runtimes=$(manifest_value runtimes)"
    FAKE_APPTAINER=1 run bash "$(installer claude)" --uninstall
    assert_success
    assert_file_missing "$(DF)"
    [ ! -e "$HOME/claude-sandbox" ] || fail_with "left in the source directory: $(ls -A "$HOME/claude-sandbox")"
    # A Dockerfile of somebody's own in that place is not the installer's.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    printf 'FROM debian:12\n' > "$(DF)"
    FAKE_APPTAINER=1 run bash "$(installer claude)" --uninstall
    assert_success
    assert_file_exists "$(DF)"
}

@test "the installer says so when script is not installed, and installs all the same" {
    # A launch whose output is redirected does without it; one at a terminal
    # is refused. Whoever installs should hear of it then.
    FAKE_APPTAINER=1 PATH="$(path_without script)" run bash "$(installer claude)" --runtime apptainer --no-path-edit
    assert_success
    assert_output_contains 'warning: `script` is not installed'
    assert_output_contains 'cannot be started at a terminal without it'
    command -v script >/dev/null 2>&1 || return 0
    FAKE_APPTAINER=1 run bash "$(installer claude)" --runtime apptainer --no-path-edit --force
    refute_output_contains '`script` is not installed'
}

@test "--uninstall on a machine with both removes both, and --purge names volumes and directories" {
    FAKE_APPTAINER=1 run_install claude --runtime all
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    assert_success
    assert_docker_ran 'image rm claude-sandbox-testuser'
    assert_docker_ran 'volume rm claude-config-testuser'
    assert_file_missing "$(SIF)"
    assert_file_missing "$(DF)"
    assert_file_missing "$(DEF)"
    assert_output_contains '--purge will delete these volumes, including your Claude Code login:'
    assert_output_contains '--purge will delete these directories, including your Claude Code login under Apptainer:'
    [ ! -e "$(STATE)" ]
}

@test "--uninstall with a runtime named is refused, and removes nothing" {
    # --uninstall removes every runtime's half (D35). Naming one would look
    # like asking for less, and with --purge the difference is the other
    # runtime's logins.
    FAKE_APPTAINER=1 run_install claude --runtime all
    : > "$(STATE)/claude-config/.credentials.json"
    : > "$FAKE_DOCKER_LOG"
    local rt
    for rt in apptainer docker all; do
        FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes --runtime "$rt"
        assert_status 64
        assert_output_contains '--uninstall takes no --runtime.'
        assert_output_contains 'Nothing was removed.'
    done
    assert_file_exists "$(MANIFEST)"
    assert_file_exists "$(SIF)"
    assert_file_exists "$(DF)"
    assert_executable "$(LAUNCHER)"
    assert_file_exists "$(STATE)/claude-config/.credentials.json"
    refute_docker_ran 'volume rm'
    refute_docker_ran 'image rm'
}

@test "--uninstall of a Docker install reads as it always did" {
    run bash "$(old_installer)"
    run bash "$(old_installer)" --uninstall --purge --yes
    local was=$output
    run_install claude
    FAKE_APPTAINER=1 run_install claude --uninstall --purge --yes
    [ "$output" = "$was" ] || fail_with "uninstalling a Docker install does not read as in v1.8.1"
    assert_apptainer_untouched
}

# ---------------------------------------------------------------------------
# Codex
# ---------------------------------------------------------------------------

@test "codex: the image is built without Codex in it, and checked by what it does have" {
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    assert_file_exists "$(SIF codex)"
    cmp -s "$(DEF codex)" "$REPO_ROOT/install/codex.def"
    # node is what the image carries; Codex is the launcher's to install.
    grep -q "exec .* $(SIF codex)\.new\.[0-9]* node --version" "$FAKE_APPTAINER_LOG" \
        || fail_with "the new image was not checked with node --version"
    refute_apptainer_ran 'codex --version'
    # Nothing of Docker's: no build, no registry lookup to pin a version for one.
    [ ! -s "$FAKE_DOCKER_LOG" ] || fail_with "docker was run: $(docker_log)"
    refute_output_contains 'pinning Codex'
    assert_file_mode 700 "$(STATE)/codex-config"
    [ ! -e "$(STATE)/claude-config" ]
}

@test "codex: config.toml is seeded into the login's directory with a plain copy, and then left alone" {
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    assert_output_contains "seeded config.toml into $(STATE)/codex-config"
    cmp -s "$(STATE)/codex-config/config.toml" "$HOME/codex-sandbox/config.toml"
    grep -q 'approval_policy = "never"' "$(STATE)/codex-config/config.toml"
    # The user's own edit, in the login, survives a re-run and an upgrade.
    printf 'model = "mine"\n' >> "$(STATE)/codex-config/config.toml"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_output_contains "config.toml already present in $(STATE)/codex-config"
    grep -q 'model = "mine"' "$(STATE)/codex-config/config.toml"
}

@test "codex: seeding never writes through a config.toml that a session has made a link" {
    # The login's directory is the session's to write. A link planted there
    # sent the copy to wherever it pointed, on the host.
    local cfg victim="$TESTDIR/victim"
    cfg="$(STATE)/codex-config/config.toml"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success

    # To a file of the user's: --force is what made the copy go ahead.
    printf 'mine\n' > "$victim"
    rm -f "$cfg"; ln -s "$victim" "$cfg"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer --force
    assert_success
    [ "$(cat "$victim")" = mine ] || fail_with "the copy went through the link: $(cat "$victim")"
    [ ! -L "$cfg" ] || fail_with "config.toml is still a link"
    cmp -s "$cfg" "$HOME/codex-sandbox/config.toml"

    # To a directory: a copy "to" it would be a copy into it.
    mkdir "$TESTDIR/somewhere"
    rm -f "$cfg"; ln -s "$TESTDIR/somewhere" "$cfg"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer --force
    assert_success
    [ -z "$(ls -A "$TESTDIR/somewhere")" ] || fail_with "something was written into the link's directory: $(ls -A "$TESTDIR/somewhere")"
    [ ! -L "$cfg" ]
    cmp -s "$cfg" "$HOME/codex-sandbox/config.toml"

    # To nothing yet: the file must not be created at the other end.
    rm -f "$cfg"; ln -s "$TESTDIR/not-yet" "$cfg"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    [ ! -e "$TESTDIR/not-yet" ] || fail_with "the copy was made at the far end of a dangling link"
    [ ! -L "$cfg" ]
    cmp -s "$cfg" "$HOME/codex-sandbox/config.toml"

    # Nothing of the copy is left beside the login.
    [ -z "$(ls -A "$(STATE)" | grep '^\.codex-config')" ] || fail_with "a temporary file was left in $(STATE)"
}

@test "codex: a run for the second runtime keeps the source directory the first was given" {
    # src_dir= went back to the default while dockerfile= stayed, and the
    # launcher, which rebuilds Codex from src_dir, found no Dockerfile there
    # at every release.
    run_install codex --src-dir "$TESTDIR/src" --prefix "$TESTDIR/bin"
    assert_success
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    [ "$(manifest_value src_dir codex)" = "$TESTDIR/src" ] || fail_with "src_dir=$(manifest_value src_dir codex)"
    [ "$(manifest_value dockerfile codex)" = "$TESTDIR/src/Dockerfile" ]
    [ "$(manifest_value bin_dir codex)" = "$TESTDIR/bin" ] || fail_with "bin_dir=$(manifest_value bin_dir codex)"
    assert_file_exists "$TESTDIR/src/codex.def"
    assert_file_exists "$TESTDIR/src/config.toml"
    [ ! -e "$HOME/codex-sandbox" ] || fail_with "the default source directory was made: $(ls -A "$HOME/codex-sandbox")"
    [ ! -e "$HOME/.local/bin/codex-sandbox" ] || fail_with "a second launcher was written to the default place"
    # The same through the launcher, which names no directory.
    export FAKE_INSTALLER_DIR="$REPO_ROOT/install"
    SANDBOX_RUNTIME=apptainer FAKE_APPTAINER=1 run bash "$TESTDIR/bin/codex-sandbox" --sandbox-upgrade --no-path-edit --force
    assert_success
    [ "$(manifest_value src_dir codex)" = "$TESTDIR/src" ] || fail_with "after --sandbox-upgrade: src_dir=$(manifest_value src_dir codex)"
    [ ! -e "$HOME/codex-sandbox" ]
}

@test "codex: a run for the second runtime with another source directory leaves Docker's Dockerfile findable" {
    # src_dir= follows the last run, and Docker's Dockerfile stays where the
    # first put it. The launcher went by src_dir=, and after the next Codex
    # release every Docker launch said "no Dockerfile".
    run_install codex --src-dir "$TESTDIR/src"
    assert_success
    FAKE_APPTAINER=1 run_install codex --runtime apptainer --src-dir "$TESTDIR/src2"
    assert_success
    [ "$(manifest_value src_dir codex)" = "$TESTDIR/src2" ]
    [ "$(manifest_value dockerfile codex)" = "$TESTDIR/src/Dockerfile" ]
    export FAKE_CODEX_VERSION=9.9.9
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    run bash "$HOME/.local/bin/codex-sandbox"
    assert_success
    refute_output_contains 'no Dockerfile at'
    assert_output_contains 'Codex 9.9.9 available'
    assert_docker_ran "$TESTDIR/src"
}

@test "codex: a source directory v1.8.1 recorded by a relative name is not looked for under the project" {
    # After a Codex release the launcher rebuilds from the Dockerfile the
    # manifest names. `src` from v1.8.1's --src-dir src was the project's own
    # src/, and its Dockerfile was built as the user's sandbox image.
    run_install codex
    assert_success
    local m; m=$(MANIFEST codex)
    sed -e 's|^src_dir=.*|src_dir=src|' -e 's|^dockerfile=.*|dockerfile=src/Dockerfile|' "$m" > "$m.new" && mv "$m.new" "$m"
    mkdir -p "$TESTDIR/proj/src"
    printf 'FROM scratch\n' > "$TESTDIR/proj/src/Dockerfile"
    cd "$TESTDIR/proj"
    export FAKE_CODEX_VERSION=9.9.9
    : > "$FAKE_DOCKER_LOG"
    run bash "$HOME/.local/bin/codex-sandbox"
    ! grep -E 'docker build .* src$' "$FAKE_DOCKER_LOG" || fail_with "the image was built from the project's own src/: $(grep 'build' "$FAKE_DOCKER_LOG")"
    assert_docker_ran "$HOME/codex-sandbox"
}

@test "codex: --force keeps a copy of the login's own settings, and never of what a link leads to" {
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    local cfg; cfg="$(STATE)/codex-config/config.toml"
    printf 'model = "mine"\n' >> "$cfg"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer --force
    assert_success
    assert_output_contains 'your version is saved as config.toml.bak.'
    grep -q 'model = "mine"' "$cfg".bak.* || fail_with "no copy of the edited settings"
    cmp -s "$cfg" "$HOME/codex-sandbox/config.toml" || fail_with "not put back as shipped"
    # A session can make the name a link to any file of the user's. A copy of
    # that in the login would hand it to the next session.
    rm -f "$cfg" "$cfg".bak.*
    printf 'secret\n' > "$TESTDIR/private"
    ln -s "$TESTDIR/private" "$cfg"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer --force
    assert_success
    ! grep -rq secret "$(STATE)/codex-config" || fail_with "the login was given a copy of the link's target"
    [ "$(cat "$TESTDIR/private")" = secret ]
}

@test "codex: the copy that seeds config.toml is made beside the login, never in it" {
    # The login's directory is a session's to write, and a name in it can be
    # a link by the time it is written to.
    mkdir -p "$TESTDIR/bin"
    local real; real=$(command -v cp)
    cat > "$TESTDIR/bin/cp" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do last=\$a; done
case "\$*" in *config.toml*) printf '%s\n' "\$last" >> "$TESTDIR/cp.log" ;; esac
exec "$real" "\$@"
EOF
    chmod 755 "$TESTDIR/bin/cp"
    PATH="$TESTDIR/bin:$PATH" FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    assert_output_contains "seeded config.toml into $(STATE)/codex-config"
    [ -s "$TESTDIR/cp.log" ] || fail_with "the stand-in saw no copy of config.toml; the test proves nothing"
    ! grep -q "^$(STATE)/codex-config/" "$TESTDIR/cp.log" || fail_with "a copy was written inside the login: $(cat "$TESTDIR/cp.log")"
    grep -q "^$(STATE)/\.codex-config\.toml\.[0-9]*$" "$TESTDIR/cp.log" || fail_with "copied to: $(cat "$TESTDIR/cp.log")"
}

@test "codex: a link to a directory put back where config.toml was removed is not entered" {
    # Between the removal and the new name a session can put a link there
    # again. A link to a directory, taken for a directory, has the file made
    # inside it.
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    local cfg; cfg="$(STATE)/codex-config/config.toml"
    mkdir -p "$TESTDIR/bin" "$TESTDIR/somewhere"
    local real; real=$(command -v rm)
    cat > "$TESTDIR/bin/rm" <<EOF
#!/usr/bin/env bash
"$real" "\$@"; rc=\$?
for a in "\$@"; do last=\$a; done
if [ "\$last" = "$cfg" ]; then ln -s "$TESTDIR/somewhere" "$cfg"; echo planted >> "$TESTDIR/rm.log"; fi
exit "\$rc"
EOF
    chmod 755 "$TESTDIR/bin/rm"
    PATH="$TESTDIR/bin:$PATH" FAKE_APPTAINER=1 run_install codex --runtime apptainer --force
    assert_success
    [ -s "$TESTDIR/rm.log" ] || fail_with "the stand-in planted nothing; the test proves nothing"
    [ -z "$(ls -A "$TESTDIR/somewhere")" ] || fail_with "written into the directory the link named: $(ls -A "$TESTDIR/somewhere")"
    assert_output_contains "could not seed config.toml into $(STATE)/codex-config"
    [ -z "$(ls -A "$(STATE)" | grep '^\.codex-config')" ] || fail_with "a temporary file was left in $(STATE)"
}

@test "adding Apptainer to an older Docker install says that Docker's half was not touched, and how to upgrade it" {
    # The run says "is at vN", which is true of the launcher and the manifest.
    # The Dockerfile and the image stay the earlier release's, as they must.
    bash "$(old_installer)" > /dev/null 2>&1
    local old_df; old_df=$(file_sha "$HOME/claude-sandbox/Dockerfile")
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    [ "$(file_sha "$HOME/claude-sandbox/Dockerfile")" = "$old_df" ] || fail_with "Docker's Dockerfile was changed by a run for Apptainer"
    assert_output_contains "  Docker's half of it was not touched: its Dockerfile and image are an earlier release's."
    assert_output_contains "  To bring that up to v$(tr -d ' \n' < "$REPO_ROOT/VERSION") too:  curl -fsSL "
    printf '%s\n' "$output" | grep 'To bring that up' | grep -q '/install/claude.sh | bash$' || fail_with "not the plain install command: $(printf '%s\n' "$output" | grep 'To bring that up')"
    # Said again for as long as it is so.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_output_contains "Docker's half of it was not touched"
    # The plain command upgrades it, and says nothing of the kind.
    run_install claude
    assert_success
    refute_output_contains "Docker's half"
    # And then there is nothing to say.
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    refute_output_contains "Docker's half"
}

@test "a run for Apptainer with no Docker half, or with a current one, says nothing about Docker's half" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    refute_output_contains "Docker's half"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    refute_output_contains "Docker's half"
    FAKE_APPTAINER=1 run_install codex --runtime all
    assert_success
    refute_output_contains "Docker's half"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    refute_output_contains "Docker's half"
    # A Dockerfile the user has edited is still this release's.
    echo '# mine' >> "$HOME/codex-sandbox/Dockerfile"
    FAKE_APPTAINER=1 run_install codex --runtime apptainer
    assert_success
    refute_output_contains "Docker's half"
}

@test "codex: under Docker the order of what is said and done is as it was" {
    run bash "$(old_installer codex)"
    assert_success
    # Paths and wording only: the two releases' own version numbers differ.
    local was
    was=$(printf '%s\n' "$output" | sed 's/v[0-9][0-9.]*//g')
    rm -rf "$HOME/codex-sandbox" "$HOME/.local" "$HOME/.bashrc" "$HOME/.profile" "$FAKE_DOCKER_STATE"; mkdir -p "$FAKE_DOCKER_STATE"
    run_install codex
    assert_success
    [ "$(printf '%s\n' "$output" | sed 's/v[0-9][0-9.]*//g')" = "$was" ] || fail_with "a Codex install under Docker does not read as in v1.8.1"
}

# --- a newer system for the image, and images that a release left alone ---------

@test "image: one built by an older release that this one would build alike is left, and is not called old" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    # One that this release built is as it was after a second run.
    local was; was=$(cksum < "$(SIF).labels")
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    [ "$(cksum < "$(SIF).labels")" = "$was" ] || fail_with "the record was written again: $(cat "$(SIF).labels")"
    sed -e 's/^installer_version=.*/installer_version=1.9.0/' "$(SIF).labels" > "$TESTDIR/l" && mv "$TESTDIR/l" "$(SIF).labels"
    mkdir -p "$TESTDIR/proj"; cd "$TESTDIR/proj"
    SANDBOX_RUNTIME=apptainer FAKE_APPTAINER=1 run bash "$HOME/.local/bin/claude-sandbox" --sandbox-doctor
    assert_output_contains 'older than this launcher'
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains 'is up to date'
    SANDBOX_RUNTIME=apptainer FAKE_APPTAINER=1 run bash "$HOME/.local/bin/claude-sandbox" --sandbox-doctor
    refute_output_contains 'older than this launcher'
    assert_output_contains 'image system        fetched today'
    # What built it is still said, and a second run adds nothing.
    grep -qx 'installer_version=1.9.0' "$(SIF).labels"
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    [ "$(grep -c '^good_for=' "$(SIF).labels")" -eq 1 ]
}

@test "image: an Apptainer image older than 30 days is built again, and kept where that fails" {
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    sed "s/^base_fetched=.*/base_fetched=$(($(date +%s) - 31 * 86400 - 60))/" "$(SIF).labels" > "$TESTDIR/l" && cp "$TESTDIR/l" "$(SIF).labels"
    # Where the build fails, and where what it built does not run.
    local was how; was=$(cksum < "$(SIF)")
    for how in FAKE_APPTAINER_BUILD_RC=1 FAKE_APPTAINER_SELFTEST_RC=127; do
        export "${how?}"
        FAKE_APPTAINER=1 run_install claude --runtime apptainer
        unset "${how%%=*}"
        assert_success
        assert_output_contains 'the one you have is kept, and works as before'
        [ "$(cksum < "$(SIF)")" = "$was" ] || fail_with "$how: the image was touched"
        [ -z "$(ls "$(STATE)" | grep -F '.new.')" ] || fail_with "$how: left behind: $(ls "$(STATE)")"
    done
    FAKE_APPTAINER=1 run_install claude --runtime apptainer
    assert_success
    assert_output_contains 'for a newer system (the one in it: fetched 31 days ago)'
    [ "$(($(date +%s) - $(sed -n 's/^base_fetched=//p' "$(SIF).labels")))" -lt 600 ]
}
