# Windows Setup

How to set up the Claude Code and Codex CLI Docker sandboxes on a Windows machine.

The good news up front: because both agents run **inside Linux containers**, Windows only has to play host — you never install Claude Code or Codex natively on Windows at all. What this page covers is the Windows-specific plumbing: getting WSL2 and Docker, choosing where your files live, and which of the two installers to run.

There are two routes. **Route A (WSL2) is strongly recommended**: you get a real Linux environment, the shell installers, and tmux. Route B (native PowerShell) exists if you can't or won't work inside WSL, at the cost of no tmux and slower file access.

Either way, the installer checks your prerequisites before it changes anything. If WSL2 is missing, or on WSL1, or Docker Desktop isn't installed, isn't running, isn't exposed to your distro, or is in Windows-container mode, or (Route B) PowerShell is older than 7.3, it stops and tells you exactly which of those it is and what to type next.

---

## Route A: WSL2 (recommended)

WSL2 (Windows Subsystem for Linux) runs a genuine Linux distribution inside Windows. Docker, bash, tmux and the shell installers all work exactly as they do on a Linux server.

### 1. Install WSL2

Open **PowerShell as Administrator** and run:

```powershell
wsl --install
```

This installs WSL2 with Ubuntu by default. Reboot when prompted, then open "Ubuntu" from the Start menu; on first launch it asks you to create a Linux username and password. If you installed WSL long ago, make sure you're on WSL2, not WSL1: `wsl -l -v` should show `VERSION 2` (upgrade with `wsl --set-version <distro> 2`).

### 2. Install Docker

Two options:

- **Docker Desktop for Windows** (easiest): install from docker.com, and in *Settings → Resources → WSL integration*, enable integration for your Ubuntu distro. The `docker` command then works inside your WSL terminal. Note Docker Desktop requires a paid subscription for larger companies (250+ employees or $10M+ revenue) — check your organization's licensing.
- **Docker Engine inside WSL2** (no Docker Desktop, no licensing question): install Docker's Linux packages directly in Ubuntu following the standard [Docker Engine install docs](https://docs.docker.com/engine/install/ubuntu/) for Ubuntu. Recent WSL2 supports systemd (enable via `/etc/wsl.conf` with `[boot]\nsystemd=true` if needed), so the service management works normally. Add yourself to the `docker` group: `sudo usermod -aG docker $USER`, then close and reopen the terminal.

Verify from your Ubuntu terminal:

```bash
docker run --rm hello-world
```

If you skip this step, the installer will detect it and print these same options — including the WSL-integration toggle, which is the single most common cause of "docker: command not found" inside WSL.

### 3. Keep your projects in the Linux filesystem

This is the single most important Windows-specific tip. WSL2 can see your Windows drives at `/mnt/c/...`, and it's tempting to keep projects there — **don't**. Cross-filesystem access is dramatically slower (git operations and builds can be 5–20× slower), and bind-mounting `/mnt/c` paths into containers compounds it, along with occasional file-permission and file-watching oddities.

Instead, keep repos in your WSL home directory:

```bash
cd ~
git clone <your-project>
```

You can still open these files from Windows apps: VS Code's WSL integration does this natively, and Explorer can browse to `\\wsl$\Ubuntu\home\<you>\`.

### 4. Install the sandboxes

From your Ubuntu terminal — you're on Linux now, so these are the ordinary shell installers:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh  | bash
```

Then follow [the main README](README.md) for first-run login and daily use. tmux works (`claude-sandbox --sandbox-tmux`), device-code auth works (open the URL in your Windows browser — same machine, no "another device" needed), and per-user namespacing behaves as on any Linux host. One nuance: WSL is typically single-user, so the `$USER` suffixes are less load-bearing than on a shared server — harmless, and kept for consistency.

### WSL-specific gotchas

- **WSL shutdown.** WSL2 (and any tmux sessions and containers inside it) stops when Windows reboots, and WSL may auto-suspend when no terminal is open. For long-running agent sessions, keep a terminal window open; a laptop that sleeps will pause sessions regardless, same as native Linux.
- **GPUs.** An NVIDIA GPU passes through to the sandbox here with nothing installed inside WSL: the Windows NVIDIA driver exposes it to WSL2, and Docker Desktop's WSL 2 backend hands it to containers. Install the driver in Windows only, never a Linux NVIDIA driver inside the distribution. The launcher notices the driver (`/usr/lib/wsl/lib/libcuda.so.1`) and passes the GPU through by default; see [GPUs](README.md#gpus).
- **Apptainer.** `--sandbox-apptainer` works here as on Linux, and WSL2 needs no AppArmor setup: install with `--with-apptainer`, then launch with the flag. See [Apptainer inside the sandbox](README.md#apptainer-inside-the-sandbox).
- **The Apptainer runtime.** The sandbox can also run *under* Apptainer instead of Docker (a different thing from the flag above: see [Running under Apptainer instead of Docker](README.md#running-under-apptainer-instead-of-docker)). WSL2 is Linux, so it works here: install Apptainer in the distribution, add `--runtime apptainer` to the install command, and launch with `--sandbox-runtime=apptainer`. On a Windows machine there is seldom a reason to, since Docker is available; it is how to try the setup you will use on a cluster. A GPU is passed through under it too.
- **Line endings.** You no longer hand-create the launcher scripts, so the classic `/bin/bash^M: bad interpreter` problem is gone — the installer writes them with LF endings. It's still worth knowing if you edit them later from a Windows editor: fix with `sed -i 's/\r$//' ~/.local/bin/claude-sandbox`, or just re-run the installer.

---

## Route B: Native Windows (PowerShell, no WSL)

Workable, but you give up tmux. Docker Desktop is required, with its WSL2 *backend* — which it manages invisibly, so you still don't use WSL directly in this route. Containers, volumes and auth behave identically; only the launcher changes.

### 1. Install PowerShell 7 and Docker Desktop

The installers and the launchers need **PowerShell 7.3 or later** (`pwsh`). The Windows PowerShell 5.1 that comes with Windows is not enough: it, and PowerShell up to 7.2, split an argument at a quote inside it when they start a program, so a value read from a project's git settings could have become options of `docker run`. Both refuse to run there, and say how to get a current one:

```powershell
winget install --id Microsoft.PowerShell --source winget
```

Then open **PowerShell 7** from the Start menu (or type `pwsh`), and use it for everything below.

```powershell
winget install -e --id Docker.DockerDesktop
```

Or download from docker.com. Launch it once and let it finish starting, keep *Settings → General → Use the WSL 2 based engine* enabled, and stay in Linux-container mode (the default). Verify:

```powershell
docker run --rm hello-world
```

### 2. Install the sandboxes

```powershell
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1 | iex
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.ps1  | iex
```

Each installer writes `%USERPROFILE%\<agent>-sandbox\Dockerfile`, a launcher pair (`claude-sandbox.ps1` and a `claude-sandbox.cmd` shim) into `%USERPROFILE%\bin`, adds that directory to your user PATH, builds the image and creates the volumes. Open a new terminal afterwards so the PATH change takes effect.

In a PowerShell 7 window, `claude-sandbox` runs the `.ps1`. The `.cmd` shim is for `cmd.exe`: it starts `pwsh` with the launcher and never trips PowerShell's execution policy, and where there is no `pwsh` it says what to install. What you type after the name reaches the launcher as cmd.exe passed it on, a `--sandbox-ro=C:\data` or a `Bash(git:*)` included; the characters cmd.exe reads for itself (`&`, `|`, `<`, `>`, `^`, `%`) need its own quoting, as anywhere else there. Typed in a Windows PowerShell 5.1 window, the launcher tells you to use `pwsh` and starts nothing (or, on a machine whose policy forbids scripts there, Windows says that instead).

cmd.exe looks for a name you type in the current directory before it looks on `PATH`, and when you start a session the current directory is the project, which an earlier session could write to. A `claude-sandbox.bat` left in a project would run in place of the launcher, and the shim cannot change that: cmd.exe has made its choice before the shim starts. (What the shim itself starts, `pwsh`, it does look for on `PATH` alone.) A PowerShell 7 window never looks in the current directory, so start sessions from one if you can. To make cmd.exe stop as well, set the user variable `NoDefaultCurrentDirectoryInExePath` to `1` (`setx NoDefaultCurrentDirectoryInExePath 1`, then open a new window).

To pass options, note that a piped script can't take arguments; create a script block instead:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1))) -Check
```

### 3. Authenticate and use

```powershell
cd C:\code\some-project
claude-sandbox                                     # log in once
claude-sandbox --dangerously-skip-permissions      # accept the bypass dialog once

codex-sandbox login --device-auth                  # device code, approve at chatgpt.com
```

Daily use: `claude-sandbox --dangerously-skip-permissions` / `codex-sandbox` from a project directory. `claude-sandbox --sandbox-doctor` reports on the image, volumes and versions; `claude-sandbox --sandbox-upgrade` re-runs the installer. Options for the installer go after it, in PowerShell's spelling: `claude-sandbox --sandbox-upgrade -WithApptainer`, `-Force`, `-Check`. **Coming from v1.8.1 or earlier, upgrade once with nothing after `--sandbox-upgrade`**: those launchers handed the options over by position, so that the first one arrived as the directory to install into. This release's installer refuses that, says so, and installs nothing; once the launcher is this release's, options are passed by name. If another `claude-sandbox` is found on `PATH` before the one the installer writes (an older one, left where an earlier `-Prefix` put it), the installer and `-Check` say so: that one is what the name runs until it is removed.

A second account works here as it does everywhere else: `claude-sandbox --sandbox-profile work` (or `$env:SANDBOX_PROFILE = 'work'`) runs under a separate, persistent login, `--sandbox-list-profiles` shows them and `--sandbox-delete-profile NAME` removes one — see [Multiple logins](README.md#multiple-logins). Claude Code logins share their project memory, which needs Docker Desktop 4.29 or later (Docker Engine 26). The volume names are built the same way on both routes, so where your Windows and WSL account names are the same (and need no rewriting for docker, see below), a profile created from WSL and one created from PowerShell against the same Docker Desktop are one login.

### Native-route caveats

- **Bind-mount performance.** Mounting Windows directories (`C:\...`) into Linux containers goes through a filesystem translation layer and is noticeably slower than Linux-native mounts — the same tax as `/mnt/c` in WSL, because under the hood it *is* the same mechanism. Heavy npm/cargo workloads feel it. This is the main reason Route A is recommended.
- **`docker`, `git` and `gh` must be the programs themselves.** If one of them on your `PATH` is a batch file (a `docker.cmd` wrapper around another tool, say), the launchers refuse to start a session, and to run `--sandbox-doctor` or list or delete a login, and the installer refuses to install; each names the file. (`--sandbox-help` and `--sandbox-version` still answer, since they run none of the three. The installer's `-Check` reports the file and ends there, without running it, and `-Uninstall` goes on: nothing the installer hands a program comes from a project.) cmd.exe runs a batch file and takes its arguments apart by rules of its own, so a value read from a project's git settings could become a command on your machine. Put the real program ahead of the batch file on `PATH`; `(Get-Command docker).Source` shows which one is found.
- **Account names docker does not take.** The image and the volumes are named after your Windows account. Docker takes no capital letter in an image's name, so for `Bob` the image is `claude-sandbox-bob`, while the volumes keep the name as it is (`claude-config-Bob`). A name with a space or another character docker refuses in either gets dashes in their place and a few characters of a hash on the end, so that two accounts never share a login. `claude-sandbox --sandbox-doctor` shows the names in use.
- **File ownership.** Docker Desktop papers over Linux UID/GID for Windows-mounted paths, so the UID-matching that the Linux installers do doesn't apply here — the PowerShell installers deliberately don't pass `--build-arg UID/GID`, and files the agent creates appear owned by you on the Windows side. Named volumes are still real Linux filesystems, so Codex's `config.toml` seeding still normalises ownership to the image's agent user. (In Route A, the UID matching matters and the shell installer handles it.)
- **Your project's path inside the container.** The launcher mounts the project at the path it has on the host, so that each project keeps its own agent memory, session history and approvals rather than all of them sharing one identity. A Windows path is not a Linux path, so it is translated the way WSL translates it: `C:\Users\you\dev\thing` becomes `/mnt/c/Users/you/dev/thing`, and `\\server\share\thing` becomes `/mnt/unc/server/share/thing`. That deliberately matches Route A, so a folder on a Windows drive opened from PowerShell and from WSL is one project and not two. `SANDBOX_WORKDIR=/workspace` restores the old fixed mount if you need it. Paths given to `--sandbox-ro` and `--sandbox-rw` are translated the same way: `D:\data` is mounted at `/mnt/d/data`. A symbolic link or a junction given to either is followed first, wherever in the path it is: what is judged, mounted and named in the launch's first lines is the file or directory it leads to. One kind of link cannot be followed from Windows at all: the kind that `ln -s` makes inside a Linux container on a Windows drive, which is the kind a session can leave in a project. Docker would follow it, so a path that is one, or goes through one, is refused, and the message says to name what it points at. `--sandbox-rw` refuses `%USERPROFILE%\AppData`, whose Startup folder runs programs at login, along with every hidden entry directly in your profile.
- **No tmux.** There's no `--sandbox-tmux` on this route and no clean native detach/reattach equivalent. For detached long-running sessions, use Windows Terminal tabs left open, or run the sandbox under WSL after all.
- **No `--sandbox-docker`.** The launcher refuses it here rather than half-honouring it. Docker Desktop's daemon runs in its own Linux VM, which cannot resolve the `/mnt/c/...` paths this container uses, so a bind mount made by a container the agent started would silently be an *empty directory* instead of your project — a wrong answer rather than an error. Under Route A the daemon and the container agree on paths and the flag works normally, so this is one more reason to prefer WSL2. Setting `SANDBOX_DOCKER=1` in the environment is ignored here, and the launcher says so.
- **GPUs work.** Unlike `--sandbox-docker`, GPU passthrough does not depend on paths, so this route has it too. With a current NVIDIA driver in Windows and Docker Desktop on its WSL 2 backend (the Hyper-V backend cannot pass a GPU through), the launcher passes the GPU through by default, and `--sandbox-no-gpu` / `--sandbox-gpu` behave as described in [GPUs](README.md#gpus). It decides whether to check by looking for `nvidia-smi` on `PATH`, which the Windows driver installs.
- **Apptainer is there, but untried.** The PowerShell installer takes `-WithApptainer` and the launcher takes `--sandbox-apptainer`, with the same behaviour as [on Linux](README.md#apptainer-inside-the-sandbox). It has been tested under WSL2 (Route A), not against Docker Desktop from native Windows; if you need Apptainer, Route A is the known-good one.
- **No Apptainer runtime.** Apptainer does not run on native Windows, so on this route the only runtime is Docker. The PowerShell installer takes `-Runtime docker`, which is the same as leaving it out, stops at `-Runtime apptainer` or `-Runtime all` with a pointer here, and refuses a `-Runtime` with no name after it; the launcher accepts `--sandbox-runtime docker` and refuses `--sandbox-runtime apptainer`, and `SANDBOX_RUNTIME=apptainer` in the environment, without starting anything. `--sandbox-host-services`, which belongs to that runtime, is refused the same way. To use Apptainer on this machine, use Route A.
- **`--cap-drop`/`no-new-privileges`** work as on Linux — they apply to the Linux container, which lives in Docker Desktop's VM regardless of host OS.

---

## Which route, in one sentence

If you can use WSL2, use Route A — it's faster (native filesystem), keeps tmux, and is the same setup that runs on a Linux server; use Route B only when WSL is unavailable to you (e.g. organizational restrictions on enabling it).
