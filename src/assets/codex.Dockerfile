# Codex CLI sandbox. Same philosophy as claude-sandbox.
# NOTE: Codex has no auto-updater — version is baked at build time.
# The launcher rebuilds when a new version ships.
#
# Managed by the agent-sandbox installer (v@@VERSION@@). Re-running the
# installer rewrites this file; local edits are backed up first.

FROM node:24-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl ca-certificates \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    jq ripgrep procps \
    && rm -rf /var/lib/apt/lists/*

# Docker CLI for --sandbox-docker; see the Claude Dockerfile note. Inert until
# that flag mounts the socket.
# @docker-only: there is a Docker socket to hand to a session only under Docker.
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

# Apptainer, for --sandbox-apptainer, when the installer is run with
# --with-apptainer; see the Claude Dockerfile note, including why the agent's
# subuid and subgid ranges are removed.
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
# @docker-only: Docker gives a new volume the owner of the image directory it is mounted on; Apptainer binds directories of the host.
USER agent
RUN mkdir -p /home/agent/.codex /home/agent/.cargo
WORKDIR /workspace
USER root

# Codex, under /opt/agent-sandbox with the rest of what the sandbox itself
# runs, and not in the agent's npm prefix. Keep this the last step that does
# any work, and CODEX_VERSION declared here and no earlier: the launcher
# rebuilds the image for every Codex release, and a build argument makes every
# RUN after its ARG line run again. Declared at the top of the file, as it was
# until v1.8.1, each release reinstalled the toolchains as well.
# @docker-only: under Apptainer the launcher installs Codex into a directory of the host and binds it here, so that a Codex release does not mean building an image.
ARG CODEX_VERSION=latest
RUN HOME=/root npm install -g --prefix /opt/agent-sandbox/codex @openai/codex@${CODEX_VERSION} \
    && rm -rf /root/.npm

USER agent
# The agent's own prefix first: a `npm install -g` in a session wins, as it
# did when Codex shared that prefix.
ENV PATH=/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH
