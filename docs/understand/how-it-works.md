# How it works

When you type `claude-sandbox`, a small script (the *launcher*) starts a container with
your project in it, and starts the agent there. A container is a closed-off space with
its own files, made here by Docker or by Apptainer. The agent takes it for a whole
computer. It is not yours.

## What is in there

| In the sandbox | Not in the sandbox |
| --- | --- |
| The directory you started in, with all that is in it | The rest of your home directory |
| The agent, and its own login | Your SSH keys, passwords and browser |
| Python, Node.js, Rust, C, `git`, `gh` and a few more tools | Your other projects |
| Your git name and email | Your git token, unless you pass `--sandbox-git` |
| The internet | Your other running programs |
| An NVIDIA GPU, if there is one | Docker, unless you pass `--sandbox-docker` |

The agent is an ordinary user in there, not an administrator, and cannot become one. On
your files it has the permissions that you have.

Each option that starts with `--sandbox-` adds or removes one thing from this list.

## What stays and what goes

```{figure-svg} what-persists
A session leaves no mess behind, and you need not log in again.
```

- **Your project** is not a copy. Changes are on your disk at once.
- **Logins, settings, plugins and what the agent remembers** are kept by the sandbox,
  apart from any such files that you have on your computer.
- **Claude Code itself** is kept too, since it updates itself.
- **The rest is thrown away**: what was installed into the session's home directory,
  temporary files, caches.

The full list is in [](../reference/storage.md).

## Your project keeps its own path

A project at `/home/you/dev/thing` is at `/home/you/dev/thing` in the sandbox too. This
is more than tidy. Both agents tell projects apart by their path, so each one has its
own memory, its own session history, and its own approvals. It also means that a path
the agent prints is one you can open.

On Windows, `C:\Users\you\dev\thing` becomes `/mnt/c/Users/you/dev/thing`, as WSL has it.

:::{dropdown} When the path cannot be kept, or must not be
A few places cannot have the same path inside: `/`, the system directories, and
`/home/agent`, which is the sandbox's own home. Started there, the project is at
`/workspace`, and the launcher says so.

Scripts that count on a fixed path can have one: `SANDBOX_WORKDIR=/workspace`. All
projects started that way are *one* project to the agent, with one memory.

Before v1.1.0 that was how it always worked. What the agents recorded then is still
there, under `projects/-workspace`, and cannot be taken apart by project.
:::

## Many people on one computer

Everybody has their own image, and their own logins, named after their account. The image
is built for your user ID, so that the files an agent writes are yours.

With an ordinary shared Docker, that prevents accidents and not intent: whoever may use
Docker can open anybody's storage in it. If you do not trust the others with that, use
[rootless Docker](https://docs.docker.com/engine/security/rootless/) or
[Apptainer](../get-started/engines.md).

## By hand

Everything here can be built without the installer, step by step:
[MANUAL.md](https://github.com/mriffle/llm-cli-docker-sandbox/blob/main/MANUAL.md).
