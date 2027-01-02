# Run sessions

## Keep working when you disconnect

Start the agent in *tmux*, and it carries on when your SSH connection drops or you
close your laptop. (Linux, macOS and WSL2. The computer it runs on must stay on.)

```{figure-svg} tmux
The same command starts the session and brings you back to it.
```

::::{tab-set}
:sync-group: agent

:::{tab-item} Claude Code
:sync: claude
```bash
claude-sandbox --sandbox-tmux --dangerously-skip-permissions
```
:::
:::{tab-item} Codex
:sync: codex
```bash
codex-sandbox --sandbox-tmux
```
:::
::::

| To | Do |
| --- | --- |
| Leave it running | press `Ctrl-b`, then `d` |
| Come back | the same command, in the same directory |
| Start it without going in | `--sandbox-tmux-detached` |
| End it | `/exit` in the agent |

Each directory has its own session, and so does each
[login](logins.md). If the agent ends with an error, the window waits for Enter, so
you can read what it said.

:::{dropdown} Names, settings and tokens in tmux
- From anywhere, a phone's SSH client too: `tmux ls` shows the sessions, named after the
  agent and the project, and `tmux attach -t NAME` opens one. A second login adds
  `@<profile>` to the name, and Apptainer adds `+apptainer`. Where two projects have
  folders of one name, the second's session has a short code at the end of its name.
- A project you reach through a link is the same project: you get its one session, named
  after the real folder.
- A session has the options and `SANDBOX_*` variables of the command that started it,
  and none left over from an earlier one. Going back to a running session changes
  nothing about it.
- With `--sandbox-git`, it gets the token in the shell you start from, never one that
  the tmux server was started with. The token is handed over in a file only you can
  read, which is removed as it is read. For that reason `respawn-pane` cannot start
  such a session again.
- From inside tmux, `--sandbox-tmux` runs the agent right there.
:::

## Several at once

Run as many sessions as you like, in different projects or in one. Two agents editing
the *same files* will get in each other's way; give each its own clone. In
the project:

```bash
git clone "$(git remote get-url origin)" ../second-copy
```

Then start the second agent in `../second-copy`.

(A `git worktree` beside the project does not do here: git in it needs the first
checkout, which is outside the sandbox.)

## In scripts

The agents' non-interactive modes work, in a pipe, a cron job or a CI job too:

```bash
claude-sandbox -p "Summarise the open TODOs" > todos.txt
codex-sandbox exec "Run the tests and fix what fails"
```

## Steer it from your phone

Claude Code's Remote Control cannot be combined with
`--dangerously-skip-permissions`
([claude-code#31908](https://github.com/anthropics/claude-code/issues/31908)). Choose
for each session: autonomous, and look in through tmux; or start without that option,
type `/remote-control`, and approve steps from the app.
