# Update

```{agent-tabs} bash
claude-sandbox --sandbox-upgrade
```

That runs the installer again. It changes only what is out of date, and **you stay
logged in**. The install command itself does the same.

| What | When it is updated |
| --- | --- |
| Claude Code | by itself, inside the sandbox |
| Codex | at the next start after a release |
| The sandbox | when you run the command above. The launcher tells you, at most once a day, when there is a newer one |
| The system in the image (Linux, Python, Node.js, ...) | when you run the command above and it was fetched more than 30 days ago. This takes a few minutes |

To see what you have and how old it is, without changing anything:

```{agent-tabs} bash
claude-sandbox --sandbox-doctor
```

## Good to know

- **With Apptainer**, `--sandbox-upgrade` updates the engine you start with, so have
  `SANDBOX_RUNTIME=apptainer` set or put `--sandbox-runtime=apptainer` before it. The
  plain install command means Docker; add `--runtime apptainer` to it.
- **Files you changed** are saved as `<file>.bak.<timestamp>` before they are replaced.
  A Codex `config.toml` that you changed is left alone, except with `--force`, which
  saves yours in the same way.
- **Windows PowerShell, from v1.8.1 or earlier:** upgrade once with nothing after
  `--sandbox-upgrade`.
- **To stop the daily check**, set `SANDBOX_NO_UPDATE_CHECK=1`. It never holds up a
  launch, and says nothing when you are offline.
