# Share more files

The agent sees the project you start it in. To give it more, name it.

```{figure-svg} share-files
You add folders one by one. Your whole home directory cannot be shared.
```

## Files to read

A dataset, documentation, another repository to look things up in:

```{agent-tabs} bash
claude-sandbox --sandbox-ro ~/data/genome --dangerously-skip-permissions
```

## Files to write

A place for results, or a second repository to work on:

```{agent-tabs} bash
claude-sandbox --sandbox-rw /data/results --sandbox-ro /data/raw --dangerously-skip-permissions
```

Use either as often as you need, for a directory or a single file. Each one is at **the
same path inside as outside**, and the launcher lists them as it starts.

:::{admonition} Read-only is not secret
:class: warning

The agent can reach the internet, so what it can read it could send away. Do not share
`~/.ssh`, credentials or anything else you would not paste into a chat.
:::

## What is refused

| | `--sandbox-ro` | `--sandbox-rw` |
| --- | --- | --- |
| Your home directory, or anything above it | refused | refused |
| System directories (`/etc`, `/usr`, `/tmp`, …) | refused | refused |
| Something that does not exist | refused | refused |
| Hidden files and folders in your home (`~/.bashrc`, `~/.ssh`, `~/.config`, …), `~/Library`, `~/AppData` | allowed, but see above | refused |
| The same path with both options | refused | refused |

Hidden files are refused for writing because your computer runs some of them when you
log in. A change there would get out of the sandbox.

## Useful combinations

- **Protect part of a project:** `--sandbox-ro fixtures` keeps that directory
  read-only while the rest stays writable.
- **Read-only inside writable:** `--sandbox-rw /data --sandbox-ro /data/raw`.
- **The repositories next to this one:** `--sandbox-ro ..` lets the agent read all of
  them, with any `.env` file they hold. The launcher warns you.

:::{dropdown} Limits of these options
- They give the agent nothing that your own account could not do.
- The launcher cannot know everything your computer runs. A dotfiles repository, a
  directory on your `PATH` or another repository's `.git/hooks` look like ordinary
  directories. Share as writable only what you would let the agent change unwatched.
- `--sandbox-docker` goes round both: a container that the agent starts can mount the
  same path writable.
- With `--sandbox-apptainer`, a read-only directory *inside* a writable one keeps its
  contents, but the agent could rename or replace the directory. Where that matters,
  share a path that is outside anything writable.
- Links are followed first: what counts is where a path leads.
:::
