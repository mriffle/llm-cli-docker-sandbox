#!/usr/bin/env bats
# Documentation is part of the deliverable: these check that what the README
# promises is what the shipped scripts actually do.

load '../helper'

setup() { common_setup; }
teardown() { common_teardown; }

RAW_BASE="https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main"

@test "the version in VERSION is stamped into all four installers" {
    local v
    v=$(tr -d ' \n' < "$REPO_ROOT/VERSION")
    grep -q "INSTALLER_VERSION=\"$v\"" "$REPO_ROOT/install/claude.sh"
    grep -q "INSTALLER_VERSION=\"$v\"" "$REPO_ROOT/install/codex.sh"
    grep -q "InstallerVersion = '$v'" "$REPO_ROOT/install/claude.ps1"
    grep -q "InstallerVersion = '$v'" "$REPO_ROOT/install/codex.ps1"
}

@test "the version is stamped into the embedded launchers too" {
    local v
    v=$(tr -d ' \n' < "$REPO_ROOT/VERSION")
    grep -q "SANDBOX_VERSION=\"$v\"" "$REPO_ROOT/install/claude.sh"
    grep -q "SandboxVersion = '$v'" "$REPO_ROOT/install/claude.ps1"
}

@test "every install URL in the docs points at a file that exists" {
    local url path
    grep -oh "$RAW_BASE/install/[a-z]*\.\(sh\|ps1\)" \
        "$REPO_ROOT/README.md" "$REPO_ROOT/WINDOWS.md" "$REPO_ROOT/MANUAL.md" \
        | sort -u | while read -r url; do
            path="$REPO_ROOT/${url#"$RAW_BASE"/}"
            [ -f "$path" ] || fail_with "docs reference a missing file: $url"
        done
}

@test "the docs' raw base matches the one compiled into the installers" {
    grep -q "RAW_BASE=\"$RAW_BASE\"" "$REPO_ROOT/install/claude.sh"
    grep -q "RawBase          = '$RAW_BASE'" "$REPO_ROOT/install/claude.ps1"
}

@test "every --sandbox-* flag the README documents is handled by the launcher" {
    local flag
    for flag in $(grep -oh -- '--sandbox-[a-z-]*' "$REPO_ROOT/README.md" | sort -u); do
        grep -qE -- "[[:space:]]$flag[|)]" "$REPO_ROOT/install/claude.sh" \
            || fail_with "README documents $flag but the launcher does not handle it"
    done
}

@test "every installer flag the README documents is accepted" {
    run_install claude --check
    local flag
    for flag in --check --force --uninstall --purge --no-build --no-path-edit --yes --quiet --help; do
        grep -qE -- "[[:space:]]$flag[|)]" "$REPO_ROOT/install/claude.sh" \
            || fail_with "README documents $flag but parse_args does not accept it"
    done
    for flag in --prefix --src-dir; do
        grep -qE -- "[[:space:]]$flag[|)=]" "$REPO_ROOT/install/claude.sh" \
            || fail_with "README documents $flag but parse_args does not accept it"
    done
}

@test "every -Flag the README documents is a real PowerShell parameter" {
    local flag
    for flag in Check Force Uninstall Purge Prefix PrintPath; do
        grep -q "\[switch\]\$$flag\|\[string\]\$$flag" "$REPO_ROOT/install/claude.ps1" \
            || fail_with "README documents -$flag but claude.ps1 has no such parameter"
    done
}

# The README tells people to wrap the installer in eval. That only works while
# the installer actually emits the line, and while nothing else reaches stdout.
@test "the eval form the README documents is a thing the installers support" {
    grep -qF 'eval "$(curl -fsSL' "$REPO_ROOT/README.md" \
        || fail_with "README no longer documents the eval install form"
    local agent
    for agent in claude codex; do
        grep -q 'emit_shell_eval' "$REPO_ROOT/install/$agent.sh" \
            || fail_with "$agent.sh does not emit the PATH line the README promises"
        grep -qF 'tee "$log" >&2' "$REPO_ROOT/install/$agent.sh" \
            || fail_with "$agent.sh lets the docker build stream reach stdout, breaking eval"
    done
}

@test "the README's paste-me PATH line is the one the installer prints" {
    grep -qF 'export PATH="$HOME/.local/bin:$PATH"' "$REPO_ROOT/README.md" \
        || fail_with "README no longer shows the export line the installer prints"
    grep -qF 'PATH_EXPORT_LINE="export PATH=' "$REPO_ROOT/install/claude.sh" \
        || fail_with "the installer no longer builds that line"
}

@test "the persistence table names the volumes the installers actually create" {
    local vol
    for vol in claude-config claude-local codex-config; do
        grep -qF "$vol" "$REPO_ROOT/README.md" || fail_with "README omits the $vol volume"
    done
    grep -q 'VOLUME_BASENAMES="claude-config claude-local"' "$REPO_ROOT/install/claude.sh"
    grep -q 'VOLUME_BASENAMES="codex-config"' "$REPO_ROOT/install/codex.sh"
}

@test "MANUAL.md still carries the hand-build path it is there to document" {
    grep -q 'FROM node:24-slim' "$REPO_ROOT/MANUAL.md"
    grep -q 'docker build --build-arg UID' "$REPO_ROOT/MANUAL.md"
    grep -q 'approval_policy = "never"' "$REPO_ROOT/MANUAL.md"
}

@test "the Dockerfiles the installers embed match the ones MANUAL.md documents" {
    # Not byte-identical (the shipped ones carry a managed-by header), but the
    # build instructions themselves must not drift apart. Every line, not just
    # each instruction's first: the entrypoint script lives in continuation
    # lines of a RUN.
    local line
    while IFS= read -r line; do
        grep -qF -- "$line" "$REPO_ROOT/MANUAL.md" \
            || fail_with "MANUAL.md is missing a Dockerfile line the installer ships: $line"
    done < <(grep -vE '^[[:space:]]*(#|$)' "$REPO_ROOT/src/assets/claude.Dockerfile")
}

@test "the Codex Dockerfile the installer embeds matches the one MANUAL.md documents" {
    local line
    while IFS= read -r line; do
        grep -qF -- "$line" "$REPO_ROOT/MANUAL.md" \
            || fail_with "MANUAL.md is missing a Dockerfile line the installer ships: $line"
    done < <(grep -vE '^[[:space:]]*(#|$)' "$REPO_ROOT/src/assets/codex.Dockerfile")
    # And the other way for the one line that was wrong in both until
    # v1.8.1: declared at the top, the version made every release a full
    # rebuild.
    [ "$(grep -c '^ARG CODEX_VERSION=' "$REPO_ROOT/MANUAL.md")" -eq 1 ] \
        || fail_with "MANUAL.md declares CODEX_VERSION more than once"
}

@test "the Claude image installs Claude Code natively, not with npm" {
    # An npm install updates itself in the image layer, so every update was
    # lost at the end of the session. Only the native install lives in the
    # claude-local volume.
    refute_file_contains "$REPO_ROOT/src/assets/claude.Dockerfile" '@anthropic-ai/claude-code'
    refute_file_contains "$REPO_ROOT/MANUAL.md" '@anthropic-ai/claude-code'
    refute_file_contains "$REPO_ROOT/MANUAL.md" 'npm install is only a first-run bootstrap'
    assert_file_contains "$REPO_ROOT/src/assets/claude.Dockerfile" 'https://claude.ai/install.sh'
}

@test "the README's security notes describe the socket as it now behaves" {
    # From v1.2.0 the images ship the Docker CLI and --sandbox-docker can mount
    # the host socket. The old note promised the opposite, which would leave a
    # false claim in the section people read to decide whether to trust this.
    refute_file_contains "$REPO_ROOT/README.md" 'The images contain no Docker client'
    assert_file_contains "$REPO_ROOT/README.md" '--sandbox-docker'
    grep -qF -- '--sandbox-docker' "$REPO_ROOT/install/claude.ps1" \
        || fail_with "the PowerShell launcher never mentions --sandbox-docker"
}

@test "the README documents the mount the launchers actually use" {
    # The fixed /workspace mount gave every project one agent identity; the
    # README has to describe the mirrored mount and the way back out of it.
    assert_file_contains "$REPO_ROOT/README.md" 'SANDBOX_WORKDIR'
    grep -qF -- 'container_workdir' "$REPO_ROOT/install/claude.sh" \
        || fail_with "README documents SANDBOX_WORKDIR but the launcher has no such override"
    grep -qF -- 'SANDBOX_WORKDIR' "$REPO_ROOT/install/claude.ps1" \
        || fail_with "the PowerShell launcher is missing the SANDBOX_WORKDIR override"
    refute_file_contains "$REPO_ROOT/README.md" '| `/workspace` | bind mount'
}

@test "CLAUDE.md documents the constraints that have actually broken the build" {
    local f="$REPO_ROOT/CLAUDE.md"
    assert_file_exists "$f"
    # The generated-file rule is the one a contributor must not miss.
    assert_file_contains "$f" 'install/` is generated'
    assert_file_contains "$f" 'tools/build.sh'
    # Each of these corresponds to a real failure this repo has already had.
    assert_file_contains "$f" 'bash 3.2'
    assert_file_contains "$f" 'here-document nested inside'
    assert_file_contains "$f" 'must not assume Linux'
    assert_file_contains "$f" 'jq'
}

@test "CLAUDE.md names the tools and tiers that actually exist" {
    local f="$REPO_ROOT/CLAUDE.md" t
    for t in tools/build.sh tools/test.sh tools/fetch-tools.sh tools/check-portability.sh; do
        assert_file_contains "$f" "$t"
        [ -x "$REPO_ROOT/$t" ] || fail_with "CLAUDE.md names $t but it is not executable"
    done
    # Every SANDBOX_FAKE_* seam it advertises must exist in the shipped code.
    local seam
    for seam in SANDBOX_FAKE_UID SANDBOX_FAKE_UNAME_S SANDBOX_OS_RELEASE SANDBOX_PROC_VERSION SANDBOX_FAKE_EUID; do
        grep -qF "$seam" "$f" || fail_with "CLAUDE.md should mention the $seam seam"
        grep -qF "$seam" "$REPO_ROOT/install/claude.sh" \
            || fail_with "CLAUDE.md documents $seam but the installer has no such seam"
    done
}

@test "CLAUDE.md's CI job names match the workflow" {
    local job
    for job in generated-files-are-fresh lint-and-test macos e2e apptainer windows-smoke; do
        assert_file_contains "$REPO_ROOT/CLAUDE.md" "$job"
        assert_file_contains "$REPO_ROOT/.github/workflows/test.yml" "$job"
    done
}

@test "CLAUDE.md says what else is generated, and how the Apptainer tests are kept off other machines" {
    local f="$REPO_ROOT/CLAUDE.md" t
    # The definition files are generated like the installers, and the
    # translator is a tool that exists.
    assert_file_contains "$f" 'install/claude.def'
    assert_file_contains "$f" 'tools/gen-def.sh'
    [ -x "$REPO_ROOT/tools/gen-def.sh" ]
    assert_file_contains "$f" '# @docker-only'
    for t in '# @from' '# @steps' '# @environment' '# @file'; do
        assert_file_contains "$f" "$t"
        grep -qF "            '$t" "$REPO_ROOT/tools/gen-def.sh" || fail_with "CLAUDE.md names the stub line $t but tools/gen-def.sh does not read it"
    done
    assert_file_contains "$REPO_ROOT/src/claude.sh" '# @embed install/claude.def AS ASSET_DEF'
    # The tier and the seams it names are real.
    assert_file_contains "$f" 'e2e-apptainer'
    grep -q 'e2e-apptainer' "$REPO_ROOT/tools/test.sh"
    [ -d "$REPO_ROOT/tests/e2e-apptainer" ]
    for t in FAKE_APPTAINER=1 FAKE_SINGULARITY=1; do
        assert_file_contains "$f" "$t"
    done
    grep -q 'FAKE_APPTAINER:-}" = 1 \] || exit 127' "$REPO_ROOT/tests/fixtures/fakebin/apptainer" \
        || fail_with "the fake apptainer is no longer opt-in"
    grep -q 'FAKE_SINGULARITY:-}" = 1 \] || exit 127' "$REPO_ROOT/tests/fixtures/fakebin/singularity" \
        || fail_with "the fake singularity is no longer opt-in"
    assert_file_contains "$f" 'SANDBOX_REQUIRE_NODE=1'
    assert_file_contains "$REPO_ROOT/.github/workflows/test.yml" 'SANDBOX_REQUIRE_NODE: "1"'
    assert_file_contains "$REPO_ROOT/.github/workflows/test.yml" 'SANDBOX_E2E_REQUIRE_APPTAINER_RUNTIME: "1"'
    # The Apptainer job is on the release Apptainer's own packages serve.
    grep -A3 '^  apptainer:$' "$REPO_ROOT/.github/workflows/test.yml" | grep -q 'runs-on: ubuntu-24.04' \
        || fail_with "the apptainer CI job is not pinned to ubuntu-24.04"
    assert_file_contains "$f" 'ubuntu-24.04'
}

@test "the installers carry the Apptainer seccomp profiles and definition file they were built with" {
    local agent arch
    for agent in claude codex; do
        # The definition file, whole, inside the installer.
        awk '/^__asset_ASSET_DEF\(\) \{$/ { on = 1; getline; next } on && /^__SANDBOX_ASSET_EOF__$/ { exit } on' \
            "$REPO_ROOT/install/$agent.sh" > "$TESTDIR/$agent.def"
        cmp -s "$TESTDIR/$agent.def" "$REPO_ROOT/install/$agent.def" \
            || fail_with "install/$agent.sh does not embed install/$agent.def as it is"
        for arch in AMD64 ARM64 NESTED_AMD64 NESTED_ARM64; do
            grep -q "^__asset_ASSET_SECCOMP_$arch() {\$" "$REPO_ROOT/install/$agent.sh" \
                || fail_with "install/$agent.sh does not carry the $arch profile"
        done
        awk '/^__asset_ASSET_SECCOMP_AMD64\(\) \{$/ { on = 1; getline; next } on && /^__SANDBOX_ASSET_EOF__$/ { exit } on' \
            "$REPO_ROOT/install/$agent.sh" > "$TESTDIR/profile"
        cmp -s "$TESTDIR/profile" "$REPO_ROOT/src/assets/seccomp-apptainer-amd64.json" \
            || fail_with "install/$agent.sh carries another amd64 profile than src/assets has"
    done
    # The PowerShell installers set up Docker only, and carry neither.
    refute_file_contains "$REPO_ROOT/install/claude.ps1" 'SCMP_ACT_TRACE'
    refute_file_contains "$REPO_ROOT/install/claude.ps1" 'Bootstrap: docker'
}

@test "the README documents --sandbox-ro as both launchers implement it" {
    # From v1.3.0 a launch can mount extra host paths, read-only. The security
    # note that promised "no host path but $PWD" would otherwise be a false
    # claim in the section people read to decide whether to trust this.
    assert_file_contains "$REPO_ROOT/README.md" '--sandbox-ro'
    refute_file_contains "$REPO_ROOT/README.md" 'the one exception being the Docker socket'
    grep -qF -- '--sandbox-ro' "$REPO_ROOT/install/claude.ps1" \
        || fail_with "the PowerShell launcher never mentions --sandbox-ro"
    grep -qF -- ':ro' "$REPO_ROOT/MANUAL.md" \
        || fail_with "MANUAL.md does not show the hand-built read-only mount"
}

@test "the docs document --sandbox-rw, and the paths it refuses, as both launchers implement it" {
    # From v1.5.0 a launch can mount extra host paths writable. The refusal of
    # home's dotfiles is the security promise; it must be stated where people
    # decide whether to use the flag.
    assert_file_contains "$REPO_ROOT/README.md" '--sandbox-rw'
    assert_file_contains "$REPO_ROOT/README.md" '~/AppData'
    assert_file_contains "$REPO_ROOT/MANUAL.md" '--sandbox-rw'
    assert_file_contains "$REPO_ROOT/WINDOWS.md" '--sandbox-rw'
    local f
    for f in claude.sh codex.sh claude.ps1 codex.ps1; do
        grep -qF -- '--sandbox-rw' "$REPO_ROOT/install/$f" \
            || fail_with "install/$f never mentions --sandbox-rw"
    done
}

@test "the GPU flags the README documents exist in both launchers" {
    # The generic flag check above reads only the shell launcher. GPU
    # passthrough is on the native Windows route too, so hold that one to the
    # README as well.
    local flag
    for flag in --sandbox-gpu --sandbox-no-gpu; do
        assert_file_contains "$REPO_ROOT/README.md" "$flag"
        grep -qF -- "'$flag'" "$REPO_ROOT/install/claude.ps1" \
            || fail_with "README documents $flag but the PowerShell launcher does not handle it"
    done
    assert_file_contains "$REPO_ROOT/README.md" 'SANDBOX_NO_GPU=1'
}

@test "the docs document Apptainer as all four installers implement it" {
    # The launcher flag, the installer option that puts Apptainer in the image,
    # and the one host that needs a profile loaded by hand.
    assert_file_contains "$REPO_ROOT/README.md" '--sandbox-apptainer'
    assert_file_contains "$REPO_ROOT/README.md" '--with-apptainer'
    assert_file_contains "$REPO_ROOT/README.md" 'SANDBOX_APPARMOR_PROFILE'
    assert_file_contains "$REPO_ROOT/README.md" 'SANDBOX_APPTAINER=1'
    assert_file_contains "$REPO_ROOT/MANUAL.md" 'seccomp-nested.json'
    assert_file_contains "$REPO_ROOT/WINDOWS.md" '--sandbox-apptainer'
    local f
    for f in claude.sh codex.sh; do
        grep -qE -- '[[:space:]]--with-apptainer\)' "$REPO_ROOT/install/$f" \
            || fail_with "install/$f does not accept --with-apptainer"
        grep -qE -- '[[:space:]]--without-apptainer\)' "$REPO_ROOT/install/$f" \
            || fail_with "install/$f does not accept --without-apptainer"
    done
    for f in claude.ps1 codex.ps1; do
        grep -qF -- "'--sandbox-apptainer'" "$REPO_ROOT/install/$f" \
            || fail_with "the PowerShell launcher in install/$f does not handle --sandbox-apptainer"
        grep -qF -- '[switch]$WithApptainer' "$REPO_ROOT/install/$f" \
            || fail_with "install/$f has no -WithApptainer parameter"
    done
}

@test "the AppArmor profile the README shows is the one the launchers print" {
    # A user may load it from either place; they must end up with one profile.
    local line
    for line in 'sudo tee /etc/apparmor.d/sandbox-userns >/dev/null' \
                'abi <abi/4.0>,' \
                'include <tunables/global>' \
                '  userns,' \
                'sudo apparmor_parser -r /etc/apparmor.d/sandbox-userns'; do
        assert_file_contains "$REPO_ROOT/README.md" "$line"
    done
    assert_file_contains "$REPO_ROOT/README.md" 'profile sandbox-userns flags=(unconfined) {'
    # In the launchers the name is a variable; the rest is literal.
    assert_file_contains "$REPO_ROOT/install/claude.sh" 'APPARMOR_PROFILE_DEFAULT=sandbox-userns'
    assert_file_contains "$REPO_ROOT/install/claude.sh" 'profile $APPARMOR_PROFILE_DEFAULT flags=(unconfined) {'
    assert_file_contains "$REPO_ROOT/install/claude.sh" 'abi <abi/4.0>,'
    assert_file_contains "$REPO_ROOT/install/claude.sh" 'sudo apparmor_parser -r /etc/apparmor.d/$APPARMOR_PROFILE_DEFAULT'
    assert_file_contains "$REPO_ROOT/install/claude.ps1" "\$ApparmorProfileDefault = 'sandbox-userns'"
    assert_file_contains "$REPO_ROOT/install/claude.ps1" "'abi <abi/4.0>,'"
    # And CI loads the same one before it tests the feature for real.
    assert_file_contains "$REPO_ROOT/.github/workflows/test.yml" 'profile sandbox-userns flags=(unconfined) {'
}

@test "the seccomp profile opens the namespace calls, and is not a hand edit" {
    local f="$REPO_ROOT/src/assets/seccomp-nested.json"
    assert_file_exists "$f"
    # Docker's default, kept: an allowlist that denies by default.
    assert_file_contains "$f" '"defaultAction": "SCMP_ACT_ERRNO"'
    # The whole difference is the last rule, exactly as tools/gen-seccomp.sh
    # writes it. Anything else added here would be a silent widening.
    local tail_want
    tail_want='  {"names": [
    "chroot", "clone", "clone3", "fsconfig", "fsmount", "fsopen", "fspick", "mount",
    "mount_setattr", "move_mount", "open_tree", "pivot_root", "setdomainname", "sethostname",
    "setns", "umount", "umount2", "unshare"
   ],
   "action": "SCMP_ACT_ALLOW"}
 ]
}'
    [ "$(tail -n 8 "$f")" = "$tail_want" ] || fail_with "the profile's last rule is not the generated one"
    # What Docker gates on a capability stays gated: each of these appears
    # twice, under CAP_SYS_ADMIN and under its own capability, and nowhere else.
    local call
    for call in bpf perf_event_open; do
        [ "$(grep -c "\"$call\"" "$f")" -eq 2 ] \
            || fail_with "$call should appear exactly twice, both times behind a capability"
    done
    grep -q '"includes": {"caps": \["CAP_SYS_ADMIN"\]}' "$f" || fail_with "the CAP_SYS_ADMIN rule is gone"
    # It is spliced into a shell here-document and a PowerShell here-string.
    refute_file_contains "$f" '$'
    refute_file_contains "$f" '`'
    refute_file_contains "$f" 'SECCOMP_JSON'
    if grep -qE "^[\"']@" "$f"; then fail_with "a line would close a PowerShell here-string"; fi
    # And it is the same text in all four installers.
    local inst
    for inst in claude.sh codex.sh claude.ps1 codex.ps1; do
        grep -qF '"mount_setattr", "move_mount", "open_tree", "pivot_root", "setdomainname", "sethostname",' \
            "$REPO_ROOT/install/$inst" || fail_with "install/$inst does not carry the profile"
    done
}

@test "the docs document --sandbox-profile as all four launchers implement it" {
    local f
    assert_file_contains "$REPO_ROOT/README.md" '--sandbox-profile'
    assert_file_contains "$REPO_ROOT/README.md" 'SANDBOX_PROFILE'
    assert_file_contains "$REPO_ROOT/WINDOWS.md" '--sandbox-profile'
    for f in claude.sh codex.sh; do
        grep -qF -- '--sandbox-profile)' "$REPO_ROOT/install/$f" \
            || fail_with "the launcher in install/$f does not handle --sandbox-profile"
        # The volume name the README's table gives is the one the launcher builds.
        grep -qF -- "'%s-profile-%s-%s'" "$REPO_ROOT/install/$f" \
            || fail_with "install/$f does not name a profile volume <agent>-profile-<name>-<user>"
    done
    for f in claude.ps1 codex.ps1; do
        grep -qF -- "'--sandbox-profile'" "$REPO_ROOT/install/$f" \
            || fail_with "the PowerShell launcher in install/$f does not handle --sandbox-profile"
    done
    assert_file_contains "$REPO_ROOT/README.md" 'claude-profile-NAME-$USER'
    assert_file_contains "$REPO_ROOT/README.md" 'codex-profile-NAME-$USER'
    # The hand-build reference shows the same volume, and why it is not a
    # suffix on the default one's name.
    assert_file_contains "$REPO_ROOT/MANUAL.md" 'claude-profile-work-$USER'
    assert_file_contains "$REPO_ROOT/MANUAL.md" 'claude-config-bob-work'
}

@test "the Codex image's system config is in MANUAL.md, line for line" {
    # A --sandbox-profile login is a volume nobody seeded; this layer is what
    # keeps Codex from running there with approvals on. The existing
    # Dockerfile comparison only covers the Claude image.
    local line n=0
    while IFS= read -r line; do
        n=$((n + 1))
        grep -qF -- "$line" "$REPO_ROOT/MANUAL.md" \
            || fail_with "MANUAL.md is missing a Codex Dockerfile line the installer ships: $line"
    done < <(grep -F -B2 '/etc/codex/config.toml' "$REPO_ROOT/src/assets/codex.Dockerfile" | grep -vE '^[[:space:]]*(#|--|$)')
    [ "$n" -ge 3 ] || fail_with "found only $n lines of the system config step in the Codex Dockerfile"
}

@test "the directories Claude logins share are the same list everywhere it is written" {
    # The shell launcher's list is the reference; the PowerShell launcher, the
    # README's table and MANUAL.md's hand-built mounts must each have every
    # entry, or a login on one route has a different memory from the other.
    local dirs dir
    dirs=$(sed -n 's/^SHARED_DIRS="\(.*\)"$/\1/p' "$REPO_ROOT/install/claude.sh" | head -n 1)
    [ -n "$dirs" ] || fail_with "no SHARED_DIRS in the Claude launcher"
    for dir in $dirs; do
        grep -qF -- "'$dir'" "$REPO_ROOT/src/ps/assets/claude-sandbox.ps1" \
            || fail_with "the PowerShell launcher does not share $dir"
        grep -qF -- "| \`$dir/\` |" "$REPO_ROOT/README.md" \
            || fail_with "the README's table of shared directories omits $dir"
        grep -qF -- "volume-subpath=$dir\"" "$REPO_ROOT/MANUAL.md" \
            || fail_with "MANUAL.md does not show the mount for $dir"
    done
    # Codex shares nothing, in either shell.
    if grep -q '^SHARED_DIRS=' "$REPO_ROOT/install/codex.sh"; then fail_with "the Codex launcher has shared directories"; fi
    if grep -qF 'script:SharedDirs = @(' "$REPO_ROOT/install/codex.ps1"; then fail_with "the PowerShell Codex launcher has shared directories"; fi
}

@test "the docs say where shared memory lives, what deleting touches, and what docker it needs" {
    assert_file_contains "$REPO_ROOT/README.md" 'A directory has one memory, whichever login opens it'
    assert_file_contains "$REPO_ROOT/README.md" 'Deleting a profile never touches memory or history'
    assert_file_contains "$REPO_ROOT/README.md" 'deletes them for every login'
    assert_file_contains "$REPO_ROOT/README.md" 'Docker Engine 26 or later'
    assert_file_contains "$REPO_ROOT/README.md" 'Codex logins share nothing'
    assert_file_contains "$REPO_ROOT/MANUAL.md" 'never the default volume itself'
    # The version the docs name is the one the launchers check for.
    grep -qF 'DOCKER_SUBPATH_API=1.45' "$REPO_ROOT/install/claude.sh"
    grep -qF "DockerSubpathApi = '1.45'" "$REPO_ROOT/install/claude.ps1"
}

@test "listing and deleting profiles are documented, and all four launchers do both" {
    local f flag
    for flag in --sandbox-list-profiles --sandbox-delete-profile; do
        assert_file_contains "$REPO_ROOT/README.md" "$flag"
        for f in claude.sh codex.sh; do
            grep -qF -- "$flag)" "$REPO_ROOT/install/$f" || fail_with "install/$f does not handle $flag"
        done
        for f in claude.ps1 codex.ps1; do
            grep -qF -- "'$flag'" "$REPO_ROOT/install/$f" || fail_with "install/$f does not handle $flag"
        done
    done
    # The README shows the agents' own status commands; the launchers run them.
    grep -qF 'claude auth status --text' "$REPO_ROOT/install/claude.sh"
    grep -qF 'codex login status' "$REPO_ROOT/install/codex.sh"
}
