# LLM Sandbox

**Let your coding agent work on its own. Keep it inside one project.**

LLM Sandbox runs [Claude Code](https://code.claude.com/docs) and [OpenAI Codex](https://github.com/openai/codex) in a container that holds the project you open and nothing else of yours. The agent stops asking permission at every step, and your other files stay out of its reach.

![Your computer with the sandbox in it: the agent can read and change this project and reach the internet; your home directory, SSH keys and other projects are locked away from it](docs/figures/hero.svg)

### 📖 [Read the documentation](https://llm-sandbox.readthedocs.io/)

- **No more "May I?"** The agent runs commands, tests and installs without stopping to ask.
- **A wall instead of a promise.** The rest of your files are not in the container at all.
- **Docker or Apptainer.** Use Docker on your own machine, or Apptainer on a cluster that does not allow Docker. The commands are the same.
- **Log in once.** You stay logged in across sessions and updates.

## Install

**With Docker**, on Linux, macOS or inside WSL2. Install either agent, or both:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh  | bash
```

**With Apptainer**, on Linux:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --runtime apptainer
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh  | bash -s -- --runtime apptainer
export SANDBOX_RUNTIME=apptainer                            # for this terminal
echo 'export SANDBOX_RUNTIME=apptainer' >> ~/.bashrc        # and for new ones
```

**On Windows without WSL**, with Docker Desktop, in PowerShell 7.3 or later:

```powershell
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1 | iex
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.ps1  | iex
```

If something is missing, the installer stops and says what to type. More in [Install](https://llm-sandbox.readthedocs.io/en/latest/get-started/install.html).

## Start

In a terminal, `cd` to your project. **Claude Code:** log in once, and leave with `/exit`. Then let it work.

```bash
claude-sandbox
```

```bash
claude-sandbox --dangerously-skip-permissions
```

**Codex:** log in once. Then let it work.

```bash
codex-sandbox login --device-auth
```

```bash
codex-sandbox
```

Something wrong? `claude-sandbox --sandbox-doctor` or `codex-sandbox --sandbox-doctor` checks everything and says what it finds.

> [!IMPORTANT]
> The agent can change anything in the directory you start it in, and it can reach the internet. Start it in a project and never in your home directory, open projects you trust, and commit your work first. See [what is and is not protected](https://llm-sandbox.readthedocs.io/en/latest/understand/security.html).

## What else it can do

| | |
| --- | --- |
| [Keep working when you disconnect](https://llm-sandbox.readthedocs.io/en/latest/tasks/sessions.html) | `--sandbox-tmux` |
| [Push to GitHub and open pull requests](https://llm-sandbox.readthedocs.io/en/latest/tasks/git.html) | `--sandbox-git` |
| [Read a dataset, write results elsewhere](https://llm-sandbox.readthedocs.io/en/latest/tasks/files.html) | `--sandbox-ro`, `--sandbox-rw` |
| [Use a second account](https://llm-sandbox.readthedocs.io/en/latest/tasks/logins.html) | `--sandbox-profile` |
| [Use an NVIDIA GPU](https://llm-sandbox.readthedocs.io/en/latest/tasks/gpus.html) | on by default |
| [Run containers inside a session](https://llm-sandbox.readthedocs.io/en/latest/tasks/containers.html) | `--sandbox-apptainer`, `--sandbox-docker` |
| [Update](https://llm-sandbox.readthedocs.io/en/latest/tasks/update.html) | `--sandbox-upgrade` |

## Working on it

`install/` is generated: edit `src/` and rebuild.

```bash
tools/fetch-tools.sh --with-pwsh   # shellcheck, bats and pwsh into ./.bin (no root)
tools/build.sh                     # src/ -> install/
tools/test.sh                      # build, lint, unit and integration (and e2e when docker is up)
```

[CLAUDE.md](CLAUDE.md) has the rules to know before changing anything, [docs/README.md](docs/README.md) how to build the documentation, and [MANUAL.md](MANUAL.md) how to set all of this up by hand, without the installers.
