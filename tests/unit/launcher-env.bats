#!/usr/bin/env bats
# A tmux pane inherits the tmux server, not the shell that asked for it, so the
# launcher writes every setting it reads into the pane's command line
# (TMUX_FORWARD in src/assets/launcher-common.sh). That list is only as good as
# its upkeep: a setting added to the launcher and not to the list is lost in a
# pane, or worse, inherited from an old one. These keep the list complete.

load '../helper'

setup() { common_setup; }
teardown() { common_teardown; }

SOURCES="$REPO_ROOT/src/assets/launcher-common.sh $REPO_ROOT/src/assets/claude-sandbox $REPO_ROOT/src/assets/codex-sandbox"

forwarded() {
    sed -n '/^TMUX_FORWARD=(/,/^)/p' "$REPO_ROOT/src/assets/launcher-common.sh" \
        | grep -oE '[A-Z][A-Z0-9_]+' | grep -v '^TMUX_FORWARD$' | sort -u
}

# Names that are deliberately not forwarded, each with its reason.
excused() {
    case "$1" in
        SANDBOX_VERSION) ;;                # stamped into the launcher at build time, never read from the environment
        SANDBOX_IN_TMUX) ;;                # set by the launcher itself, for the pane
        SANDBOX_PWD) ;;                    # a tmux session variable, not the process environment
        SANDBOX_GIT_USER*|SANDBOX_GIT_TOKEN*) ;;  # resolved inside the pane; a secret never goes on a command line
        SANDBOX_FAKE_*) ;;                 # test seams
        *) return 1 ;;
    esac
}

@test "the list of forwarded settings can be read out of the launcher" {
    run forwarded
    assert_success
    assert_output_contains SANDBOX_DOCKER
    assert_output_contains DOCKER_HOST
}

@test "every SANDBOX_ name the launchers mention travels into a tmux pane, or says why not" {
    local missing='' name
    # shellcheck disable=SC2086  # a list of paths with no spaces in them
    for name in $(cat $SOURCES | grep -oE '[A-Z_]*SANDBOX_[A-Z0-9_]+' | sort -u); do
        forwarded | grep -qx -- "$name" && continue
        excused "$name" && continue
        missing="$missing $name"
    done
    [ -z "$missing" ] || fail_with "read by a launcher but neither in TMUX_FORWARD nor excused in this file:$missing"
}

@test "nothing on the list is a name the launchers no longer use" {
    local dead='' name
    for name in $(forwarded); do
        case "$name" in DOCKER_CONTEXT|DOCKER_CONFIG) continue ;; esac   # read by docker itself, not by the launcher
        # shellcheck disable=SC2086
        [ "$(cat $SOURCES | grep -c -- "$name")" -ge 2 ] || dead="$dead $name"
    done
    [ -z "$dead" ] || fail_with "in TMUX_FORWARD but not otherwise used:$dead"
}

@test "a secret is never on the list" {
    run forwarded
    refute_output_contains TOKEN
    refute_output_contains GIT_USER
}
