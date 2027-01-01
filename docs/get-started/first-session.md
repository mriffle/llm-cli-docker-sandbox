# Your first session

:::{admonition} Before you start
:class: warning

- **Start in the project.** The agent gets the whole directory you start in, hidden files
  included. In your home directory the sandbox will not start.
- **Open a project you trust.** Text in a repository can mislead an agent.
- **Commit your work.** The agent can change and delete anything in the project.
- **The internet is open.** What the agent can read, it could send somewhere.

[What is and is not protected](../understand/security.md)
:::

:::{admonition} Using Apptainer?
:class: note

The commands below are the same once `export SANDBOX_RUNTIME=apptainer` is in your
shell's startup file. Without it, add `--sandbox-runtime=apptainer` right after
`claude-sandbox` or `codex-sandbox` each time.
:::

::::{tab-set}
:sync-group: agent

:::{tab-item} Claude Code
:sync: claude

**1. Log in.** In a terminal, `cd` to your project and start the sandbox. Open the address
it prints in any browser, on any computer, and paste the code back.

```bash
claude-sandbox
```

**2. Quit** with `/exit`, and **start it again in full autonomy.** Claude Code asks
you, once, whether you accept that.

```bash
claude-sandbox --dangerously-skip-permissions
```

That option tells Claude Code to stop asking. On your bare computer it would be risky, as
its name says. In the sandbox there is much less to put at risk.
:::

:::{tab-item} Codex
:sync: codex

**1. Log in.** In a terminal, `cd` to your project. This shows a code to approve at
chatgpt.com, from any browser.

```bash
codex-sandbox login --device-auth
```

**2. Start it.** It needs no option: the sandbox sets Codex up for full autonomy.

```bash
codex-sandbox
```
:::
::::

That is all. Ask it to do something, look at the files in your editor as they change,
and leave with `/exit`. You stay logged in for the next time, in every project.

## From here on

`cd` to any project, and:

```{agent-tabs} bash
claude-sandbox --dangerously-skip-permissions
```

What you type after the command goes to the agent as it is:
`claude-sandbox --resume`, `codex-sandbox resume`, and so on. The
[sandbox's own options](../reference/options.md) all begin with `--sandbox-` and
come first.

**Something not right?** This checks everything and says what it finds:

```{agent-tabs} bash
claude-sandbox --sandbox-doctor
```

Next: [keep it running when you disconnect](../tasks/sessions.md), or let it
[push to GitHub](../tasks/git.md).
