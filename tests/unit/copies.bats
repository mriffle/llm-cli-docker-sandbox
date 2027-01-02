#!/usr/bin/env bats
# One rule, one text.
#
# An installer and a launcher are each a single piped file, so neither can
# source the other, and a number of small rules are needed by both: which
# Apptainer is old enough, the options every container is started with, what
# a private directory's mode is, what a container is asked about itself. The
# same on the PowerShell side, between the installer's library and the
# launcher. Those rules are written once, in src/lib/shared.sh and
# src/ps/shared.ps1, and the build splices each file into both sides.
#
# These tests hold that it stays so: that each shared rule is defined in its
# shared file and nowhere else under src/, that both sides take the file in,
# and that the file is definitions only, since it arrives above a launcher's
# last line. A rule written out a second time is how a fix goes half in.
#
# One pair is still two texts (the state directory, which each side has
# under its own name from before there was a second runtime). It is compared
# as code: whole-line comments and blank lines are left out, and so is a
# comment at the end of a line of code.

load '../helper'

setup() { common_setup; }
teardown() { common_teardown; }

LAUNCHER_APT="$REPO_ROOT/src/assets/launcher-apptainer.sh"
LAUNCHER="$REPO_ROOT/src/assets/launcher-common.sh"
INSTALLER="$REPO_ROOT/src/lib/common.sh"
PS_INSTALLER="$REPO_ROOT/src/ps/lib.ps1"
PS_LAUNCHER="$REPO_ROOT/src/ps/assets/launcher-common.ps1"

# Comments and blank lines out. A comment at the end of a line of code is one
# that follows white space and has no quote after it: with a quote after it,
# the # is as likely inside a string, and the line is left as it is.
code_only() {
    sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' -e "s/[[:space:]][[:space:]]*#[[:space:]][^\"']*\$//"
}

# The body of the shell function NAME in FILE, without its name: from
# `NAME() {` to the closing brace in the first column, or the one line when
# the function is written on one.
sh_body() {
    awk -v name="$2" '
        index($0, name "() {") == 1 {
            print substr($0, length(name) + 1)
            if ($0 !~ /\{[[:space:]]*$/) exit
            inside = 1; next
        }
        inside { print; if ($0 == "}") exit }
    ' "$1" | code_only
}

# same WHAT TEXT_A TEXT_B: fails, showing how they differ, unless the two are
# the same and there is something in them. An empty body is a function that
# was renamed or moved, and comparing nothing with nothing proves nothing.
same() {
    [ -n "$2" ] || fail_with "$1: nothing found on the first side; was it renamed or moved?"
    [ -n "$3" ] || fail_with "$1: nothing found on the second side; was it renamed or moved?"
    [ "$2" = "$3" ] || fail_with "$1: the two copies differ:
$(diff <(printf '%s\n' "$2") <(printf '%s\n' "$3"))"
}

# same_sh NAME [NAME_IN_INSTALLER] [LAUNCHER_FILE]
same_sh() {
    local a=$1 b=${2:-$1} file=${3:-$LAUNCHER_APT}
    same "$a (${file##*/}) and $b (${INSTALLER##*/})" "$(sh_body "$file" "$a")" "$(sh_body "$INSTALLER" "$b")"
}

# The one line that sets NAME at the start of a line in FILE.
setting() { grep "^$2=" "$1"; }

# ---------------------------------------------------------------------------
# bash: the launcher and the installer
# ---------------------------------------------------------------------------
# Most of what the two share is no longer two copies: it is written once, in
# src/lib/shared.sh, and tools/build.sh splices that file into both. What is
# held here is that it stays so: each of those rules is defined in that file
# and nowhere else under src/, under one name, and both sides take the file
# in. A rule that is still written twice is compared as before.

SHARED="$REPO_ROOT/src/lib/shared.sh"
SHARED_FUNCTIONS='version_gt profile_valid host_arch sif_path sidecar_get apptainer_version singularity_version path_mode mode_private own_dir apptainer_probe_script probe_field path_within link_trail kept_beside led_to link_unread no_login_dir remove_through docker_rootless days_since age_text'
SHARED_SETTINGS='APPTAINER_MIN APPTAINER_FLAGS'

# Every file under src/ that defines the shell function, or sets the
# variable, NAME at the start of a line.
defined_in() {
    grep -rlE "^$1(\\(\\) \\{|=)" "$REPO_ROOT/src" | sed "s|^$REPO_ROOT/||" | sort | tr '\n' ' '
}

@test "shared: the installer and the launcher both take in the one file, once each" {
    [ -f "$SHARED" ] || fail_with "there is no src/lib/shared.sh"
    [ "$(grep -cx '# @include lib/shared.sh' "$INSTALLER")" -eq 1 ] \
        || fail_with "src/lib/common.sh does not include lib/shared.sh exactly once"
    [ "$(grep -cx '# @include lib/shared.sh' "$LAUNCHER")" -eq 1 ] \
        || fail_with "src/assets/launcher-common.sh does not include lib/shared.sh exactly once"
    # And nothing else does: a third place would be a third copy in whatever
    # is built from it.
    [ "$(grep -rlx '# @include lib/shared.sh' "$REPO_ROOT/src" | wc -l | tr -d ' ')" -eq 2 ] \
        || fail_with "included from: $(grep -rlx '# @include lib/shared.sh' "$REPO_ROOT/src" | tr '\n' ' ')"
}

@test "shared: each rule the two sides share is written once under src/, in that file" {
    local name where
    for name in $SHARED_FUNCTIONS $SHARED_SETTINGS; do
        where=$(defined_in "$name")
        [ "$where" = 'src/lib/shared.sh ' ] \
            || fail_with "$name is defined in [ $where], not in src/lib/shared.sh alone: a second copy is how a fix goes half in"
    done
    # APPTAINER_FLAGS is one line, and the whole of it: a list that went on
    # over a second line would be read by its first (docs.bats holds this
    # line to the manual's).
    case "$(setting "$SHARED" APPTAINER_FLAGS)" in
        'APPTAINER_FLAGS=('*')') ;;
        *) fail_with "APPTAINER_FLAGS is no longer one line: $(setting "$SHARED" APPTAINER_FLAGS)" ;;
    esac
}

@test "shared: the names the installer used to have for three of them are gone, and not a second copy under another name" {
    local name
    for name in file_mode apptainer_arch __probe_script; do
        [ -z "$(defined_in "$name")" ] || fail_with "$name is defined again, in $(defined_in "$name")"
        ! grep -rqE "(^|[^A-Za-z0-9_])$name([^A-Za-z0-9_]|\$)" "$REPO_ROOT/src" \
            || fail_with "$name is still named under src/: $(grep -rnE "(^|[^A-Za-z0-9_])$name([^A-Za-z0-9_]|\$)" "$REPO_ROOT/src" | head -3)"
    done
}

@test "shared: the installer lists profiles by the launcher's own rule, for volumes and for directories" {
    # The pattern was written out twice in the installer and once in the
    # launcher. A name one side would make and the other not recognise is a
    # login that --purge leaves behind.
    [ "$(grep -c 'profile_valid "$name" || continue' "$INSTALLER")" -eq 2 ] \
        || fail_with "the installer does not ask profile_valid in both places it lists profiles"
    ! grep -n "^[[:space:]]*''|_\\*|" "$INSTALLER" "$LAUNCHER" "$LAUNCHER_APT" \
        || fail_with "a profile's name is judged somewhere by a pattern of its own"
}

@test "shared: reading the file runs nothing, and defines what it says and no more" {
    # It is spliced into two piped scripts above their last line: anything
    # that ran when it was read would run in a download that was cut short.
    local want got
    want=$(printf '%s\n' $SHARED_FUNCTIONS | LC_ALL=C sort | tr '\n' ' ')
    # With no program to run: only the shell's own words are to hand, so a
    # line of the file that ran one would say so. declare -F lists by name.
    run env -i PATH=/nonexistent LC_ALL=C "$BASH" --norc -uc 'source "$1"; declare -F | while read -r _ _ f; do printf "%s " "$f"; done
        printf "|%s|%s\n" "$APPTAINER_MIN" "${APPTAINER_FLAGS[*]}"' _ "$SHARED"
    assert_success
    got=${output%%|*}
    [ "$got" = "$want" ] || fail_with "the file defines [ $got], and is said to define [ $want]"
    # And by its text, since a word of the shell's own (set +e, umask, export)
    # runs with no program to hand and leaves nothing to see: outside its
    # functions the file has comments, blank lines and the two settings.
    local stray
    stray=$(awk '
        /^[A-Za-z_][A-Za-z0-9_]*\(\) \{.*\}$/ { next }
        /^[A-Za-z_][A-Za-z0-9_]*\(\) \{$/ { inside = 1; next }
        inside { if ($0 == "}") inside = 0; next }
        /^[[:space:]]*(#.*)?$/ { next }
        /^APPTAINER_MIN=[0-9.]+$/ { next }
        /^APPTAINER_FLAGS=\(.*\)$/ { next }
        { print NR ": " $0 }' "$SHARED")
    [ -z "$stray" ] || fail_with "src/lib/shared.sh has something outside its functions that is no definition: $stray"
    case "$output" in
        *"|1.2|--containall --no-eval --no-privs --no-mount bind-paths,hostfs") ;;
        *) fail_with "the two settings are not what a container is started with: $output" ;;
    esac
}

@test "shared: a built installer has each rule in its own text and again in the launcher it carries" {
    local agent name n
    for agent in claude codex; do
        for name in $SHARED_FUNCTIONS; do
            n=$(grep -c "^$name() {" "$REPO_ROOT/install/$agent.sh")
            [ "$n" -eq 2 ] || fail_with "install/$agent.sh defines $name $n times: once for the installer and once in the launcher is what the build should give"
        done
    done
}

@test "copies: the state directory is the same directory to the launcher and to the installer" {
    # One body under two names, and still two copies: each is its side's own
    # name for it, from before there was anything to share.
    same_sh state_dir manifest_dir "$LAUNCHER"
}

# ---------------------------------------------------------------------------
# PowerShell: what the installer's library and the launcher share
# ---------------------------------------------------------------------------
# These were copies, in src/ps/lib.ps1 and in src/ps/assets/launcher-common.ps1.
# They are written once now, in src/ps/shared.ps1, which the build splices into
# both. So there is nothing left to compare. What is held instead is that it
# stays that way: each of them is defined in that file and in no other under
# src/ps, where a second one written beside it would be a copy again, and
# both files take the shared one in.

PS_SHARED="$REPO_ROOT/src/ps/shared.ps1"

# ps_once NAME...: each is a function of shared.ps1, once, and of no other
# file under src/ps.
ps_once() {
    local name where
    for name in "$@"; do
        [ "$(grep -cE "^function $name([ ({]|\$)" "$PS_SHARED")" -eq 1 ] \
            || fail_with "$name is not defined, once, in ${PS_SHARED##*/}"
        where=$(grep -rlE "^[[:space:]]*function $name([ ({]|\$)" "$REPO_ROOT/src/ps" | sort | tr '\n' ' ')
        [ "$where" = "$PS_SHARED " ] \
            || fail_with "$name is written again outside ${PS_SHARED##*/}: $where"
    done
}

# Nothing under src/ps names WORD, a name one side used to have for a shared
# function. Get-User is not Get-UserPath.
ps_gone() {
    local found
    found=$(grep -rnE "(^|[^A-Za-z-])$1([^A-Za-z]|\$)" "$REPO_ROOT/src/ps" || true)
    [ -z "$found" ] || fail_with "$1 is back, which was one side's name for a shared function: $found"
}

@test "copies (PowerShell): the installer and the launcher both take in the shared rules" {
    local f agent
    for f in "$PS_INSTALLER" "$PS_LAUNCHER"; do
        [ "$(grep -cxF '# @include ps/shared.ps1' "$f")" -eq 1 ] \
            || fail_with "${f##*/} does not include ps/shared.ps1, once"
    done
    # And so does what is built from them: once in the installer's own text,
    # once in the launcher it carries.
    for agent in claude codex; do
        [ "$(grep -cF '(src/ps/shared.ps1)' "$REPO_ROOT/install/$agent.ps1")" -eq 2 ] \
            || fail_with "install/$agent.ps1 does not carry the shared rules twice"
    done
    # Only definitions and the one value: a file that is spliced in above
    # Assert-PowerShell must not run anything.
    local runs
    runs=$(awk '
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        /^function / { inside = 1; next }
        inside { if ($0 == "}") inside = 0; next }
        { print }' "$PS_SHARED")
    [ "$(printf '%s\n' "$runs" | grep -c .)" -eq 1 ] \
        || fail_with "shared.ps1 has more at its top level than one value: $runs"
    printf '%s\n' "$runs" | grep -qE "^.script:MinPowerShell = '[0-9.]+'\$" \
        || fail_with "what shared.ps1 has at its top level is not the one value: $runs"
}

@test "copies (PowerShell): who the user is, for a volume and for an image, is written once" {
    ps_once Get-SandboxUser Get-NameHash Get-VolumeUser Get-ImageUser
    ps_gone Get-User
}

@test "copies (PowerShell): comparing two versions, and the PowerShell that is needed, are written once" {
    # The seam in Get-PowerShellVersion can only make PowerShell older: with
    # one copy there is no second file for it to be a way past the refusal in.
    ps_once Compare-SandboxVersion Get-PowerShellVersion Get-PwshVersion
    ps_gone Compare-Version
    [ "$(grep -rhE 'MinPowerShell[[:space:]]*=' "$REPO_ROOT/src/ps" | grep -c .)" -eq 1 ] \
        || fail_with "the oldest PowerShell is set in more than one place: $(grep -rnE 'MinPowerShell[[:space:]]*=' "$REPO_ROOT/src/ps")"
}

@test "copies (PowerShell): finding a program that is a batch file is written once" {
    ps_once Get-BatchFile
}

@test "copies (PowerShell): a profile's name is judged by one function, and its pattern is nowhere else" {
    ps_once Test-ProfileName
    local pattern
    pattern=$(sed -n "s/.*-cmatch '\\(\\^\\[a-z0-9\\][^']*\\)'.*/\\1/p" "$PS_SHARED")
    [ -n "$pattern" ] || fail_with "Test-ProfileName has no pattern"
    [ "$(grep -rhF -- "$pattern" "$REPO_ROOT/src/ps" | grep -c .)" -eq 1 ] \
        || fail_with "the pattern for a profile's name is written again: $(grep -rnF -- "$pattern" "$REPO_ROOT/src/ps")"
}
