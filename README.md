# Sandboxed Coding Agents on Shared Servers

Docker-based sandbox environments for running **Claude Code** and **OpenAI Codex CLI** in full-autonomy mode on shared Linux servers — installed by one command per agent.

The problem this solves: you want to run a coding agent with permission prompts disabled (`--dangerously-skip-permissions` / `--yolo`), but you don't trust the agent to respect instructions like "don't touch files outside this directory." Instead of trusting the agent, these setups make the boundary physical: the agent runs in a container where **the only host path it can see is the project directory you launched it from**, plus small named volumes for credentials and state.

Design principles:

- **Docker is the sandbox.** No reliance on agent self-restraint or agent-internal sandboxing.
- **Log in once.** Auth tokens persist in per-user named volumes across sessions, rebuilds and upgrades.
- **Minimal images.** The image is a sandbox skeleton plus everyday toolchains (C, Python, Rust) and the GitHub CLI. Anything else a project needs gets installed into that project's own directory (`./.jdk`, `./.bin`, `./.venv`) — resist adding it to the image.
- **Per-user everything.** Image, volume and container names are namespaced by `$USER`, and the image is built with your UID, so multiple users on a shared rootful Docker daemon don't collide.

## Install

**Linux, macOS, or inside WSL2:**

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh  | bash
```

**Windows (native, no WSL) — in PowerShell 7.3 or later:**

```powershell
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1 | iex
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.ps1  | iex
```

That is `pwsh`, not the Windows PowerShell 5.1 that comes with Windows, which
the installer and the launchers refuse. `winget install --id Microsoft.PowerShell --source winget`
installs it; see [WINDOWS.md](WINDOWS.md).

The installer puts the launcher in `~/.local/bin`, and no script can change
the `PATH` of the shell that ran it. If that directory wasn't already on your
`PATH`, wrap the command in `eval` and it will be:

```bash
eval "$(curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash)"
```

Everything an install prints goes to stderr, so the only thing `eval` ever
sees is the one `export PATH=...` line — and only when it is needed. (`--check`
and `--version`, which install nothing, print their answer on stdout.) Run it
without `eval` and the installer prints that line for you to paste instead.

Install either agent, or both — they share nothing but the `PATH` entry. See [WINDOWS.md](WINDOWS.md) for which Windows route to pick (WSL2 is recommended, and uses the bash installers above).

**Docker is the only prerequisite** (on native Windows, PowerShell 7.3 as well), and you don't have to work out how to get it: if it's missing or unreachable, the installer stops and prints the exact commands for your system — `apt-get`/`dnf`/`pacman` with the docker-group step on Linux, `brew install --cask docker` (or colima, or OrbStack) on macOS, `winget install Docker.DockerDesktop` on Windows, and the Docker Desktop WSL-integration toggle inside WSL. It also tells apart "not installed", "daemon not running" and "you're not in the docker group", because the fix differs.

**Not allowed to run Docker?** On a cluster or a shared server that offers [Apptainer](https://apptainer.org/) instead, add `--runtime apptainer` to the install command and `--sandbox-runtime=apptainer` to each launch — see [Running under Apptainer instead of Docker](#running-under-apptainer-instead-of-docker). It is never chosen for you: an install or a launch that names no runtime means Docker.

### First run

```bash
cd ~/some-project
claude-sandbox                                     # log in once (token persists)
claude-sandbox --dangerously-skip-permissions      # accept the bypass dialog once

codex-sandbox login --device-auth                  # device code, approve at chatgpt.com
```

If the installer had to add `~/.local/bin` to your `PATH`, it says so and
prints the one line that fixes the terminal you are in:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

New terminals pick it up from your shell's rc file. For bash that means
`~/.bashrc`, plus `~/.bash_profile` (or `~/.bash_login`, or `~/.profile`) unless
that file sources `~/.bashrc`, and a new `~/.profile` where none of the three
exists — otherwise a login shell, which is what a new
Terminal window on macOS and every ssh session gives you, would never read it.
The line the installer writes re-checks `$PATH` at shell start, so it is
harmless in both files and never stacks a second copy.

## Daily use

```bash
cd ~/some-project
claude-sandbox --dangerously-skip-permissions
codex-sandbox                     # no flag needed; autonomy comes from Codex's config
```

**In tmux, for sessions that survive an SSH disconnect** (Linux/macOS):

```bash
claude-sandbox --sandbox-tmux --dangerously-skip-permissions
```

This starts (or re-attaches to) a tmux session named for the current project and drops you straight into it. Detach with `Ctrl-b d`; re-attach later — including from a phone SSH client — with the same command, or `tmux attach -t claude-<project>` (under the [Apptainer runtime](#running-under-apptainer-instead-of-docker) the name ends in `+apptainer`). Quitting the agent normally (`/exit`, `Ctrl-d`) ends the session; if the agent exits with an error the pane waits for Enter so the output isn't lost. `--sandbox-tmux-detached` starts it in the background without attaching. Two different directories that share a basename get separate sessions rather than one hijacking the other's, and running it from inside tmux runs directly instead of nesting.

The session is set up by this command, flags and `SANDBOX_*` variables alike, and by nothing else. tmux itself would give the session whatever environment its server was started with, perhaps by an earlier launch in another project; the launcher overrides that, so `--sandbox-docker` or `SANDBOX_GIT=1` on one launch never carries over to the next. Re-attaching to a session that is already running changes nothing about it.

With `--sandbox-git`, that goes for a token in `GH_TOKEN` or `GITHUB_TOKEN` too (and `GH_ENTERPRISE_TOKEN` or `GITHUB_ENTERPRISE_TOKEN`, which `gh` reads for a GitHub Enterprise host): the session gets the one in the shell you start from, and never the one the tmux server was started with. With none in your shell, `gh` and your git credential helper are asked, as outside tmux. A token is not something to write into a command line, where `ps` shows it, so it is handed over in a file that only you can read, in `$XDG_RUNTIME_DIR` where you have one, else in `$TMPDIR` or `/tmp` (one where another user could put a file in its place is passed over); the session's launch reads it and removes it before anything else. It is handed over once: tmux's `respawn-pane` cannot start such a session again, and says so.

Everything else you pass is handed to the agent untouched. The launcher recognises a few flags of its own, **only in first position**:

| Flag | What it does |
| --- | --- |
| `--sandbox-git` | also forward a git credential, so the agent can push and use `gh` — see [Git](#git) |
| `--sandbox-docker` | also mount the host Docker socket, so the agent can use Docker — see [Docker](#docker-inside-the-sandbox) |
| `--sandbox-gpu` / `--sandbox-no-gpu` | require an NVIDIA GPU / leave it out; by default one is passed through when available — see [GPUs](#gpus) |
| `--sandbox-apptainer` | let the agent run Apptainer containers inside the session — see [Apptainer](#apptainer-inside-the-sandbox) |
| `--sandbox-ro PATH` | also mount a host directory or file read-only; repeatable — see [Sharing read-only data](#sharing-read-only-data) |
| `--sandbox-rw PATH` | also mount a host directory or file read-write; repeatable — see [Sharing writable directories](#sharing-writable-directories) |
| `--sandbox-profile NAME` | run under a second login instead of the default one — see [Multiple logins](#multiple-logins) |
| `--sandbox-runtime NAME` | run under `docker` (the default) or `apptainer` — see [Running under Apptainer](#running-under-apptainer-instead-of-docker) |
| `--sandbox-host-services` | under Apptainer only: let the session reach services on this machine's own addresses — see [the network](#the-network-is-a-proxy) |
| `--sandbox-list-profiles` / `--sandbox-delete-profile NAME` | list the logins and who each is, or delete one |
| `--sandbox-tmux` / `--sandbox-tmux-detached` | run inside a tmux session for this project |
| `--sandbox-doctor` | report on image, volumes, UIDs, versions — start here when something's wrong |
| `--sandbox-upgrade` | re-run the installer to update |
| `--sandbox-version` / `--sandbox-help` | version, and the list above |

## Git

**Your name and email are passed in automatically**, so the agent can commit.
Without them `git commit` fails outright inside the container ("Author identity
unknown"), and an autonomous agent works around that by inventing an identity —
either one that vanishes at session exit, or one it writes into your real
`.git/config` through the bind mount. The launcher reads the *effective*
`user.name` / `user.email` from the directory you launch in, so a repo-local
override is respected. No secret is involved and nothing is mounted.

**Pushing, and `gh`, need `--sandbox-git`**, which is opt-in per session:

```bash
claude-sandbox --sandbox-git --dangerously-skip-permissions
```

That resolves a credential on the *host* — from `$GH_TOKEN`, else `gh auth
token`, else your own git credential helper — and passes it in as environment.
Because the host does the lookup, it works the same whether your credentials
live in macOS Keychain, Windows Credential Manager, libsecret, or a plain file;
the container never learns which.

**`gh` is logged in by the same flag.** The GitHub CLI is in both images. When
the credential is for `github.com`, the session also gets the token as
`GH_TOKEN`, which is where `gh` looks, so the agent can open pull requests,
read issues and fetch CI logs. You do not need `gh` on the host. Without the
flag it is there and logged in to nothing. Two things to know before using it:

- **It makes everything the token allows easy, merging a pull request
  included.** `gh` adds no permission: the token is in the session either way.
  The token's own permissions are the limit, so give it few: a fine-grained
  token for the repositories concerned. A token that was only ever used to push
  may in turn be refused what `gh` asks for.
- **Other tools read `GH_TOKEN` too.** A project's release script that
  publishes when it finds one will find one.

For a GitHub Enterprise host the agent can push, and `gh` is not logged in. In
a session started in a clone from that host it can still be used, by naming the
host and handing over the token the session has:

```bash
GH_HOST=github.example.com GH_ENTERPRISE_TOKEN="$SANDBOX_GIT_TOKEN" gh pr list
```

(On a `*.ghe.com` host the second variable is `GH_TOKEN`.) Do not copy that into
a session started above several repositories: `SANDBOX_GIT_TOKEN` is there the
token of the first host the launcher names, `SANDBOX_GIT_TOKEN_2` the second's,
and the wrong one would hand your `github.com` token to the other server.

`gh`'s usage reports to GitHub are switched off in the image.

Two limits worth knowing:

- **HTTPS remotes only.** An `ssh://` or `git@host:path` remote never consults a
  credential helper, so there is nothing to forward. The launcher says so rather
  than failing later. (An `http://` origin is read for its host, and what is
  forwarded is still that host's `https` credential, offered to `https` URLs
  alone.)
- **Scoped to the origin's host, not to the repo.** The credential is installed
  as `credential.https://<host>.helper`, so it is never offered to any other
  host — but within that host, whatever the token can reach, the agent can
  reach. Use a fine-grained token.

**More than one account on a host.** Git has two ways of saying which account
a project uses, and the launcher asks your helper as git would: a name in the
remote's URL (`https://work@github.com/org/repo.git`), and failing that
`credential.https://github.com.username`, in the repository's configuration or
your own. The session gets that account's token. With neither, a helper that
holds two accounts answers with whichever it has first. (A token in `$GH_TOKEN`
or from `gh` is used before either is looked at, whichever account it is.)

**Launching above several repositories.** A directory that holds a few clones
side by side is not a repository itself, so it has no remote to take a host
from. There `--sandbox-git` reads the `origin` of each repository directly
below and forwards one credential per host, so the agent can push from any of
them:

```text
$ cd ~/work            # ~/work/api, ~/work/web, ~/work/infra are clones
$ claude-sandbox --sandbox-git --dangerously-skip-permissions
sandbox: --sandbox-git: forwarding a credential for github.com, the remote of a repository below this directory
```

Each host it names gets its own helper and its own token, and a host with
nothing stored is reported and skipped. It looks one level down and no further,
and only when the launch directory has no `origin` of its own: inside a
repository, that repository's remote is the whole answer, whatever is checked
out underneath it.

`--sandbox-doctor` reports what would be passed (never the credential itself),
and `SANDBOX_NO_GIT=1` turns the whole thing off: no identity and no credential,
`--sandbox-git` or not. Run with it set, `--sandbox-doctor` says that git is
switched off, in place of the identity and the credential.

## Multiple logins

One login per agent is the default, and for most people the only one. When you
have two accounts (a work subscription and a personal one, or a subscription
and an API key), name a profile:

```bash
claude-sandbox --sandbox-profile work --dangerously-skip-permissions
codex-sandbox --sandbox-profile work login --device-auth
```

The first launch under a new name says so and starts logged out: sign in once,
and that login is kept for every later launch under the same name. Leave the
flag off and you are in the default login, exactly as before.

A profile is its own config volume, so it has its own account, settings,
plugins and MCP servers, and none of that is copied from another login. The
Claude Code binary is common to all of them; it holds no account. That makes
profiles a guard against mistakes (the wrong account in the wrong repository)
and not a wall between sessions: the binary's directory is writable in every
session, since Claude Code updates itself there, so a session that has been
turned against you can leave something there for the next session, under
whichever login, to run. Do not keep an account you would not trust a session
with beside one you would.

- **Names** are lowercase letters, digits and `_`, at most 32 characters.
  `default` means the login with no name.
- **`SANDBOX_PROFILE=work`** in the environment does the same as the flag, so
  an alias or a tool like direnv can pick the profile for you. The flag wins,
  and `--sandbox-profile default` overrides an exported variable.
- **Every launch under a profile names it** on the first line, because the
  mistake worth catching is a work repository opened under the wrong account.
- **`--sandbox-tmux`** gives each profile its own session in a directory,
  named `claude-<project>@<profile>`.

**Seeing and removing them:**

```bash
claude-sandbox --sandbox-list-profiles           # every login, and who it is logged in as
claude-sandbox --sandbox-delete-profile work     # asks first; add --yes to skip the question
```

The list asks the agent itself about each login (`claude auth status`,
`codex login status`) and passes its answer on. Deleting a profile deletes
that login and the settings made under it, and nothing else; the default login
is not a profile and is only removed by the installer's `--uninstall --purge`.

### What Claude Code logins share

A directory has one memory, whichever login opens it. Claude Code logins share
the four directories in which it records things per project:

| Directory | What is in it |
| --- | --- |
| `projects/` | each project's memory, and its session history |
| `file-history/` | file checkpoints, so rewind works on a session resumed under another login |
| `plans/` | plan-mode plans |
| `paste-cache/` | large pastes that a session refers back to |

So what Claude has learned about a repository is there under every account,
and `--resume` lists that repository's sessions whoever started them. (Claude
Code asks before continuing a conversation under a different account.) Two
sessions in one project can update the same memory without seeing each other's
changes until they restart, exactly as two sessions under one login already
can.

These live in the **default login's volume**, `claude-config-$USER`, and a
profile's session mounts those four directories out of it and nothing else, so
one account's credentials are never inside another's session. (Under the
Apptainer runtime they are in a directory of their own beside the logins,
`claude-shared/`, and every session is given the four out of it: see
[What persists where](#what-persists-where).) Two things follow:

- Deleting a profile never touches memory or history. Deleting
  `claude-config-$USER` deletes them for every login.
- Mounting one directory of a volume needs **Docker Engine 26 or later**. On
  an older one a Claude profile refuses to start and says why; the default
  login is unaffected.

Everything a project keeps in its own repository (`CLAUDE.md`, `.claude/`,
`.mcp.json`) was always common to every login. What stays per login, because
Claude Code stores it with the account: user-scope MCP servers, the trust
prompt for a project, and prompt history.

**Codex logins share nothing.** Codex's memory is tied to its session database
and cannot be mounted separately, so a Codex profile is a wholly separate
login. Codex's own `--profile` is something else again: it selects a set of
configuration, not a login, and works inside whichever sandbox profile you are
in.

## Docker inside the sandbox

Some projects *are* Docker: the tests bring up a compose stack, the build
produces an image. `--sandbox-docker` mounts the host's Docker socket into the
session so the agent can do that work:

```bash
claude-sandbox --sandbox-docker --dangerously-skip-permissions
```

It is opt-in per launch, and it warns every time, because it is the one flag
here that removes the sandbox's boundary.

**What it actually changes.** It grants the agent nothing you did not already
have: reaching the daemon at all means being able to run `docker` without
`sudo`, and on a rootful daemon that is already root-equivalent — you could
always type `docker run -v /:/host` yourself. What changes is *who* holds that
power. An autonomous session that gets prompt-injected can start a container
that mounts any path on the host, your home directory included, and the
`--cap-drop=ALL` hardening on the sandbox does not apply to the containers it
starts. Turn it on for projects that need it; leave it off otherwise.

**Paths work, because the project keeps its host path.** The containers the
agent starts are siblings on your daemon, not children, so their `-v` paths are
resolved by the *host*. That lines up here: `docker run -v "$PWD:/app"` from
inside the session mounts the very directory you launched from. See
[why the project keeps its own path](#why-the-project-keeps-its-own-path-inside-the-container)
— this is a second reason that decision matters.

Two consequences worth knowing:

- **A path that exists only inside the container mounts as an empty
  directory**, silently. `/tmp/scratch` in the session is not `/tmp/scratch` on
  the host, and the daemon just creates it. Keep bind-mount sources under the
  project.
- **Containers the agent starts outlive the session.** Nothing cleans them up
  when the sandbox exits. Tell the agent to use `--rm` in your project's
  `CLAUDE.md` / `AGENTS.md`, and check `docker ps -a` now and then.

**Which daemon.** The launcher hands over whatever socket your active Docker
context names, so rootless Docker works and is the configuration to prefer —
the blast radius is then your own account rather than the host. If the endpoint
is `tcp://` or `ssh://` there is no socket to pass through and the launcher
says so instead of half-working. On **native Windows** the flag is refused
outright: Docker Desktop's daemon runs in a Linux VM that cannot resolve the
container's `/mnt/c/...` paths, so bind mounts made inside the session would be
silently empty. Run the sandbox from WSL2 instead, where it works normally.

`--sandbox-doctor` shows the socket it would mount and the group it would join,
whether or not you pass the flag. The Docker CLI (plus `buildx` and `compose`)
is in the image either way — without the socket it simply has no daemon to talk
to, and says so.

## GPUs

**An NVIDIA GPU is passed through automatically** when there is one docker can
hand over, so the agent can train, run inference, and check that CUDA code
actually works. Nothing to turn on; the launch names what it found:

```
sandbox: GPU: NVIDIA GeForce RTX 4090 (--sandbox-no-gpu to leave it out)
```

What docker needs to do it:

- **Linux:** the NVIDIA driver, and the [NVIDIA Container
  Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
  configured for docker (`sudo nvidia-ctk runtime configure --runtime=docker`,
  then restart the daemon).
- **Windows (WSL2 or native):** a current NVIDIA driver in Windows, and Docker
  Desktop on its WSL 2 backend. Nothing to install inside WSL.
- **macOS:** no CUDA, so nothing happens and nothing is checked.

**What the agent gets** is the driver (`libcuda`) and `nvidia-smi`, injected as
the container starts — not a CUDA toolkit. That is what most work needs:
PyTorch, JAX, TensorFlow and CuPy wheels bring their own CUDA runtime and need
only the driver. If a project compiles CUDA itself (`nvcc`), install the toolkit
the way you would any other per-project dependency. Every GPU the daemon has is
passed through; to confine the agent to some, tell it to set
`CUDA_VISIBLE_DEVICES` in your project's `CLAUDE.md` / `AGENTS.md`.

**How it decides.** If the host shows an NVIDIA driver, the launcher asks the
daemon by starting a throwaway container with `--gpus all`, under the same
hardening as the session, and listing what arrives — about half a second, and
the answer is the one the session will get. On a host with no driver it does
not ask at all, so a launch on a laptop without one costs nothing. If the host
has a driver but docker cannot pass it through (usually: no Container Toolkit),
the launch says so, with docker's reason, and carries on without it.

| | |
| --- | --- |
| `--sandbox-no-gpu`, or `SANDBOX_NO_GPU=1` | leave the GPU out, and skip the check |
| `--sandbox-gpu`, or `SANDBOX_GPU=1` | ask the daemon even when this host shows no driver (a remote daemon), and refuse to start without a GPU rather than quietly running without one |

`--sandbox-doctor` reports what a session would get, and why not when it would
not.

A GPU does not open the sandbox the way `--sandbox-docker` does: the agent gets
a device, not a way to start containers or mount host paths. It is not nothing
either — see [Security notes](#security-notes).

## Apptainer inside the sandbox

The agent can run [Apptainer](https://apptainer.org/) containers inside its
session: pull and run images, and build them from definition files. It is off
by default and takes two steps.

**1. Put Apptainer in the image.** You do this once; later upgrades remember
it. It adds about 200 MB, which is why it is not there by default.

If the sandbox is already installed, run:

```bash
claude-sandbox --sandbox-upgrade --with-apptainer
```

(From PowerShell on native Windows the installer's options are spelled its way: `claude-sandbox --sandbox-upgrade -WithApptainer`. See [WINDOWS.md](WINDOWS.md) for upgrading from v1.8.1 there.)

If you have not installed the sandbox yet, use the normal install command with
`--with-apptainer` added on the end:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --with-apptainer
```

The `bash -s --` part is how an option is handed to a script that is piped into
bash: everything after it goes to the installer. For Codex, use
`codex-sandbox` in the first command and `codex.sh` in the second.

**2. Start the session with `--sandbox-apptainer`.**

```bash
claude-sandbox --sandbox-apptainer --dangerously-skip-permissions
```

On most hosts that is everything. One kind of host needs a third step, once.

### Ubuntu 23.10 and later (including 24.04): load one AppArmor profile

Apptainer works by creating a *user namespace*, and on these releases AppArmor
stops a container from using one. You do not have to work out whether this is
you: on a host that needs it, `--sandbox-apptainer` stops and prints these same
commands. Run them once, then start the session again.

```bash
sudo tee /etc/apparmor.d/sandbox-userns >/dev/null <<'EOF'
abi <abi/4.0>,
include <tunables/global>

profile sandbox-userns flags=(unconfined) {
  userns,
}
EOF
sudo apparmor_parser -r /etc/apparmor.d/sandbox-userns
```

This needs `sudo`, which is why the launcher prints it instead of running it.
It survives reboots, and one profile covers every user and both agents on the
machine.

### Every other host: nothing extra

| Host | What you do |
| --- | --- |
| Ubuntu 23.10 or later | load the profile above, once |
| AppArmor without that restriction (Debian, Ubuntu 22.04 and earlier) | nothing: the launcher detects it and steps out of Docker's default AppArmor profile for that session |
| No AppArmor (WSL2, Docker Desktop) | nothing |

`claude-sandbox --sandbox-doctor` says which of these you are, without starting
a session:

```
  apptainer in image  yes
  nested containers   ok (AppArmor profile sandbox-userns) — run Apptainer with --sandbox-apptainer
```

If your administrator loads AppArmor profiles under their own names, set
`SANDBOX_APPARMOR_PROFILE=their-name` and the launcher uses that one instead of
`sandbox-userns`.

### Good to know

- **Images and builds work as usual:** `apptainer pull`, `run`, `exec`, and
  `apptainer build` from a definition file. For an Alpine (musl) base image,
  add `--ignore-fakeroot-command` to `apptainer build`.
- **Apptainer's cache is lost when the session ends**, because it lives in the
  container's home. To keep pulled images between sessions, point
  `APPTAINER_CACHEDIR` at a directory inside the project.
- **`SANDBOX_APPTAINER=1`** is the same as the flag, for your shell profile.
- **Tested on Linux and WSL2.** The flag exists on macOS and native Windows
  too, but has not been tried against Docker Desktop there, nor against a
  daemon that enforces SELinux.

**What the flag changes.** A stock container may not create user namespaces,
mount inside them, or open `/dev/fuse`, and Docker hides parts of `/proc` from
it. Apptainer needs all of that to be otherwise, so the flag changes exactly
those four things:

- It replaces Docker's seccomp profile with a copy that also permits the
  namespace and mount calls. This is not `seccomp=unconfined`: everything else
  Docker blocks stays blocked.
- It adds `/dev/fuse`, which is how Apptainer mounts an image file.
- It turns off Docker's hiding of parts of `/proc` and `/sys`
  (`systempaths=unconfined`). Without this, `apptainer exec --pid` and
  `--containall` fail on Ubuntu, and `--pid` is how Nextflow runs Apptainer.
- On an AppArmor host, it runs the session under a profile that permits user
  namespaces.

The dropped capabilities and `no-new-privileges` stay. See
[Security notes](#security-notes) for what all this costs.

## Running under Apptainer instead of Docker

Many clusters and shared servers do not let users run Docker, because access to the Docker daemon is as good as root. They often do offer [Apptainer](https://apptainer.org/), which needs no daemon and no root. The sandbox can run under it: the same agents, the same toolchains, the same flags, and a host locked away as tightly as under Docker. It needs Linux (or WSL2) and Apptainer 1.2 or later, and nothing else but the `script` and `setsid` commands that nearly every Linux system has (both are part of util-linux; on Fedora 42 and later `script` is a package of its own, `util-linux-script`). A site whose Apptainer is configured not to give a container a process namespace of its own (`allow pid ns = no` in its `apptainer.conf`, which some clusters set) cannot be used: the installer, every launch and `--sandbox-doctor` check for it and say so, because a session there would see your other processes on the machine and could signal them.

Two things with similar names, so that they are not confused:

- `--sandbox-runtime=apptainer` is what the *session itself* runs under, in place of Docker. This section.
- `--sandbox-apptainer` lets the *agent* run Apptainer containers inside its session, under either runtime. [The section above.](#apptainer-inside-the-sandbox)

**1. Install it, naming the runtime.** On a cluster, load Apptainer first if it is a module (`module load apptainer`).

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --runtime apptainer
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh  | bash -s -- --runtime apptainer
```

The image is built on this machine, as you, without root: about a minute, and it needs a few GB free under `/tmp` while it builds (`SANDBOX_APPTAINER_TMPDIR` names another local directory). Before anything is installed, the installer starts a test container under a session's own options and checks from inside that the protections are really on: the system-call filter, no privileges, no network of its own. A machine that fails one is refused, with the reason. (`--no-build` skips the image, and this check with it. Where no image was built before, nothing can start a session until one is; where one was, sessions go on using it. Every launch asks a container for its namespaces and its filter, and `--sandbox-doctor` makes the whole check at any time.) A machine where your account cannot build an image is told so, and what an administrator would change. Images are built on the machine that runs them; copying one in from another machine is not supported in this release.

`--runtime all` sets up Docker and Apptainer both. `--runtime docker` installs what naming none does. (`--uninstall` takes no `--runtime` at all: it removes the sandbox under every runtime it was set up for.)

**2. Start sessions with the runtime named**, on each launch or once in your shell profile:

```bash
claude-sandbox --sandbox-runtime=apptainer --dangerously-skip-permissions

export SANDBOX_RUNTIME=apptainer      # in ~/.bashrc or ~/.bash_profile, once
claude-sandbox --dangerously-skip-permissions
```

**Nothing ever picks Apptainer for you.** A launch that names no runtime uses Docker, on every machine, and fails where Docker cannot be used; an install that names none sets up Docker, and fails the same way. When Apptainer is on the machine, that error says so and gives the commands above. The other way round is the same: a launch that names Apptainer never falls back to Docker.

Everything in this README works the same under it — `--sandbox-git`, `--sandbox-ro`, `--sandbox-rw`, `--sandbox-profile` with its shared project memory, `--sandbox-tmux`, `--sandbox-gpu`, `--sandbox-apptainer`, `--sandbox-doctor` — except `--sandbox-docker`, which is refused: there is no Docker to hand over. `--sandbox-doctor` checks the protections again, on the spot, and is the first thing to run when something is wrong. A tmux session's name ends in `+apptainer` here (`claude-<project>+apptainer`, `claude-<project>@<profile>+apptainer`), so one directory can have a session under each runtime.

### The network is a proxy

This is the one thing that behaves differently, and the agent will notice it.

Without root, Apptainer can give a container the host's whole network or none at all. The whole network would include every service listening on the machine's loopback, so a session gets **none**, and reaches the internet through a small proxy that the launcher runs beside it for as long as the session lasts. Inside the session the usual variables point at it (`HTTPS_PROXY` and friends, at `http://127.0.0.1:3128`), and `SANDBOX_NETWORK=proxy` says what kind of network this is.

- **https works** for everything that honours those variables, which is nearly everything: both agents, git over https, npm, pip, cargo, curl, Python, Node.
- **Plain `http://` URLs are refused**, with a message saying so. A package index or an internal mirror served only over http cannot be used.
- **`localhost` is the session's own.** A server your project starts inside the session is reached at `localhost` or `127.0.0.1`, as in a Docker container; nothing outside the session is there.
- **There is no DNS, UDP or ping in the session**, and a program that ignores the proxy variables and opens its own connection gets nowhere. Names are resolved by the proxy.
- **Cloud metadata services are refused**, always: they hand out the machine's own credentials. That is the link-local range every provider uses, and besides it a list of the addresses that providers are known to put one at outside that range. An address a provider adds tomorrow is not on the list until a release puts it there.
- **This machine itself is out of reach**: its loopback, always, and by default every other address the machine has. A database, a model server or a mirror you run on the same machine is one of those. `--sandbox-host-services` (or `SANDBOX_HOST_SERVICES=1`) allows the machine's own addresses for that session, through the proxy as everything else goes: that reaches a service that speaks https, or a client that can be told to use an http proxy's `CONNECT`, and not a plain `http://` URL or a client that opens its own connection (most database drivers); loopback stays closed either way, as it is under Docker. Under Docker the flag is an error, because a Docker session is not restricted this way. Which addresses are the machine's own is asked of the kernel at each connection. Two arrangements get past that question, both only on a machine set to let programs bind addresses that are not its own (`net.ipv4.ip_nonlocal_bind=1`, used for failover pairs): a second address in one subnet on an interface that is down, and an IPv4 address in a range that a route of the administrator's own makes local to the machine, are not recognised.
- Other machines on your network, private addresses included, are reachable, as they are from a Docker container.

It is not a filter on what the agent may talk to: like Docker's network, it is open to the internet. It exists to keep the host's own services out of the session.

Worth a line in a project's `CLAUDE.md` or `AGENTS.md`, so that an autonomous session does not find all this out by trial and error:

```markdown
## Network (when SANDBOX_NETWORK=proxy)
- Outbound access is https only, through the proxy in HTTPS_PROXY. Plain http:// URLs,
  ping, nslookup and ssh do not work; use https:// URLs for everything, git remotes included.
- Services on this machine (localhost, or its own address) are not reachable.
- The system directories are read-only: install tools into the project, never with apt or
  into /usr/local (so `rustup target add` and `rustup update` do not work).
```

### What else is different

- **Logins and memory are separate from Docker's.** Someone who uses both runtimes on one machine logs in to each. Under Apptainer they are directories in your home, readable by you alone, where Docker keeps volumes: see [What persists where](#what-persists-where).
- **The image is read-only.** Under Docker the container's own filesystem can be written where the agent's user may write, for as long as the session lasts; here nothing of the image can. (The system directories are root's under both, and the agent is not root: `apt` and `rustup update` work under neither.) The session's home directory and `/tmp` are writable and, as under Docker, discarded when it ends. They are kept on the host meanwhile, in a directory under `$TMPDIR`, or under `/tmp` where that is not set: a scheduler gives each job a `TMPDIR` of its own and removes it with the job, so a session killed with its job leaves nothing behind. `SANDBOX_SESSION_DIR` names another local directory, by an absolute path, anywhere but inside where the logins are kept. Where that place is on a filesystem mounted `noexec` (a hardened `/tmp` often is), nothing in the session's home or `/tmp` can be run, which is where `npm install -g` and `cargo install` put things: the launch and `--sandbox-doctor` say so, and the same setting is the way round. A session left running for longer than the machine keeps files in `/tmp` (ten days by `systemd-tmpfiles`' own default, thirty on Ubuntu) can lose its proxy's socket and old files of its home to that cleaning: for sessions that long, point `SANDBOX_SESSION_DIR` somewhere that is not cleaned.
- **Codex is installed beside the image, not in it.** An Apptainer image cannot be rebuilt a layer at a time, so the launcher installs each Codex release into its own directory (a few seconds, at the launch after a release) and the session gets the current one read-only.
- **Upgrading names the runtime.** `claude-sandbox --sandbox-upgrade` from an Apptainer session upgrades the Apptainer image; the plain install command upgrades Docker's and leaves the Apptainer image alone. The launcher tells you when its image was built by an older release, with the command to rebuild it.
- **A GPU is passed through** the same way, found by a test container (Apptainer's `--nv`). On a site whose Apptainer gives *every* container the GPU, `--sandbox-no-gpu` cannot be honoured and is an error, not a quiet no-op.
- **`--sandbox-apptainer` inside it** does what it does under Docker, with no AppArmor profile to load. The image has to have Apptainer in it (`--runtime apptainer --with-apptainer`): without it the launch is refused, where under Docker it goes ahead with a warning. Inside the session, `apptainer build` needs `--ignore-fakeroot-command`.
- **If you customise the image**, change `~/claude-sandbox/claude.def` and build it yourself, with the `apptainer build` command in [MANUAL.md](MANUAL.md#under-apptainer-by-hand), into `~/.local/share/agent-sandbox/apptainer/claude.sif`. The installer never builds a file you have changed: its next run puts the definition back as it shipped, keeps yours beside it as `claude.def.bak.<timestamp>`, and says so; and an upgrade builds the shipped one over your image. So keep your own copy, and build it again after an upgrade. The file is made from the sandbox's Dockerfile where the sandbox is made, not on your machine: with Docker set up too, the Dockerfile is beside it, and a change you want under both runtimes is made in both files. The Dockerfile's steps marked `# @docker-only` are the ones with no counterpart in the `.def`.
- **The session has a terminal of its own**, as under Docker, so Ctrl-Z does not put it in the background: use `--sandbox-tmux` for that. With its input or output redirected (`claude-sandbox -p ... > file`, or in a pipeline) it has no terminal at all, and what it reads and writes is copied to and from your files and pipes: it has none of them open. With only the output redirected and the terminal still its input, it reads nothing: what you type meanwhile is your shell's. The copying reads ahead, as Docker's does: input that the session did not read is not left for a command that comes after it.
- **`--sandbox-ro` is read-only for everything that is mounted there when the session starts**, filesystems mounted below the path included, as under Docker. One that is mounted below it *later* arrives writable, if it is writable for you on the host: Apptainer has no way to ask otherwise. An automounter is what does that, and the launcher says so when it sees one under a `--sandbox-ro` path.
- **`/proc` is not masked.** Docker hides a few files of `/proc` and `/sys/firmware` from a container (`/proc/keys`, `/proc/interrupts` and the like). Under Apptainer a session can read whatever of them your own account can read on the host; they stay read-only, as `/sys` is.
- **32-bit programs do not run** in a session: under Apptainer's filter a 32-bit system call ends the program. Nothing in the image is 32-bit.

### Where it has and has not been run

Sessions have been run on Ubuntu 22.04 and 24.04, x86-64, natively and under WSL2, with Apptainer 1.4.5 and 1.6.1, for an account with and without a subordinate ID range, with a home directory on GPFS, and with a GPU under WSL2. Not yet measured, and allowed all the same because the installer and `--sandbox-doctor` check the protections on the machine itself: arm64 and a cluster's setuid installation of Apptainer (on both, what the design rests on was checked by itself, the system-call filter, the namespaces and an image build, and no session has been run), an Enterprise Linux kernel, home directories on NFS or Lustre, and a GPU on native Linux. A node that reaches the internet only through the site's own HTTP proxy will not work: the sandbox's proxy connects out directly.

SingularityCE is a different program and is refused by name. Ubuntu 23.10 and later with Ubuntu's own `apptainer` package cannot start a container at all until an AppArmor profile for it is installed, which the Apptainer project's packages bring; the installer says so when it meets one.

## Sharing read-only data

Some work needs more than the project: a dataset next to it, a reference
checkout, fixtures the agent should read but never touch. `--sandbox-ro`
mounts a host directory (or a single file) into the session **read-only**, and
can be repeated:

```bash
claude-sandbox --sandbox-ro ~/data/genome --sandbox-ro=../reference-impl --dangerously-skip-permissions
```

Write access stays exactly what it was: the project, and nothing else unless
you also ask for [`--sandbox-rw`](#sharing-writable-directories).

**Where it lands.** At the same path it has on the host, for the same reasons
[the project does](#why-the-project-keeps-its-own-path-inside-the-container):
absolute symlinks inside the data resolve, paths the agent prints resolve on
your side, and a sibling container started with `--sandbox-docker` can name the
same directory. Relative paths resolve against the directory you launch from,
symlinks against what they point at, and on native Windows `D:\data` becomes
`/mnt/d/data` like the project. The launcher prints one `read-only: …` line per
mount at launch, and `--sandbox-doctor` shows what it would do without
launching.

**What is refused**, before anything starts, each with a one-line reason:

- **A path that does not exist.** Docker would create it on the host as a
  root-owned directory and mount that.
- **A system path** (`/etc`, `/usr`, `/tmp`, …) or anything under the agent's
  own home, which is where the volumes live.
- **Your home directory, or anything above it.** Read-only is not
  confidentiality: egress is open, so a prompt-injected session can read
  `~/.ssh` and ship it just as well as it can read a CSV. Mount data, not
  homes.
- **The project itself.** It is already mounted writable.

A path *inside* the project is allowed and useful: `--sandbox-ro fixtures`
pins that directory read-only while the rest of the project stays writable.

A directory *containing* the project is allowed too — `--sandbox-ro ..` from
`~/dev/thing` to let the agent read the repositories beside it — but it always
comes with a warning:

```text
sandbox: read-only: /home/you/dev
sandbox:   warning: /home/you/dev contains the project, which stays writable;
sandbox:   everything else under it, other projects included, is readable by the agent
```

The project inside it stays writable, because Docker lays the deeper mount on
top of the shallower one, and everything else under it becomes readable —
including any `.env` file or local credential a sibling repository keeps. With
`SANDBOX_WORKDIR` set, the project is writable only at that path; its own path
under the parent shows through read-only, and the warning says so.
Two things the flag does not do: it grants nothing you could not already read
(the bind mount keeps host permissions, and the agent runs as your UID), and it
does not survive `--sandbox-docker` — a sibling container the agent starts can
mount the same path writable, which is one more reason that flag is a
deliberate opt-in.

## Sharing writable directories

When the agent has to produce something outside the project — results into a
shared output directory, a change across a sibling repository — `--sandbox-rw`
mounts a host directory (or a single file) into the session **read-write**:

```bash
claude-sandbox --sandbox-rw /data/results --sandbox-ro /data/raw --dangerously-skip-permissions
```

It works exactly like [`--sandbox-ro`](#sharing-read-only-data) — same path
inside and out, one `read-write: …` line per mount at launch, a line in
`--sandbox-doctor` — and refuses everything that flag refuses. It refuses one
thing more, because a writable mount can do what a read-only one cannot: plant
code your host runs later.

- **Every hidden entry directly in your home, and everything under it**
  (`~/.bashrc`, `~/.profile`, `~/.ssh`, `~/.config`, `~/.local`, …), plus
  **`~/Library`** and **`~/AppData`**. Your shell runs `~/.bashrc` at every
  login, `~/.local/bin` is on your `PATH`, `~/.config/autostart`,
  `~/Library/LaunchAgents` and AppData's Startup folder start programs when you
  log in. A writable mount of any of them lets a prompt-injected session put
  something there that runs *outside* the sandbox, as you, after it has exited.
  A symlink with an innocent name is resolved first, so it is no way around
  this. Ordinary directories under home (`~/data`, `~/dev/other-repo`) are
  fine.

Two rules apply across both flags. A path given to both `--sandbox-ro` and
`--sandbox-rw` is refused rather than settled by whichever mount Docker
applies last. And mounts nest either way round:
`--sandbox-rw /data --sandbox-ro /data/raw` leaves `/data/raw` read-only
inside a writable `/data`.

A directory *containing* the project is allowed, with a warning that
everything under it — other repositories included — is writable by the agent.

The dotfile rule cannot see everything your host executes. A dotfiles
repository that `~/.bashrc` symlinks into, a directory on your `PATH` outside
home, or another repository's `.git/hooks` are all just as dangerous to make
writable, and look like ordinary directories. The same holds for the project
itself; `--sandbox-rw` extends that trust to each path you name, so name only
directories you would let the agent modify unsupervised. As with
`--sandbox-ro`, the mount grants nothing you could not already write (the agent
runs as your UID), and `--sandbox-docker` bypasses all of it.

## Upgrading

**Re-run the same install command.** It is idempotent: it compares what's on disk against what it ships, rewrites only what changed, and rebuilds the image only if the Dockerfile changed. Your login volumes are never touched.

```bash
claude-sandbox --sandbox-upgrade        # shortcut for re-running the installer
claude-sandbox --sandbox-doctor         # what's installed, and is it current?
```

**If you installed before this repo was renamed** (it was `llm-coding-docker-sandbox-instructions`), nothing breaks: your launcher has the old URL compiled into it, and GitHub keeps serving that path, so the update check and `--sandbox-upgrade` both keep working. Re-running the install command above replaces the baked-in URL with the current one.

Once a day, at most, a launcher checks whether a newer sandbox has been published and prints a one-line note if so. It has a two-second ceiling, is silent when offline, and never blocks a launch. Turn it off with `SANDBOX_NO_UPDATE_CHECK=1`.

Claude Code itself doesn't need any of this — it self-updates inside the container, into a volume that survives rebuilds. (Before v1.3.2 those updates were silently lost at session exit. The first launch after upgrading moves Claude Code into the volume once, and says so.) Codex has no updater, so its launcher checks the npm registry and rebuilds when a new release ships (a no-op when you're current).

Under the [Apptainer runtime](#running-under-apptainer-instead-of-docker), `--sandbox-upgrade` hands that runtime to the installer, so it is the Apptainer image that is rebuilt; re-running the install command yourself needs `--runtime apptainer` for that, because without it the installer means Docker.

If you've edited an installed file yourself, an upgrade backs your version up to `<file>.bak.<timestamp>` before replacing it, and says so. A Codex `config.toml` you've changed is left alone entirely.

## Checking and removing

```bash
curl -fsSL .../install/claude.sh | bash -s -- --check       # report status, change nothing
curl -fsSL .../install/claude.sh | bash -s -- --uninstall   # remove files and image; keep your login
curl -fsSL .../install/claude.sh | bash -s -- --uninstall --purge   # also delete the volumes
```

`--uninstall` deliberately leaves the named volumes alone, so uninstalling doesn't log you out. `--purge` deletes them, every [login profile](#multiple-logins) included, and asks first. Both cover every runtime the sandbox was set up for here: the Apptainer image goes with Docker's, and with `--purge` so do its login directories. `--purge` also finds, lists and deletes logins that an earlier install under the other runtime left behind. A login directory that is a link, to scratch space on a machine whose home has a quota, say, is deleted together with the directory it leads to, and the list names both before you are asked, with `--quiet` too. A link that cannot be followed from this machine (its far end is closed, or is not mounted here) is left, and said to be. So is one that leads to a directory another login is kept in too, since deleting it would delete the other as well. Other flags: `--force`, `--prefix DIR` and `--src-dir DIR` (both remembered: a later run with neither goes where the install went, and so does `--sandbox-upgrade`; a remembered directory that no longer exists, or that you can no longer write, after a home directory has moved, is not gone back to: the run uses the default and says so), `--no-build`, `--no-path-edit`, `--yes`, `--quiet`, `--help`, `--runtime docker|apptainer|all` (see [Running under Apptainer](#running-under-apptainer-instead-of-docker)), and `--with-apptainer` / `--without-apptainer` (see [Apptainer](#apptainer-inside-the-sandbox)). In PowerShell they're `-Check`, `-Uninstall`, `-Purge`, `-Force`, `-Prefix`, `-PrintPath`, `-WithApptainer`, and so on (`-Runtime` takes `docker` only: Apptainer needs Linux or WSL2); because a piped script can't take arguments, use:
```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1))) -Check
```

**You can change your mind later.** After a plain `--uninstall`, or a question you answered no, `--uninstall --purge` finds the logins that are still there by their names, lists them and asks. With no install on record it deletes logins and nothing else.

**A purge needs Docker running** when the sandbox was set up for Docker, because that is where the logins are. If Docker can't be reached it removes nothing, says so and ends with an error (10 when there is no `docker`, 11 when it doesn't answer): start Docker and run the same command again. A plain `--uninstall` doesn't need Docker. With no install on record, a Docker that doesn't answer is an error too, since nobody can say what is in it; login directories under Apptainer are still listed and deleted. On a machine that runs both Windows and WSL, the two can share one Docker, and with the same user name on both sides they share these volumes: a purge on one side deletes the other's login.

To look for yourself, or to remove a login by hand:

```bash
docker volume ls -q | grep -E "^(claude|codex)-(config|local|profile-[a-z0-9_]+)-$USER\$"   # logins under Docker
docker volume rm claude-config-$USER claude-local-$USER                                      # each name the first line listed
ls -l ~/.local/share/agent-sandbox/apptainer/                                               # logins under Apptainer
rm -rf ~/.local/share/agent-sandbox/apptainer/claude-config                                 # each directory you want gone
```

The first line lists your volumes alone, on a Docker that other accounts use too: a profile's name has no dash in it, so `claude-profile-work-$USER` is yours and a volume with more between `profile-` and your name is somebody else's. Where a login under Apptainer is a link (`ls -l` shows where it leads), `rm -rf` of the name removes the link and leaves the login: remove the directory it leads to as well.

## What gets installed

```
~/claude-sandbox/Dockerfile               image definition
~/codex-sandbox/Dockerfile                image definition
~/codex-sandbox/config.toml               Codex settings seeded into the default login — yours to edit
~/.local/bin/claude-sandbox               launcher
~/.local/bin/codex-sandbox                launcher
~/.local/share/agent-sandbox/*.manifest   what was installed, and its hashes
```

With `--runtime apptainer`, in place of the Dockerfile and the image in Docker's own storage:

```
~/claude-sandbox/claude.def                         image definition
~/codex-sandbox/codex.def                           image definition
~/.local/share/agent-sandbox/apptainer/claude.sif   the image, and claude.sif.labels beside it
~/.local/share/agent-sandbox/apptainer/codex.sif
~/.local/share/agent-sandbox/apptainer/seccomp-*.json   the system-call filter a session runs under
~/.local/share/agent-sandbox/apptainer/codex-bin/   Codex itself, one directory a release
```

The login directories listed under [What persists where](#what-persists-where) are beside them. The launchers are the same files under both runtimes. Building the image also fills a download cache, `~/.cache/agent-sandbox/apptainer` (under `$XDG_CACHE_HOME` where that is set), so that a rebuild does not fetch the base image again; `--uninstall --purge` removes it. A plain `--uninstall` leaves it, and so does a purge with no install on record: delete the directory by hand.

On native Windows the launchers land in `%USERPROFILE%\bin` as a `.ps1` plus a `.cmd` shim (so they work from `cmd.exe` and never trip PowerShell's execution policy), and the manifest lives under `%LOCALAPPDATA%\agent-sandbox`. Both need PowerShell 7.3 or later.

Nothing outside these paths is touched, except two small files under `~/.cache/agent-sandbox` (one remembers when a newer release was last looked for; the other, `seccomp-nested-<version>.json`, is the filter that `--sandbox-apptainer` and `--sandbox-doctor` hand to docker), what a build keeps under `/tmp` while it runs (and the log of a build that failed), under Apptainer the directory a session's own files are in while it runs (`agent-sandbox-<uid>` under `$TMPDIR` or `/tmp`, which stays, empty, afterwards) and an empty `~/.apptainer` that Apptainer makes for itself, and one guarded two-line block appended to your shell rc file if `~/.local/bin` isn't already on `PATH` — and to your login rc file as well when that one wouldn't otherwise read it.

`-PrintPath` is the PowerShell counterpart to the `eval` form above; it writes the session's `PATH` command to the success stream so `... -PrintPath | iex` makes the launcher runnable at once. It needs the explicit switch because PowerShell's success stream reaches `| iex` without the process's stdout ever being redirected, so there is no "am I being captured" test to key off.

### What persists where

| Path in container | Backing | Lifetime |
| --- | --- | --- |
| your project's own path | bind mount of `$PWD` | your repo — permanent |
| `~/.claude` | `claude-config-$USER` volume | auth, settings, plugins, session history — permanent |
| `~/.claude`, under `--sandbox-profile NAME` | `claude-profile-NAME-$USER` volume | that login's auth, settings and plugins — permanent |
| `~/.claude/projects`, `file-history`, `plans`, `paste-cache`, under a profile | those directories of `claude-config-$USER` | project memory and session history, shared by every Claude login — permanent |
| `~/.local` | `claude-local-$USER` volume | auto-updated Claude binary — permanent |
| `~/.codex` | `codex-config-$USER` volume | auth, `config.toml`, state DB — permanent |
| `~/.codex`, under `--sandbox-profile NAME` | `codex-profile-NAME-$USER` volume | the same, for that login only — permanent |
| git identity (and, with `--sandbox-git`, a credential) | environment only | that session — never written to a volume or a file (but for a token on its way into a [tmux](#daily-use) session: a file of your own, removed as it is read) |
| `/var/run/docker.sock`, only with `--sandbox-docker` | bind mount of the host socket | that session — see [Docker inside the sandbox](#docker-inside-the-sandbox) |
| each `--sandbox-ro` path, at its own path | read-only bind mount | that session — the agent can read it, never write it |
| each `--sandbox-rw` path, at its own path | bind mount | its changes are permanent, like the project's |
| everything else (`~/.cargo`, `~/.npm-global`, …) | container layer | discarded at session exit |

Plugins installed via `/plugin install` live in the config volume, so they persist and are shared across all of that user's projects.

Under the Apptainer runtime the same things are kept, in directories instead of volumes. They are under `~/.local/share/agent-sandbox/apptainer/` (or `$XDG_DATA_HOME`), mode `0700`, and they are a separate set from Docker's: a login made under one runtime is not seen by the other. One of them may be a link to a directory kept elsewhere, where the home directory has a quota: keep that directory out of any project, since a session is refused a project or a mounted path that contains it. While the storage it is on is not mounted, a launch is refused, and it and `--sandbox-doctor` say where the link leads.

| Path in session | Backing | Lifetime |
| --- | --- | --- |
| `~/.claude` | `claude-config/` | auth, settings, plugins — permanent |
| `~/.claude`, under `--sandbox-profile NAME` | `claude-profile-NAME/` | that login's auth, settings and plugins — permanent |
| `~/.claude/projects`, `file-history`, `plans`, `paste-cache`, under every login | those directories of `claude-shared/` | project memory and session history, shared by every Claude login — permanent |
| `~/.local` | `claude-local/` | auto-updated Claude binary — permanent |
| `~/.codex` | `codex-config/`, or `codex-profile-NAME/` | auth, `config.toml`, state DB — permanent |
| `/opt/agent-sandbox/codex` | the current release in `codex-bin/`, read-only | replaced when Codex ships a release |
| the rest of the home directory, and `/tmp` | a directory under `$TMPDIR/agent-sandbox-<uid>/` on the host, or under `/tmp` where `TMPDIR` is not set | discarded at session exit |
| everything else | the image, read-only | changes only when the image is rebuilt |

### Why the project keeps its own path inside the container

The container sees your project at the same path it has on the host —
`/home/you/dev/thing` stays `/home/you/dev/thing`, and on native Windows
`C:\Users\you\dev\thing` becomes `/mnt/c/Users/you/dev/thing`, the form WSL
itself uses.

That is not cosmetic. Both agents key their per-project state on the **working
directory string**: Claude Code keeps session transcripts and its memory under
`~/.claude/projects/<that path, slugified>/`, records per-project tool
approvals and trust under the same key in `.claude.json`, and Codex writes the
cwd into every session rollout so `codex resume` can find its way back. Mount
every project at one fixed `/workspace`, as this sandbox did before v1.1.0, and
all of them are the *same* project to the agent: one shared memory store, a
`--resume` list mixing every repository you have ever opened, and approvals
granted in one project silently applying in the next.

Two consequences worth knowing:

- **State recorded before v1.1.0 stays pooled** in the config volume under
  `projects/-workspace`. Nothing is lost and nothing is deleted, but it cannot
  be split back apart — there is no record of which project each session
  belonged to. `--sandbox-doctor` points at it when it's there; list it with
  `docker run --rm -v claude-config-$USER:/v claude-sandbox-$USER ls /v/projects`.
- **If you have `/workspace` written into a project `CLAUDE.md`, `AGENTS.md` or
  a helper script**, set `SANDBOX_WORKDIR=/workspace` to get the old fixed
  mount back. Every project run that way shares one identity again, which is
  the behaviour that env var exists to restore.

A handful of paths cannot be mirrored — `/`, the bare system directories, and
`/home/agent` (the container's own home). Running from one of those falls back
to `/workspace` and says so.

**Remote Control:** Claude Code's Remote Control (steer sessions from the Claude app / claude.ai) currently cannot be combined with `--dangerously-skip-permissions` — the flags are mutually exclusive and the mobile UI re-prompts for approvals regardless (see [anthropics/claude-code#31908](https://github.com/anthropics/claude-code/issues/31908)). Pick per session: autonomous (flag, monitor via tmux) or remote-steerable (type `/remote-control` in a session, approve from the app).

## Per-project toolchains

The images deliberately omit occasional-use toolchains (Java, Go, etc.). Projects self-provision into their own directories — no root needed, persists with the repo via the bind mount. Document the conventions in `CLAUDE.md` (Claude) / `AGENTS.md` (Codex) so autonomous sessions follow them instead of attempting `apt-get`:

```markdown
## Toolchain conventions
- Python: use a venv (`python3 -m venv .venv`); bare pip installs hit PEP 668.
- Java: no system JVM. Install Temurin into ./.jdk:
    curl -fsSL "https://api.adoptium.net/v3/binary/latest/21/ga/linux/x64/jdk/hotspot/normal/eclipse" | tar -xz -C .jdk --strip-components=1
  then export JAVA_HOME="$PWD/.jdk", PATH="$JAVA_HOME/bin:$PATH". Reuse existing ./.jdk.
- Other tools: static binaries go in ./.bin.
- Gitignore all of: .venv/ .jdk/ .bin/
- No root/sudo available; never attempt apt-get install.
```

## Multiple sessions and multiple users

- **Concurrent sessions (one user):** fully supported. Containers are independent; the shared volumes tolerate concurrency (this is the same as running the agent in several terminal tabs). The only real hazard is two sessions editing the *same checkout* — use `git worktree` for parallel work on one repo.
- **Multiple users (shared rootful Docker):** the `$USER`-namespaced images and volumes prevent *accidental* cross-user interference. They do **not** prevent deliberate access: anyone in the `docker` group can mount anyone's volume, because docker-group membership on a rootful daemon is root-equivalent. Treat this configuration as *collision-proof, not confidential*. If users on the box aren't mutually trusted with each other's agent credentials, use [rootless Docker](https://docs.docker.com/engine/security/rootless/) per user instead — every user gets an isolated daemon and truly private volumes, and the installers work unchanged.
- **Why images are per-user too:** the container's `agent` user must have *your* UID, or the bind-mounted project (owned by you on the host) isn't writable from inside — the agent reports something like "couldn't save, /home/you/dev/thing is owned by UID 1003 but this session runs as UID 1001." The installer passes `--build-arg UID/GID`, tags the image `*-$USER`, records the UID as an image label, and rebuilds automatically if your UID ever stops matching. It also detects volumes left owned by the wrong UID (the failure that breaks Codex's state DB) and repairs them in place, without losing your login. Docker layer caching keeps per-user images cheap: users with identical Dockerfiles share every layer up to the `useradd`.

If something looks wrong, `claude-sandbox --sandbox-doctor` (or `codex-sandbox --sandbox-doctor`) prints all of this state in one go — that's the first thing to run before filing an issue.

## Security notes

- **The container is the entire boundary.** In bypass/yolo mode, a prompt-injected or misbehaving session can do anything *inside* it: modify the mounted project, read the agent credentials in its volume, and reach the open network. Only run against repositories you trust.
- **Never mount host secrets** (`~/.ssh`, cloud credential files, `~/.gitconfig` with tokens) into the container. The launchers mount no host path but `$PWD` unless you ask: `--sandbox-ro` adds paths read-only, `--sandbox-rw` adds them writable, and `--sandbox-docker` adds the Docker socket. (A passed-through GPU adds the NVIDIA driver's own libraries and tools, read-only, and nothing of yours.) Read-only is not confidentiality — anything mounted can be read and, with open egress, exfiltrated — which is why both mount flags refuse your home directory and anything above it outright, and `--sandbox-rw` also refuses the dotfiles, `~/Library` and `~/AppData` your host runs code from. Git identity and, with `--sandbox-git`, a git credential are passed as *environment*, resolved on the host, for one session. The token is handed to docker through its environment too, never on its command line, so other users on a shared machine cannot read it with `ps`.
- **A forwarded git credential is a real grant.** `--sandbox-git` is opt-in per launch for that reason. It is scoped to the origin remote's host (launched above several repositories, to each of their hosts, and the launcher names every one), but within a host the token's own permissions apply, and an autonomous session that is prompt-injected can use it or exfiltrate it (egress is open — see below). For `github.com` that is more than pushing: the same token logs in `gh`, so merging, releasing and editing issues are one command each where the token allows them. The host is the one the project's `origin` names, and the agent can change that: look at `git remote -v` if you use the flag in a directory an earlier session has worked in. Your own credential helpers are asked, and never one that the repository itself configures, since a session could have written it; when it passes one over, the launcher says so, and so does `--sandbox-doctor`. Set such a helper in your global git configuration instead. A repository can also say that it has no helper at all (`helper =` with nothing after it), and then nothing is forwarded for it. The one thing more the repository decides is which of your accounts on that host is asked for: by a name in the remote's own URL (`https://work@github.com/...`), and failing that by `credential.<url>.username`; the agent can change both. That is read in the directory the session is started in: started above several repositories, each host is asked for without the account a repository below names (one that your own configuration names for the host is still asked for). And a token in `GH_TOKEN` or from `gh auth token` is used before git is asked at all, whichever account it belongs to. Any other credential setting in the repository (`credential.namespace`, say, which Git Credential Manager reads) is not passed on to your helpers, and the launcher names each one it passed over. Your helpers are asked from outside the project, so one that decides by the directory it is run in answers as it would there, not as it would in the project. And all of this needs git 2.31 or later: an older git cannot be told which settings are yours, so where its credential settings in the project are not the ones it has outside it (a helper chosen by `includeIf`, or anything the repository sets), nothing is forwarded for that host, and the launcher and `--sandbox-doctor` say why. Prefer a fine-grained, revocable token over one with broad `repo` scope, and leave the flag off when the agent has no reason to push. Identity alone (the default) carries no secret.
- **Egress is unrestricted by default** in these launchers. For defense against exfiltration, adapt the default-deny firewall from Anthropic's [reference devcontainer](https://github.com/anthropics/claude-code/tree/main/.devcontainer) (`init-firewall.sh` + `NET_ADMIN`/`NET_RAW` caps) — and be prepared to maintain a domain allowlist for package registries your projects use.
- **The Docker socket is a conscious opt-in, and it ends the sandbox.** By default no socket is mounted and no privileged flags are passed; the Docker CLI that ships in the image has no daemon to reach. `--sandbox-docker` changes that for one session, and with it an autonomous agent can start a sibling container that mounts any host path — that is a sandbox escape by design, not a bug in it. It escalates nothing you did not already hold (docker access without `sudo` is root-equivalent on a rootful daemon), but it delegates that to a session that can be prompt-injected. Use [rootless Docker](https://docs.docker.com/engine/security/rootless/) if you use the flag routinely, and see [Docker inside the sandbox](#docker-inside-the-sandbox). Mounting the socket `:ro` is not a mitigation — it restricts the mount, not the API.
- **A GPU is passed through by default, and it is a smaller grant than it looks, but not none.** When docker can supply an NVIDIA GPU, the session gets it (see [GPUs](#gpus)). The NVIDIA toolkit adds the device nodes and bind-mounts the driver's libraries read-only; the hardening stays on, and the agent runs as your UID, so it gains a device and no way out of the container. What does change: the agent can reach the NVIDIA kernel driver, a large surface whose bugs are fixed in driver updates, so keep the driver current. It can also use GPU time and memory that other work on the machine wanted, which matters on a shared server. `SANDBOX_NO_GPU=1` turns it off for good.
- **`--sandbox-apptainer` keeps the boundary but widens the kernel surface.** With it the agent can create user namespaces and become root *inside one*. That root maps to nothing outside the namespace, the capabilities stay dropped, and no host path or socket is added, so unlike `--sandbox-docker` the container remains the boundary. What changes is how much of the host's kernel a session can reach: namespace and mount code that an unprivileged container normally cannot call, which is where container escapes have historically been found and why Ubuntu restricts it. The seccomp filter stays on, as Docker's default plus those calls only. The flag also stops Docker hiding parts of `/proc` and `/sys`, because the kernel will not give a nested container its own `/proc` otherwise. The agent is not root and holds no capabilities, so this lets it read things Docker normally hides, such as `/proc/interrupts` and the names (not the contents) of your keyring entries in `/proc/keys`; the files that matter most there, like `/proc/kcore` and `/proc/sysrq-trigger`, are restricted to root by their own permissions. Opt-in per launch, and announced every time. On Ubuntu 23.10 and later the AppArmor profile it needs is one you load yourself, as root; it is unconfined apart from allowing user namespaces, and only containers started with the flag run under it. One more thing it changes: a `--sandbox-ro` path that lies inside the project (or inside a `--sandbox-rw` path) keeps its contents read-only but not its name. A session that can make a mount namespace of its own can step outside the read-only mount and rename or replace the directory in the writable one above it. Give `--sandbox-ro` a path outside what the session can write when it matters.
- **Under the Apptainer runtime the boundary is as tight, built from different parts, and a few things differ.** There is no daemon and no root anywhere: the session runs as you, with no capabilities and no way to gain any, under Docker's own default system-call filter, in an image it cannot write. It sees your project, the paths you mount, and its own login directory; nothing of your home, your environment or the machine's other processes. What differs from a Docker session:
  - *Egress goes through a proxy* ([above](#the-network-is-a-proxy)). It is still open to the internet, so everything this section says about exfiltration applies. It is stricter than Docker in one way, on purpose: the machine's own addresses are out of reach unless you pass `--sandbox-host-services`.
  - *Logins are files in your home directory*, in directories only you can read, where Docker keeps volumes that only root can. The launcher refuses a project directory or a `--sandbox-ro`/`--sandbox-rw` path that would take those directories in, or that is inside them, and puts a directory back to private if it finds one opened. Where you keep a login elsewhere and leave a link to it there (on scratch space, by a home directory with a quota), the same goes for the place the link leads to: no session is started in or above it.
  - *The filter is the same list, held up by three rules where Docker has one.* Apptainer cannot make one system call answer "not implemented" the way Docker does for `clone3`, so the profile gets the same answer another way and closes the two routes round it: a tracer that asks for system-call filter events, and a filter of the session's own with a listener attached. The visible effect: a debugger that asks for filter events (`strace --seccomp-bpf`) fails, and so does a program that sets up seccomp user notification, which container runtimes do and little else does; an ordinary `strace` or `gdb` works, and so does an ordinary filter.
  - *The session's terminal is made by the launcher*, with `script`, where Docker makes one itself. Apptainer would leave the session on yours, where it could go on reading what you type after you thought it had stopped. The filter also refuses the two requests that put input into a terminal (`TIOCSTI` and `TIOCLINUX`), which Docker's allows; nothing in the image uses either.
  - *The hostname and `/sys` are the host's*, `/sys` read-only as under Docker, and the session can read the host paths of its image and its mounts. It cannot reach either.
  - *With `--sandbox-apptainer`* a session can mount the control group it is in, which it shares with the terminal you started it from: it could end that terminal's processes, and whatever else runs in the same group: other panes of a tmux started there, or the editor whose terminal it is. Under Docker the group is the container's own.
  - *On a site whose Apptainer gives every container the GPU*, `--sandbox-no-gpu` is refused, since it could not be honoured.
  - *A state database on a network filesystem* (Codex keeps one, in SQLite) is only as reliable as that filesystem's locking. A home on GPFS was measured to work; NFS and Lustre were not measured.
- **Non-root inside the container** (`agent` user) is required by Claude Code's bypass flag and is good hygiene for both agents regardless. Under Apptainer the session's user is you, under your own name.
- **About `curl … | bash`.** It's the same delivery Claude Code itself uses, and it deserves the same scrutiny as any other. The scripts are plain, readable, and at a stable URL, so you can look first:

  ```bash
  curl -fsSL .../install/claude.sh -o claude-install.sh
  less claude-install.sh
  bash claude-install.sh
  ```

  Two properties worth knowing: the script defines only functions until its final line (`{ main "$@"; }`), so a download that's cut short does nothing rather than half-installing — this is tested at six different truncation points, and at every cut of that last line, which is in braces so that no part of it is a command — and it refuses to run as root.

## Development

`install/` is generated. Edit `src/` and rebuild:

```bash
tools/fetch-tools.sh --with-pwsh   # vendor shellcheck, bats, pwsh into ./.bin (no root)
tools/build.sh                     # src/ -> install/
tools/test.sh                      # build + lint + unit + integration (+ e2e if docker is up)
```

A single-file script can't `source` a sibling, so `tools/build.sh` inlines the shared library and embeds the Dockerfiles and launchers via two comment directives, `# @include` and `# @embed`. CI checks that the committed `install/` matches a fresh build.

The suite runs in tiers: shellcheck and PSScriptAnalyzer plus a portability guard that parses the generated installers with a real `bash:3.2` image; unit tests of the shared library; integration tests that drive the built installers and launchers against a scripted fake `docker` (covering upgrades, hand-edited files, dead daemons, wrong UIDs, failed builds, truncated downloads); and an end-to-end tier that builds real images and checks real UIDs, mounts and volumes. The Apptainer runtime has the same pair: a scripted fake `apptainer` in the integration tier, and a tier of its own (`tools/test.sh e2e-apptainer`) that builds real images and starts real sessions through the real proxy. See `tests/`.

CI runs on every push to `main` and on pull requests: the freshness check above, lint plus unit and integration on Linux, the same suite on macOS under **bash 3.2** and BSD userland, real-Docker end-to-end, real-Apptainer end-to-end, and a Windows job that exercises the PowerShell installers on a real Windows runner.

`CLAUDE.md` has the constraints worth knowing before changing anything — chiefly that bash 3.2 cannot parse a here-document inside `$( )`, and that the tests must not assume a Linux host.

## References

- Manual, build-it-yourself instructions: [MANUAL.md](MANUAL.md)
- Windows setup (WSL2 and native): [WINDOWS.md](WINDOWS.md)
- Claude Code dev container docs: https://code.claude.com/docs/en/devcontainer
- Anthropic reference devcontainer (firewall, hardened example): https://github.com/anthropics/claude-code/tree/main/.devcontainer
- Claude Code permission modes: https://code.claude.com/docs/en/permission-modes
- Codex CLI: https://github.com/openai/codex
- Remote Control + bypass incompatibility: https://github.com/anthropics/claude-code/issues/31908
