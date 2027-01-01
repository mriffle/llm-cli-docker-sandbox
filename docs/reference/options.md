# All options

Three kinds of option: what you add to a **launch**, what you add to an
**install**, and **environment variables** that set a launch option for good.

## Launch options

These go straight after `claude-sandbox` or `codex-sandbox`, **before anything
meant for the agent**. Everything from the first word the launcher does not know
is handed to the agent untouched.

```bash
claude-sandbox --sandbox-git --sandbox-ro ~/data --dangerously-skip-permissions
```

Here `--dangerously-skip-permissions` is for Claude Code, and all before it for the
sandbox.

### Engine

| Option | What it does |
| --- | --- |
| `--sandbox-runtime NAME` | Run under `docker` (the default) or `apptainer`. See [](../get-started/engines.md) |
| `--sandbox-host-services` | Apptainer only: let the session reach services on this machine's own addresses. See [the network](apptainer.md#the-network-is-a-proxy) |

### What the session can use

| Option | What it does |
| --- | --- |
| `--sandbox-git` | Forward a git credential, so the agent can push and use `gh`. See [](../tasks/git.md) |
| `--sandbox-ro PATH` | Also mount a host directory or file, read-only. Repeatable. See [](../tasks/files.md) |
| `--sandbox-rw PATH` | Also mount a host directory or file, writable. Repeatable. See [](../tasks/files.md) |
| `--sandbox-gpu` | Refuse to start without an NVIDIA GPU. See [](../tasks/gpus.md) |
| `--sandbox-no-gpu` | Leave the GPU out, and skip the check for one |
| `--sandbox-docker` | Mount the host's Docker socket. **This ends the sandbox's protection for that session.** See [](../tasks/containers.md) |
| `--sandbox-apptainer` | Let the agent run Apptainer containers inside the session. See [](../tasks/containers.md) |

### Accounts

| Option | What it does |
| --- | --- |
| `--sandbox-profile NAME` | Use the login called `NAME`. See [](../tasks/logins.md) |
| `--sandbox-list-profiles` | List the logins, and who each one is |
| `--sandbox-delete-profile NAME` | Delete a login. Asks first; `--yes` skips the question |

### Running and looking after it

| Option | What it does |
| --- | --- |
| `--sandbox-tmux` | Run in a tmux session for this project, or go back to the one that is running. See [](../tasks/sessions.md) |
| `--sandbox-tmux-detached` | The same, in the background |
| `--sandbox-doctor` | Report on the image, logins, GPU, versions and more. See [](troubleshooting.md) |
| `--sandbox-upgrade` | Run the installer again to update. Installer options can follow it |
| `--sandbox-version`, `--sandbox-help` | The version; this list |

`PATH` and `NAME` can also be joined on with `=`, as in `--sandbox-ro="$HOME/data"`. (`~` works only after
a space.)

## Environment variables

Put one in your shell profile to make a choice permanent. A launch option wins
over its variable.

| Variable | What it does |
| --- | --- |
| `SANDBOX_RUNTIME=apptainer` | Same as `--sandbox-runtime apptainer` |
| `SANDBOX_PROFILE=NAME` | Same as `--sandbox-profile NAME` |
| `SANDBOX_GIT=1` | Same as `--sandbox-git` |
| `SANDBOX_NO_GIT=1` | Pass no git name, email or credential at all |
| `SANDBOX_GPU=1`, `SANDBOX_NO_GPU=1` | Same as `--sandbox-gpu`, `--sandbox-no-gpu` |
| `SANDBOX_DOCKER=1` | Same as `--sandbox-docker` |
| `SANDBOX_APPTAINER=1` | Same as `--sandbox-apptainer` |
| `SANDBOX_APPARMOR_PROFILE=NAME` | With `--sandbox-apptainer`: the AppArmor profile to use, in place of `sandbox-userns` |
| `SANDBOX_HOST_SERVICES=1` | Same as `--sandbox-host-services` |
| `SANDBOX_WORKDIR=/workspace` | Mount the project at this fixed path. [Every project run this way shares one memory](../understand/how-it-works.md#your-project-keeps-its-own-path) |
| `SANDBOX_ALLOW_HOME=1` | Start in your home directory, or above it, all the same. **The agent gets everything in it**, SSH keys and logins included |
| `SANDBOX_NO_UPDATE_CHECK=1` | Never look for a newer sandbox |
| `SANDBOX_SESSION_DIR=DIR` | Apptainer: keep a session's temporary home and `/tmp` under this absolute path |
| `SANDBOX_APPTAINER_TMPDIR=DIR` | Apptainer, at install: a local directory with a few GB free to build the image in |

## Installer options

A script that is piped into `bash` takes its options after `bash -s --`:

```{agent-tabs} bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --check
```

Once the sandbox is installed, they can follow `--sandbox-upgrade`:

```{agent-tabs} bash
claude-sandbox --sandbox-upgrade --with-apptainer
```

| Linux, macOS, WSL2 | PowerShell | What it does |
| --- | --- | --- |
| `--runtime NAME` | `-Runtime` | Set up `docker` (the default), `apptainer`, or `all`. `-Runtime` takes `docker` only |
| `--check` | `-Check` | Report what is installed and whether it is current. Changes nothing |
| `--force` | `-Force` | Reinstall and rebuild, even when all looks current, from freshly fetched packages. Puts files you have changed back as shipped, and keeps your versions as `.bak` files |
| `--with-apptainer` | `-WithApptainer` | Put Apptainer *in* the image, for `--sandbox-apptainer`. Remembered |
| `--without-apptainer` | `-WithoutApptainer` | Take it out again |
| `--uninstall` | `-Uninstall` | Remove the launcher and the image. Keeps your logins |
| `--purge` | `-Purge` | With `--uninstall`: delete the logins and the memory too |
| `--prefix DIR` | `-Prefix` | Where the launcher goes. Remembered |
| `--src-dir DIR` | `-SrcDir` | Where the image definition goes. Remembered |
| `--no-build` | `-NoBuild` | Install the files, but build no image. Under Apptainer this also skips the check of your machine |
| `--no-path-edit` | `-NoPathEdit` | Leave your shell's startup files alone |
| | `-PrintPath` | Print the `PATH` command, to pipe into `iex` |
| `--yes` | `-Yes` | Answer yes to every question |
| `--quiet` | `-Quiet` | Print warnings and errors only |
| `--version`, `--help` | `-Version`, `-Help` | The version; this list |
| `--allow-root` | | Permit running as root. Not recommended |

A PowerShell script that is piped cannot take options either. Use this form:

```{agent-tabs} powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1))) -Check
```

:::{note}
`--prefix` and `--src-dir` are remembered: a later run, and `--sandbox-upgrade`,
go where the install went. If that directory has gone, or you can no longer
write to it, the run uses the default and says so.
:::
