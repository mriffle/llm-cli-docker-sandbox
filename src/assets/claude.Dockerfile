# Sandbox image for running Claude Code with --dangerously-skip-permissions.
# Philosophy: sandbox skeleton plus everyday toolchains (C, Python, Rust) and
# the GitHub CLI.
# Anything else a project needs gets installed into that project's own
# directory (./.jdk, ./.bin, etc.) — resist adding it here.
#
# Managed by the agent-sandbox installer (v@@VERSION@@). Re-running the
# installer rewrites this file; local edits are backed up first, but the
# supported way to customise is to keep your own copy elsewhere and build
# with --src-dir.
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

# Docker CLI, for --sandbox-docker (Docker-out-of-Docker). Inert on its own:
# without the socket, which only that flag mounts, every command fails with
# "cannot connect to the Docker daemon". Copied from the official image rather
# than installed from Docker's apt repository — no key or source-list handling,
# and the multi-arch image gives the right binary on arm64 as well as amd64.
# The CLI is a static Go binary despite being built on Alpine, so it runs here.
# @docker-only: there is a Docker socket to hand to a session only under Docker.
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
# @docker-only: a Docker image is built for one user's UID; an Apptainer session runs as whoever starts it.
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

# Apptainer, for --sandbox-apptainer. Only when the installer is run with
# --with-apptainer: it adds about 200 MB that most sessions never use. Inert on
# its own, like the docker CLI above — in a session started without that flag
# it stops at "failed to create user namespace".
#
# From the project's own release, not Debian's, which does not package it; the
# .deb pulls in the rest (squashfuse and fuse-overlayfs come bundled).
#
# The agent's /etc/subuid and /etc/subgid ranges go, because with them
# Apptainer maps IDs through the setuid newuidmap, which no-new-privileges
# stops, and `apptainer build` and --fakeroot fail outright. Without them it
# maps the agent to root in the namespace directly, which needs no helper.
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
# Not logged in by itself: it takes its login from GH_TOKEN, which the
# launcher sets with --sandbox-git and at no other time. It reports its usage
# to GitHub unless told not to, and looks for a newer version of itself that
# nobody could install here, so both are off.
#
# Below the toolchains and above the agent, so that adding it reinstalls
# neither Rust nor Apptainer.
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
# in the environment, not with `npm config set`: that writes ~/.npmrc, and the
# setting has to hold wherever the home directory comes from.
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
# @docker-only: Docker fills a new volume from the image and gives it the image directory's owner; Apptainer binds directories of the host, and the entrypoint fills an empty one.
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

# The seed, for an image the step above did not already give one: the same
# installer, run as root under a home of its own that is removed again, with
# only the binary kept. Everything the sandbox itself needs at run time is
# under /opt/agent-sandbox and nowhere in the agent's home, because a session
# may get that home from outside the image.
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
