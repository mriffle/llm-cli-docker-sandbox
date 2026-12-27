#!/usr/bin/env bats
# One rule, written twice, held to one text.
#
# An installer and a launcher are each a single piped file, so neither can
# source the other, and a number of small rules are written in both: which
# Apptainer is old enough, the options every container is started with, what
# a private directory's mode is, what a container is asked about itself. The
# same on the PowerShell side, between the installer's library and the
# launcher. Each side's own tests hold its own copy. Nothing else notices
# when one copy is changed and the other is not, and that has been the usual
# way for a fix to go half in: these tests are what notices.
#
# What is compared is code. Whole-line comments and blank lines are left out,
# and so is a comment at the end of a line of code, so a copy may explain
# itself in its own words. Where two copies are meant to differ, the test
# says in what, and holds the rest.
#
# A pair that fails here is to be made one again, in both files, in the same
# commit. If the two are meant to part ways, the pair leaves this file with a
# test of its own saying what each side now does.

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

@test "copies: the oldest Apptainer and the options every container is started with are the launcher's and the installer's alike" {
    same 'APPTAINER_MIN' "$(setting "$LAUNCHER_APT" APPTAINER_MIN)" "$(setting "$INSTALLER" APPTAINER_MIN)"
    same 'APPTAINER_FLAGS' "$(setting "$LAUNCHER_APT" APPTAINER_FLAGS)" "$(setting "$INSTALLER" APPTAINER_FLAGS)"
    # One line each, and the whole of it: a list that went on over a second
    # line would be compared by its first.
    case "$(setting "$INSTALLER" APPTAINER_FLAGS)" in
        'APPTAINER_FLAGS=('*')') ;;
        *) fail_with "APPTAINER_FLAGS is no longer one line: $(setting "$INSTALLER" APPTAINER_FLAGS)" ;;
    esac
}

@test "copies: which program is Apptainer and which is SingularityCE is decided alike" {
    same_sh apptainer_version
    same_sh singularity_version
}

@test "copies: where the image is and what was recorded beside it are read alike" {
    same_sh sif_path
    same_sh sidecar_get
}

@test "copies: what a private directory's mode is, and how a mode is read, are alike" {
    same_sh mode_private
    # One body under two names.
    same_sh path_mode file_mode
}

@test "copies: the state directory is the same directory to the launcher and to the installer" {
    # One body under two names.
    same_sh state_dir manifest_dir "$LAUNCHER"
}

@test "copies: the two architectures are named alike, whichever way the machine's name is read" {
    # The names go into the filter files' names, which the installer writes
    # and the launcher reads. The one line that differs is the one that asks
    # for the machine's name: the installer has a function for it.
    local a b
    a=$(sh_body "$LAUNCHER_APT" host_arch | grep -v '^[[:space:]]*case ')
    b=$(sh_body "$INSTALLER" apptainer_arch | grep -v '^[[:space:]]*case ')
    same 'host_arch and apptainer_arch, but for the line that reads the machine' "$a" "$b"
    # And that line is still the only one left out.
    [ "$(sh_body "$LAUNCHER_APT" host_arch | grep -c '^[[:space:]]*case ')" -eq 1 ]
    [ "$(sh_body "$INSTALLER" apptainer_arch | grep -c '^[[:space:]]*case ')" -eq 1 ]
}

@test "copies: a container is asked the same about itself at install and by doctor, and one field is read the same way" {
    same_sh probe_field
    # The launcher's report has one line more: what under /sys is writable,
    # which only a session's own binds can answer for. Everything else is
    # line for line the installer's.
    local a b
    a=$(sh_body "$LAUNCHER_APT" apptainer_probe_script)
    b=$(sh_body "$INSTALLER" __probe_script)
    [ "$(printf '%s\n' "$a" | grep -c "^printf 'sysfs='")" -eq 1 ] \
        || fail_with "the launcher's report no longer has exactly one sysfs= line"
    ! printf '%s\n' "$b" | grep -q 'sysfs=' || fail_with "the installer's report has a sysfs= line now: hold the two whole"
    same 'apptainer_probe_script and __probe_script, but for sysfs=' "$(printf '%s\n' "$a" | grep -v "^printf 'sysfs='")" "$b"
}

@test "copies: a profile's name is judged by one pattern, in the launcher and both places the installer lists profiles" {
    local pattern length n
    pattern=$(sh_body "$LAUNCHER" profile_valid | sed -n "s/^[[:space:]]*\\(''|[^)]*\\)).*/\\1/p")
    [ -n "$pattern" ] || fail_with "profile_valid has no pattern to compare: $(sh_body "$LAUNCHER" profile_valid)"
    n=$(grep -cF -- "$pattern) continue ;;" "$INSTALLER")
    [ "$n" -eq 2 ] || fail_with "the installer has the launcher's pattern $n times, not twice: $pattern"
    # No other pattern of that kind beside them.
    [ "$(grep -c "^[[:space:]]*''|_\\*|" "$INSTALLER")" -eq 2 ] \
        || fail_with "the installer judges a profile's name somewhere by another pattern: $(grep -n "^[[:space:]]*''|_\\*|" "$INSTALLER")"
    length=$(sh_body "$LAUNCHER" profile_valid | sed -n 's/.*-le \([0-9][0-9]*\).*/\1/p')
    [ -n "$length" ] || fail_with "profile_valid has no longest name"
    [ "$(grep -c "\"\${#name}\" -le $length \\] || continue" "$INSTALLER")" -eq 2 ] \
        || fail_with "the installer does not hold a profile's name to $length characters in both places"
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
