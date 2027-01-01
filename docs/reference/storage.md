# Where everything is kept

Nothing outside the places on this page is touched.

## What the installer adds

::::{tab-set}
:sync-group: engine

:::{tab-item} Docker
:sync: docker

```text
~/.local/bin/claude-sandbox               the launcher
~/.local/bin/codex-sandbox                the launcher
~/claude-sandbox/Dockerfile               what the image is built from
~/codex-sandbox/Dockerfile                what the image is built from
~/codex-sandbox/config.toml               first settings for the default login
~/.local/share/agent-sandbox/*.manifest   what was installed
```

The image and the logins are in Docker's own storage.
:::

:::{tab-item} Apptainer
:sync: apptainer

```text
~/.local/bin/claude-sandbox               the launcher
~/.local/bin/codex-sandbox                the launcher
~/claude-sandbox/claude.def               what the image is built from
~/codex-sandbox/codex.def                 what the image is built from
~/.local/share/agent-sandbox/*.manifest   what was installed

~/.local/share/agent-sandbox/apptainer/
    claude.sif, codex.sif                 the images, each with a .labels file beside it
    seccomp-*.json                        the system-call filter a session runs under
    codex-bin/                            Codex itself, one directory a release
    claude-config/, codex-config/, ...    the logins (see below)
```

Building also fills a download cache, `~/.cache/agent-sandbox/apptainer`.
`--uninstall --purge` removes it; a plain `--uninstall` leaves it.
:::

:::{tab-item} Windows
:sync: windows

```text
%USERPROFILE%\bin\                        the launchers, a .ps1 and a .cmd each
%USERPROFILE%\claude-sandbox\Dockerfile   what the image is built from
%USERPROFILE%\codex-sandbox\Dockerfile    what the image is built from
%LOCALAPPDATA%\agent-sandbox\             what was installed
```
:::
::::

Besides these there are:

- **Your shell's startup file.** One guarded two-line block, only when
  `~/.local/bin` is not on your `PATH` already. It goes into your login shell's
  file too when that one would not read the first.
- **`~/.cache/agent-sandbox`**: two small files. One remembers when a newer
  release was last looked for; the other is a filter handed to Docker.
- **`/tmp`** while an image is being built, and the log of a build that failed.
- **Under Apptainer**, a session's own temporary files
  (`agent-sandbox-<uid>` under `$TMPDIR` or `/tmp`), and an empty `~/.apptainer`
  that Apptainer makes for itself.

## What persists, under Docker

Each row is a *volume*: storage that Docker keeps outside any container.

| In the session | Kept in | Holds |
| --- | --- | --- |
| your project's own path | your project directory | your files |
| `~/.claude` | volume `claude-config-$USER` | login, settings, plugins, memory, session history |
| `~/.claude` with `--sandbox-profile NAME` | volume `claude-profile-NAME-$USER` | that login, its settings and plugins |
| `projects`, `file-history`, `plans`, `paste-cache` in it | `claude-config-$USER`, always | project memory and history, shared by every Claude login |
| `~/.local` | volume `claude-local-$USER` | Claude Code itself, which updates itself |
| `~/.codex` | volume `codex-config-$USER` | login, `config.toml`, session database |
| `~/.codex` with `--sandbox-profile NAME` | volume `codex-profile-NAME-$USER` | the same, for that login |
| each `--sandbox-rw` path | that path on your computer | your files |
| everything else | the container | **thrown away when the session ends** |

A git credential is never written to a volume. It exists in the session's
environment and goes when the session does.

## What persists, under Apptainer

The same things, in directories instead of volumes. They are under
`~/.local/share/agent-sandbox/apptainer/` (or `$XDG_DATA_HOME`), and readable by
you alone.

| In the session | Kept in | Holds |
| --- | --- | --- |
| your project's own path | your project directory | your files |
| `~/.claude` | `claude-config/` | login, settings, plugins |
| `~/.claude` with `--sandbox-profile NAME` | `claude-profile-NAME/` | that login, its settings and plugins |
| `projects`, `file-history`, `plans`, `paste-cache` in it | `claude-shared/` | project memory and history, shared by every Claude login |
| `~/.local` | `claude-local/` | Claude Code itself, which updates itself |
| `~/.codex` | `codex-config/`, or `codex-profile-NAME/` | login, `config.toml`, session database |
| `/opt/agent-sandbox/codex` | the current release in `codex-bin/`, read-only | Codex itself |
| the rest of the home directory, and `/tmp` | `$TMPDIR/agent-sandbox-<uid>/`, or under `/tmp` where `TMPDIR` is not set | **thrown away when the session ends** |

:::{note}
**The two engines keep separate logins and memory.** A login made under Docker is
not seen under Apptainer, nor the other way round.
:::

### When your home directory has a quota

A login directory may be a link to a directory elsewhere, on scratch space for
example. Keep that directory out of any project: a session is refused a project
or a mounted path that contains it. While the storage it is on is not mounted,
launches are refused, and `--sandbox-doctor` says where the link leads.

## Look for yourself

```bash
docker volume ls -q | grep -E "^(claude|codex)-(config|local|profile-[a-z0-9_]+)-$USER\$"   # logins under Docker
ls -l ~/.local/share/agent-sandbox/apptainer/                                               # logins under Apptainer
```

The first line lists your volumes alone, on a Docker that other accounts use too.
To delete what you find, see [](../tasks/uninstall.md#remove-a-login-by-hand).
