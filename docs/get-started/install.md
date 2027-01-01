# Install

Choose your engine, then your agent. To have both agents, run both commands.

::::{tab-set}
:sync-group: engine
:class: choice

:::{tab-item} Docker
:sync: docker

**On Linux, macOS, or inside WSL2 on Windows.** You need Docker, and nothing else.

```{agent-tabs} bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
```

If Docker is missing, is not running, or is not open to your account, the installer
stops and prints the exact commands for your system.
:::

:::{tab-item} Apptainer
:sync: apptainer

**On Linux, where Docker is not allowed.** You need Apptainer 1.2 or later. On a
cluster, load it first if it is a module: `module load apptainer`.

```{agent-tabs} bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --runtime apptainer
```

Then make Apptainer the engine for this terminal and for new ones:

```bash
export SANDBOX_RUNTIME=apptainer
echo 'export SANDBOX_RUNTIME=apptainer' >> ~/.bashrc
```

Without this, a start that does not say `--sandbox-runtime=apptainer` means Docker. If
`echo $SANDBOX_RUNTIME` prints nothing the next time you log in over SSH, run the second
line again with `~/.bash_profile` or `~/.profile`, whichever you have, in place of
`~/.bashrc`.
:::

:::{tab-item} Windows PowerShell
:sync: windows

**On Windows without WSL.** You need Docker Desktop and **PowerShell 7.3 or later**
(`pwsh`). The PowerShell that comes with Windows is too old.

```powershell
winget install --id Microsoft.PowerShell --source winget
```

In a PowerShell 7 window:

```{agent-tabs} powershell
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1 | iex
```

Open a new window afterwards.

**If you can use WSL2, we recommend it instead**: it is faster and does more. Inside
WSL2 you are on Linux, so use the first tab. [Windows, step by step](../reference/windows.md)
:::
::::

Not sure which tab? See [](engines.md).

## If the command is not found

The installer puts `claude-sandbox` and `codex-sandbox` in `~/.local/bin`. If that
was not on your `PATH`, new terminals will have it. For the terminal you are in, the
installer prints this line to paste:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

:::::{dropdown} Do both in one go
Wrap the install in `eval`. All messages go to the screen, and the one line that
`eval` gets is that `export`, only when you need it.

::::{tab-set}
:sync-group: engine
:class: choice

:::{tab-item} Docker
:sync: docker
```{agent-tabs} bash
eval "$(curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash)"
```
:::
:::{tab-item} Apptainer
:sync: apptainer
```{agent-tabs} bash
eval "$(curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --runtime apptainer)"
```
:::
::::
:::::

:::::{dropdown} Read the script before you run it
A good habit with any `curl … | bash`:

::::{tab-set}
:sync-group: engine
:class: choice

:::{tab-item} Docker
:sync: docker
```{agent-tabs} bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh -o claude-install.sh
less claude-install.sh
bash claude-install.sh
```
:::
:::{tab-item} Apptainer
:sync: apptainer
```{agent-tabs} bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh -o claude-install.sh
less claude-install.sh
bash claude-install.sh --runtime apptainer
```
:::
::::

The script does nothing until its last line, so a download that is cut short
installs nothing. It refuses to run as root.
:::::

Next: [](first-session.md).
