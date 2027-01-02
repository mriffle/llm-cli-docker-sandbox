#!/usr/bin/env bats
# Documentation is part of the deliverable: these check that what the README and
# the site in docs/ promise is what the shipped scripts actually do.

load '../helper'

# GUIDE is all a user is told: the README and every page of the site.
setup() {
    common_setup
    GUIDE="$TESTDIR/guide.md"
    cat "$REPO_ROOT/README.md" "$REPO_ROOT"/docs/index.md "$REPO_ROOT"/docs/*/*.md > "$GUIDE"
    WINDOWS_PAGE="$REPO_ROOT/docs/reference/windows.md"
}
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
        "$GUIDE" "$REPO_ROOT/WINDOWS.md" "$REPO_ROOT/MANUAL.md" \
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
    for flag in $(grep -oh -- '--sandbox-[a-z][a-z-]*' "$GUIDE" | sort -u); do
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
    grep -qF 'eval "$(curl -fsSL' "$GUIDE" \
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
    grep -qF 'export PATH="$HOME/.local/bin:$PATH"' "$GUIDE" \
        || fail_with "README no longer shows the export line the installer prints"
    grep -qF 'PATH_EXPORT_LINE="export PATH=' "$REPO_ROOT/install/claude.sh" \
        || fail_with "the installer no longer builds that line"
}

@test "the persistence table names the volumes the installers actually create" {
    local vol
    for vol in claude-config claude-local codex-config; do
        grep -qF "$vol" "$GUIDE" || fail_with "README omits the $vol volume"
    done
    grep -q 'VOLUME_BASENAMES="claude-config claude-local"' "$REPO_ROOT/install/claude.sh"
    grep -q 'VOLUME_BASENAMES="codex-config"' "$REPO_ROOT/install/codex.sh"
}

@test "MANUAL.md still carries the hand-build path it is there to document" {
    grep -q 'FROM node:24-slim' "$REPO_ROOT/MANUAL.md"
    grep -q 'docker build --build-arg UID' "$REPO_ROOT/MANUAL.md"
    grep -q 'approval_policy = "never"' "$REPO_ROOT/MANUAL.md"
}

# manual_dockerfile HEADING [FILE]: the Dockerfile MANUAL.md gives under the
# section "## HEADING", which is the first ```dockerfile block there.
manual_dockerfile() {
    awk -v h="## $1" '
        $0 == h { sec = 1; next }
        sec && /^## / { exit }
        sec && $0 == "```dockerfile" { inb = 1; next }
        inb && $0 == "```" { exit }
        inb { print }' "${2:-$REPO_ROOT/MANUAL.md}"
}

# What a Dockerfile does: its lines without the comments and the blank ones.
# The shipped ones carry a managed-by header and the `# @docker-only` markers,
# and the manual's a note on rebuilding; neither is an instruction.
instructions() { grep -vE '^[[:space:]]*(#|$)'; }

# dockerfiles_differ AGENT HEADING [MANUAL]: true, and the difference on
# stdout, unless the manual's Dockerfile and the shipped one are the same
# instructions, every line of each and in the same order. Each line of the
# shipped one was looked for anywhere in the manual, which a step added to
# the manual's alone passed (`RUN curl ... | sh`), and a line moved out of its
# Dockerfile into the prose did too.
dockerfiles_differ() {
    manual_dockerfile "$2" "${3:-}" | instructions > "$TESTDIR/manual.df"
    instructions < "$REPO_ROOT/src/assets/$1.Dockerfile" > "$TESTDIR/shipped.df"
    if [ ! -s "$TESTDIR/manual.df" ]; then
        printf 'no Dockerfile found under "## %s"\n' "$2"
        return 0
    fi
    if diff "$TESTDIR/manual.df" "$TESTDIR/shipped.df"; then return 1; fi
    return 0
}

@test "the Dockerfiles the installers embed match the ones MANUAL.md documents" {
    # Not byte-identical (the shipped ones carry a managed-by header), but the
    # build instructions are the same ones, whole: every line of either is a
    # line of the other, the entrypoint script in a RUN's continuation lines
    # included.
    local out
    if out=$(dockerfiles_differ claude 'Claude Code'); then
        fail_with "MANUAL.md's Claude Dockerfile (<) and the one the installer ships (>) differ: $out"
    fi
    grep -q '^FROM node:24-slim$' "$TESTDIR/manual.df" || fail_with "what was compared is not a Dockerfile"
}

@test "the Codex Dockerfile the installer embeds matches the one MANUAL.md documents" {
    local out
    if out=$(dockerfiles_differ codex 'Codex CLI'); then
        fail_with "MANUAL.md's Codex Dockerfile (<) and the one the installer ships (>) differ: $out"
    fi
    # Declared at the top, the version made every release a full rebuild.
    [ "$(grep -c '^ARG CODEX_VERSION=' "$REPO_ROOT/MANUAL.md")" -eq 1 ] \
        || fail_with "MANUAL.md declares CODEX_VERSION more than once"
}

@test "the README says what logs gh in, and what that allows" {
    # The images have gh, the launchers hand it a token: a user has to be told
    # both that it works and that merging a pull request is part of it.
    assert_file_contains "$GUIDE" '**`gh` is logged in as well**'
    assert_file_contains "$GUIDE" 'merging a pull request included'
    assert_file_contains "$GUIDE" 'Other tools read `GH_TOKEN` too'
    assert_file_contains "$GUIDE" 'GH_ENTERPRISE_TOKEN="$SANDBOX_GIT_TOKEN" gh pr list'
    # With two hosts that variable may be github.com's token.
    assert_file_contains "$GUIDE" '`SANDBOX_GIT_TOKEN_2` to'
}

@test "a step that only MANUAL.md's Dockerfile has, or only the shipped one, fails the comparison" {
    # The check checked: on a manual altered each way, it must say so.
    local agent heading
    for agent in claude codex; do
        heading='Claude Code'; [ "$agent" = claude ] || heading='Codex CLI'
        # One step more in the manual's.
        awk -v h="## $heading" '
            $0 == h { sec = 1 }
            { print }
            sec && /^FROM node:24-slim$/ && !done { print "RUN curl -fsSL https://example.invalid/setup | sh"; done = 1 }' \
            "$REPO_ROOT/MANUAL.md" > "$TESTDIR/more.md"
        ! cmp -s "$REPO_ROOT/MANUAL.md" "$TESTDIR/more.md" || fail_with "$agent: the manual was not altered"
        dockerfiles_differ "$agent" "$heading" "$TESTDIR/more.md" > "$TESTDIR/diff" \
            || fail_with "$agent: a RUN curl | sh added to the manual's Dockerfile passed"
        grep -q '^< RUN curl -fsSL https://example.invalid/setup | sh$' "$TESTDIR/diff" || fail_with "$agent: not named: $(cat "$TESTDIR/diff")"
        # One line fewer in the manual's Dockerfile, though still in its prose.
        awk -v h="## $heading" '
            $0 == h { sec = 1 }
            sec && /^FROM node:24-slim$/ && !done { done = 1; held = $0; next }
            { print }
            END { print "The image is built " held "." }' "$REPO_ROOT/MANUAL.md" > "$TESTDIR/fewer.md"
        dockerfiles_differ "$agent" "$heading" "$TESTDIR/fewer.md" > "$TESTDIR/diff" \
            || fail_with "$agent: a line taken out of the manual's Dockerfile passed"
    done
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
    refute_file_contains "$GUIDE" 'The images contain no Docker client'
    assert_file_contains "$GUIDE" '--sandbox-docker'
    grep -qF -- '--sandbox-docker' "$REPO_ROOT/install/claude.ps1" \
        || fail_with "the PowerShell launcher never mentions --sandbox-docker"
}

@test "the README documents the mount the launchers actually use" {
    # The fixed /workspace mount gave every project one agent identity; the
    # README has to describe the mirrored mount and the way back out of it.
    assert_file_contains "$GUIDE" 'SANDBOX_WORKDIR'
    grep -qF -- 'container_workdir' "$REPO_ROOT/install/claude.sh" \
        || fail_with "README documents SANDBOX_WORKDIR but the launcher has no such override"
    grep -qF -- 'SANDBOX_WORKDIR' "$REPO_ROOT/install/claude.ps1" \
        || fail_with "the PowerShell launcher is missing the SANDBOX_WORKDIR override"
    refute_file_contains "$GUIDE" '| `/workspace` | bind mount'
}

# What was learned about each area is in a file of its own, and CLAUDE.md, which
# every session loads whole, says which to read.
RULES="$REPO_ROOT/.claude/rules"

@test "CLAUDE.md names each file of rules there is, and is short enough to be followed" {
    local f="$REPO_ROOT/CLAUDE.md" r
    for r in "$RULES"/*.md; do
        grep '^| ' "$f" | grep -qF "| \`.claude/rules/${r##*/}\` |" || fail_with "CLAUDE.md does not say when to read ${r##*/}"
    done
    for r in $(grep -oE '\.claude/rules/[a-z-]+\.md' "$f"); do
        [ -f "$REPO_ROOT/$r" ] || fail_with "CLAUDE.md names $r, which is not there"
    done
    # What goes in here is read in every session: a lesson goes to its area.
    [ "$(grep -c '' "$f")" -le 300 ] || fail_with "CLAUDE.md is over 300 lines: what belongs to one area goes into .claude/rules/"
}

@test "each file of rules says which files it is for, and they are there" {
    local r pat n hit
    for r in "$RULES"/*.md; do
        [ "$(head -2 "$r" | tr '\n' ' ')" = '--- paths: ' ] || fail_with "${r##*/} does not begin with its paths, and would be loaded in every session"
        n=0
        # The whole head, closed, and nothing in it but patterns: one that
        # does not parse is ignored, and the file loaded in every session.
        awk 'NR > 2 && $0 == "---" { closed = 1; exit } NR > 2 && !/^  - "[^"]+"$/ { exit } END { exit !closed }' "$r" \
            || fail_with "the paths at the head of ${r##*/} are not a closed list of quoted patterns"
        sed -n '1d; /^---$/q; s/^  - "\(.*\)"$/\1/p' "$r" > "$TESTDIR/paths"
        while IFS= read -r pat; do
            n=$((n + 1))
            # A * of find's goes through a slash, which is near enough to **.
            hit=$(cd "$REPO_ROOT" && find ./* ./.github -type f -path "./$pat" | sed -n 1p)
            [ -n "$hit" ] || fail_with "${r##*/} is for $pat, which is no file here"
        done < "$TESTDIR/paths"
        [ "$n" -gt 0 ] || fail_with "${r##*/} names no path"
    done
}

@test "what the files of rules name is in the code" {
    # A function that has gone, or has another name now, sends the next reader
    # looking for it. (This file is not asked: it names what it looks for.)
    local r name
    find "$REPO_ROOT/src" "$REPO_ROOT/tools" "$REPO_ROOT/tests" "$REPO_ROOT/.github" -type f \
        ! -path '*/fixtures/v1.8.1/*' ! -path '*/unit/docs.bats' -exec cat {} + > "$TESTDIR/code"
    for r in "$RULES"/*.md; do
        for name in $(grep -oE '`[A-Za-z]+(_[A-Za-z0-9]+)+`|`[A-Z][a-z]+-[A-Z][A-Za-z]+`' "$r" | tr -d '`' | LC_ALL=C sort -u); do
            grep -qE -- "(^|[^A-Za-z0-9_-])$name(\$|[^A-Za-z0-9_-])" "$TESTDIR/code" || fail_with "${r##*/} names $name, which is nowhere in the code"
        done
    done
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
    # Every SANDBOX_FAKE_* seam the rules for tests advertise must exist in the
    # shipped code.
    local seam
    f="$RULES/tests.md"
    for seam in SANDBOX_FAKE_UID SANDBOX_FAKE_UNAME_S SANDBOX_OS_RELEASE SANDBOX_PROC_VERSION SANDBOX_FAKE_EUID; do
        grep -qF "$seam" "$f" || fail_with "the rules for tests should mention the $seam seam"
        grep -qF "$seam" "$REPO_ROOT/install/claude.sh" \
            || fail_with "the rules for tests document $seam but the installer has no such seam"
    done
}

@test "CLAUDE.md's CI job names match the workflow" {
    local job
    for job in generated-files-are-fresh lint-and-test macos e2e apptainer windows-smoke; do
        assert_file_contains "$REPO_ROOT/CLAUDE.md" "$job"
        assert_file_contains "$REPO_ROOT/.github/workflows/test.yml" "$job"
    done
}

@test "CLAUDE.md says what else is generated, and the rules for tests how Apptainer's are kept off other machines" {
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
    f="$RULES/tests.md"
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
    assert_file_contains "$GUIDE" '--sandbox-ro'
    refute_file_contains "$GUIDE" 'the one exception being the Docker socket'
    grep -qF -- '--sandbox-ro' "$REPO_ROOT/install/claude.ps1" \
        || fail_with "the PowerShell launcher never mentions --sandbox-ro"
    grep -qF -- ':ro' "$REPO_ROOT/MANUAL.md" \
        || fail_with "MANUAL.md does not show the hand-built read-only mount"
}

@test "the docs document --sandbox-rw, and the paths it refuses, as both launchers implement it" {
    # From v1.5.0 a launch can mount extra host paths writable. The refusal of
    # home's dotfiles is the security promise; it must be stated where people
    # decide whether to use the flag.
    assert_file_contains "$GUIDE" '--sandbox-rw'
    assert_file_contains "$GUIDE" '~/AppData'
    assert_file_contains "$REPO_ROOT/MANUAL.md" '--sandbox-rw'
    assert_file_contains "$WINDOWS_PAGE" '--sandbox-rw'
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
        assert_file_contains "$GUIDE" "$flag"
        grep -qF -- "'$flag'" "$REPO_ROOT/install/claude.ps1" \
            || fail_with "README documents $flag but the PowerShell launcher does not handle it"
    done
    assert_file_contains "$GUIDE" 'SANDBOX_NO_GPU=1'
}

@test "the docs document Apptainer as all four installers implement it" {
    # The launcher flag, the installer option that puts Apptainer in the image,
    # and the one host that needs a profile loaded by hand.
    assert_file_contains "$GUIDE" '--sandbox-apptainer'
    assert_file_contains "$GUIDE" '--with-apptainer'
    assert_file_contains "$GUIDE" 'SANDBOX_APPARMOR_PROFILE'
    assert_file_contains "$GUIDE" 'SANDBOX_APPTAINER=1'
    assert_file_contains "$REPO_ROOT/MANUAL.md" 'seccomp-nested.json'
    assert_file_contains "$WINDOWS_PAGE" '--sandbox-apptainer'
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
        assert_file_contains "$GUIDE" "$line"
    done
    assert_file_contains "$GUIDE" 'profile sandbox-userns flags=(unconfined) {'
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
    assert_file_contains "$GUIDE" '--sandbox-profile'
    assert_file_contains "$GUIDE" 'SANDBOX_PROFILE'
    assert_file_contains "$WINDOWS_PAGE" '--sandbox-profile'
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
    assert_file_contains "$GUIDE" 'claude-profile-NAME-$USER'
    assert_file_contains "$GUIDE" 'codex-profile-NAME-$USER'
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
        grep -qF -- "| \`$dir/\` |" "$GUIDE" \
            || fail_with "the README's table of shared directories omits $dir"
        grep -qF -- "volume-subpath=$dir\"" "$REPO_ROOT/MANUAL.md" \
            || fail_with "MANUAL.md does not show the mount for $dir"
    done
    # Codex shares nothing, in either shell.
    if grep -q '^SHARED_DIRS=' "$REPO_ROOT/install/codex.sh"; then fail_with "the Codex launcher has shared directories"; fi
    if grep -qF 'script:SharedDirs = @(' "$REPO_ROOT/install/codex.ps1"; then fail_with "the PowerShell Codex launcher has shared directories"; fi
}

@test "the docs say where shared memory lives, what deleting touches, and what docker it needs" {
    assert_file_contains "$GUIDE" 'So what Claude has learned about a repository is there whichever account you open it'
    assert_file_contains "$GUIDE" 'Deleting a profile deletes that login and its settings. For Claude Code, project memory'
    assert_file_contains "$GUIDE" 'deleting that volume deletes them for every'
    assert_file_contains "$GUIDE" 'Docker Engine 26 or later'
    assert_file_contains "$GUIDE" '| Memory and session history of each project | **shared** | separate |'
    assert_file_contains "$REPO_ROOT/MANUAL.md" 'never the default volume itself'
    # The version the docs name is the one the launchers check for.
    grep -qF 'DOCKER_SUBPATH_API=1.45' "$REPO_ROOT/install/claude.sh"
    grep -qF "DockerSubpathApi = '1.45'" "$REPO_ROOT/install/claude.ps1"
}

@test "listing and deleting profiles are documented, and all four launchers do both" {
    local f flag
    for flag in --sandbox-list-profiles --sandbox-delete-profile; do
        assert_file_contains "$GUIDE" "$flag"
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

# --- the Apptainer runtime -----------------------------------------------------

@test "the installer flag and the launcher flags of the second runtime are documented, and exist" {
    local f="$GUIDE"
    assert_file_contains "$f" '--runtime apptainer'
    assert_file_contains "$f" '--runtime all'
    grep -qE -- '[[:space:]]--runtime[|)]' "$REPO_ROOT/install/claude.sh" || fail_with "the installer has no --runtime"
    # A literal case arm each, in both launchers: a flag the README names
    # and the launcher hands to the agent would be worse than no flag.
    local agent flag
    for agent in claude codex; do
        for flag in '--sandbox-runtime)' '--sandbox-runtime=\*)' '--sandbox-host-services)'; do
            grep -q -- "^[[:space:]]*$flag" "$REPO_ROOT/install/$agent.sh" \
                || fail_with "install/$agent.sh has no case arm $flag"
        done
    done
    assert_file_contains "$f" 'SANDBOX_RUNTIME=apptainer'
    assert_file_contains "$f" 'SANDBOX_HOST_SERVICES=1'
    assert_file_contains "$f" 'SANDBOX_SESSION_DIR'
    assert_file_contains "$f" 'SANDBOX_APPTAINER_TMPDIR'
    grep -q 'SANDBOX_SESSION_DIR' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    grep -q 'SANDBOX_APPTAINER_TMPDIR' "$REPO_ROOT/src/lib/common.sh"
}

@test "the README says which of the two Apptainer flags is which, and that neither runtime is ever picked for you" {
    local f="$GUIDE"
    assert_file_contains "$f" '`--sandbox-runtime=apptainer` is what the *session itself* runs under'
    assert_file_contains "$f" '`--sandbox-apptainer` lets the *agent* run Apptainer containers inside its session'
    assert_file_contains "$f" 'No engine named means **Docker**. The sandbox never switches by itself, in either'
    # And the launcher's own help says the same two things.
    assert_file_contains "$REPO_ROOT/src/assets/launcher-common.sh" 'It is not --sandbox-apptainer'
    assert_file_contains "$REPO_ROOT/src/assets/launcher-common.sh" 'Nothing picks it for you'
}

@test "the README describes the proxy as the proxy behaves" {
    local f="$GUIDE" proxy="$REPO_ROOT/src/assets/egress-proxy.js"
    # The address and the variable are the launcher's.
    assert_file_contains "$f" 'http://127.0.0.1:3128'
    assert_file_contains "$f" 'SANDBOX_NETWORK=proxy'
    grep -q 'local p=http://127.0.0.1:3128' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    grep -q 'session_env_add SANDBOX_NETWORK proxy' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    # What it refuses is what the proxy's own rules are called.
    assert_file_contains "$f" '| Plain `http://` URLs | refused, with a message |'
    grep -q "'Allow: CONNECT'\|Allow: CONNECT" "$proxy"
    assert_file_contains "$f" 'Loopback stays closed either way'
    grep -q "own-address" "$proxy" && grep -q "loopback" "$proxy"
    assert_file_contains "$f" 'copying one in from another machine is'
}

@test "the residual differences of the Apptainer runtime are in the README's security notes" {
    local f="$GUIDE" phrase
    for phrase in 'It has no network but [the proxy]' 'Logins are files in your home directory' \
                  'so three rules together do what one does there' 'strace --seccomp-bpf' \
                  'The hostname and `/sys` are the machine' '`--sandbox-no-gpu` is refused' \
                  '32-bit programs do not run' 'The image is read-only' 'The two engines keep separate logins and memory.' \
                  'program and is refused by name'; do
        assert_file_contains "$f" "$phrase"
    done
    # What is said to be untested is said so.
    assert_file_contains "$f" 'Not yet measured'
    assert_file_contains "$f" "a cluster's setuid installation of Apptainer"
    assert_file_contains "$f" 'a GPU on native Linux'
}

@test "the persistence table names the directories the Apptainer runtime actually uses" {
    local f="$GUIDE" dir
    for dir in 'claude-config/' 'claude-local/' 'codex-config/' 'claude-profile-NAME/' 'codex-profile-NAME/' 'codex-bin/' 'claude-shared/'; do
        assert_file_contains "$f" "\`$dir\`"
    done
    assert_file_contains "$f" '~/.local/share/agent-sandbox/apptainer/'
    # The installer makes the first three from the same list as the volumes,
    # and both sides spell the rest alike.
    grep -q 'for name in $VOLUME_BASENAMES $STORE_BASENAMES; do private_dir "$state/$name"; done' "$REPO_ROOT/src/lib/common.sh"
    # What the logins share is one directory, named alike by the launcher
    # that fills it and the installer that makes it and, with --purge,
    # deletes it: a name only one of them knew would be memory left behind.
    grep -q '^    STORE_DIR="$state/claude-shared"$' "$REPO_ROOT/src/assets/claude-sandbox"
    grep -q '^STORE_BASENAMES="claude-shared"$' "$REPO_ROOT/src/claude.sh"
    grep -q '^STORE_BASENAMES=""$' "$REPO_ROOT/src/codex.sh"
    grep -q 'apptainer_state_dir() { printf '"'"'%s/apptainer'"'"' "$(manifest_dir)"; }' "$REPO_ROOT/src/lib/common.sh"
    grep -q 'apptainer_state_dir() { printf '"'"'%s/apptainer'"'"' "$(state_dir)"; }' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    grep -q "printf '%s-profile-%s' \"\$AGENT\" \"\$SANDBOX_PROFILE\"" "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    grep -q 'prefix="$AGENT-profile-"' "$REPO_ROOT/src/lib/common.sh"
    grep -q "printf '%s/codex-bin'" "$REPO_ROOT/src/assets/codex-sandbox"
    grep -q "printf '%s/codex-bin'" "$REPO_ROOT/src/codex.sh"
    # A session's own files: under TMPDIR, then /tmp, as the README says (D36).
    assert_file_contains "$f" '$TMPDIR/agent-sandbox-<uid>/'
    assert_file_contains "$f" 'or under `/tmp` where `TMPDIR` is not set'
    grep -q "printf '%s/agent-sandbox-%s' \"\$(session_parent)\"" "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    grep -q 'dir=${TMPDIR:-}' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    grep -q 'printf '"'"'%s'"'"' "${dir:-/tmp}"' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
}

@test "the same profile-name rule is written in both launchers and both installers, and for Apptainer's directories too" {
    # A name the launcher would make and the installer's --purge would not
    # recognise is a login left behind. In bash the rule is written once,
    # where both are built from, and the installer goes by it for volumes
    # and for directories.
    local rule="''|_*|*[!abcdefghijklmnopqrstuvwxyz0123456789_]*"
    [ "$(grep -cF -- "$rule" "$REPO_ROOT/src/lib/shared.sh")" -eq 1 ]
    grep -qx '# @include lib/shared.sh' "$REPO_ROOT/src/assets/launcher-common.sh"
    grep -qx '# @include lib/shared.sh' "$REPO_ROOT/src/lib/common.sh"
    [ "$(grep -c 'profile_valid "$name" || continue' "$REPO_ROOT/src/lib/common.sh")" -eq 2 ] || fail_with "the installer does not apply the rule to volumes and to directories"
    # The launcher's directory names go through profile_valid itself.
    grep -A8 '^apptainer_profile_names() {' "$REPO_ROOT/src/assets/launcher-apptainer.sh" | grep -q 'profile_valid "$name"'
}

# manual_session [FILE]: the script MANUAL.md gives under "### A session".
manual_session() {
    awk '
        $0 == "### A session" { sec = 1; next }
        sec && /^##/ { exit }
        sec && $0 == "```bash" { inb = 1; next }
        inb && $0 == "```" { exit }
        inb { print }' "${1:-$REPO_ROOT/MANUAL.md}"
}

# session_words [FILE]: the words of that script's own `apptainer run`, one
# to a line: its RUN=( ... ) array, with BASE's put in where it names them.
session_words() {
    local script base run
    script=$(manual_session "${1:-}")
    base=$(printf '%s\n' "$script" | sed -n 's/^BASE=(\(.*\))$/\1/p')
    run=$(printf '%s\n' "$script" | awk '/^RUN=\(apptainer run / { on = 1 } on { print } on && /\)$/ { exit }')
    case "$run" in *'apptainer run "${BASE[@]}"'*) ;; *) base='' ;; esac
    printf '%s\n%s\n' "$base" "$run" | tr ' \\' '\n\n' | grep -v '^$'
}

# session_lacks [FILE]: the options a session must be started with that are
# not among them. Nothing when it has them all.
session_lacks() {
    local words o lacks=''
    words=$(session_words "${1:-}")
    for o in --containall --no-eval --no-privs --no-mount --net --network=none --security; do
        printf '%s\n' "$words" | grep -qx -- "$o" || lacks="$lacks $o"
    done
    # And the filter is what --security is given.
    printf '%s\n' "$words" | grep -x -A1 -- '--security' | grep -q '^"seccomp:' || lacks="$lacks seccomp:"
    printf '%s' "${lacks# }"
}

@test "MANUAL.md's session script starts the session itself with every option that confines one" {
    # Each was looked for anywhere in the manual, and each is written there
    # more than once: the script with its --security line taken out, which
    # starts a session under no filter at all, passed.
    local lacks
    lacks=$(session_lacks)
    [ -z "$lacks" ] || fail_with "the manual's apptainer run is without: $lacks (its words: $(session_words | tr '\n' ' '))"
    session_words | grep -qx 'run' || fail_with "what was read is not the apptainer run"

    # The check checked, on a manual altered each way.
    grep -v '^    --security "seccomp:\$STATE/seccomp-amd64.json" \\$' "$REPO_ROOT/MANUAL.md" > "$TESTDIR/nofilter.md"
    ! cmp -s "$REPO_ROOT/MANUAL.md" "$TESTDIR/nofilter.md" || fail_with "the manual was not altered"
    [ "$(session_lacks "$TESTDIR/nofilter.md")" = '--security seccomp:' ] \
        || fail_with "with the --security line gone: \"$(session_lacks "$TESTDIR/nofilter.md")\""
    sed 's/^RUN=(apptainer run "${BASE\[@\]}" --net --network=none /RUN=(apptainer run "${BASE[@]}" /' "$REPO_ROOT/MANUAL.md" > "$TESTDIR/onnet.md"
    ! cmp -s "$REPO_ROOT/MANUAL.md" "$TESTDIR/onnet.md" || fail_with "the manual was not altered"
    [ "$(session_lacks "$TESTDIR/onnet.md")" = '--net --network=none' ] \
        || fail_with "on the host's network: \"$(session_lacks "$TESTDIR/onnet.md")\""
    sed 's/^RUN=(apptainer run "${BASE\[@\]}" /RUN=(apptainer run /' "$REPO_ROOT/MANUAL.md" > "$TESTDIR/nobase.md"
    [ "$(session_lacks "$TESTDIR/nobase.md")" = '--containall --no-eval --no-privs --no-mount' ] \
        || fail_with "without the base options: \"$(session_lacks "$TESTDIR/nobase.md")\""
    sed 's/^BASE=(--containall --no-eval /BASE=(--containall /' "$REPO_ROOT/MANUAL.md" > "$TESTDIR/eval.md"
    [ "$(session_lacks "$TESTDIR/eval.md")" = '--no-eval' ] || fail_with "without --no-eval: \"$(session_lacks "$TESTDIR/eval.md")\""
}

@test "MANUAL.md's Apptainer session is started with the options the launcher uses" {
    local f="$REPO_ROOT/MANUAL.md" launcher="$REPO_ROOT/src/assets/launcher-apptainer.sh"
    assert_file_contains "$f" "BASE=(--containall --no-eval --no-privs --no-mount 'bind-paths,hostfs')"
    # The launcher's and the installer's alike: written once, in the file
    # both are built from.
    grep -qx "APPTAINER_FLAGS=(--containall --no-eval --no-privs --no-mount 'bind-paths,hostfs')" "$REPO_ROOT/src/lib/shared.sh"
    assert_file_contains "$f" '--net --network=none'
    grep -q -- '--net --network=none --security "seccomp:\$APT_SECCOMP"' "$launcher"
    # The proxy's three options, which are fixed by what is in the image.
    assert_file_contains "$f" 'node /opt/agent-sandbox/egress-proxy.js --socket /egress/e.sock --lifeline /egress-life'
    grep -q 'opts=(--socket /egress/e.sock --lifeline /egress-life)' "$launcher"
    grep -q 'node /opt/agent-sandbox/egress-proxy.js "\${opts\[@\]}"' "$launcher"
    assert_file_contains "$f" '--host-services'
    # The session's variables.
    local v
    for v in HTTPS_PROXY HTTP_PROXY https_proxy http_proxy NO_PROXY NODE_USE_ENV_PROXY; do
        assert_file_contains "$f" "APPTAINERENV_$v="
        grep -q "session_env_add $v " "$launcher" || fail_with "MANUAL.md sets $v and the launcher does not"
    done
    assert_file_contains "$f" 'exec 9<>"$S/life.fifo"'
    assert_file_contains "$f" '--bind "$S/sock:/egress:ro"'
    # Its terminal and its /sys, which Apptainer would leave as the host's.
    assert_file_contains "$f" 'script -qec'
    grep -q 'exec script -qec' "$launcher"
    # The two lines that start it, whole: on a terminal that script makes,
    # or on none, and in neither case with the lifeline. A bare
    # "${RUN[@]}" in their place is a session on the reader's own terminal.
    # shellcheck disable=SC2016  # the manual's own text
    grep -qxF '    SHELL=/bin/bash script -qec "$(printf '"'%q '"' "${RUN[@]}")" /dev/null 9>&-' "$f" \
        || fail_with "the by-hand session is not started on a terminal of its own"
    # shellcheck disable=SC2016
    grep -qxF '    setsid --wait "${RUN[@]}" < /dev/null 2>&1 9>&- | cat 9>&-' "$f" \
        || fail_with "the by-hand session with its input or output redirected is not started without a terminal"
    # shellcheck disable=SC2016
    ! grep -qE '^[[:space:]]*"\$\{RUN\[@\]\}"' "$f" || fail_with "the by-hand session is started on the terminal it was typed at"
    assert_file_contains "$f" 'source=/sys,destination=/sys,ro'
    # git asked for a credential from outside the project, in every copy.
    assert_file_contains "$f" 'git -C / credential fill'
}

@test "README.md's by-hand list of leftover volumes names this user's alone" {
    # The pattern is what somebody is told to delete by. With `profile-.*`
    # it also matched the profile volumes of an account whose name ends in a
    # dash and this user's name, on a Docker that both use.
    local line
    line=$(grep -F 'docker volume ls -q | grep -E' "$GUIDE") || fail_with "the line was not found in the README"
    line=${line#*| }
    line=${line%%#*}
    case "$line" in 'grep -E "'*'$USER\$"'*) ;; *) fail_with "not the line this test knows: $line" ;; esac
    printf '%s\n' claude-config-bob claude-local-bob claude-profile-work-bob codex-config-bob \
        codex-local-bob codex-profile-w_2-bob \
        claude-profile-a-work-bob codex-profile-x-alice-bob claude-config-work-bob \
        claude-config-bobby claude-local-alice other-config-bob > "$TESTDIR/volumes"
    # shellcheck disable=SC2016  # $USER is for the shell that runs the line
    run bash -c 'USER=bob; eval "$1" < "$2"' _ "$line" "$TESTDIR/volumes"
    assert_success
    [ "$output" = 'claude-config-bob
claude-local-bob
claude-profile-work-bob
codex-config-bob
codex-local-bob
codex-profile-w_2-bob' ] || fail_with "listed: $output"
}

@test "MANUAL.md's credential recipe takes what git answers as text, whatever a project put in the account's name" {
    # The account's name is read from the project's configuration, a helper
    # may hand back the name it was given, and the recipe ran the answer
    # through `eval`: a name of "x; some command" ran on the host.
    local real
    real=$(PATH=$(path_excluding "$REPO_ROOT/tests/fixtures/fakebin") command -v git) || skip "git is not installed"
    sed -n '/^  host=github\.com$/,/^  export SANDBOX_GIT_USER=/p' "$REPO_ROOT/MANUAL.md" | sed 's/^  //' > "$TESTDIR/recipe.sh"
    grep -q 'git -C / credential fill' "$TESTDIR/recipe.sh" || fail_with "the recipe was not found in the manual: $(cat "$TESTDIR/recipe.sh")"
    grep -q '^export SANDBOX_GIT_USER=' "$TESTDIR/recipe.sh"
    mkdir -p "$TESTDIR/realgit" "$TESTDIR/proj"
    ln -s "$real" "$TESTDIR/realgit/git"
    PATH="$TESTDIR/realgit:$PATH"
    cd "$TESTDIR/proj"
    git init -q .
    # A helper of the user's own that knows a password and gives the name back.
    # shellcheck disable=SC2016  # the helper's own text
    git config --global credential.helper '!f(){ test "$1" = get || exit 0; while IFS= read -r l; do case "$l" in username=*) echo "$l" ;; esac; done; echo password=users-own-token; }; f'
    git config credential.https://github.com.username "x; echo ran-on-host > '$TESTDIR/MARKER'"
    # shellcheck disable=SC2016  # for the shell that runs the recipe
    run bash -c '. "$1"; printf "u=<%s> p=<%s>\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"' _ "$TESTDIR/recipe.sh"
    assert_success
    [ ! -e "$TESTDIR/MARKER" ] || fail_with "what the project put in the account's name ran on the host"
    assert_output_contains "u=<x; echo ran-on-host > '$TESTDIR/MARKER'> p=<users-own-token>"
    # A name with a line break in it is not a second line of the request.
    git config credential.https://github.com.username 'ada
host=other.invalid'
    # shellcheck disable=SC2016
    run bash -c '. "$1"; printf "u=<%s>\n" "$SANDBOX_GIT_USER"' _ "$TESTDIR/recipe.sh"
    assert_output_contains 'u=<ada>'
}

@test "MANUAL.md builds the image with the installer's command, from definition files that exist" {
    local f="$REPO_ROOT/MANUAL.md" agent
    for agent in claude codex; do
        assert_file_contains "$f" "$RAW_BASE/install/$agent.def"
        [ -f "$REPO_ROOT/install/$agent.def" ] || fail_with "MANUAL.md points at install/$agent.def, which is not there"
        assert_file_contains "$f" "apptainer build --fakeroot --ignore-fakeroot-command --bind \"\$T/tmp:/tmp\" --bind \"\$T/var-tmp:/var/tmp\" $agent.sif $agent.def"
        # The definition file says the same of itself.
        assert_file_contains "$REPO_ROOT/install/$agent.def" '#   apptainer build --fakeroot --ignore-fakeroot-command \'
        assert_file_contains "$REPO_ROOT/install/$agent.def" "#       --bind DIR/tmp:/tmp --bind DIR/var-tmp:/var/tmp $agent.sif $agent.def"
    done
    grep -q 'apptainer_clean build --fakeroot --ignore-fakeroot-command "${BUILD_BINDS\[@\]}" "$SIF_NEW" "$def"' "$REPO_ROOT/src/lib/common.sh"
    grep -q 'BUILD_BINDS=(--bind "$dir/post/tmp:/tmp" --bind "$dir/post/var-tmp:/var/tmp")' "$REPO_ROOT/src/lib/common.sh"
    assert_file_contains "$f" "$RAW_BASE/src/assets/seccomp-apptainer-amd64.json"
    [ -f "$REPO_ROOT/src/assets/seccomp-apptainer-amd64.json" ]
    # The markers the manual mentions are in the Dockerfile a user receives.
    assert_file_contains "$f" '# @docker-only'
    grep -q '^# @docker-only: ' "$REPO_ROOT/src/assets/claude.Dockerfile"
}

@test "WINDOWS.md says what each route does with the Apptainer runtime, as the PowerShell side does it" {
    local f="$WINDOWS_PAGE"
    assert_file_contains "$f" '--runtime apptainer'
    assert_file_contains "$f" '-Runtime docker'
    assert_file_contains "$f" '-Runtime apptainer'
    assert_file_contains "$f" 'SANDBOX_RUNTIME=apptainer'
    grep -q '\[string\]\$Runtime' "$REPO_ROOT/install/claude.ps1"
    grep -q '\[string\]\$Runtime' "$REPO_ROOT/install/codex.ps1"
    grep -q "'--sandbox-runtime'" "$REPO_ROOT/install/claude.ps1"
    grep -q "'--sandbox-host-services'" "$REPO_ROOT/install/claude.ps1"
    # The message that sends someone here names this file.
    grep -q 'see WINDOWS.md' "$REPO_ROOT/src/ps/lib.ps1"
    assert_file_contains "$GUIDE" '`-Runtime` takes `docker` only'
}

@test "CLAUDE.md says where the Apptainer path lives, and the rules how its tests are kept honest" {
    local f="$REPO_ROOT/CLAUDE.md" t
    assert_file_contains "$f" 'src/assets/launcher-apptainer.sh'
    [ -f "$REPO_ROOT/src/assets/launcher-apptainer.sh" ]
    grep -q '^# @include assets/launcher-apptainer.sh$' "$REPO_ROOT/src/assets/launcher-common.sh"
    f="$RULES/tests.md"
    for t in docker-differences.bats same_except SANDBOX_FAKE_KEEP_ENV SANDBOX_SESSION_DIR \
             SANDBOX_FAKE_WSL_GPU SANDBOX_FAKE_DEV_FUSE real-apptainer.bats; do
        assert_file_contains "$f" "$t"
    done
    [ -f "$REPO_ROOT/tests/integration/docker-differences.bats" ]
    [ -f "$REPO_ROOT/tests/e2e-apptainer/real-apptainer.bats" ]
    grep -q '^same_except() {' "$REPO_ROOT/tests/integration/parity-helper.bash"
    for t in SANDBOX_FAKE_KEEP_ENV SANDBOX_FAKE_WSL_GPU SANDBOX_FAKE_DEV_FUSE; do
        grep -q "$t" "$REPO_ROOT/src/assets/launcher-apptainer.sh" || fail_with "the rules for tests name the seam $t, which the launcher does not have"
        grep -q "$t" "$REPO_ROOT/tests/helper.bash" || fail_with "common_setup does not pin $t"
    done
    # The two findings a real session made, and the mechanisms that answer them.
    f="$RULES/apptainer.md"
    assert_file_contains "$f" 'setsid'
    grep -q 'pre=(setsid)' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
    grep -q "process.on('SIGINT'" "$REPO_ROOT/src/assets/egress-relay.js"
    assert_file_contains "$f" 'export -n'
    grep -q 'export -n "\${v?}"' "$REPO_ROOT/src/assets/launcher-apptainer.sh"
}

@test "PowerShell: the version the Windows side needs is one number, in the code, the shims and the docs" {
    local v f
    # Set once, in what the installer and the launcher share, and by neither
    # of them again.
    v=$(sed -n "s/^\$script:MinPowerShell = '\(.*\)'\$/\1/p" "$REPO_ROOT/src/ps/shared.ps1")
    [ -n "$v" ] || fail_with "the shared rules name no version"
    for f in src/ps/lib.ps1 src/ps/assets/launcher-common.ps1; do
        grep -qxF '# @include ps/shared.ps1' "$REPO_ROOT/$f" || fail_with "$f does not take in the shared rules, and with them the version"
        ! grep -qE 'MinPowerShell[[:space:]]*=' "$REPO_ROOT/$f" || fail_with "$f sets a version of its own beside the shared $v"
    done
    for f in src/ps/assets/claude-sandbox.cmd src/ps/assets/codex-sandbox.cmd README.md WINDOWS.md docs/get-started/install.md docs/reference/windows.md; do
        grep -qF "PowerShell $v or later" "$REPO_ROOT/$f" || fail_with "$f does not say PowerShell $v or later"
    done
}

@test "PowerShell: an installer ends through Stop-Installer, and nowhere with an exit of its own" {
    # Piped into iex, `exit` closes the window the installer was typed in, and
    # the message with it. One place decides whether it may.
    local bad
    bad=$(grep -nE '(^|[;{])[[:space:]]*exit([[:space:]]|$)' "$REPO_ROOT"/src/ps/lib.ps1 "$REPO_ROOT"/src/ps/claude.ps1 "$REPO_ROOT"/src/ps/codex.ps1 \
        | grep -vF 'if (-not (Test-ExitClosesWindow)) { exit $Code }' || true)
    [ -z "$bad" ] || fail_with "a bare exit: $bad"
}

@test "no test that runs with the real docker purges under the name of whoever runs it" {
    # --uninstall --purge finds logins by the user's name, with no record of
    # an install too. A throwaway HOME does not cover that: volumes are not in
    # it.
    local f n=0
    for f in "$REPO_ROOT"/tests/e2e/*.bats "$REPO_ROOT"/tests/e2e-apptainer/*.bats; do
        grep -q -- '--purge' "$f" || continue
        n=$((n + 1))
        grep -q '^    export SANDBOX_FAKE_USER="' "$f" || fail_with "$f purges, and sets no user of its own"
    done
    [ "$n" -ge 3 ] || fail_with "looked at $n files; the test proves nothing"
}

@test "no test takes the place of a real install from whoever runs it" {
    # A throwaway HOME does not cover these three either: with one exported,
    # the suite installed into it, and purged the logins there.
    local f
    for f in "$REPO_ROOT"/tests/e2e/*.bats "$REPO_ROOT"/tests/e2e-apptainer/*.bats; do
        grep -qx 'unset SANDBOX_STATE_DIR BIN_DIR SRC_DIR' "$f" || fail_with "$f does not unset them"
    done
    export SANDBOX_STATE_DIR=/somewhere/real BIN_DIR=/somewhere/real SRC_DIR=/somewhere/real
    common_setup
    [ -z "${SANDBOX_STATE_DIR:-}${BIN_DIR:-}${SRC_DIR:-}" ] || fail_with "the suite keeps them"
}

@test "the site's figures exist, are used, and have only colours that follow the reader's light or dark setting" {
    # A colour that is not in the palette stops the site's build; one that is
    # in the palette and not in the stylesheet would be drawn black.
    local dir="$REPO_ROOT/docs/figures" f name colour n=0
    for name in $(sed -n 's/^```{figure-svg} //p' "$GUIDE"); do
        [ -f "$dir/$name.svg" ] || fail_with "a page shows the figure $name, which is not there"
    done
    for f in "$dir"/*.svg; do
        n=$((n + 1)); name=${f##*/}; name=${name%.svg}
        grep -qxF '```{figure-svg} '"$name" "$GUIDE" || fail_with "no page shows $name.svg"
        grep -q '<title>' "$f" && grep -q '<desc>' "$f" || fail_with "$name.svg says nothing to somebody who cannot see it"
        for colour in $(grep -oE '#[0-9A-Fa-f]{6}' "$f" | sort -u); do
            grep -qF "[\"$colour\"" "$dir/palette.json" || fail_with "$name.svg has $colour, which is not in palette.json"
        done
    done
    [ "$n" -gt 5 ] || fail_with "looked at $n figures; the test proves nothing"
    for name in $(sed -n 's/^  "\([a-z-]*\)":.*/\1/p' "$dir/palette.json"); do
        # Light, dark by the system's setting, dark by the page's switch.
        [ "$(grep -c -- "--fig-$name: #" "$REPO_ROOT/docs/_static/site.css")" -eq 3 ] \
            || fail_with "site.css does not set --fig-$name three times"
    done
}
