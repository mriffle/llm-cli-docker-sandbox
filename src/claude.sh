#!/usr/bin/env bash
#
# Claude Code sandbox installer.
#
#   curl -fsSL @@RAW_BASE@@/install/claude.sh | bash
#
# Creates ~/claude-sandbox/Dockerfile, ~/.local/bin/claude-sandbox, a per-user
# image, and the named volumes that hold your login. Re-run it to upgrade.
set -euo pipefail

INSTALLER_VERSION="@@VERSION@@"
RAW_BASE="@@RAW_BASE@@"
REPO_URL="@@REPO_URL@@"

AGENT=claude
AGENT_NAME="Claude Code"
LAUNCHER_NAME=claude-sandbox
IMAGE_BASENAME=claude-sandbox
SRC_DIR_DEFAULT="$HOME/claude-sandbox"
VOLUME_BASENAMES="claude-config claude-local"
# Under Apptainer each of those is a directory, and there is one more: what
# every login shares, which Docker keeps inside the default login's volume
# and the launcher here keeps apart (see set_state_dirs in the launcher).
STORE_BASENAMES="claude-shared"
# What is run from a new Apptainer image before it replaces the old one.
SIF_SELFTEST="claude --version"

# @include lib/common.sh

# @embed assets/claude.Dockerfile AS ASSET_DOCKERFILE
# @embed assets/claude-sandbox AS ASSET_LAUNCHER
# @embed install/claude.def AS ASSET_DEF

print_next_steps() {
    say ""
    say "${C_BOLD}Next steps${C_RESET}"
    print_path_step
    if wants_docker; then
        say "  1. Log in once — the token persists in claude-config-$(sandbox_user):"
    else
        say "  1. Log in once — the token persists in $(apptainer_state_dir)/claude-config:"
    fi
    local cmd
    cmd=$(launch_cmd)
    say "       cd ~/some-project && $cmd"
    say "     On a headless server, open the printed URL in a browser anywhere,"
    say "     sign in, and paste the code back at the prompt."
    say ""
    say "  2. Accept the bypass-permissions dialog once, interactively:"
    say "       $cmd --dangerously-skip-permissions"
    say ""
    say "  3. Daily use, from any project directory:"
    say "       $cmd --dangerously-skip-permissions"
    say "       $cmd --sandbox-tmux --dangerously-skip-permissions   # survives SSH drops"
    say ""
    say "  claude-sandbox --sandbox-help    for the sandbox-specific flags"
    say "  $REPO_URL"
}

# In braces, so that no cut of this line is a command: a download that ends
# after `main` would run a plain install with the caller's arguments dropped,
# and `--uninstall` would be an install. A group that is not closed runs
# nothing.
{ main "$@"; }
