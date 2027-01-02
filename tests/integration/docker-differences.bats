#!/usr/bin/env bats
# What a Docker user can notice of the second runtime, and that it is all
# they can notice (APPTAINER-PLAN.md, section 5.10). docker-parity.bats holds
# every scenario in which this tree's launcher does exactly what v1.8.1's
# did. The scenarios here are the ones in which it does not, by intent. Each
# is still run through both launchers and compared whole, with the one
# difference it is here for named, required to be present, and taken out
# before the comparison.
#
# There are eight:
#   --sandbox-help          describes two more flags and three more variables
#   --sandbox-doctor        says one line about the Apptainer runtime, on Linux
#   a tmux session's pane   is handed four more settings, each of them empty
#   doctor, SANDBOX_NO_GIT  says git is switched off, where it listed an identity
#                           and a credential that the launch would not pass
#   --sandbox-git           gives the session a github.com token once more, as
#                           GH_TOKEN, which logs in gh; doctor says so in a line
#   an image's age          doctor says when the system in it was fetched, and a
#                           rebuild for a new Codex keeps that date
#   the home directory      is no place to start a session, nor is one above it
#   no terminal             a session is started without one where the caller has
#                           none (v1.8.1's docker refused to start it)
# (Those two are held in launcher.bats: there is nothing of v1.8.1's to compare.)
# And another that needs the real git, and is in tests/unit/launcher-lists.bats:
#   --sandbox-git, doctor   run no credential helper that the project itself names
# and say that they passed one over, which is at the end of launcher.bats.

load '../helper'
load 'parity-helper'

setup() {
    parity_setup
    # Doctor's line is for a machine where Apptainer can run. Pinned, so that
    # the macOS job sees what a Linux user sees.
    export SANDBOX_FAKE_UNAME_S=Linux
    # The suite keeps an Apptainer session's files out of the real /tmp with
    # this. A Docker user has it unset, and that is who these tests are about.
    unset SANDBOX_SESSION_DIR
}
teardown() { common_teardown; }

# The one line, in its one place: directly after what doctor says of docker.
doctors_apptainer_line() {
    awk '
        prev ~ /^  docker              / && $0 == "  apptainer runtime   not set up" && !gone { gone = 1; prev = $0; next }
        { print; prev = $0 }'
}

# The session notes the project's directory by its physical path, where v1.8.1
# noted it as typed. From a directory that is no link's the two are one, and
# that is where these start: macOS has its temporary files behind a link.
# (launcher.bats has what a link does.)
from_the_real_directory() { cd "$(pwd -P)" || return 1; }

# A project's tmux session is looked for by its own name, the one with a hash,
# before the plain one: one more question to tmux. Says so where it is not asked.
session_looked_for() {
    awk '
        !found && /^tmux has-session -t =[^ ]*-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/ { found = 1; next }
        { print }
        END { if (!found) print "the session was not looked for by its own name" }
    '
}

# The settings a pane is handed, after the ones it was always handed.
panes_runtime_settings() {
    session_looked_for | sed "s/ DOCKER_CONFIG='' SANDBOX_RUNTIME='' SANDBOX_HOST_SERVICES='' SANDBOX_SESSION_DIR='' SANDBOX_ALLOW_HOME='' / DOCKER_CONFIG='' /"
}

# The login gh reads: one more name on docker's command line, and its value in
# the container's environment.
# Exactly one of each, and the token that git was given: a filter that names
# several differences would otherwise pass with this one missing.
gh_login() {
    awk '
        held && $0 == "GH_TOKEN" && !arg { arg = 1; held = 0; next }
        held { print "-e"; held = 0 }
        /^=== / { section = $0 }
        section == "=== docker argv ===" && $0 == "-e" { held = 1; next }
        # In each of these fixtures github.com is the first credential.
        section == "=== container environment ===" && /^SANDBOX_GIT_TOKEN=./ {
            expected = "GH_TOKEN=" substr($0, length("SANDBOX_GIT_TOKEN=") + 1)
        }
        section == "=== container environment ===" && expected && $0 == expected && !env_seen {
            env_seen = 1; next
        }
        { print }
        END { if (!arg || !env_seen) print "missing gh login in docker arguments or environment" }'
}

# What doctor says of it, directly after the credential it is.
doctors_gh_line() {
    awk '
        prev ~ /^  git credential      available for github\.com/ && $0 == "  gh                  logged in to github.com by the same flag" { prev = $0; next }
        { print; prev = $0 }'
}
doctors_two_lines() { doctors_apptainer_line | doctors_gh_line; }

# And when the system in its image was fetched, which doctor says since then.
doctors_apptainer_and_age() { doctors_apptainer_line | image_age; }
doctors_two_and_age() { doctors_two_lines | image_age; }
doctors_git_off_and_age() { doctors_git_off | image_age; }
panes_settings_and_age() { panes_runtime_settings | image_age; }

# --- help ------------------------------------------------------------------

help_of() {
    PATH="$PATH" bash "$TESTDIR/$1/$2-sandbox" --sandbox-help 2>&1 | normalise
}

@test "differences: --sandbox-help has every line it had, in order, and these more" {
    local agent
    for agent in claude codex; do
        help_of old "$agent" > "$TESTDIR/help.old"
        help_of new "$agent" > "$TESTDIR/help.new"
        # Nothing taken away and nothing reworded: only additions.
        if diff "$TESTDIR/help.old" "$TESTDIR/help.new" | grep -q '^<'; then
            diff "$TESTDIR/help.old" "$TESTDIR/help.new" >&2 || true
            fail_with "--sandbox-help of $agent lost or changed a line that v1.8.1 printed"
        fi
        diff "$TESTDIR/help.old" "$TESTDIR/help.new" | sed -n 's/^> \{0,1\}//p' > "$TESTDIR/help.added"
        if ! diff "$TESTDIR/help.added" - <<'ADDED' >&2
  --sandbox-runtime NAME [args...]   run under docker (the default) or apptainer (see below)
  --sandbox-host-services [args...]  under Apptainer, let the session reach this machine's
                                     own addresses (see below)
For github.com the same token also logs in gh, the GitHub CLI in the image, so
the agent can open pull requests, read issues and CI logs, and do anything
else on GitHub that the token allows.
--sandbox-runtime apptainer (or --sandbox-runtime=apptainer) runs the session
under Apptainer and not Docker, for a Linux machine where Docker is not
allowed. It has to be set up first, by the installer's --runtime apptainer.
Nothing picks it for you: a launch that names no runtime uses Docker, on
every machine, and fails where Docker cannot be used. It keeps its own logins
and memory, separate from Docker's: a login there is a directory in your home
and not a volume, and what Claude Code logins share needs no particular
Docker. Every other flag here works under it but --sandbox-docker.
It is not --sandbox-apptainer, which lets the agent run Apptainer inside a
session, under either runtime.

An Apptainer session has no network of its own. It reaches the internet
through a proxy the launcher runs beside it, which carries https (anything
that speaks CONNECT) and refuses plain http, this machine's loopback, and
this machine's own addresses. --sandbox-host-services allows the last of
those, for a service on this machine the agent is meant to use, which has to
speak https or be reached by CONNECT: it is still the proxy that carries it.
Loopback stays closed. Under Docker it is an error: a Docker session is not
restricted that way. A session's home and /tmp are kept on this machine for as long as it
runs, in a directory under $TMPDIR, or under /tmp where that is not set;
SANDBOX_SESSION_DIR names another local directory.

  SANDBOX_ALLOW_HOME=1        start in your home directory, or above it, all the
                              same; the agent gets everything in it
  SANDBOX_RUNTIME=apptainer   same as --sandbox-runtime apptainer; the flag wins
  SANDBOX_HOST_SERVICES=1     same as --sandbox-host-services
  SANDBOX_SESSION_DIR=DIR     under Apptainer, keep a session's home and /tmp
                              under DIR, not $TMPDIR or /tmp (a local disk)
ADDED
        then
            fail_with "--sandbox-help of $agent gained something other than the text above"
        fi
    done
}

# --- doctor ----------------------------------------------------------------

@test "differences: --sandbox-doctor says one line about Apptainer, and is otherwise v1.8.1's" {
    same_except doctors_apptainer_and_age claude --sandbox-doctor
    [ "$RAN_DOCKER" -gt 0 ] || fail_with "doctor asked docker nothing"
    mkdir -p "$TESTDIR/data one"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    stage docker volume create claude-profile-work-testuser >/dev/null
    # With a github.com credential, the line about gh too.
    FAKE_DOCKER_GPUS='NVIDIA A' FAKE_DOCKER_APPARMOR=1 FAKE_DOCKER_LEGACY_PROJECTS=1 \
        same_except doctors_two_and_age claude --sandbox-profile work --sandbox-ro "$TESTDIR/data one" --sandbox-rw /usr --sandbox-doctor
    grep -q '^  gh                  logged in to github.com by the same flag$' "$TESTDIR/new.record" \
        || fail_with "doctor does not say that gh is logged in"
    FAKE_DOCKER_API_VERSION=1.44 same_except doctors_two_and_age claude --sandbox-doctor
    same_except doctors_two_and_age codex --sandbox-doctor
    unset SANDBOX_NO_UPDATE_CHECK
    FAKE_UPSTREAM_VERSION=99.0.0 same_except doctors_two_and_age claude --sandbox-doctor
}

# With SANDBOX_NO_GIT set, the one line doctor says of git now, put back to
# the two that v1.8.1 said in its place for this identity and this remote.
doctors_git_off() {
    doctors_apptainer_line | awk '
        $0 == "  git                 switched off for this launch (SANDBOX_NO_GIT): no identity and no credential is passed" {
            print "  git identity        Ada Lovelace <ada@example.com>"
            print "  git credential      available for github.com — forward with --sandbox-git"
            next
        }
        { print }'
}

@test "differences: with SANDBOX_NO_GIT set, doctor says git is switched off, and is otherwise v1.8.1's" {
    # v1.8.1 listed the identity and the credential all the same, though the
    # launch it reported on would pass neither.
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    SANDBOX_NO_GIT=1 same_except doctors_git_off_and_age claude --sandbox-doctor
    grep -q '^  git                 switched off for this launch' "$TESTDIR/new.record" \
        || fail_with "this tree's doctor did not say git is switched off"
    grep -q '^  git identity        Ada Lovelace <ada@example.com>$' "$TESTDIR/old.record" \
        || fail_with "v1.8.1 did not list the identity; the test proves nothing"
    SANDBOX_NO_GIT=1 same_except doctors_git_off_and_age codex --sandbox-doctor
}

@test "differences: the line is there when docker is not, and doctor still stops where it did" {
    FAKE_DOCKER_INFO_RC=1 same_except doctors_apptainer_line claude --sandbox-doctor
    [ "$status" -eq 1 ] || fail_with "doctor did not fail with the daemon unreachable"
    LAUNCH_PATH="$(path_without docker)" same_except doctors_apptainer_line claude --sandbox-doctor
    [ "$status" -eq 1 ] || fail_with "doctor did not fail with no docker"
    case "$output" in *"docker              NOT INSTALLED"*) ;; *) fail_with "the scenario did not hide docker" ;; esac
}

@test "differences: doctor starts no container and runs nothing of Apptainer's but its version" {
    export FAKE_APPTAINER=1
    record new claude --sandbox-doctor
    case "$output" in
        *"  apptainer runtime   not set up (Apptainer 1.4.5 is installed; the installer's --runtime apptainer sets it up)"*) ;;
        *) fail_with "doctor did not say that Apptainer is on the machine" ;;
    esac
    [ "$(grep -c . "$FAKE_APPTAINER_LOG")" -eq 1 ] || fail_with "apptainer was run more than once: $(cat "$FAKE_APPTAINER_LOG")"
    grep -qx 'apptainer --version' "$FAKE_APPTAINER_LOG"
}

@test "differences: on macOS doctor says nothing about Apptainer: it is v1.8.1's, whole" {
    export SANDBOX_FAKE_UNAME_S=Darwin
    same_except image_age claude --sandbox-doctor
    [ "$RAN_DOCKER" -gt 0 ] || fail_with "doctor asked docker nothing"
    FAKE_DOCKER_INFO_RC=1 same claude --sandbox-doctor
}

# --- gh --------------------------------------------------------------------

@test "differences: --sandbox-git logs in gh with the token it forwards for github.com, and is otherwise v1.8.1's" {
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    same_except gh_login claude --sandbox-git
    assert_session
    container_env_has "SANDBOX_GIT_TOKEN=ghp_parity_token"
    container_env_has "GH_TOKEN=ghp_parity_token"
    SANDBOX_GIT=1 same_except gh_login claude
    same_except gh_login codex --sandbox-git
    # Everything at once.
    mkdir -p "$TESTDIR/data one" "$TESTDIR/data two"
    export SANDBOX_FAKE_NVIDIA_HOST=yes FAKE_DOCKER_GPUS='NVIDIA A'
    same_except gh_login claude --sandbox-git --sandbox-docker --sandbox-apptainer --sandbox-profile work \
        --sandbox-ro "$TESTDIR/data one" --sandbox-rw "$TESTDIR/data two" --resume "a b"
    assert_session
    same_except gh_login claude --sandbox-rw "$TESTDIR/data two" --sandbox-profile=work --sandbox-apptainer \
        --sandbox-ro "$TESTDIR/data one" --sandbox-docker --sandbox-git
}

@test "differences: above clones of two hosts gh is given github.com's token, and the rest is v1.8.1's" {
    fake_clone "$PROJECT/one" "https://github.com/ada/one.git"
    fake_clone "$PROJECT/two" "https://gitlab.com/ada/two.git"
    fake_clone "$PROJECT/three" "git@example.com:ada/three.git"
    printf 'github.com ada gh-secret\ngitlab.com lovelace gl-secret\n' > "$TESTDIR/creds"
    export FAKE_GIT_CRED_STORE="$TESTDIR/creds" FAKE_GIT_NAME="Ada Lovelace"
    same_except gh_login claude --sandbox-git
    assert_session
    container_env_has "SANDBOX_GIT_TOKEN_2=gl-secret"
    container_env_has "GH_TOKEN=gh-secret"
}

# --- tmux ------------------------------------------------------------------

# With --sandbox-git the four names a token can have as well, empty: a pane is
# not to take the tmux server's. This shell has none to hand over. And the
# session in the pane has gh's login.
panes_git_tokens() {
    panes_runtime_settings | gh_login \
        | sed '/^tmux new-session /s/ GH_TOKEN= GITHUB_TOKEN= GH_ENTERPRISE_TOKEN= GITHUB_ENTERPRISE_TOKEN= / /'
}

@test "differences: a tmux pane is handed four more settings, empty, and the session is v1.8.1's" {
    from_the_real_directory
    mkdir -p "$TESTDIR/data one"
    export FAKE_GIT_NAME="Ada Lovelace" FAKE_GIT_EMAIL="ada@example.com"
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" FAKE_GH_TOKEN="ghp_parity_token"
    export FAKE_TMUX_SERVER_ENV='SANDBOX_DOCKER=1 SANDBOX_NO_GIT=1 SANDBOX_PROFILE=stale'
    same_except panes_git_tokens claude --sandbox-git --sandbox-ro "$TESTDIR/data one" --sandbox-tmux-detached --resume "a b"
    grep -q '^tmux new-session .* GH_TOKEN= GITHUB_TOKEN= GH_ENTERPRISE_TOKEN= GITHUB_ENTERPRISE_TOKEN= ' "$FAKE_TMUX_LOG" \
        || fail_with "the pane is left to the tmux server's tokens"
    # The pane ran, and what it asked of docker was among what was compared.
    assert_session
    grep -q 'new-session -d -s claude-my-project ' "$FAKE_TMUX_LOG" || fail_with "the session is not named as v1.8.1 named it"
    FAKE_TMUX_SERVER_ENV='' SANDBOX_WORKDIR="/work space/x" SANDBOX_DOCKER=1 \
        same_except panes_runtime_settings claude --sandbox-profile work --sandbox-tmux
    unset FAKE_TMUX_SERVER_ENV
    same_except panes_runtime_settings claude --sandbox-tmux-detached
    FAKE_CODEX_VERSION=9.9.9 FAKE_TMUX_SERVER_ENV='' same_except panes_settings_and_age codex --sandbox-tmux-detached
}

@test "differences: a tmux launch that does not ask for git is v1.8.1's with a token in the environment too" {
    from_the_real_directory
    export FAKE_GIT_ORIGIN="https://github.com/ada/engine.git" GH_TOKEN=ghp_parity_token FAKE_TMUX_SERVER_ENV=''
    same_except panes_runtime_settings claude --sandbox-tmux-detached
    # The flag's name where it is a word for the agent.
    same_except panes_runtime_settings claude --sandbox-tmux-detached -p --sandbox-git
    assert_session
}

@test "differences: with no image and no daemon a tmux launch looks for the session by its own name, and is refused as v1.8.1's" {
    rm -f "$WORLD/images/claude-sandbox-testuser.labels"
    FAKE_DOCKER_INFO_RC=1 same_except session_looked_for claude --sandbox-tmux
    [ "$status" -ne 0 ] || fail_with "a launch with no daemon succeeded"
    ! grep -q '^tmux new-session' "$FAKE_TMUX_LOG" || fail_with "a session was started with no daemon"
}

@test "differences: a tmux server started by an Apptainer launch does not make the next plain launch one" {
    # The reason the settings are written out empty. A pane inherits the tmux
    # server, and the server remembers the shell that started it.
    export FAKE_APPTAINER=1
    export FAKE_TMUX_SERVER_ENV='SANDBOX_RUNTIME=apptainer SANDBOX_HOST_SERVICES=1'
    record new claude --sandbox-tmux-detached
    [ "$status" -eq 0 ] || fail_with "the launch failed"
    assert_session
    ! grep -q -e ' run ' -e ' exec ' "$FAKE_APPTAINER_LOG" || fail_with "the pane started an Apptainer container: $(cat "$FAKE_APPTAINER_LOG")"
    ! grep -q 'host-services' "$FAKE_TMUX_STATE/pane.out" || fail_with "the pane took the server's SANDBOX_HOST_SERVICES: $(cat "$FAKE_TMUX_STATE/pane.out")"
}

@test "differences: the Codex rebuild at launch carries the age of the image's system over, and is otherwise v1.8.1's" {
    # The image is labelled 1.2.3 (setup). A newer release rebuilds it.
    FAKE_CODEX_VERSION=9.9.9 same_except image_age codex
    assert_session
    grep -qxF -- "CODEX_VERSION=9.9.9" "$FAKE_DOCKER_ARGV" || fail_with "the scenario rebuilt nothing"
    grep -qx -- 'sandbox.base_fetched=[0-9][0-9]*' "$FAKE_DOCKER_ARGV" || fail_with "the date was not carried over"
    FAKE_CODEX_VERSION=9.9.9 FAKE_DOCKER_BUILD_RC=1 same_except image_age codex
    # An image that carries Apptainer keeps it through the rebuild.
    printf 'sandbox.apptainer=1\n' >> "$WORLD/images/codex-sandbox-testuser.labels"
    FAKE_CODEX_VERSION=9.9.9 same_except image_age codex --sandbox-apptainer
}
