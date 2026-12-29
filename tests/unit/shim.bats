#!/usr/bin/env bats
# The Windows .cmd shims, as text: the one line in them whose place is fixed.
#
# cmd.exe reads a batch file a command at a time, by position, and opens the
# file again after each. An upgrade replaces the shim while a cmd.exe is in
# the middle of the old one: the one the upgrade was typed in, and any that
# has a session open. That cmd.exe reads on in the new file from the byte it
# had reached in the old one. Every release from v1.5.0 to v1.8.1 had reached
# byte 392 of Claude's shim and 390 of Codex's, the end of an `if ( ) else ( )`
# block; this release's shims reach the same byte when pwsh comes back. So
# `exit /b %ERRORLEVEL%` begins at that byte, in every release from now on.
# Anything else there is run as a command of its own (a letter out of the
# middle of a comment, once), and the lines after it start the launcher again.
#
# If one of these fails, the shim was edited above that line: put the line
# back at its byte (the `rem ---` line above it is there to be lengthened or
# shortened), or read the end of the shim before deciding otherwise. What
# real cmd.exe does is tried in tests/windows/launcher.ps1.

load '../helper'

setup() { common_setup; }
teardown() { common_teardown; }

SHIMS="$REPO_ROOT/src/ps/assets"

# NAME's shim with the version put in as the build does it.
shim_text() { sed "s/@@VERSION@@/$2/g" "$SHIMS/$1-sandbox.cmd"; }

# The line that ends a run begins at byte AT of FILE, and the line before it
# starts pwsh.
ends_the_run_at() {
    local file=$1 at=$2 got before
    got=$(dd if="$file" bs=1 skip="$at" count=21 2>/dev/null)
    [ "$got" = 'exit /b %ERRORLEVEL%' ] \
        || fail_with "$file: the line that ends a run does not begin at byte $at (found: $got). cmd.exe reads on from that byte after an upgrade: see the head of this test file."
    before=$(head -c "$at" "$file" | tail -n 1)
    [ "$before" = 'pwsh -NoProfile -ExecutionPolicy Bypass -File "%SANDBOX_PS1%" %*' ] \
        || fail_with "$file: the line before byte $at is not the one that starts pwsh, so this release's own cmd.exe would read on somewhere else: $before"
}

@test "shim: the line that ends a run begins at the byte every earlier release reads on from" {
    local v
    # Whatever the version: 1.8.1, one a character longer, one much longer.
    for v in 1.8.1 1.10.0 12.345.678-rc1; do
        shim_text claude "$v" > "$TESTDIR/claude.cmd"
        shim_text codex "$v" > "$TESTDIR/codex.cmd"
        ends_the_run_at "$TESTDIR/claude.cmd" 392
        ends_the_run_at "$TESTDIR/codex.cmd" 390
    done
}

@test "shim: nothing that changes from one release to the next is above that line" {
    local agent at
    for agent in claude codex; do
        at=392; [ "$agent" = claude ] || at=390
        if head -c "$at" "$SHIMS/$agent-sandbox.cmd" | grep -q '@@'; then
            fail_with "$agent-sandbox.cmd has something the build fills in above byte $at: its length would move the line"
        fi
        # And the shim is plain ASCII with bare line feeds, which is how the
        # installer writes it whatever it was given.
        if LC_ALL=C grep -q "$(printf '\r')" "$SHIMS/$agent-sandbox.cmd"; then fail_with "$agent-sandbox.cmd has a carriage return in it: every byte after it moves"; fi
        if LC_ALL=C tr -d '\11\12\40-\176' < "$SHIMS/$agent-sandbox.cmd" | grep -q .; then fail_with "$agent-sandbox.cmd has a byte that is not plain ASCII"; fi
    done
}

@test "shim: the built installers carry the shims as they are in src/" {
    # The installer writes what it carries, with a line feed at the end: that
    # file is the one cmd.exe reads.
    local agent at
    for agent in claude codex; do
        at=392; [ "$agent" = claude ] || at=390
        awk '/^\$AssetShim = @'"'"'$/ { on = 1; next } on && /^'"'"'@$/ { exit } on { print }' "$REPO_ROOT/install/$agent.ps1" > "$TESTDIR/$agent.cmd"
        [ -s "$TESTDIR/$agent.cmd" ] || fail_with "no shim found in install/$agent.ps1"
        ends_the_run_at "$TESTDIR/$agent.cmd" "$at"
    done
}

@test "shim: comments say nothing that cmd.exe would act on, and the label is where goto finds it" {
    local agent
    for agent in claude codex; do
        # A rem line is still read for these.
        if grep -n '^rem' "$SHIMS/$agent-sandbox.cmd" | grep -q '[%<>|&^]'; then
            fail_with "a comment in $agent-sandbox.cmd has a character cmd.exe acts on: $(grep -n '^rem' "$SHIMS/$agent-sandbox.cmd" | grep '[%<>|&^]')"
        fi
        # cmd.exe looks for a label a block of 512 bytes at a time.
        [ "$(grep -b -x ':nopwsh' "$SHIMS/$agent-sandbox.cmd" | cut -d: -f1)" -lt 500 ] \
            || fail_with ":nopwsh is not within the first block of $agent-sandbox.cmd"
    done
}
