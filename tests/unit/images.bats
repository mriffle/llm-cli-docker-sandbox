#!/usr/bin/env bats
# The shape of the two Dockerfiles, read without building them.
#
# The same files are to give a second image format its steps (APPTAINER-PLAN.md,
# sections 5.1 and 5.2), and that only works while they keep to a few rules:
# what the sandbox itself runs is outside the agent's home, every step the two
# formats share runs as root, and the steps that exist for Docker alone say
# so. The rules that protect a Docker user are here too: who makes the
# directories volumes are mounted on, and where the Codex install sits.

load '../helper'

setup() { common_setup; }
teardown() { common_teardown; }

CLAUDE_DF="$REPO_ROOT/src/assets/claude.Dockerfile"
CODEX_DF="$REPO_ROOT/src/assets/codex.Dockerfile"

# One line per instruction: "<docker-only|shared> <user> <the instruction's
# first line>". A `# @docker-only:` comment marks the instructions after it up
# to the next blank line; <user> is whoever a RUN at that point runs as.
walk() {
    awk '
        BEGIN { user = "root"; only = 0; cont = 0 }
        cont { cont = ($0 ~ /\\$/); next }
        /^[[:space:]]*$/ { only = 0; next }
        /^# @docker-only/ { only = 1; next }
        /^[[:space:]]*#/ { next }
        {
            if ($1 == "USER") user = $2
            printf "%s %s %s\n", (only ? "docker-only" : "shared"), user, $0
            cont = ($0 ~ /\\$/)
        }
    ' "$1"
}

@test "images: the walk reads a Dockerfile the way these tests need" {
    cat > "$TESTDIR/Dockerfile" <<'EOF'
FROM base
RUN one \
    && two

# why
# @docker-only: a reason.
ARG UID=1
USER agent
RUN three
USER root

RUN four
EOF
    run walk "$TESTDIR/Dockerfile"
    assert_success
    [ "$output" = 'shared root FROM base
shared root RUN one \
docker-only root ARG UID=1
docker-only agent USER agent
docker-only agent RUN three
docker-only root USER root
shared root RUN four' ] || fail_with "the walk misread the fixture"
}

@test "images: every step the two image formats share runs as root" {
    local f
    for f in "$CLAUDE_DF" "$CODEX_DF"; do
        run walk "$f"
        assert_success
        printf '%s\n' "$output" | grep '^shared ' | grep ' RUN ' > "$TESTDIR/shared" \
            || fail_with "$f has no shared RUN at all"
        ! grep -v '^shared root RUN ' "$TESTDIR/shared" \
            || fail_with "$f: a step outside every @docker-only block does not run as root"
    done
}

@test "images: every Docker-only marker gives its reason, and sits on the step it marks" {
    local f
    for f in "$CLAUDE_DF" "$CODEX_DF"; do
        grep -q '^# @docker-only' "$f" || fail_with "$f marks nothing as Docker-only"
        ! grep -n '^# @docker-only' "$f" | grep -v ':# @docker-only: [A-Za-z].*\.$' \
            || fail_with "$f: a marker without a reason written as a sentence"
        # Directly above an instruction: a blank line or another comment
        # after it would leave the marker covering nothing.
        ! awk 'prev ~ /^# @docker-only/ && ($0 ~ /^[[:space:]]*$/ || $0 ~ /^[[:space:]]*#/) { print FILENAME ": " prev }
               { prev = $0 }' "$f" | grep . \
            || fail_with "$f: a marker that is not directly above an instruction"
    done
}

@test "images: what only Docker can do is marked Docker-only" {
    local f
    for f in "$CLAUDE_DF" "$CODEX_DF"; do
        run walk "$f"
        # A COPY out of another image, the UID the image is built for, and
        # anything done as or for the agent user, who exists only here.
        ! printf '%s\n' "$output" | grep '^shared ' | grep -E ' (COPY|ADD) |ARG (UID|GID)=|agent:agent|usermod|useradd' \
            || fail_with "$f: a Docker-only step is not marked"
        printf '%s\n' "$output" | grep -q '^docker-only root COPY --from=docker:29-cli' \
            || fail_with "$f: the docker CLI copy is not marked"
        printf '%s\n' "$output" | grep -q '^docker-only root ARG UID=' \
            || fail_with "$f: the UID step is not marked"
    done
    run walk "$CODEX_DF"
    printf '%s\n' "$output" | grep -q '^docker-only root ARG CODEX_VERSION=' \
        || fail_with "the Codex version argument is not part of the marked install"
    printf '%s\n' "$output" | grep -q '^docker-only root RUN .*npm install -g .*@openai/codex@' \
        || fail_with "the Codex install is not marked, or does not run as root"
}

@test "images: a session still runs as the agent, in /workspace" {
    local f
    for f in "$CLAUDE_DF" "$CODEX_DF"; do
        run walk "$f"
        [ "$(printf '%s\n' "$output" | grep ' USER ' | tail -1 | cut -d' ' -f2)" = agent ] \
            || fail_with "$f does not end as the agent user"
        # Made while the agent is the user, so that it is the agent's.
        printf '%s\n' "$output" | grep -q ' agent WORKDIR /workspace$' \
            || fail_with "$f does not make /workspace as the agent"
    done
}

@test "images: the directories volumes are mounted on are made by the agent" {
    # Docker gives a new volume the owner of the directory it is mounted on.
    # Made by root, the volume is root's and the agent cannot save a login.
    run walk "$CLAUDE_DF"
    printf '%s\n' "$output" | grep -q '^docker-only agent RUN ' \
        || fail_with "nothing in the Claude image runs as the agent"
    awk '/^USER agent$/ { a = 1 } /^USER root$/ { a = 0 }
         a && /mkdir -p \/home\/agent\/\.claude \/home\/agent\/\.local\/bin \/home\/agent\/\.local\/share/ { ok = 1 }
         END { exit !ok }' "$CLAUDE_DF" || fail_with "the Claude mount points are not made as the agent"
    run walk "$CODEX_DF"
    printf '%s\n' "$output" | grep -q '^docker-only agent RUN mkdir -p /home/agent/.codex /home/agent/.cargo$' \
        || fail_with "the Codex mount points are not made as the agent"
}

@test "images: Claude Code is put into ~/.local by the agent, under the agent's home" {
    # Installed under another home and copied across, its links would point
    # back there, and every new volume would download Claude Code at launch.
    run walk "$CLAUDE_DF"
    printf '%s\n' "$output" | grep -q '^docker-only agent RUN curl .*https://claude.ai/install.sh' \
        || fail_with "the native install into ~/.local is not the agent's own, marked step"
    assert_file_contains "$CLAUDE_DF" 'HOME=/home/agent bash /tmp/claude-install.sh latest'
    # And the seed is a link made in that same step, not a second copy.
    assert_file_contains "$CLAUDE_DF" 'ln /home/agent/.local/share/claude/versions/* /opt/agent-sandbox/claude-seed/claude'
}

@test "images: what the sandbox itself runs is under /opt/agent-sandbox, not in the agent's home" {
    assert_file_contains "$CLAUDE_DF" 'ENTRYPOINT ["/opt/agent-sandbox/entrypoint"]'
    assert_file_contains "$CLAUDE_DF" '/opt/agent-sandbox/claude-seed/claude install'
    assert_file_contains "$CODEX_DF" 'npm install -g --prefix /opt/agent-sandbox/codex '
    local f
    for f in "$CLAUDE_DF" "$CODEX_DF" "$REPO_ROOT/MANUAL.md" "$REPO_ROOT/README.md"; do
        refute_file_contains "$f" '.claude-seed'
    done
    # On PATH: the volume's own Claude Code first, then the seed; and the
    # agent's npm prefix ahead of the Codex the image carries.
    assert_file_contains "$CLAUDE_DF" 'ENV PATH=/home/agent/.local/bin:/opt/agent-sandbox/claude-seed:'
    assert_file_contains "$CODEX_DF" 'ENV PATH=/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:'
}

@test "images: the seed has a step of its own that needs no agent user" {
    # The shared step that makes the seed where the Docker-only one did not.
    run walk "$CLAUDE_DF"
    printf '%s\n' "$output" | grep -q '^shared root RUN if \[ ! -x /opt/agent-sandbox/claude-seed/claude \]; then' \
        || fail_with "no shared step makes the seed"
    assert_file_contains "$CLAUDE_DF" 'HOME=/opt/agent-sandbox/claude-home bash /tmp/claude-install.sh latest'
    assert_file_contains "$CLAUDE_DF" 'rm -rf /opt/agent-sandbox/claude-home'
}

@test "images: npm's prefix is set in the environment, and no step writes ~/.npmrc" {
    local f
    for f in "$CLAUDE_DF" "$CODEX_DF"; do
        grep -qx 'ENV NPM_CONFIG_PREFIX=/home/agent/.npm-global' "$f" \
            || fail_with "$f does not set NPM_CONFIG_PREFIX"
        # As an instruction; the comment that explains the choice names it.
        ! grep -v '^[[:space:]]*#' "$f" | grep -q 'npm config set' \
            || fail_with "$f still writes npm's prefix into ~/.npmrc"
    done
}

@test "images: installing Codex is the last step that makes a layer" {
    # The launcher rebuilds this image for every Codex release. Whatever
    # comes after the install is rebuilt with it, every time.
    run walk "$CODEX_DF"
    assert_success
    local last
    last=$(printf '%s\n' "$output" | grep -E '^[a-z-]+ [a-z]+ (RUN|COPY|ADD|WORKDIR) ' | tail -1)
    case "$last" in
        *'npm install -g '*'@openai/codex@${CODEX_VERSION}'*) ;;
        *) fail_with "the last layer is not the Codex install: $last" ;;
    esac
}

@test "images: the Codex version is declared where it is used, not before" {
    # A build argument makes every RUN after its ARG line run again when the
    # value changes. At the top of the file, as it was until v1.8.1, each
    # Codex release reinstalled the toolchains too.
    run walk "$CODEX_DF"
    local n arg
    n=$(printf '%s\n' "$output" | grep -c -E ' (RUN|COPY|ADD|WORKDIR) ')
    arg=$(printf '%s\n' "$output" | grep -E ' (RUN|COPY|ADD|WORKDIR) | ARG CODEX_VERSION=' \
        | grep -n ' ARG CODEX_VERSION=' | cut -d: -f1)
    [ "$arg" = "$n" ] || fail_with "ARG CODEX_VERSION comes before step $arg of $n; only the last may follow it"
    [ "$(grep -c 'CODEX_VERSION' "$CLAUDE_DF")" -eq 0 ]
}
