---
sd_hide_title: true
myst:
  html_meta:
    description: Run Claude Code and Codex in a container that holds one project and nothing else of yours, with Docker or Apptainer.
---

# LLM Sandbox

<p class="hero-title">Let your coding agent work on its own.<br>Keep it inside one project.</p>

<p class="hero-lead">LLM Sandbox runs <strong>Claude Code</strong> and <strong>Codex</strong> in a container that holds the project you open and nothing else of yours. The agent stops asking permission at every step, and your other files stay out of its reach.</p>

::::{div} hero-buttons
```{button-ref} get-started/install
:ref-type: doc
:color: primary

Get started
```
```{button-ref} understand/how-it-works
:ref-type: doc
:color: primary
:outline:

How it works
```
::::

```{figure-svg} hero
The agent can read and change the project you opened. The rest of your files are not there for it to see.
```

## Why use it?

::::{grid} 1 1 3 3
:gutter: 3
:class-container: reasons

:::{grid-item-card} No more "May I?"
A coding agent is most useful when it can run commands, tests and installs without
stopping to ask. The sandbox makes that a reasonable thing to allow.
:::

:::{grid-item-card} A wall instead of a promise
You could ask an agent to stay in one directory and hope. Here the rest of your
files are not in the container at all.
:::

:::{grid-item-card} Nothing new to learn
Go to a project and type `claude-sandbox` or `codex-sandbox`. You log in once, and
the agent works on your real files.
:::
::::

## Docker or Apptainer: you choose the engine

```{figure-svg} engines
The commands, the agents and the sandbox are the same with either.
```

**Docker** is the usual choice on a laptop, a workstation or your own server.
**Apptainer** needs no root and no daemon, so it is there on many clusters and
shared servers that do not allow Docker. [Which one is for me?](get-started/engines.md)

## Quick start

Choose your agent. You can install both.

::::::{tab-set}
:sync-group: agent
:class: choice

:::::{tab-item} Claude Code
:sync: claude

```{rubric} 1. Install
:class: step
```

::::{tab-set}
:sync-group: engine

:::{tab-item} With Docker
:sync: docker

On Linux, macOS or WSL2:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
```
:::

:::{tab-item} With Apptainer
:sync: apptainer

On Linux or WSL2:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --runtime apptainer
```

Then make Apptainer the engine for this terminal and for new ones:

```bash
export SANDBOX_RUNTIME=apptainer
echo 'export SANDBOX_RUNTIME=apptainer' >> ~/.bashrc
```

(If a new terminal asks for Docker all the same, see [Install](get-started/install.md).)
:::
::::

If the installer prints a line that begins with `export PATH=`, paste it into your terminal.

```{rubric} 2. Open a project and log in, once
:class: step
```

In a terminal, `cd` to your project. Then:

```bash
claude-sandbox
```

```{rubric} 3. Let it work
:class: step
```

Leave with `/exit`, and start it again so that it no longer asks at every step:

```bash
claude-sandbox --dangerously-skip-permissions
```
:::::

:::::{tab-item} Codex
:sync: codex

```{rubric} 1. Install
:class: step
```

::::{tab-set}
:sync-group: engine

:::{tab-item} With Docker
:sync: docker

On Linux, macOS or WSL2:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh | bash
```
:::

:::{tab-item} With Apptainer
:sync: apptainer

On Linux or WSL2:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh | bash -s -- --runtime apptainer
```

Then make Apptainer the engine for this terminal and for new ones:

```bash
export SANDBOX_RUNTIME=apptainer
echo 'export SANDBOX_RUNTIME=apptainer' >> ~/.bashrc
```

(If a new terminal asks for Docker all the same, see [Install](get-started/install.md).)
:::
::::

If the installer prints a line that begins with `export PATH=`, paste it into your terminal.

```{rubric} 2. Open a project and log in, once
:class: step
```

In a terminal, `cd` to your project. Then:

```bash
codex-sandbox login --device-auth
```

```{rubric} 3. Let it work
:class: step
```

```bash
codex-sandbox
```
:::::
::::::

On Windows without WSL? [Install in PowerShell](get-started/install.md). Want each step
explained? [Your first session](get-started/first-session.md).

:::{admonition} What the sandbox does not do
:class: warning

The agent can change anything in the directory you start it in, and it can reach the
internet. Start it in a project and never in your home directory, open projects you
trust, and commit your work first.
[What is and is not protected](understand/security.md)
:::

## What would you like to do?

::::{grid} 1 2 3 3
:gutter: 3
:class-container: tasks

:::{grid-item-card} Keep it running
:link: tasks/sessions
:link-type: doc
Close your laptop; the agent carries on.
:::

:::{grid-item-card} Push to GitHub
:link: tasks/git
:link-type: doc
Commits, pull requests and CI logs.
:::

:::{grid-item-card} Share more files
:link: tasks/files
:link-type: doc
A dataset to read, a folder for results.
:::

:::{grid-item-card} Use two accounts
:link: tasks/logins
:link-type: doc
Work and personal, one memory a project.
:::

:::{grid-item-card} Use a GPU
:link: tasks/gpus
:link-type: doc
Passed through when there is one.
:::

:::{grid-item-card} Run containers
:link: tasks/containers
:link-type: doc
Docker or Apptainer, inside a session.
:::
::::

```{toctree}
:hidden:
:caption: Get started

get-started/engines
get-started/install
get-started/first-session
```

```{toctree}
:hidden:
:caption: Everyday tasks

tasks/sessions
tasks/git
tasks/files
tasks/logins
tasks/tools
tasks/gpus
tasks/containers
tasks/update
tasks/uninstall
```

```{toctree}
:hidden:
:caption: Understand it

understand/how-it-works
Security <understand/security>
```

```{toctree}
:hidden:
:caption: Reference

reference/troubleshooting
reference/options
reference/storage
reference/git
reference/apptainer
reference/windows
```
