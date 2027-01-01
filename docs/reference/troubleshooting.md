# Troubleshooting

Start here. It changes nothing:

```{agent-tabs} bash
claude-sandbox --sandbox-doctor
```

It reports on the engine, the image, your logins, the GPU and more, and says what to do
about what it finds. Add the options you start with (before `--sandbox-doctor`), and it
checks those too.

## Installing

| What you see | What to do |
| --- | --- |
| `claude-sandbox: command not found` | Open a new terminal, or paste `export PATH="$HOME/.local/bin:$PATH"` |
| Docker is not installed, not running, or refuses you | Follow the commands the installer prints. They differ in the three cases |
| `docker: command not found` in WSL | Docker Desktop: *Settings → Resources → WSL integration*, and switch on your distribution |
| You may not use Docker on this machine | [Use Apptainer](../get-started/engines.md) |
| Docker cannot use your account name | A name with a capital letter or an `@` in it, say. [Use Apptainer](../get-started/engines.md) on Linux, and [tell us](https://github.com/mriffle/llm-cli-docker-sandbox/issues) |
| Apptainer is refused | The installer says why. The common causes are in [](apptainer.md#requirements) |
| An upgrade changed nothing | `--sandbox-doctor` shows which file runs. An older copy may come first on your `PATH`; the installer names it |

## Starting

| What you see | What to do |
| --- | --- |
| It wants Docker, and you installed for Apptainer | `export SANDBOX_RUNTIME=apptainer`, or add `--sandbox-runtime=apptainer` |
| You are asked to log in again | Another engine or another [profile](../tasks/logins.md) has its own logins. Check `SANDBOX_RUNTIME` and `SANDBOX_PROFILE` |
| The agent does not know an option beginning with `--sandbox-` | Put the sandbox's options first, before the agent's |
| A Claude profile will not start | It needs Docker Engine 26 or later |
| This is your home directory, or contains it | Go to a project first: the agent gets everything below the place you start in |
| The project is at `/workspace` | You started in a system directory. Start in a project |

## In a session

| What happens | Why, and what to do |
| --- | --- |
| The agent cannot push | Start with [`--sandbox-git`](../tasks/git.md), and use an `https://` remote |
| The agent cannot change any file | `--sandbox-doctor` says `ROOTLESS`: the sandbox does not work with rootless Docker. Use an ordinary Docker, or [Apptainer](../get-started/engines.md) |
| A file outside the project "does not exist" | It is not in the sandbox. [Share it](../tasks/files.md) |
| `apt-get` or `sudo` fails | There is no root. [Install into the project](../tasks/tools.md) |
| A tool installed yesterday is gone | It was in the session's home directory. Install it into the project |
| "owned by UID …", "unable to open database file" | The image was made for another user ID. Run the installer again: it repairs this, and keeps your login |
| There is no GPU | [](../tasks/gpus.md), and `--sandbox-doctor` for the reason |
| Under Apptainer, a download over `http://` fails, or a database on this machine cannot be reached | The [network is a proxy](apptainer.md#the-network-is-a-proxy) |
| Under Apptainer, "permission denied" for a program you just installed | `/tmp` is mounted `noexec`. Set `SANDBOX_SESSION_DIR` to a directory on another local disk |

## Ask for help

Open an [issue](https://github.com/mriffle/llm-cli-docker-sandbox/issues) with what you
typed, what you saw, and what `--sandbox-doctor` printed. It shows your user name, paths
and git email, and no tokens: take out what you would rather keep to yourself.
