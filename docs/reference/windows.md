# Windows in depth

The agents run in a Linux container, so you never install Claude Code or Codex on Windows
itself. There are two ways to run the sandbox.

```{figure-svg} windows-routes
If you can use WSL2, do.
```

| | Route A: WSL2 | Route B: PowerShell 7 |
| --- | --- | --- |
| Speed of file access | full | slower |
| [tmux](../tasks/sessions.md) | yes | no |
| Engine | Docker or Apptainer | Docker |
| [`--sandbox-docker`](../tasks/containers.md) | yes | refused |
| GPU, git, second accounts, shared files | yes | yes |

Either way, the installer checks what you have before it changes anything, and says what
is missing and how to get it.

## Route A: WSL2 (recommended)

WSL2 is a real Linux inside Windows.

**1. Install WSL2.** In PowerShell, as administrator:

```powershell
wsl --install
```

Restart, open *Ubuntu* from the Start menu, and choose a user name and password. If you
have had WSL for a long time, `wsl -l -v` should say `VERSION 2`; if it does not,
`wsl --set-version <name> 2`.

**2. Install Docker.** One of:

- **Docker Desktop** (easiest). Install it from docker.com, and switch on your
  distribution in *Settings → Resources → WSL integration*. Larger companies need a paid
  subscription.
- **Docker Engine inside WSL2**, as on any Ubuntu:
  [Docker's instructions](https://docs.docker.com/engine/install/ubuntu/). Then
  `sudo usermod -aG docker $USER`, and open a new terminal.

Try it with `docker run --rm hello-world`.

**3. Keep your projects in Linux**, in your home directory there and not under
`/mnt/c/`. This is the most important tip on this page: across the border, git and builds
can be 5 to 20 times slower.

```bash
cd ~
git clone https://github.com/you/your-project.git
```

VS Code opens them with its WSL extension, and Explorer at `\\wsl$\Ubuntu\home\<you>\`.

**4. Install the sandbox**, in the Ubuntu terminal. You are on Linux now:
[](../get-started/install.md), first tab.

:::{dropdown} Good to know in WSL2
- **WSL stops when Windows restarts**, and may pause when no terminal is open. Keep one
  open for a long session.
- **GPU:** install the NVIDIA driver in Windows only, never in the distribution.
- **Apptainer** works as an engine (install with `--runtime apptainer`) and inside a
  session, and needs no AppArmor set up.
- **If you edit the launcher in a Windows editor** and get
  `bad interpreter: /bin/bash^M`, run the installer again.
:::

## Route B: PowerShell, without WSL

**1. Install PowerShell 7.3 or later, and Docker Desktop.** The PowerShell 5.1 that comes
with Windows does not pass arguments to programs safely, and is refused.

```powershell
winget install --id Microsoft.PowerShell --source winget
winget install -e --id Docker.DockerDesktop
```

Start Docker Desktop once and let it finish. Leave *Use the WSL 2 based engine* on, and
stay with Linux containers.

**2. Install the sandbox**, in a **PowerShell 7** window (`pwsh`):

```{agent-tabs} powershell
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1 | iex
```

Then open a new window.

**3. Use it**, as on [any other system](../get-started/first-session.md). `cd` to your
project, and then:

::::{tab-set}
:sync-group: agent

:::{tab-item} Claude Code
:sync: claude
```powershell
claude-sandbox                                     # log in once
claude-sandbox --dangerously-skip-permissions
```
:::
:::{tab-item} Codex
:sync: codex
```powershell
codex-sandbox login --device-auth                  # log in once
codex-sandbox
```
:::
::::

### Options for the installer

They have PowerShell's spelling, and can follow `--sandbox-upgrade`:

```{agent-tabs} powershell
claude-sandbox --sandbox-upgrade -WithApptainer
```

Without an installed launcher, use this form:

```{agent-tabs} powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1))) -Check
```

**From v1.8.1 or earlier, upgrade once with nothing after `--sandbox-upgrade`.** Those
launchers took the first option for the directory to install into. The installer refuses
that, and says so.

### What to know about this route

**Start sessions from PowerShell 7, not cmd.exe.** cmd.exe runs a program in the current
directory before one on your `PATH`, and the current directory is the project, where an
earlier session could have left a `claude-sandbox.bat`. To switch that off:
`setx NoDefaultCurrentDirectoryInExePath 1`, and open a new window.

**Paths are translated** as WSL does it: `C:\Users\you\thing` is `/mnt/c/Users/you/thing`
in the session, `D:\data` is `/mnt/d/data`, and `\\server\share\thing` is
`/mnt/unc/server/share/thing`. So a folder is one project, with one memory, from both
routes.

**A second account** works as on the [task page](../tasks/logins.md):
`--sandbox-profile work`, or `$env:SANDBOX_PROFILE = 'work'`. Logins are shared with WSL
when both use the same Docker Desktop and your user name is the same in both.

**Sharing files** works as on the [task page](../tasks/files.md). `--sandbox-rw` refuses
`%USERPROFILE%\AppData` and hidden entries in your profile. A link is followed first. A
link that was made with `ln -s` inside a Linux container cannot be followed from Windows,
and is refused: name what it points at.

:::{dropdown} `docker`, `git` and `gh` must be real programs
If one of them on your `PATH` is a batch file (a `docker.cmd` that wraps something else),
the launcher and the installer refuse, and name it. cmd.exe takes a batch file's arguments
apart by its own rules, so a value from a project's git settings could become a command on
your computer. Put the real program first; `(Get-Command docker).Source` shows which one
is found.
:::

:::{dropdown} `--sandbox-docker` is refused here
Docker Desktop runs in a Linux machine of its own, which does not know the `/mnt/c/…`
paths of this route. A container that the agent started would have an empty directory in
place of your project. `SANDBOX_DOCKER=1` is ignored, and the launcher says so.
:::

:::{dropdown} Apptainer on this route
Apptainer does not run on Windows itself, so the engine is Docker. `-Runtime apptainer`,
`--sandbox-runtime apptainer` and `SANDBOX_RUNTIME=apptainer` are refused, and point here;
`-Runtime docker` is the same as leaving it out. `--sandbox-host-services` belongs to that
engine and is refused too. Use Route A.

Running Apptainer *inside* a session (`-WithApptainer`, then `--sandbox-apptainer`) is
there, but has been tried under WSL2 only.
:::

:::{dropdown} Account names that Docker does not take
Images and logins are named after your Windows account. A capital letter is made small in
the image's name (`claude-sandbox-bob` for `Bob`). A name with a space gets dashes and a
few characters of a hash, so that no two accounts share a login. `--sandbox-doctor` shows
the names.
:::

:::{dropdown} What the installer writes
`claude-sandbox.ps1` and a `claude-sandbox.cmd` into `%USERPROFILE%\bin`, which it adds to
your user `PATH`; the `Dockerfile` into `%USERPROFILE%\claude-sandbox`; and a record of it
under `%LOCALAPPDATA%\agent-sandbox`. The `.cmd` is for cmd.exe, and starts `pwsh`.
:::
