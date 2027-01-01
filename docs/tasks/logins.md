# Use more than one account

One login is all most people need. If you have two, say one for work and one of your
own, give the second a name:

::::{tab-set}
:sync-group: agent

:::{tab-item} Claude Code
:sync: claude
```bash
claude-sandbox --sandbox-profile work --dangerously-skip-permissions
```
:::
:::{tab-item} Codex
:sync: codex
```bash
codex-sandbox --sandbox-profile work login --device-auth
codex-sandbox --sandbox-profile work
```
:::
::::

The first time, you log in; after that the name is enough. Without the option you are
in your usual login. Each launch under a name says so on its first line.

```{figure-svg} profiles
Two accounts, each with its own settings. What Claude Code knows about a project is shared.
```

## What is separate, what is shared

| | Claude Code | Codex |
| --- | --- | --- |
| Account, settings, plugins, MCP servers | separate | separate |
| Memory and session history of each project | **shared** | separate |
| The program itself | shared | shared |

So what Claude has learned about a repository is there whichever account you open it
with, and `--resume` lists the sessions of both.

:::{admonition} Profiles prevent mix-ups. They are not a wall
:class: warning

All Claude Code logins run the same copy of the program, which updates itself and so
can be written in every session. A session that has been turned against you could leave
something there for the next one, whatever its login. Do not keep an account that you
would not trust a session with beside one that you would.
:::

## Look after your logins

```{agent-tabs} bash
claude-sandbox --sandbox-list-profiles           # every login, and who it is
claude-sandbox --sandbox-delete-profile work     # asks first
```

Deleting a profile deletes that login and its settings. For Claude Code, project memory
stays. For Codex, which shares none, that login's memory and history go too.

## Good to know

- Names are lowercase letters, digits and `_`, up to 32 characters.
- `export SANDBOX_PROFILE=work` does the same as the option. It goes well with
  [direnv](https://direnv.net/), to choose the account by directory.
  `--sandbox-profile default` takes you back.
- With Docker, a Claude Code profile needs **Docker Engine 26 or later** (Docker
  Desktop 4.29).
- Codex has a `--profile` option of its own. That chooses a set of settings, not a
  login.

:::{dropdown} What exactly do Claude Code logins share?
The four directories in which Claude Code keeps things by project:

| Directory | What is in it |
| --- | --- |
| `projects/` | each project's memory, and its session history |
| `file-history/` | file checkpoints, so rewind works on a session resumed under another login |
| `plans/` | plan-mode plans |
| `paste-cache/` | large pastes that a session refers back to |

A profile's session is given these four from the default login and nothing else of it,
so one account's credentials are never inside another's session. (Under Docker they
are in the volume `claude-config-$USER`: deleting that volume deletes them for every
login.) Two sessions in one project at the same time see each other's new memory only
after a restart.

Kept by login: MCP servers added for your user, whether you trust a project, and prompt
history. What a repository carries itself (`CLAUDE.md`, `.claude/`, `.mcp.json`) is of
course the same for all.
:::
