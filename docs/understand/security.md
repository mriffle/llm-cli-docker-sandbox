# Security: what is protected, and what is not

The sandbox puts a wall round the agent. It does not make the agent trustworthy. What is
inside the wall is the agent's to use.

::::{grid} 1 1 2 2
:gutter: 3

:::{grid-item-card} Protected
:class-card: card-good
- Everything outside the directory you start in: the rest of your home directory, your
  other projects
- SSH keys, cloud credentials, passwords
- Other programs, and the system itself
- Your Docker, and everything it can reach
:::

:::{grid-item-card} Not protected
:class-card: card-care
- **The directory you start in**, hidden files included. The agent can change or delete all
  of it
- **The agent's own login**, which it has to be able to read
- **Whatever you add**: files you share, a git token
- **What leaves over the internet.** There is no filter
:::
::::

The second list matters because an agent can be *misled*: a web page, an issue or a file
in a repository can hold instructions meant for it. Assume that such a session does the
worst it can with what it has.

## Five habits

1. **Start in the project itself**, not in a directory above many projects: whatever is
   below the place you start in is the agent's. (In your home directory, or above it, the
   sandbox refuses to start.)
2. **Open only projects you trust**, and commit before you start.
3. **Share data, not secrets.** Read-only files can still be sent away.
4. **Add an option when a task needs it**, not for good.
5. **Use narrow tokens**: [fine-grained](https://github.com/settings/personal-access-tokens),
   for the repositories at hand, and easy to revoke.

## What each option opens

```{figure-svg} option-scale
Most options let in one thing more. `--sandbox-docker` takes the wall down.
```

| Option | The agent can also | The wall |
| --- | --- | --- |
| none | | holds |
| `--sandbox-ro` | read those files, and send them away | holds |
| `--sandbox-rw` | change those files | holds, if nothing in them is run by your computer |
| `--sandbox-git` | do on that host all that the token allows | holds |
| a GPU (on by default) | use the GPU and its driver | holds; keep the driver up to date |
| `--sandbox-apptainer` | reach more of the system's kernel | holds, with more to attack |
| `--sandbox-docker` | start any container, with any of your files in it | **is gone for that session** |

## If you need more

The internet is open by default. To keep an agent to a list of sites, adapt the firewall
in Anthropic's [reference dev container](https://github.com/anthropics/claude-code/tree/main/.devcontainer),
and be ready to look after the list of package registries that your projects use.

---

## The details

For those who decide whether to allow this on a machine, and how the protections are
built.

### The container

Under **Docker** the session runs as a user with your user ID, with all capabilities
dropped and `no-new-privileges` set, under Docker's default system-call filter. No
privileged option is used, and no socket is mounted.

Under **Apptainer** there is no daemon and no root anywhere. The session runs as you, with
no capabilities and no way to gain any, in an image it cannot write, under Docker's own
default filter. It sees nothing of your environment or of the machine's other processes.
It has no network but [the proxy](../reference/apptainer.md#the-network-is-a-proxy), which
keeps the machine's own services out of reach.

### A git token

- It is looked up on your computer and passed in the session's environment: never on a
  command line, where `ps` would show it, and never in a volume.
- It is offered only to the host that the project's `origin` names, over https. The agent can change
  that name, so look at `git remote -v` before you use `--sandbox-git` in a directory
  where an earlier session has worked.
- Only *your* credential helpers are asked, never one that the repository configures, since
  a session could have put it there.

The rules for hosts and accounts are in [](../reference/git.md).

### What `--sandbox-docker` opens

It gives the agent nothing that you did not have: using Docker without `sudo` is as good
as being root. But it hands that to a session that can be misled. A container that the
agent starts has none of the sandbox's restrictions. Mounting the socket read-only would
not help, since that limits the file and not what can be asked of Docker.

### What `--sandbox-apptainer` opens

A container may normally not create user namespaces, mount inside them, or open
`/dev/fuse`, and Docker hides parts of `/proc` from it. Apptainer needs all four, and the
option allows exactly those:

- The system-call filter is replaced by a copy that also permits the namespace and mount
  calls. All else that Docker blocks stays blocked.
- `/dev/fuse` is added.
- Docker no longer hides parts of `/proc` and `/sys`. The agent is not root, so the
  dangerous files there stay closed to it. It can read a few others, such as
  `/proc/interrupts` and the names, not the contents, of your keyring's entries.
- Where AppArmor is in force, the session runs under a profile that permits user
  namespaces. On Ubuntu 23.10 and later you load that one yourself.

The dropped capabilities and `no-new-privileges` stay. The price is that more of the
kernel can be reached, and that is where ways out of containers have been found.

With this option under the *Apptainer* engine, a session can also mount the control group
it shares with the terminal you started it from, and could end what runs there: the
terminal's own processes, other panes of a tmux started there, or the editor it is in.

### A GPU

The session gets the device, and the driver's libraries read-only. The driver is a large
piece of the kernel whose faults are fixed in updates. `SANDBOX_NO_GPU=1` leaves the GPU
out for good.

### What differs under Apptainer

- **Logins are files in your home directory**, which only you can read. A project or a
  shared path that would take them in is refused.
- **The session's terminal is made by the launcher**, so that a session can neither read
  what you type at yours afterwards nor put words into it. The filter refuses the two
  requests that do the latter, which Docker's allows.
- **`clone3` is refused by another route.** Docker answers "not implemented" to that one
  system call, which Apptainer cannot, so three rules together do what one does there. You
  may notice it with `strace --seccomp-bpf`, which fails.
- **The hostname and `/sys` are the machine's own**, `/sys` read-only. A session can read
  the host paths of its image and its mounts, and can reach neither.
- **`/proc` is not masked.** Docker hides a few files of it; here a session can read those
  that your account can.
- **Codex keeps a database**, which is only as reliable as the locking of the filesystem
  your home is on. GPFS was measured to work; NFS and Lustre were not measured.

### The installer

`curl … | bash` deserves the same care as any program you download. The script is
readable, and at a fixed address: [read it first](../get-started/install.md) if you like.
It only defines things until its last line, so a download that is cut short does nothing,
and it refuses to run as root.
