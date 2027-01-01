# Uninstall

Choose how much goes:

| | `--uninstall` | `--uninstall --purge` |
| --- | --- | --- |
| Launcher and image | removed | removed |
| Your logins, settings and plugins | **kept** | deleted |
| Project memory and session history | **kept** | deleted |
| Your projects | kept | kept |

## On Linux, macOS or WSL2

Remove the sandbox, and **keep** your logins:

```{agent-tabs} bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --uninstall
```

Remove it, and **delete** your logins and memory too:

```{agent-tabs} bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --uninstall --purge
```

## In Windows PowerShell

Keep your logins:

```{agent-tabs} powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1))) -Uninstall
```

Delete them too:

```{agent-tabs} powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1))) -Uninstall -Purge
```

Logins are listed, and you are asked, before any is deleted. On Linux and WSL2 the command
covers Docker and Apptainer both. In PowerShell it covers Docker, the only engine there.

## Good to know

- **You can purge later.** After a plain `--uninstall`, the second command still finds
  the logins that are left.
- **Docker must be running for a purge** while the sandbox is installed for Docker, since
  that is where its logins are. If it cannot be reached, nothing is removed and you are
  told. (Once it is uninstalled, a purge without Docker still lists the logins under
  Apptainer, and deletes them if you say yes.)
- **Windows and WSL can share one Docker.** With the same user name on both sides, they
  share their logins, and a purge on one side deletes the other's.
- **A login that is a link** to a directory elsewhere, under Apptainer, is deleted along
  with that directory, and the list names both. A link that cannot be followed from
  this machine is left, and so is one to a directory that another login uses.

## Remove a login by hand

For a [second account](logins.md), use `--sandbox-delete-profile`: it leaves the rest
alone. What follows is for what an uninstall left behind. First see what there is:

```bash
docker volume ls -q | grep -E "^(claude|codex)-(config|local|profile-[a-z0-9_]+)-$USER\$"   # logins under Docker
ls -l ~/.local/share/agent-sandbox/apptainer/                                               # logins under Apptainer
```

Then remove the login, its settings and its project memory. Under Docker:

::::{tab-set}
:sync-group: agent

:::{tab-item} Claude Code
:sync: claude
```bash
docker volume rm claude-config-$USER claude-local-$USER
```
:::
:::{tab-item} Codex
:sync: codex
```bash
docker volume rm codex-config-$USER
```
:::
::::

Under Apptainer:

::::{tab-set}
:sync-group: agent

:::{tab-item} Claude Code
:sync: claude
```bash
cd ~/.local/share/agent-sandbox/apptainer && rm -rf claude-config claude-shared claude-local
```
:::
:::{tab-item} Codex
:sync: codex
```bash
cd ~/.local/share/agent-sandbox/apptainer && rm -rf codex-config
```
:::
::::

Where a login under Apptainer is a link (`ls -l` shows where it leads), `rm -rf` of the
name removes only the link. Remove the directory it leads to as well.
