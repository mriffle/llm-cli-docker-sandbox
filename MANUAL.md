# Manual setup — building the sandboxes by hand

> **You probably want [the installers](README.md) instead.** One command per agent
> sets all of this up, keeps it upgradable, and repairs the ownership problems
> documented at the bottom of this page:
>
> ```bash
> curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash
> curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.sh  | bash
> ```
>
> This page is the reference: exactly what those scripts create and why, for
> anyone who wants to read it before running it, customise the images, or build
> the whole thing without running a script at all.

The problem this solves: you want to run a coding agent with permission prompts disabled (`--dangerously-skip-permissions` / `--yolo`), but you don't trust the agent to respect instructions like "don't touch files outside this directory." Instead of trusting the agent, these setups make the boundary physical: the agent runs in a container where **the only host path it can see is the project directory you launched it from**, plus small named volumes for credentials and state.

Design principles:

- **Docker is the sandbox.** No reliance on agent self-restraint or agent-internal sandboxing.
- **Log in once.** Auth tokens persist in per-user named volumes across sessions and rebuilds.
- **Minimal images.** The image is a sandbox skeleton plus everyday toolchains (C, Python, Rust) and the GitHub CLI. Anything else a project needs gets installed into that project's own directory (`./.jdk`, `./.bin`, `./.venv`) — resist adding it to the image.
- **Per-user everything.** Volume and container names are namespaced by `$USER` so multiple users on a shared rootful Docker daemon don't collide.

## What you'll create

Nothing needs to be cloned — read along and create the files on your system. By the end you'll have:

```
~/claude-sandbox/Dockerfile        # Claude Code image definition
~/codex-sandbox/Dockerfile         # Codex CLI image definition
~/codex-sandbox/config.toml        # Codex autonomy config (seeded into its volume)
~/.local/bin/claude-sandbox        # Claude launcher script
~/.local/bin/codex-sandbox         # Codex launcher script
```

plus two Docker images and three named volumes that the launchers create and maintain.

The installers create the same files, with two additions: a manifest under
`~/.local/share/agent-sandbox/` recording what was installed, and launchers that
carry `--sandbox-tmux`, `--sandbox-docker`, `--sandbox-ro`, `--sandbox-rw`,
`--sandbox-gpu`, `--sandbox-apptainer`, `--sandbox-doctor` and `--sandbox-upgrade`, and pass an NVIDIA
GPU through when there is one. The hand-built launchers below are the plain versions.

These instructions target Linux and macOS hosts. **Windows users:** see
[the Windows page](https://llm-sandbox.readthedocs.io/en/latest/reference/windows.html).

## Before you start: a bin directory on your PATH

The setups below install small launcher scripts (`claude-sandbox`, `codex-sandbox`) that you'll run by name from any project directory. For that to work, the scripts must live in a directory that's on your **PATH** — the list of directories your shell searches when you type a command. If they're not, you'll get `command not found` even though the file exists.

**Step 1 — check whether you already have one.** The conventional per-user script directory on modern Linux is `~/.local/bin` (some setups use `~/bin`). See if it's already on your PATH:

```bash
echo "$PATH" | tr ':' '\n' | grep "$HOME"
```

If the output includes `/home/<you>/.local/bin` (or `/home/<you>/bin`), you're set — use that directory in the install steps below and skip to the next section.

**Step 2 — if not, create one and add it to your PATH.** These instructions use `~/.local/bin`:

```bash
mkdir -p ~/.local/bin
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
source ~/.bashrc
```

(If your shell is zsh, use `~/.zshrc` instead of `~/.bashrc`. The `source` command applies the change to your current terminal; new terminals pick it up automatically. Note for Debian/Ubuntu users: the default `~/.profile` already adds `~/.local/bin` to PATH *if the directory exists* — but only at login, so after `mkdir` you'd still need to log out and back in. The `~/.bashrc` line above works immediately and unconditionally.)

One caveat if you keep your own dotfiles: a bash **login** shell — a new Terminal window on macOS, every ssh session — reads `~/.bash_profile`, `~/.bash_login` or `~/.profile`, and never `~/.bashrc` unless one of those sources it. If yours doesn't, add the same line to whichever of those files you have, or `~/.bashrc` will be read only by non-login shells and `command not found` will follow you into every new session. Making the line self-guarding lets you put it in both files without stacking duplicate PATH entries:

```bash
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac
```

(This is exactly what the automated installers write, and why.)

**Step 3 — verify:**

```bash
which claude-sandbox   # after installing a launcher below, this should print its path
```

Throughout this page, install commands write to `~/.local/bin`. If you prefer `~/bin` or another PATH directory, substitute it consistently.

---

## Claude Code

### How updates work

Claude Code has a built-in auto-updater. The image installs Claude Code natively into `~/.local`, which is backed by the `claude-local-$USER` volume, so the updater's new versions land in `~/.local/share/claude` and survive the session. `PATH` prefers that updater-managed binary. You essentially never rebuild the image except to change system packages.

Before v1.3.2 this image installed Claude Code with npm. That copy updated itself in place, in the image layer, and every update was lost when the container exited. A `claude-local` volume from that time has no Claude Code in it, and Docker only fills a volume from the image while the volume is empty. So the first `claude` run on such a volume installs Claude Code into it once, taking about ten seconds. The image's entrypoint does this, and it prints a line when it does.

### Image

Create the directory and Dockerfile — `mkdir -p ~/claude-sandbox`, then save this as `~/claude-sandbox/Dockerfile`:

```dockerfile
# Sandbox image for running Claude Code with --dangerously-skip-permissions.
# Philosophy: sandbox skeleton plus everyday toolchains (C, Python, Rust) and
# the GitHub CLI.
# Anything else a project needs gets installed into that project's own
# directory (./.jdk, ./.bin, etc.) — resist adding it here.
#
# Rebuild (rare):
#   docker build --build-arg UID=$(id -u) --build-arg GID=$(id -g) \
#     -t claude-sandbox-$USER ~/claude-sandbox
#
# Claude Code version is NOT managed here: the binary built into the image
# only seeds the per-user claude-local volume (mounted at /home/agent/.local);
# the auto-updater keeps it current there, where updates survive the session.


FROM node:24-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl ca-certificates \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    jq ripgrep procps \
    && rm -rf /var/lib/apt/lists/*

# Docker CLI, for the optional socket mount below (--sandbox-docker in the
# installed launcher). Inert without the socket. Copied from the official
# image: no apt repository or key handling, and the multi-arch image gives the
# right binary on arm64 too. The CLI is static despite being built on Alpine.
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/

# Rust toolchain (read-only at runtime; update = rebuild image)
ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo
# Downloaded to a file rather than piped into sh: a failed `curl | sh` exits 0
# because sh simply reads empty input, so a transient network blip silently
# installs nothing and only surfaces two commands later as a confusing
# "chmod: cannot access /usr/local/rustup". With && the download failure is fatal.
RUN curl -fsSL --retry 3 --retry-connrefused https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
    && rm -f /tmp/rustup-init.sh \
    && chmod -R a+rX ${RUSTUP_HOME} ${CARGO_HOME}

# Non-root user (required: claude rejects --dangerously-skip-permissions as
# root). UID/GID must match the host user so the bind-mounted project is
# writable — pass them at build time; the image is therefore built per user.
#
# node:24-slim already ships a `node` user at UID/GID 1000, which is the first
# non-root UID on most Linux hosts. Take that identity over instead of failing
# the build with "UID 1000 is not unique".
ARG UID=1001
ARG GID=1001
RUN set -eux; \
    if getent group "${GID}" >/dev/null; then \
        old_group="$(getent group "${GID}" | cut -d: -f1)"; \
        [ "$old_group" = agent ] || groupmod -n agent "$old_group"; \
    else \
        groupadd -g "${GID}" agent; \
    fi; \
    if getent passwd "${UID}" >/dev/null; then \
        old_user="$(getent passwd "${UID}" | cut -d: -f1)"; \
        [ "$old_user" = agent ] || usermod -l agent "$old_user"; \
        usermod -g "${GID}" -s /bin/bash agent; \
        old_home="$(getent passwd agent | cut -d: -f6)"; \
        [ "$old_home" = /home/agent ] || usermod -d /home/agent -m agent; \
    else \
        useradd -m -s /bin/bash -u "${UID}" -g "${GID}" agent; \
    fi

# Apptainer, for running containers inside the session (--sandbox-apptainer in
# the installed launcher). Optional, about 200 MB: build with
# `--build-arg WITH_APPTAINER=1` to include it. Inert without the launch
# options described below.
#
# The agent's /etc/subuid and /etc/subgid ranges go, because with them
# Apptainer maps IDs through the setuid newuidmap, which no-new-privileges
# stops, and `apptainer build` and --fakeroot fail outright.
ARG WITH_APPTAINER=
ARG APPTAINER_VERSION=1.6.0
RUN if [ -n "${WITH_APPTAINER}" ]; then set -eux; \
        arch="$(dpkg --print-architecture)"; \
        curl -fsSL --retry 3 --retry-connrefused -o /tmp/apptainer.deb \
            "https://github.com/apptainer/apptainer/releases/download/v${APPTAINER_VERSION}/apptainer_${APPTAINER_VERSION}_${arch}.deb"; \
        apt-get update; \
        apt-get install -y --no-install-recommends /tmp/apptainer.deb; \
        rm -rf /tmp/apptainer.deb /var/lib/apt/lists/*; \
        : > /etc/subuid; : > /etc/subgid; \
    fi

# GitHub CLI, for pull requests, issues and CI logs. From GitHub's own signed
# apt repository: Debian's is years behind, and is what apt would install,
# without a word, where GitHub's cannot be reached: hence --error-on.
#
# Not logged in by itself: it takes its login from GH_TOKEN (see "To let the
# agent push", below). It reports its usage to GitHub unless told not to, and
# looks for a newer version of itself that nobody could install here, so both
# are off.
RUN mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL --retry 3 --retry-connrefused https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update --error-on=any && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*
ENV GH_TELEMETRY=false GH_NO_UPDATE_NOTIFIER=1

# Cargo runtime writes (registry cache, `cargo install`) go to writable
# (ephemeral) home; the toolchain itself stays read-only in the image.
ENV CARGO_HOME=/home/agent/.cargo

# Writable (ephemeral) prefix, so the agent can `npm install -g` a tool. Set
# in the environment, not with `npm config set`, which writes ~/.npmrc.
ENV NPM_CONFIG_PREFIX=/home/agent/.npm-global

# Claude Code, installed natively into ~/.local — not with npm. An npm install
# records itself as "global", and its updater then rewrites the npm copy in
# place, in the image layer, so every update was lost when the session ended.
# The native install lives in ~/.local, which is the claude-local volume, and
# Docker fills a new volume from what the image has there. So this runs as the
# agent, with the agent's home: the volume must be the agent's to write, and
# the links the installer makes must point to where the volume is mounted.
# Downloaded to a file for the same reason as rustup above.
#
# The binary is also hard-linked to /opt/agent-sandbox/claude-seed, outside
# both volumes (same RUN, so the link costs no space; it is 300 MB): Docker
# fills a volume only while it is empty, so a claude-local volume from an
# npm-era image never gets this ~/.local, and the entrypoint below installs
# from the seed instead. The config the installer wrote goes, so a new
# claude-config volume starts empty.
#
# Last, the directories that back named volumes, made by the agent so that
# each volume is agent-owned at its first mount.
RUN mkdir -p /opt/agent-sandbox/claude-seed && chown agent:agent /opt/agent-sandbox/claude-seed
USER agent
RUN curl -fsSL --retry 3 --retry-connrefused https://claude.ai/install.sh -o /tmp/claude-install.sh \
    && HOME=/home/agent bash /tmp/claude-install.sh latest \
    && rm -f /tmp/claude-install.sh \
    && ln /home/agent/.local/share/claude/versions/* /opt/agent-sandbox/claude-seed/claude \
    && rm -rf /home/agent/.claude /home/agent/.claude.json /home/agent/.cache/claude \
    && mkdir -p /home/agent/.claude /home/agent/.local/bin /home/agent/.local/share \
        /home/agent/.cargo
USER root

# The seed, for an image the step above did not already give one. In this
# image it finds the seed there and does nothing.
RUN if [ ! -x /opt/agent-sandbox/claude-seed/claude ]; then \
        mkdir -p /opt/agent-sandbox/claude-seed /opt/agent-sandbox/claude-home \
        && curl -fsSL --retry 3 --retry-connrefused https://claude.ai/install.sh -o /tmp/claude-install.sh \
        && HOME=/opt/agent-sandbox/claude-home bash /tmp/claude-install.sh latest \
        && rm -f /tmp/claude-install.sh \
        && ln /opt/agent-sandbox/claude-home/.local/share/claude/versions/* /opt/agent-sandbox/claude-seed/claude \
        && rm -rf /opt/agent-sandbox/claude-home; \
    fi

# Runs before every command, and only ever acts on `claude`. On a claude-local
# volume with no native install yet it runs `claude install` once (a download
# of ten seconds or so), which also switches the updater to the volume. If that
# fails, the seed on PATH runs this session and the next launch tries again.
RUN printf '%s\n' \
    '#!/bin/sh' \
    'if [ "${1:-}" = claude ] && [ ! -x "$HOME/.local/bin/claude" ]; then' \
    '    echo "sandbox: moving Claude Code into the claude-local volume (once)..." >&2' \
    '    if out=$(/opt/agent-sandbox/claude-seed/claude install 2>&1); then' \
    '        echo "sandbox: done; Claude Code now updates itself there" >&2' \
    '    else' \
    '        printf "%s\n" "$out" >&2' \
    '        echo "sandbox: that failed; using the built-in Claude Code for now" >&2' \
    '    fi' \
    'fi' \
    'exec "$@"' \
    > /opt/agent-sandbox/entrypoint \
    && chmod 755 /opt/agent-sandbox/entrypoint

USER agent
# Only the default, for a container run by hand. The launchers override it with
# `docker run -w`, mounting the project at the same path it has on the host so
# that each project keeps its own agent memory and session history.
WORKDIR /workspace

# Order matters: the volume's self-updating claude (~/.local/bin) shadows the seed
ENV PATH=/home/agent/.local/bin:/opt/agent-sandbox/claude-seed:/home/agent/.npm-global/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH
ENV CLAUDE_CONFIG_DIR=/home/agent/.claude
ENTRYPOINT ["/opt/agent-sandbox/entrypoint"]
CMD ["claude"]
```

### Launcher

Save this as `~/.local/bin/claude-sandbox` (see "Before you start" for the PATH setup), then make it executable with `chmod 755 ~/.local/bin/claude-sandbox`:

```bash
#!/bin/bash
# claude-sandbox — run Claude Code sandboxed in the current directory.
# Shared rootful Docker: volumes are namespaced per host user to avoid
# collisions in the daemon's global volume namespace.
#
# The project is mounted at the path it already has on the host, not at a fixed
# /workspace. Claude Code keys its session transcripts and memory on the working
# directory (~/.claude/projects/<cwd-slugified>/), as does .claude.json for
# per-project approvals, so a fixed mount would make every repository on the
# machine one project: a single shared memory store and a --resume list mixing
# all of them together. Codex records the same cwd in every session rollout.

CONFIG_VOL="claude-config-$USER"
LOCAL_VOL="claude-local-$USER"
docker volume create "$CONFIG_VOL" >/dev/null
docker volume create "$LOCAL_VOL" >/dev/null

# A terminal where there is one; in a pipe, a script or a cron job, none. With
# only the output redirected, no input either: the agent would wait for its end.
tty=-i; if [ -t 0 ]; then tty=; if [ -t 1 ]; then tty=-it; fi; fi

exec docker run $tty --rm --init \
  --name "claude-$USER-$(basename "$PWD")-$(date +%s)" \
  -v "$PWD:$PWD" -w "$PWD" \
  -v "$CONFIG_VOL:/home/agent/.claude" \
  -v "$LOCAL_VOL:/home/agent/.local" \
  -e "GIT_CONFIG_COUNT=2" \
  -e "GIT_CONFIG_KEY_0=user.name"  -e "GIT_CONFIG_VALUE_0=$(git config --get user.name)" \
  -e "GIT_CONFIG_KEY_1=user.email" -e "GIT_CONFIG_VALUE_1=$(git config --get user.email)" \
  --cap-drop=ALL \
  --security-opt=no-new-privileges \
  claude-sandbox-$USER claude "$@"
```

Notes:

- `docker volume create` is idempotent — it does real work exactly once per user, then no-ops. Named volumes are **not** deleted by `--rm`; they persist until `docker volume rm`.
- The container name includes user, project, and timestamp so concurrent sessions (and concurrent users) don't collide.
- **`--init` keeps orphaned processes from piling up as zombies.** It runs Docker's bundled `tini` as PID 1 instead of the agent. Whatever the agent backgrounds and abandons (a dev server, a watcher, a shell that exits before its child) is handed to PID 1 when its parent dies, and neither Claude Code nor node reaps processes it did not start itself, so without the flag each one stays a zombie until the session ends.
- **The `GIT_CONFIG_*` block is what lets the agent commit.** With no git identity in the container, `git commit` fails with "Author identity unknown". `GIT_CONFIG_COUNT`/`KEY`/`VALUE` sets real config, so `git config --get user.email` reads back correctly for hooks and tooling — `GIT_AUTHOR_*` would set the commit but leave the config empty. Drop the block (or set `COUNT=0`) if you have no identity configured on the host; the installed launcher probes first and omits it.
- **To let the agent push**, additionally pass a credential for the remote's host. Resolve it on the host, so you never mount a secret:

  ```bash
  host=github.com
  who=$(git config --get-urlmatch credential.username "https://$host" | head -1)   # the account this project names, if it does
  # A remote written https://work@github.com/... names the account itself: write who=work here for one.
  u= p=
  while IFS= read -r line; do
      case "$line" in username=*) u=${line#*=} ;; password=*) p=${line#*=} ;; esac
  done < <( { echo protocol=https; echo "host=$host"; [ -z "$who" ] || echo "username=$who"; echo; } \
      | GIT_TERMINAL_PROMPT=0 git -C / credential fill )
  export SANDBOX_GIT_USER="$u" SANDBOX_GIT_TOKEN="$p"
  # ...then add to the docker run above (bumping GIT_CONFIG_COUNT to 3):
  #   -e SANDBOX_GIT_USER -e SANDBOX_GIT_TOKEN \
  #   -e "GIT_CONFIG_KEY_2=credential.https://$host.helper" \
  #   -e 'GIT_CONFIG_VALUE_2=!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f'
  # For github.com, to log in gh with the same token as well:
  #   export GH_TOKEN="$p"      and      -e GH_TOKEN
  ```

  `-C /` matters: git runs whatever the repository it is started in names as a credential helper, and the project's `.git/config` is a file the agent can write. Asked from the project, git would run a command an earlier session had left there, on your machine and as you. The answer is read a line at a time and never handed to `eval`, for the same reason: the account's name does come from the project's configuration, a helper may hand back the name it was given, and a name is whatever the agent wrote there. `GIT_TERMINAL_PROMPT=0` matters too — without it a missing credential makes git prompt on the terminal instead of declining. Pass the two variables by name, as shown, never as `-e "SANDBOX_GIT_TOKEN=$p"`: docker copies a bare `-e NAME` from its own environment, whereas a value on the command line sits in the attached docker process's argv for the whole session, where any user on the machine can read it with `ps`. The helper key is scoped to one host, so the credential is never offered to another; within that host, the token's own permissions apply. For a second host, repeat the block with its own pair of variables and its own key: `SANDBOX_GIT_USER_2` / `SANDBOX_GIT_TOKEN_2`, named in that host's helper in place of the plain pair, so that neither helper can hand out the other's token. The installed launcher does all of this behind `--sandbox-git`, including the second host: started in a directory that is not a repository, it takes the hosts from the repositories directly below. It also does three things this recipe leaves to you. It reads the account out of a remote's URL that names one (`https://work@github.com/...`), which git puts before `credential.username`. It forwards nothing for a repository that has cleared the list of helpers (`helper =` with nothing after it in its `.git/config`): asked from `/`, git no longer sees that the repository said so, and this recipe hands over what your own helper answers. And it hands git the settings of your own that depend on where the project is: a helper or an account that your configuration chooses for this project with `includeIf "gitdir:..."` is not in force when git is asked from `/`, so this recipe gets the answer of your unconditional settings, which may be another account's.
- **To let the agent use Docker**, mount the host's socket and join its group. Two arguments, and they are the ones to think hardest about before adding:

  ```bash
  sock=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
  sock=${sock#unix://}                    # tcp:// and ssh:// cannot be mounted
  # The group as the daemon presents the socket *once mounted* — not the host's
  # view of the same file, which Docker Desktop makes wrong.
  gid=$(docker run --rm -v "$sock:/var/run/docker.sock" claude-sandbox-$USER \
          stat -c %g /var/run/docker.sock)
  # ...then add to the docker run above:
  #   -v "$sock:/var/run/docker.sock" --group-add "$gid" \
  ```

  A supplementary group is applied before capabilities are dropped, so this works alongside `--cap-drop=ALL` and `--security-opt=no-new-privileges` — which is also the point: those flags protect the sandbox, not the sibling containers the agent starts through the socket. Anything it launches can mount any host path. The containers are siblings on your daemon, so their `-v` sources are host paths; that works because the project is mounted at its own host path, and a path that exists only inside the container will silently mount as an empty directory. The installed launcher does all of this behind `--sandbox-docker`, and warns every time.
- **To share data the agent may read but not modify**, add a read-only bind mount at the same host path, one per directory or file:

  ```bash
  # ...add to the docker run above:
  #   -v /data/genome:/data/genome:ro \
  ```

  Mirroring the host path keeps absolute symlinks inside the data working and makes the paths the agent prints resolve on the host. Read-only is not confidentiality — the agent can still read and, with open egress, exfiltrate whatever you mount — so never mount your home directory this way. The installed launcher does this behind `--sandbox-ro`, and refuses the home directory and its ancestors, the project itself, system paths and paths that do not exist. A directory containing the project is allowed, with a warning: Docker applies the project's deeper, writable mount on top, so the project stays writable while everything else under that directory becomes readable.
- **To let the agent write somewhere besides the project**, drop the `:ro`:

  ```bash
  # ...add to the docker run above:
  #   -v /data/results:/data/results \
  ```

  Never point a writable mount at anything your host executes: `~/.bashrc` and the other dotfiles, `~/.local/bin` or any directory on your `PATH`, `~/.config/autostart`, `~/Library/LaunchAgents`, AppData's Startup folder. A prompt-injected session could leave code there that runs outside the container, as you, after it exits. The installed launcher does this behind `--sandbox-rw`, which refuses everything `--sandbox-ro` does plus every hidden entry directly in home, `~/Library` and `~/AppData`.
- **To give the agent an NVIDIA GPU**, add one flag. On Linux this needs the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html) configured for docker; on Windows, Docker Desktop's WSL 2 backend:

  ```bash
  # ...add to the docker run above:
  #   --gpus all \
  ```

  It works alongside `--cap-drop=ALL` and `--security-opt=no-new-privileges`, as the non-root agent user: the toolkit adds the device nodes and mounts the driver's `libcuda` and `nvidia-smi` from a hook on the host before the container's process starts. The image needs no CUDA of its own, since PyTorch and the like ship their CUDA runtime in their wheels. Check it with `docker run --rm --gpus all claude-sandbox-$USER nvidia-smi -L`. If the daemon cannot supply a GPU, `docker run` fails outright, so do not add the flag unconditionally on a machine that might not have one. The installed launcher checks first, passes the GPU through when it can, and has `--sandbox-no-gpu` and `--sandbox-gpu` to leave it out or require it.
- **To let the agent run Apptainer**, build the image with `--build-arg WITH_APPTAINER=1`, fetch the seccomp profile the installed launcher uses, and add four options:

  ```bash
  curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/src/assets/seccomp-nested.json \
    -o ~/claude-sandbox/seccomp-nested.json
  # ...then add to the docker run above:
  #   --security-opt=seccomp=$HOME/claude-sandbox/seccomp-nested.json \
  #   --security-opt=systempaths=unconfined \
  #   --device=/dev/fuse \
  #   --security-opt=apparmor=sandbox-userns \
  ```

  Unprivileged Apptainer creates a user namespace and mounts inside it, which a stock container is denied four ways. The seccomp profile is Docker's default with the namespace and mount calls allowed without `CAP_SYS_ADMIN`; it is not `seccomp=unconfined`, which would also open everything else Docker blocks. `/dev/fuse` is how Apptainer mounts an image file. `systempaths=unconfined` stops Docker mounting over parts of `/proc` and `/sys`: with those masks in place the kernel refuses a nested PID namespace a `/proc` of its own, so `apptainer exec --pid` and `--containall` fail (on GitHub's Ubuntu 26.04 runner, at least; a WSL2 kernel lets it through). The last option depends on the host: leave it out where Docker has no AppArmor (`docker info` lists none), use `apparmor=unconfined` on Debian or Ubuntu 22.04 and earlier, and on Ubuntu 23.10 and later load the `sandbox-userns` profile shown [in the documentation](https://llm-sandbox.readthedocs.io/en/latest/tasks/containers.html#ubuntu-23-10-and-later-with-docker-one-step-more) first, because there an unconfined process gets no capabilities in a user namespace it creates. Keep `--cap-drop=ALL` and `--security-opt=no-new-privileges`; it works with both. Check it with `docker run --rm <those options> claude-sandbox-$USER unshare -Urpfm --mount-proc true`. The installed launcher does all of this behind `--sandbox-apptainer`, and works out the AppArmor case by asking the daemon.
- No resource limits are set. If runaway sessions on a shared box ever become a problem, add `--memory`, `--cpus`, and `--pids-limit` here.

### Setup (per user)

```bash
# 1. Build the image — per user, so the container UID matches yours and the
#    bind-mounted project is writable
docker build --build-arg UID=$(id -u) --build-arg GID=$(id -g) \
  -t claude-sandbox-$USER ~/claude-sandbox

# 2. Verify the launcher is in place and executable (created above)
which claude-sandbox   # should print ~/.local/bin/claude-sandbox

# 3. First run: authenticate
cd ~/some-project
claude-sandbox
# Headless login: open the printed URL in a browser on another machine,
# sign in, paste the code back at the prompt. One-time — the token
# persists in the claude-config-$USER volume.

# 4. Accept the bypass-permissions dialog once, interactively
claude-sandbox --dangerously-skip-permissions
# (The acceptance persists in the config volume; after this, detached
# and scripted starts work cleanly.)
```

### Daily use

```bash
cd ~/some-project
claude-sandbox --dangerously-skip-permissions
```

In tmux (recommended for long-running sessions — survives SSH disconnects):

```bash
tmux new-session -s "claude-$(basename "$PWD")" -c "$PWD" \
  'claude-sandbox --dangerously-skip-permissions; ec=$?; \
   if [ $ec -ne 0 ]; then echo "exited with status $ec — press Enter to close"; read; fi'
```

This drops you straight into the running session inside tmux. Detach (leave it running in the background) with `Ctrl-b d`; reattach later — including from a phone SSH client — with `tmux attach -t claude-<project>` (`tmux ls` lists sessions). When you quit the agent normally (`/exit` or `Ctrl-d`), the tmux session ends with it; the pane only lingers (waiting for Enter) if the agent exited with an error, so crash output isn't lost. To start a session in the background *without* attaching (e.g., from a script), add `-d` after `new-session` and attach whenever you like.

**Remote Control:** Claude Code's Remote Control (steer sessions from the Claude app / claude.ai) currently cannot be combined with `--dangerously-skip-permissions` — the flags are mutually exclusive and the mobile UI re-prompts for approvals regardless (see [anthropics/claude-code#31908](https://github.com/anthropics/claude-code/issues/31908)). Pick per session: autonomous (flag, monitor via tmux) or remote-steerable (type `/remote-control` in a session, approve from the app).

### What persists where

| Path in container | Backing | Lifetime |
| --- | --- | --- |
| your project's own path | bind mount of `$PWD` | your repo — permanent |
| `~/.claude` | `claude-config-$USER` volume | auth, settings, plugins, session history — permanent |
| `~/.local` | `claude-local-$USER` volume | auto-updated Claude binary — permanent |
| everything else (`~/.cargo`, `~/.npm-global`, …) | container layer | discarded at session exit |

Plugins installed via `/plugin install` live in the config volume, so they persist and are shared across all of that user's projects.

---

## Codex CLI

Same architecture, three differences:

1. **No auto-updater.** Codex must be updated via npm reinstall, so the version is baked at image build time and the launcher rebuilds the image when a new version ships (a cached no-op otherwise).
2. **Autonomy is config, not a flag.** Codex has two dials — approval policy and its own OS-level sandbox. Inside Docker, the container is the boundary and Codex's sandbox generally can't function anyway, so the standard container config is `approval_policy = "never"` + `sandbox_mode = "danger-full-access"`, persisted in `config.toml`. (Per-session equivalent: `codex --dangerously-bypass-approvals-and-sandbox`, alias `--yolo`.)
3. **Auth is device-code based.** `codex login --device-auth` prints a code you approve at chatgpt.com from any device — no localhost callback. Tokens land in `~/.codex` (volume-backed).

### Image

Create the directory and Dockerfile — `mkdir -p ~/codex-sandbox`, then save this as `~/codex-sandbox/Dockerfile`:

```dockerfile
# Codex CLI sandbox. Same philosophy as claude-sandbox.
# NOTE: Codex has no auto-updater — version is baked at build time.
# The launcher rebuilds when a new version ships.

FROM node:24-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl ca-certificates \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    jq ripgrep procps \
    && rm -rf /var/lib/apt/lists/*

# Docker CLI for the optional socket mount; see the Claude image above.
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/

ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo
# Downloaded to a file rather than piped into sh: a failed `curl | sh` exits 0
# because sh simply reads empty input, so a transient network blip silently
# installs nothing and only surfaces two commands later as a confusing
# "chmod: cannot access /usr/local/rustup". With && the download failure is fatal.
RUN curl -fsSL --retry 3 --retry-connrefused https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
    && rm -f /tmp/rustup-init.sh \
    && chmod -R a+rX ${RUSTUP_HOME} ${CARGO_HOME}

# UID/GID must match the host user (see the Claude Dockerfile note, including
# why an already-taken UID is renamed rather than treated as an error)
ARG UID=1001
ARG GID=1001
RUN set -eux; \
    if getent group "${GID}" >/dev/null; then \
        old_group="$(getent group "${GID}" | cut -d: -f1)"; \
        [ "$old_group" = agent ] || groupmod -n agent "$old_group"; \
    else \
        groupadd -g "${GID}" agent; \
    fi; \
    if getent passwd "${UID}" >/dev/null; then \
        old_user="$(getent passwd "${UID}" | cut -d: -f1)"; \
        [ "$old_user" = agent ] || usermod -l agent "$old_user"; \
        usermod -g "${GID}" -s /bin/bash agent; \
        old_home="$(getent passwd agent | cut -d: -f6)"; \
        [ "$old_home" = /home/agent ] || usermod -d /home/agent -m agent; \
    else \
        useradd -m -s /bin/bash -u "${UID}" -g "${GID}" agent; \
    fi

# Apptainer, optional: see the Claude Dockerfile note.
ARG WITH_APPTAINER=
ARG APPTAINER_VERSION=1.6.0
RUN if [ -n "${WITH_APPTAINER}" ]; then set -eux; \
        arch="$(dpkg --print-architecture)"; \
        curl -fsSL --retry 3 --retry-connrefused -o /tmp/apptainer.deb \
            "https://github.com/apptainer/apptainer/releases/download/v${APPTAINER_VERSION}/apptainer_${APPTAINER_VERSION}_${arch}.deb"; \
        apt-get update; \
        apt-get install -y --no-install-recommends /tmp/apptainer.deb; \
        rm -rf /tmp/apptainer.deb /var/lib/apt/lists/*; \
        : > /etc/subuid; : > /etc/subgid; \
    fi

# GitHub CLI; see the Claude Dockerfile note. Above Codex, so that a Codex
# release does not fetch it again.
RUN mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL --retry 3 --retry-connrefused https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update --error-on=any && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*
ENV GH_TELEMETRY=false GH_NO_UPDATE_NOTIFIER=1

# Codex autonomy, for every login. The container is the security boundary, so
# Codex's own OS-level sandbox is off and approvals are disabled. Codex reads
# this as a layer below ~/.codex/config.toml, so the config volume can still
# override it. It is here, and not only in that volume, because a volume
# nobody seeded would otherwise run Codex with approvals on and a sandbox it
# cannot set up in this container, and every --sandbox-profile login starts
# as one.
RUN mkdir -p /etc/codex \
    && printf '%s\n' 'approval_policy = "never"' 'sandbox_mode = "danger-full-access"' \
        > /etc/codex/config.toml

ENV CARGO_HOME=/home/agent/.cargo

# Writable (ephemeral) prefix, so the agent can `npm install -g` a tool; see
# the Claude Dockerfile note. Codex itself is not installed there.
ENV NPM_CONFIG_PREFIX=/home/agent/.npm-global

# The directories that back named volumes, made by the agent so that each
# volume is agent-owned at its first mount, and the default working directory.
# That one is only for a container run by hand: the launchers override it with
# `docker run -w`, mounting the project at the same path it has on the host so
# that each project keeps its own agent memory and session history.
USER agent
RUN mkdir -p /home/agent/.codex /home/agent/.cargo
WORKDIR /workspace
USER root

# Codex, under /opt/agent-sandbox and not in the agent's npm prefix. Keep this
# the last step that does any work, and CODEX_VERSION declared here and no
# earlier: the launcher rebuilds the image for every Codex release, and a
# build argument makes every RUN after its ARG line run again.
ARG CODEX_VERSION=latest
RUN HOME=/root npm install -g --prefix /opt/agent-sandbox/codex @openai/codex@${CODEX_VERSION} \
    && rm -rf /root/.npm

USER agent
# The agent's own prefix first: a `npm install -g` in a session wins.
ENV PATH=/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH
```

### Autonomy config

Save this as `~/codex-sandbox/config.toml` (seeded into the volume during setup):

```toml
approval_policy = "never"
sandbox_mode = "danger-full-access"
```

The image above writes the same two lines to `/etc/codex/config.toml`, which
Codex reads as a layer underneath the volume's own `config.toml`. The seeded
file is where you add settings of your own; the image's copy is what keeps a
config volume that was never seeded, such as a second login's, from running
with approvals on.

### Launcher

Save this as `~/.local/bin/codex-sandbox`, then `chmod 755 ~/.local/bin/codex-sandbox`:

```bash
#!/bin/bash
# codex-sandbox — run Codex CLI sandboxed in the current directory.
# The project is mounted at its host path for the same reason as in
# claude-sandbox above: Codex writes the cwd into every session rollout, so a
# fixed /workspace makes `codex resume` unable to tell projects apart.
# Codex has no self-updater: check the npm registry for a newer version and
# rebuild the image only when the version actually changed (tracked via an
# image label). Prints progress when rebuilding; silent when up to date.
# Uses jq if present, with a grep fallback so no host dependency is required.

# Where the Dockerfile directory created above lives — must be an absolute
# path, since this script runs from arbitrary project directories.
SANDBOX_SRC="${CODEX_SANDBOX_SRC:-$HOME/codex-sandbox}"

CONFIG_VOL="codex-config-$USER"
docker volume create "$CONFIG_VOL" >/dev/null

LATEST=$(curl -fsSL https://registry.npmjs.org/@openai/codex/latest 2>/dev/null \
  | { jq -r .version 2>/dev/null || grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4; })

if [ -n "$LATEST" ] && [ "$LATEST" != "null" ]; then
  CURRENT=$(docker image inspect -f '{{index .Config.Labels "codex_version"}}' \
    "codex-sandbox-$USER" 2>/dev/null)
  if [ "$LATEST" != "$CURRENT" ]; then
    if [ -f "$SANDBOX_SRC/Dockerfile" ]; then
      echo "codex-sandbox: new Codex version $LATEST available (have: ${CURRENT:-none}); rebuilding image — this can take a minute..." >&2
      docker build -q --build-arg CODEX_VERSION="$LATEST" \
        --build-arg UID=$(id -u) --build-arg GID=$(id -g) \
        --label "codex_version=$LATEST" \
        -t "codex-sandbox-$USER" "$SANDBOX_SRC" >/dev/null \
        && echo "codex-sandbox: now on Codex $LATEST" >&2 \
        || echo "codex-sandbox: WARNING: rebuild failed; running existing image" >&2
    else
      echo "codex-sandbox: WARNING: Codex $LATEST available but Dockerfile not found at $SANDBOX_SRC (set CODEX_SANDBOX_SRC); running existing image" >&2
    fi
  fi
else
  echo "codex-sandbox: WARNING: npm version check failed; running existing image without update check" >&2
fi

# A terminal where there is one; in a pipe, a script or a cron job, none. With
# only the output redirected, no input either: the agent would wait for its end.
tty=-i; if [ -t 0 ]; then tty=; if [ -t 1 ]; then tty=-it; fi; fi

exec docker run $tty --rm --init \
  --name "codex-$USER-$(basename "$PWD")-$(date +%s)" \
  -v "$PWD:$PWD" -w "$PWD" \
  -v "$CONFIG_VOL:/home/agent/.codex" \
  -e "GIT_CONFIG_COUNT=2" \
  -e "GIT_CONFIG_KEY_0=user.name"  -e "GIT_CONFIG_VALUE_0=$(git config --get user.name)" \
  -e "GIT_CONFIG_KEY_1=user.email" -e "GIT_CONFIG_VALUE_1=$(git config --get user.email)" \
  --cap-drop=ALL \
  --security-opt=no-new-privileges \
  codex-sandbox-$USER codex "$@"
```

> The `GIT_CONFIG_*` block is the same one explained under the Claude launcher
> above, and for the same reason: without it `git commit` fails inside the
> container. The credential recipe there applies here unchanged.

> The default `SANDBOX_SRC` matches the `~/codex-sandbox` location used above;
> if you put the Dockerfile elsewhere, edit that line or export
> `CODEX_SANDBOX_SRC`. If launch-time version checks annoy you, move the
> check-and-rebuild block into a nightly cron and let the launcher just
> `docker run`. Note the version comparison relies on the `codex_version`
> image label: an image built without it (e.g., by the plain initial build
> below, or from an older version of these instructions) triggers one extra
> rebuild — mostly cache hits, quick — after which the label exists and
> up-to-date launches skip the build entirely.

### Setup (per user)

```bash
# 1. Initial build — per user, matching your UID (deliberate first build,
#    so the first login doesn't hide a slow image compile)
docker build --build-arg UID=$(id -u) --build-arg GID=$(id -g) \
  -t codex-sandbox-$USER ~/codex-sandbox

# 2. Verify the launcher is in place and executable (created above)
which codex-sandbox   # should print ~/.local/bin/codex-sandbox

# 3. Authenticate (one-time; device code, approve at chatgpt.com)
cd ~/some-project
codex-sandbox login --device-auth

# 4. Seed the autonomy config into the volume
#    (the chown matters: this helper runs as root, and without it the file —
#    or on a fresh volume, the whole directory — ends up root-owned and Codex
#    can't write its state DB)
docker run --rm -v "codex-config-$USER:/cfg" \
  -v "$HOME/codex-sandbox/config.toml:/src/config.toml:ro" \
  node:24-slim sh -c "cp /src/config.toml /cfg/ && chown -R $(id -u):$(id -g) /cfg"
```

### Daily use

```bash
cd ~/some-project
codex-sandbox            # full autonomy via config.toml; no flag needed
```

In tmux (note the command differs from the Claude version — no flag, since
autonomy comes from `config.toml`):

```bash
tmux new-session -s "codex-$(basename "$PWD")" -c "$PWD" \
  'codex-sandbox; ec=$?; \
   if [ $ec -ne 0 ]; then echo "exited with status $ec — press Enter to close"; read; fi'
```

Same mechanics as the Claude tmux section: you're attached immediately, `Ctrl-b d` detaches leaving it running, `tmux attach -t codex-<project>` reattaches, quitting Codex normally (`/exit`) ends the tmux session, and the pane waits for Enter only after an error exit. Add `-d` to start in the background without attaching.

There is no Remote Control equivalent for Codex — remote steering is SSH + tmux.

---

## A second login

The installed launchers do this with `--sandbox-profile NAME`. By hand it
starts as one changed line: a login, and everything the agent records under
it, lives in the config volume, so a different volume is a different account.

```bash
# in a copy of the launcher, e.g. ~/.local/bin/claude-sandbox-work
CONFIG_VOL="claude-profile-work-$USER"      # Codex: codex-profile-work-$USER
```

`docker volume create` makes the volume, Docker fills it from the image's own
`~/.claude` (or `~/.codex`) at the first mount, which is what leaves it owned
by the agent user, and the first run asks you to log in. Keep
`claude-local-$USER` as it is: the Claude Code binary holds no account, so
every login can share one copy. A Codex volume made this way has no
`config.toml`, and does not need one: the image's `/etc/codex/config.toml`
supplies the autonomy settings.

The name is `<agent>-profile-<name>-<user>`, not a suffix on the default
volume's name, because user names may contain dashes:
`claude-config-bob-work` could be bob's second login or the only login of a
user called `bob-work`.

### One memory for every Claude login

Left like that, the second login would start with no memory of any project.
Claude Code records memory and session history per project, under
`~/.claude/projects`, with file checkpoints, plans and large pastes in three
directories beside it. The installed launcher mounts those four directories
of the default login's volume over the second login's own, so a directory has
one memory whichever account opens it. Add to the `docker run` in the copy:

```bash
  --mount "type=volume,src=claude-config-$USER,dst=/home/agent/.claude/projects,volume-subpath=projects" \
  --mount "type=volume,src=claude-config-$USER,dst=/home/agent/.claude/file-history,volume-subpath=file-history" \
  --mount "type=volume,src=claude-config-$USER,dst=/home/agent/.claude/plans,volume-subpath=plans" \
  --mount "type=volume,src=claude-config-$USER,dst=/home/agent/.claude/paste-cache,volume-subpath=paste-cache" \
```

Two things to know. `volume-subpath` needs Docker Engine 26 or later. And
Docker refuses to mount a directory that does not exist yet, which is the case
for any of the four that Claude Code has not had a reason to create, so make
them first, as the agent user:

```bash
docker run --rm -v "claude-config-$USER:/home/agent/.claude" claude-sandbox-$USER \
  sh -c 'cd /home/agent/.claude && mkdir -p projects file-history plans paste-cache'
```

Mount the four directories, never the default volume itself: that would put
one account's credentials inside another account's session. Codex has no
equivalent; its memory is tied to its session database.

---

## Under Apptainer, by hand

Where Docker is not allowed, the same sandbox runs under [Apptainer](https://apptainer.org/), unprivileged. The installers do all of this with `--runtime apptainer` (see [Docker or Apptainer?](https://llm-sandbox.readthedocs.io/en/latest/get-started/engines.html)); this is what they do, for anyone who wants to read it first or build it themselves. It needs Linux and Apptainer 1.2 or later.

### Image

An Apptainer image is built from a definition file. The sandbox's are not written by hand: each is the Dockerfile above, translated step for step, with the steps that exist for Docker alone left out (the UID rename, the Docker CLI, the volume mount points) and what only Apptainer needs added (the proxy and relay described below, and a `%runscript`). In the Dockerfiles the installer writes, the Docker-only steps are the ones under a `# @docker-only` comment. The generated files are published beside the installers:

```bash
mkdir -p ~/.local/share/agent-sandbox/apptainer && cd ~/.local/share/agent-sandbox/apptainer
chmod 700 .
curl -fsSLO https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.def
curl -fsSLO https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.def

# The steps download into /tmp and run what they downloaded. Give them one
# of the build's own: `apptainer build` would hand them the machine's.
T=$(mktemp -d) && mkdir "$T/tmp" "$T/var-tmp"
apptainer build --fakeroot --ignore-fakeroot-command --bind "$T/tmp:/tmp" --bind "$T/var-tmp:/var/tmp" claude.sif claude.def
apptainer build --fakeroot --ignore-fakeroot-command --bind "$T/tmp:/tmp" --bind "$T/var-tmp:/var/tmp" codex.sif codex.def
rm -r "$T"
```

The two binds matter on a machine that others use: under Docker a build step's `/tmp` is the build's own, and the steps were written for that. Both flags matter too. `--fakeroot` builds as you, in a user namespace, and works for an account with no subordinate ID range as well as for one with. `--ignore-fakeroot-command` keeps Apptainer from binding the *host's* `fakeroot` program into the build, which fails whenever the host's C library is newer than the image's. Build on a local disk: point `APPTAINER_TMPDIR` at a directory under `/tmp` if your home is a network filesystem. Check the result before trusting it (`apptainer exec --containall claude.sif claude --version`): a build has been seen to succeed with nothing in the image, which is why every step in the definition file tests its own exit status.

Codex is not in `codex.sif`. An Apptainer image cannot be rebuilt one layer at a time, and Codex ships several times a week, so it is installed into a directory of the host and bound in read-only at `/opt/agent-sandbox/codex`, where the image's `PATH` expects it.

### The system-call filter

Apptainer applies no system-call filter unless it is given one, and without one a session can create user namespaces and mount inside them. The sandbox uses Docker's own default profile, reshaped into the form Apptainer reads, one file per architecture:

```bash
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/src/assets/seccomp-apptainer-amd64.json -o seccomp-amd64.json   # or -arm64
```

Apptainer reads the file on the host, before the container exists, so it cannot be inside the image.

It differs from Docker's in what it lets `ioctl` do. Docker allows every request, because a container has a terminal of its own. `apptainer run` gives a session none, and leaves it on yours; input put there with `TIOCSTI` (or, on a virtual console, `TIOCLINUX`) would be read and run by your shell after it ended. The profile allows `ioctl` for every request but those two. That is the second line of defence: the first is that a session is not left on your terminal at all, as below.

It differs in three more rules, all for one purpose. Docker answers `clone3` with "not implemented", so that the C library falls back to `clone`, whose arguments a filter can read. Apptainer cannot be given that answer, so the profile has `clone3` under an action that gives the same one when nothing is attached to the process, and then keeps anything from being attached: `ptrace` may not ask for filter events (by `PTRACE_SETOPTIONS`, `PTRACE_SEIZE`, or x86's old request 21), and `seccomp` may not be asked for a listener on a filter of the session's own. Either would let a session wave its own `clone3` through, user namespace and all.

### A session

Apptainer's defaults are the opposite of a sandbox: left alone it gives a container your home directory, your environment and the host's network. Everything below is there to take one of those away.

```bash
#!/bin/bash
# One session of Claude Code under Apptainer, by hand.
STATE=~/.local/share/agent-sandbox/apptainer
mkdir -p "$STATE/claude-config" "$STATE/claude-local" && chmod 700 "$STATE/claude-config" "$STATE/claude-local"
S=$(mktemp -d /tmp/sandbox-session.XXXXXX)          # local disk, and private
mkdir "$S/sock" "$S/work" "$S/home"
mkfifo "$S/life.fifo"
exec 9<>"$S/life.fifo"                              # held open for as long as this script lives

# Nothing of the host's home, environment, processes or site binds; no shell
# evaluation of a variable's value; no capability a site grants.
BASE=(--containall --no-eval --no-privs --no-mount 'bind-paths,hostfs')

# The proxy: the session's only way out. It runs on the host's network, from
# the same image, and ends when descriptor 9 closes, which is when this script
# does. It must not inherit that descriptor (9>&-), or it holds its own
# lifeline open for ever. setsid keeps Ctrl-C in the terminal away from it.
setsid apptainer exec "${BASE[@]}" \
    --bind /etc/resolv.conf:/etc/resolv.conf:ro --bind /etc/hosts:/etc/hosts:ro \
    --bind "$S/sock:/egress" --bind "$S/life.fifo:/egress-life" \
    "$STATE/claude.sif" \
    node /opt/agent-sandbox/egress-proxy.js --socket /egress/e.sock --lifeline /egress-life \
    > "$S/proxy.log" 2>&1 9>&- < /dev/null &
for _ in {1..300}; do [ -e "$S/sock/ready" ] && break; sleep 0.1; done
[ -e "$S/sock/ready" ] || { cat "$S/proxy.log"; rm -rf "$S"; exit 1; }

# The host's /sys, read-only, and each filesystem mounted under it: left as
# Apptainer binds it, your own control groups are there to be written.
SYS=(--mount type=bind,source=/sys,destination=/sys,ro)
while read -r m; do
    [ ! -e "$m" ] || SYS+=(--mount "type=bind,source=$m,destination=$m,ro")
done < <(awk '$5 ~ /^\/sys\// { print $5 }' /proc/self/mountinfo | sort -u)

# The session: no network of its own, the filter, a home and a /tmp of its
# own on disk, the project at its own path, and the proxy's socket read-only.
# The image's runscript starts a relay on 127.0.0.1:3128 to that socket.
P=http://127.0.0.1:3128
export APPTAINERENV_HTTPS_PROXY=$P APPTAINERENV_HTTP_PROXY=$P \
    APPTAINERENV_https_proxy=$P APPTAINERENV_http_proxy=$P \
    APPTAINERENV_NO_PROXY=localhost,127.0.0.1,::1 APPTAINERENV_NODE_USE_ENV_PROXY=1
RUN=(apptainer run "${BASE[@]}" --net --network=none "${SYS[@]}" \
    --security "seccomp:$STATE/seccomp-amd64.json" \
    --workdir "$S/work" --home "$S/home:/home/agent" \
    --bind "$STATE/claude-config:/home/agent/.claude" \
    --bind "$STATE/claude-local:/home/agent/.local" \
    --bind "$S/sock:/egress:ro" \
    --bind "$PWD:$PWD" --pwd "$PWD" \
    "$STATE/claude.sif" claude "$@")

# On a terminal of its own, which script(1) makes, and never on yours. On
# yours it could stop this script with a signal to its process group, and go
# on reading what you then typed at your shell. With input or output
# redirected it gets no terminal at all.
if [ -t 0 ] && [ -t 1 ]; then
    SHELL=/bin/bash script -qec "$(printf '%q ' "${RUN[@]}")" /dev/null 9>&-
    rc=$?
else
    setsid --wait "${RUN[@]}" < /dev/null 2>&1 9>&- | cat 9>&-
    rc=${PIPESTATUS[0]}
fi

exec 9>&-                                           # the proxy sees its lifeline close, and exits
chmod -R u+w "$S"; rm -rf "$S"
exit $rc
```

What the installed launcher does beyond this, and why it is worth having:

- It starts `apptainer` with **nothing of your shell's environment** but `PATH`, `HOME`, `TERM`, `USER`, `LANG` and `XDG_RUNTIME_DIR`. A module system on a cluster exports `APPTAINER_BIND`, `APPTAINERENV_*` and more, and `--containall` does not keep those out. The script above inherits whatever your shell has.
- It passes binds as `--mount type=bind,"source=...","destination=..."`, because `--bind` splits a path at its commas and colons, and every variable as `APPTAINERENV_NAME`, never `--env`, which splits a value at its commas.
- It closes **every** descriptor above 2 for the proxy and for the session, not only the one it opened itself: Apptainer hands whatever it inherits to the container.
- It forwards the git identity and, with `--sandbox-git`, a credential, exported only in the process that becomes the session and never on a command line.
- It refuses a project, or an extra mount, that contains the directory the image and the logins are in, or is inside it, by whatever name it is reached. The script above mounts whatever directory it is started in: started in your home directory, it hands over your home directory.
- It refuses to start a session at all if the proxy does not come up, as the script does, and it never retries without `--net --network=none` or without the filter.
- It ends the session when it ends itself, whatever ended it: a session that ignores being asked is killed, and a process beside it does the same when the launcher is killed outright or its terminal closes. What is left in `/tmp` even so is removed by a later launch, by a lock and not by a process ID.
- It passes redirected input through to the session, and an interrupt; the script above does neither. Files and pipes of yours go through a pipe of its own each way, as output does above: a session that has a file of yours open can open it again through `/proc/self/fd`, to write to what it was given to read, and the reading end of a pipe opened again that way is its writing end.
- It makes every filesystem mounted below a read-only bind read-only too, as it does those under `/sys`: read-only does not reach a mount under a mount.
- It starts the proxy under the session's filter as well (`--security seccomp:`); the script above starts it without, and nothing the proxy does needs more.
- It asks a container, before every session, whether it is under the filter (a file that says nothing, `{}`, is taken by Apptainer for no filter at all), and whether it was given a process namespace and an IPC namespace of its own, and starts nothing where it was not. With `--sandbox-apptainer` the container that tries a namespace is asked the same about the nested filter, which is the one that session gets. `--containall` asks for both and a site's `apptainer.conf` can refuse either (`allow pid ns = no`); Apptainer then only warns. The `hostfs` in `--no-mount` above is for a third such setting, `mount hostfs = yes`, which that option does switch off.
- It gives the session an `/etc/hosts` that names its own loopback (`127.0.0.1 localhost`); the image's is empty, and the script above leaves it so.
- It probes for a GPU (`--nv`) and, for `--sandbox-apptainer`, swaps in the second filter and binds `/dev/fuse`.
- It installs Codex, and each new release of it, into `codex-bin/` beside the image.
- It keeps what Claude Code records per project (`projects`, `file-history`, `plans`, `paste-cache`) in a directory of its own, `claude-shared/`, and binds each of the four into every session over the login's own, so that every login shares them. They are not inside a login's directory because Apptainer follows a link at the source of a bind, and a session can write its login's directory: one session could leave a link there for the next one's bind to follow out of the sandbox. The script above keeps them in the login, where the launcher will not look for them.

The proxy carries `CONNECT` and nothing else: https works, plain `http://` is refused, and so are the host's loopback and, unless it is started with `--host-services`, every address the host itself has. It is in the image (`/opt/agent-sandbox/egress-proxy.js`) and readable there.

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
- **Multiple users (shared rootful Docker):** the `$USER`-namespaced volumes prevent *accidental* cross-user interference. They do **not** prevent deliberate access: anyone in the `docker` group can mount anyone's volume, because docker-group membership on a rootful daemon is root-equivalent. Treat this configuration as *collision-proof, not confidential*. If users on the box aren't mutually trusted with each other's agent credentials, use Apptainer instead (below), which keeps each login in a directory only its owner can read. Rootless Docker is no way round it: there your user ID belongs to somebody else inside a container, and a session can read your project and not change it.
- **Why images are per-user too:** the container's `agent` user must have *your* UID, or the bind-mounted project (owned by you on the host) isn't writable from inside — the agent will report something like "couldn't save, /home/you/dev/thing is owned by UID 1003 but this session runs as UID 1001." That's why every build command passes `--build-arg UID=$(id -u) --build-arg GID=$(id -g)` and tags the image `*-$USER`. Docker layer caching keeps this cheap: users with identical Dockerfiles share all layers up to the `useradd`.
- **Troubleshooting UID mismatches on existing volumes:** if you built an image before setting the UID args (or your UID changed), your volumes may contain files owned by the old UID and the agent can't write its own config. Symptoms include the `... is owned by UID X but this session runs as UID Y` message, and for Codex specifically a startup failure like `unable to open database file` for `~/.codex/state_5.sqlite` plus `could not create PATH aliases: Permission denied` — that means the *image's* agent UID and the *volume's* file ownership disagree. Verify with `docker run --rm codex-sandbox-$USER id -u` (should print your `id -u`). Fix by rebuilding the image with the UID build-args, then chowning the volumes in place without losing auth:
  ```bash
  docker run --rm -v "claude-config-$USER:/v" alpine chown -R "$(id -u):$(id -g)" /v
  docker run --rm -v "claude-local-$USER:/v"  alpine chown -R "$(id -u):$(id -g)" /v
  docker run --rm -v "codex-config-$USER:/v"  alpine chown -R "$(id -u):$(id -g)" /v
  ```
  If Codex still reports a damaged database after the ownership fix, delete its state DB (auth is in `auth.json`, unaffected): `docker run --rm -v "codex-config-$USER:/v" alpine sh -c 'rm -f /v/state_5.sqlite*'`

## Security notes

- **The container is the entire boundary.** In bypass/yolo mode, a prompt-injected or misbehaving session can do anything *inside* it: modify the mounted project, read the agent credentials in its volume, and reach the open network. Only run against repositories you trust.
- **Never mount host secrets** (`~/.ssh`, cloud credential files, `~/.gitconfig` with tokens) into the container. Pass git identity and, when the agent genuinely needs to push, a git credential as *environment* instead — resolved on the host, for one session. The Launcher sections above show both.
- **A forwarded git credential is a real grant.** Scope it to the remote's host (the `credential.https://<host>.helper` form above), and remember that within that host the token's own permissions apply. An autonomous session that is prompt-injected can use it or exfiltrate it, since egress is open. Prefer a fine-grained, revocable token, and pass none at all when the agent only needs to commit locally.
- **Egress is unrestricted by default** in these launchers. For defense against exfiltration, adapt the default-deny firewall from Anthropic's [reference devcontainer](https://github.com/anthropics/claude-code/tree/main/.devcontainer) (`init-firewall.sh` + `NET_ADMIN`/`NET_RAW` caps) — and be prepared to maintain a domain allowlist for package registries your projects use.
- **No Docker socket, no privileged flags.** The images contain a Docker client and nothing for it to reach: no socket is mounted. Mounting the host Docker socket into an autonomous agent's container is a sandbox escape (root-equivalent on rootful daemons). Keep it out, or make it a conscious opt-in.
- **Non-root inside the container** (`agent` user) is required by Claude Code's bypass flag and is good hygiene for both agents regardless.
- **Under Apptainer, nothing is on by default.** Every option in [the session above](#a-session) removes something a plain `apptainer run` would have handed over. Leave one out and the result still runs, and is no longer a sandbox: without `--containall` the agent has your home directory, without `--net --network=none` it has the host's loopback, without `--security seccomp:` it can make itself root in a namespace. Use the installed launcher unless you have a reason not to.

## References

- The installers that automate all of this: [README.md](README.md)
- Claude Code dev container docs: https://code.claude.com/docs/en/devcontainer
- Anthropic reference devcontainer (firewall, hardened example): https://github.com/anthropics/claude-code/tree/main/.devcontainer
- Claude Code permission modes: https://code.claude.com/docs/en/permission-modes
- Codex CLI: https://github.com/openai/codex
- Remote Control + bypass incompatibility: https://github.com/anthropics/claude-code/issues/31908
