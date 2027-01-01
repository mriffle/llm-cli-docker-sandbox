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

@test "images: gh is installed for both formats, below the toolchains and above the agent, and reports nothing" {
    local f gh
    for f in "$CLAUDE_DF" "$CODEX_DF"; do
        run walk "$f"
        assert_success
        # Its place decides what is rebuilt: Rust and Apptainer stay cached
        # when it is added, and a Codex release does not fetch it again.
        gh=$(printf '%s\n' "$output" | grep -n '^shared root RUN .*/etc/apt/keyrings' | cut -d: -f1)
        [ -n "$gh" ] || fail_with "$f: no step both formats share installs gh"
        [ "$(printf '%s\n' "$output" | grep -n -e 'RUN .*rustup' -e 'RUN .*WITH_APPTAINER' | tail -1 | cut -d: -f1)" -lt "$gh" ] \
            || fail_with "$f: gh is installed before a toolchain"
        [ "$(printf '%s\n' "$output" | grep -n -e 'RUN .*claude\.ai' -e 'ARG CODEX_VERSION' | head -1 | cut -d: -f1)" -gt "$gh" ] \
            || fail_with "$f: gh is installed after the agent"
        # With GitHub's index out of reach a plain update succeeds, and
        # Debian's gh, years older, is installed in its place.
        assert_file_contains "$f" 'apt-get update --error-on=any && apt-get install -y --no-install-recommends gh '
        grep -qx 'ENV GH_TELEMETRY=false GH_NO_UPDATE_NOTIFIER=1' "$f" || fail_with "$f: gh's usage reports are not off"
    done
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

# ---------------------------------------------------------------------------
# The Apptainer definition files, which tools/gen-def.sh translates from the
# Dockerfiles above (APPTAINER-PLAN.md, section 5.2). First the translator, on
# small Dockerfiles made here; then the two files it has generated.
# ---------------------------------------------------------------------------

CLAUDE_DEF="$REPO_ROOT/install/claude.def"
CODEX_DEF="$REPO_ROOT/install/codex.def"

# The least a stub can be.
write_stub() {
    cat > "$TESTDIR/stub.in" <<'STUB'
# @from

%post
    echo before
# @steps
    echo after

%environment
# @environment

%runscript
    exec "$@"
STUB
}

# translate <<'DOCKERFILE' ... : run the translator on the Dockerfile given on
# stdin, with the stub above.
translate() {
    cat > "$TESTDIR/Dockerfile"
    [ -f "$TESTDIR/stub.in" ] || write_stub
    run "$REPO_ROOT/tools/gen-def.sh" "$TESTDIR/Dockerfile" "$TESTDIR/stub.in"
}

# The %post section of $output, as a script.
post_of() { printf '%s\n' "$output" | awk '/^%post$/ { on = 1; next } /^%/ { on = 0 } on'; }

@test "translator: an ARG after an ENV of the same name is refused, since Docker keeps the ENV" {
    printf 'FROM a\nENV V=env\nARG V=arg\nRUN echo $V\n' > "$TESTDIR/D"
    run "$REPO_ROOT/tools/gen-def.sh" "$TESTDIR/D" "$REPO_ROOT/src/assets/codex.def.in"
    assert_failure
    assert_output_contains 'ARG V after an ENV of the same name'
    # The other way round is what both do.
    printf 'FROM a\nARG V=arg\nENV V=env\nRUN echo $V\n' > "$TESTDIR/D"
    run "$REPO_ROOT/tools/gen-def.sh" "$TESTDIR/D" "$REPO_ROOT/src/assets/codex.def.in"
    assert_success
}

@test "translator: FROM, RUN, ENV and ARG become a definition file" {
    translate <<'EOF_DF'
# A header nobody needs twice.

FROM debian:12

# why one
RUN one \
    && two

ARG WITH_X=
ARG X_VERSION=1.2.3
ENV A=/a B=/b
EOF_DF
    assert_success
    [ "$output" = 'Bootstrap: docker
From: debian:12

%post
    echo before
    # why one
    ( one \
    && two
    )
    [ $? -eq 0 ] || exit 1

    export WITH_X=""
    export X_VERSION="1.2.3"
    export A="/a" B="/b"
    echo after

%environment
    export A="/a"
    export B="/b"

%runscript
    exec "$@"' ] || fail_with "not the translation expected"
}

@test "translator: an ENV set twice is exported twice, in place, and its last value is the session's" {
    # CARGO_HOME is /usr/local/cargo while rustup installs and the agent's
    # own afterwards. A step between the two must see the first.
    translate <<'EOF_DF'
FROM debian:12
ENV CARGO_HOME=/usr/local/cargo RUSTUP_HOME=/usr/local/rustup
RUN echo "during: $CARGO_HOME"
ENV CARGO_HOME=/home/agent/.cargo
ENV PATH=/home/agent/.cargo/bin:$PATH
RUN echo "after: $CARGO_HOME"
EOF_DF
    assert_success
    [ "$(printf '%s\n' "$output" | grep -n 'CARGO_HOME' | cut -d: -f2- | sed 's/^ *//')" = 'export CARGO_HOME="/usr/local/cargo" RUSTUP_HOME="/usr/local/rustup"
( echo "during: $CARGO_HOME"
export CARGO_HOME="/home/agent/.cargo"
( echo "after: $CARGO_HOME"
export CARGO_HOME="/home/agent/.cargo"' ] || fail_with "CARGO_HOME is not exported at both points and last in %environment"
    # In %environment each name once, in the order first set, with $PATH left
    # for the session's shell to fill in.
    [ "$(printf '%s\n' "$output" | awk '/^%environment$/ { on = 1; next } /^%/ { on = 0 } on && NF')" = '    export CARGO_HOME="/home/agent/.cargo"
    export RUSTUP_HOME="/usr/local/rustup"
    export PATH="/home/agent/.cargo/bin:$PATH"' ] || fail_with "%environment is not the last value of each name"
    # And the script does what a Dockerfile would.
    post_of > "$TESTDIR/post.sh"
    run sh -e "$TESTDIR/post.sh"
    assert_success
    assert_output_contains "during: /usr/local/cargo"
    assert_output_contains "after: /home/agent/.cargo"
}

@test "translator: a marked block leaves nothing behind, its arguments and its comments included" {
    translate <<'EOF_DF'
FROM debian:12

RUN echo kept-one

# This explains the step below, which is not coming.
# So it does not come either.
# @docker-only: an image is built for one UID only under Docker.
ARG UID=1001
ARG GID=1001
RUN set -eux; \
    groupadd -g "${GID}" agent; \
    useradd -u "${UID}" -g "${GID}" agent
USER agent
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
WORKDIR /workspace
USER root

# stays with kept-two
RUN echo kept-two
EOF_DF
    assert_success
    [ "$(post_of)" = '    echo before
    ( echo kept-one
    )
    [ $? -eq 0 ] || exit 1

    # stays with kept-two
    ( echo kept-two
    )
    [ $? -eq 0 ] || exit 1
    echo after' ] || fail_with "something of the marked block is in %post"
    # UID is read-only in bash: an assignment would stop %post where sh is bash.
    refute_output_contains 'UID'
    refute_output_contains 'GID'
    refute_output_contains 'docker:29-cli'
    refute_output_contains 'COPY'
}

@test "translator: USER, WORKDIR, ENTRYPOINT and CMD are dropped, with the comments above them" {
    translate <<'EOF_DF'
FROM debian:12
RUN echo step
USER agent
# Only the default, for a container run by hand.
WORKDIR /workspace

# about the entrypoint
ENTRYPOINT ["/opt/agent-sandbox/entrypoint"]
CMD ["claude"]
EOF_DF
    assert_success
    refute_output_contains 'agent'
    refute_output_contains 'workspace'
    refute_output_contains 'by hand'
    refute_output_contains 'about the entrypoint'
    refute_output_contains 'claude'
}

@test "translator: a step that fails stops the script, whichever way its body is written" {
    # The two ways a Dockerfile step fails. Copied bare into a script under
    # `set -e`, the first does not stop it; wrapped as `( body ) || exit 1`,
    # the second does not. Both built an image and reported success.
    local body
    for body in 'true && false && echo WENT-ON' 'set -e; false; echo WENT-ON' \
                'if true; then set -eux; false; echo WENT-ON; fi' 'false'; do
        translate <<EOF_DF
FROM debian:12
RUN $body
RUN echo NEXT-STEP-RAN
EOF_DF
        assert_success
        post_of > "$TESTDIR/post.sh"
        # As Apptainer runs %post, and as a careless shell would.
        run sh -e "$TESTDIR/post.sh"
        assert_failure
        refute_output_contains 'WENT-ON'
        refute_output_contains 'NEXT-STEP-RAN'
        refute_output_contains 'after'
        run sh "$TESTDIR/post.sh"
        assert_failure
        refute_output_contains 'NEXT-STEP-RAN'
    done
    # And one that succeeds goes on, keeping nothing of what it set.
    translate <<'EOF_DF'
FROM debian:12
RUN set -eu; cd /; leaked=yes
RUN echo "leaked=${leaked:-no} in $(pwd)"
EOF_DF
    post_of > "$TESTDIR/post.sh"
    mkdir -p "$TESTDIR/cwd"
    run sh -c 'cd "$1" && sh -e "$2"' _ "$TESTDIR/cwd" "$TESTDIR/post.sh"
    assert_success
    assert_output_contains "leaked=no in "
    refute_output_contains "leaked=no in /
"
    assert_output_contains 'after'
}

@test "translator: what it does not know stops it" {
    local line
    for line in 'COPY entrypoint /opt/entrypoint' 'ADD https://example.com/x /x' \
                'COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker' \
                'VOLUME /data' 'EXPOSE 80' 'LABEL a=b' 'SHELL ["/bin/bash", "-c"]' \
                'HEALTHCHECK CMD true' 'ONBUILD RUN true' 'STOPSIGNAL 9' 'run echo lowercase'; do
        translate <<EOF_DF
FROM debian:12
RUN echo fine
$line
EOF_DF
        assert_failure
        assert_output_contains 'gen-def: '
        assert_output_contains ':3: '
        refute_output_contains '%post'
    done
}

@test "translator: a Docker-only marker has to give its reason, and sit on its step" {
    translate <<'EOF_DF'
FROM debian:12
# @docker-only:
COPY a /a
EOF_DF
    assert_failure
    assert_output_contains 'must give its reason'
    translate <<'EOF_DF'
FROM debian:12
# @docker-only
COPY a /a
EOF_DF
    assert_failure
    translate <<'EOF_DF'
FROM debian:12
# @docker-only: a reason.

COPY a /a
EOF_DF
    assert_failure
    assert_output_contains 'no instruction directly below'
    translate <<'EOF_DF'
FROM debian:12
# @docker-only: a reason.
# another comment
COPY a /a
EOF_DF
    assert_failure
    translate <<'EOF_DF'
FROM debian:12
RUN echo fine
# @docker-only: a reason, and then the file ends.
EOF_DF
    assert_failure
}

@test "translator: a build argument that a shell cannot be given stops it" {
    local name
    for name in UID GID EUID PPID HOME PATH; do
        translate <<EOF_DF
FROM debian:12
ARG $name=1001
RUN echo fine
EOF_DF
        assert_failure
        assert_output_contains "ARG $name cannot become a shell variable"
    done
    # A default is required: an argument with none has no value under
    # Apptainer, where nothing passes one in.
    translate <<'EOF_DF'
FROM debian:12
ARG CODEX_VERSION
EOF_DF
    assert_failure
}

@test "translator: a value or a body that Docker and a shell read differently stops it" {
    local line
    for line in 'ENV A="two words"' 'ENV A=two\ words' 'ENV A b' 'ENV A=$(id)' 'ENV A=`id`' \
                'ENV A=$B' 'ENV A=${B}/x' 'ENV PATH=/x:${PATH:-/bin}' 'ARG A=$HOME' "ENV A='x'" \
                'ENV A=x;id' 'RUN ["echo", "exec form"]' 'RUN --mount=type=cache,target=/x echo' \
                'RUN cat <<EOT' 'FROM debian:12 AS build' 'FROM --platform=linux/amd64 debian:12'; do
        translate <<EOF_DF
FROM debian:12
$line
EOF_DF
        assert_failure
        assert_output_contains 'gen-def: '
    done
    # Docker removes a backslash-newline before the shell sees it, inside
    # quotes as anywhere else; a shell keeps it there.
    translate <<'EOF_DF'
FROM debian:12
RUN echo 'one \
    two'
EOF_DF
    assert_failure
    assert_output_contains 'inside a quoted string'
    # Docker drops a comment line inside a continued RUN; a shell would end
    # the command there.
    translate <<'EOF_DF'
FROM debian:12
RUN one \
    # why two
    && two
EOF_DF
    assert_failure
    assert_output_contains 'a comment line inside a RUN'
    # Quotes that close on the same line are fine, and so is an escaped one.
    translate <<'EOF_DF'
FROM debian:12
RUN printf '%s\n' 'a "b" c' "it's" \
    'if [ "$1" = x ]; then' \
    && echo \" done
EOF_DF
    assert_success
}

@test "translator: the stub is held to its three places, and to what Apptainer will read as written" {
    local d
    for d in '# @from' '# @steps' '# @environment'; do
        write_stub
        grep -v -x -F "$d" "$TESTDIR/stub.in" > "$TESTDIR/stub.tmp" && mv "$TESTDIR/stub.tmp" "$TESTDIR/stub.in"
        translate <<'EOF_DF'
FROM debian:12
RUN echo fine
EOF_DF
        assert_failure
        assert_output_contains "exactly one '$d' line"
        write_stub
        printf '%s\n' "$d" >> "$TESTDIR/stub.in"
        translate <<'EOF_DF'
FROM debian:12
RUN echo fine
EOF_DF
        assert_failure
    done
    write_stub
    printf '# @nonsense\n' >> "$TESTDIR/stub.in"
    translate <<'EOF_DF'
FROM debian:12
RUN echo fine
EOF_DF
    assert_failure
    assert_output_contains 'a line this script does not know'
    # A line starting with % opens a section wherever it stands, and {{ }}
    # is a template from Apptainer 1.2 on. Neither may come in by accident.
    write_stub
    printf '%%files\n    a b\n' >> "$TESTDIR/stub.in"
    translate <<'EOF_DF'
FROM debian:12
RUN echo fine
EOF_DF
    assert_success
    write_stub
    printf '%%notasection\n' >> "$TESTDIR/stub.in"
    translate <<'EOF_DF'
FROM debian:12
RUN echo fine
EOF_DF
    assert_failure
    assert_output_contains 'would open a section'
    write_stub
    translate <<'EOF_DF'
FROM debian:12
RUN echo '{{ version }}'
EOF_DF
    assert_failure
    assert_output_contains "template syntax"
}

# --- the two files it has generated ----------------------------------------

@test "definitions: the committed files are what the translator makes of the Dockerfiles today" {
    local agent
    for agent in claude codex; do
        run "$REPO_ROOT/tools/gen-def.sh" "$REPO_ROOT/src/assets/$agent.Dockerfile" "$REPO_ROOT/src/assets/$agent.def.in"
        assert_success
        printf '%s\n' "$output" | sed "s/@@VERSION@@/$(tr -d ' \r\n' < "$REPO_ROOT/VERSION")/g" > "$TESTDIR/$agent.def"
        cmp -s "$TESTDIR/$agent.def" "$REPO_ROOT/install/$agent.def" \
            || fail_with "install/$agent.def is stale: run tools/build.sh"
        refute_file_contains "$REPO_ROOT/install/$agent.def" '@@'
    done
}

@test "definitions: every shared step of the Dockerfile is there, and every one is fatal" {
    local f def n
    for f in claude codex; do
        def="$REPO_ROOT/install/$f.def"
        run walk "$REPO_ROOT/src/assets/$f.Dockerfile"
        n=$(printf '%s\n' "$output" | grep -c '^shared root RUN ')
        [ "$n" -ge 3 ]
        # Opened, closed and checked, as many times as there are steps.
        [ "$(grep -c '^    ( ' "$def")" -eq "$n" ] || fail_with "$def does not open $n steps"
        [ "$(grep -c '^    )$' "$def")" -eq "$n" ] || fail_with "$def does not close $n steps"
        [ "$(grep -c '^    \[ \$? -eq 0 \] || exit 1$' "$def")" -eq "$n" ] || fail_with "$def does not check $n steps"
        # The check is the very next line after the body closes.
        awk 'prev == "    )" && $0 != "    [ $? -eq 0 ] || exit 1" { bad = 1 } { prev = $0 } END { exit bad }' "$def" \
            || fail_with "$def: a step is closed without its status being tested on the next line"
        # Never the short form: a subshell on the left of || ignores set -e.
        ! grep -n -E '^[[:space:]]*\)[[:space:]]*\|\|' "$def" || fail_with "$def has a subshell followed by ||"
        ! grep -n -E '^    \( .*\)[[:space:]]*\|\|' "$def" || fail_with "$def has ( body ) || on one line"
        # Each step's first line is the Dockerfile's own.
        printf '%s\n' "$output" | sed -n 's/^shared root RUN //p' > "$TESTDIR/want"
        sed -n 's/^    ( //p' "$def" > "$TESTDIR/got"
        cmp -s "$TESTDIR/want" "$TESTDIR/got" || fail_with "$def: the steps are not the Dockerfile's shared ones, in order"
    done
}

@test "definitions: nothing of a Docker-only step came across" {
    local def
    for def in "$CLAUDE_DEF" "$CODEX_DEF"; do
        ! grep -n -E '(^|[[:space:];])(export[[:space:]]+)?(UID|GID)=' "$def" || fail_with "$def assigns UID or GID"
        ! grep -n -E 'docker:29-cli|usermod|useradd|groupadd|agent:agent|@openai/codex@|CODEX_VERSION' "$def" \
            || fail_with "$def carries part of a Docker-only step"
        ! grep -n -E '^[[:space:]]*(COPY|ADD|USER|WORKDIR|ENTRYPOINT|CMD|ARG|ENV|RUN)[[:space:]]' "$def" \
            || fail_with "$def has a Dockerfile instruction left in it"
        refute_file_contains "$def" '@docker-only: '
    done
    # The native install into the agent's home is Docker's; the seed is not.
    refute_file_contains "$CLAUDE_DEF" 'HOME=/home/agent bash'
    assert_file_contains "$CLAUDE_DEF" 'HOME=/opt/agent-sandbox/claude-home bash /tmp/claude-install.sh latest'
    assert_file_contains "$CLAUDE_DEF" '> /opt/agent-sandbox/entrypoint'
    assert_file_contains "$CODEX_DEF" "> /etc/codex/config.toml"
}

@test "definitions: apt is told it has one user before the first apt-get, and node's user is gone" {
    local def override first
    for def in "$CLAUDE_DEF" "$CODEX_DEF"; do
        override=$(grep -n "APT::Sandbox::User \"root\";' > /etc/apt/apt.conf.d/" "$def" | head -1 | cut -d: -f1)
        first=$(grep -n 'apt-get' "$def" | head -1 | cut -d: -f1)
        [ -n "$override" ] && [ -n "$first" ] && [ "$override" -lt "$first" ] \
            || fail_with "$def: the apt override is not before the first apt-get"
        assert_file_contains "$def" 'if getent passwd node >/dev/null; then userdel node || exit 1; fi'
        assert_file_contains "$def" '    umask 022'
    done
}

@test "definitions: the session's environment is the Dockerfile's last word on each name" {
    [ "$(awk '/^%environment$/ { on = 1; next } /^%/ { on = 0 } on && NF' "$CLAUDE_DEF")" = '    export RUSTUP_HOME="/usr/local/rustup"
    export CARGO_HOME="/home/agent/.cargo"
    export GH_TELEMETRY="false"
    export GH_NO_UPDATE_NOTIFIER="1"
    export NPM_CONFIG_PREFIX="/home/agent/.npm-global"
    export PATH="/home/agent/.local/bin:/opt/agent-sandbox/claude-seed:/home/agent/.npm-global/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH"
    export CLAUDE_CONFIG_DIR="/home/agent/.claude"' ] || fail_with "the Claude image's environment has changed"
    [ "$(awk '/^%environment$/ { on = 1; next } /^%/ { on = 0 } on && NF' "$CODEX_DEF")" = '    export RUSTUP_HOME="/usr/local/rustup"
    export CARGO_HOME="/home/agent/.cargo"
    export GH_TELEMETRY="false"
    export GH_NO_UPDATE_NOTIFIER="1"
    export NPM_CONFIG_PREFIX="/home/agent/.npm-global"
    export PATH="/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH"' ] \
        || fail_with "the Codex image's environment has changed"
    # While rustup installs, cargo's home is still the image's own.
    local def before rustup after
    for def in "$CLAUDE_DEF" "$CODEX_DEF"; do
        before=$(grep -n -x '    export RUSTUP_HOME="/usr/local/rustup" CARGO_HOME="/usr/local/cargo"' "$def" | cut -d: -f1)
        rustup=$(grep -n 'sh /tmp/rustup-init.sh -y' "$def" | cut -d: -f1)
        after=$(grep -n -x '    export CARGO_HOME="/home/agent/.cargo"' "$def" | head -1 | cut -d: -f1)
        [ -n "$before" ] && [ -n "$rustup" ] && [ -n "$after" ] && [ "$before" -lt "$rustup" ] && [ "$rustup" -lt "$after" ] \
            || fail_with "$def: cargo's home is not set around the rustup step as in the Dockerfile"
    done
}

@test "definitions: the optional Apptainer step is one line away from on" {
    # A definition file takes no build argument. The installer turns the step
    # on by rewriting this line, so there has to be exactly one of it.
    local def
    for def in "$CLAUDE_DEF" "$CODEX_DEF"; do
        [ "$(grep -c -x '    export WITH_APPTAINER=""' "$def")" -eq 1 ] \
            || fail_with "$def does not have the one WITH_APPTAINER line the installer rewrites"
        [ "$(grep -c 'export WITH_APPTAINER=' "$def")" -eq 1 ]
        assert_file_contains "$def" '( if [ -n "${WITH_APPTAINER}" ]; then set -eux; \'
        assert_file_contains "$def" ': > /etc/subuid; : > /etc/subgid; \'
    done
}

@test "definitions: the proxy and the relay are in the image, byte for byte" {
    local def f
    for def in "$CLAUDE_DEF" "$CODEX_DEF"; do
        for f in egress-proxy.js egress-relay.js; do
            awk -v open="    cat > /opt/agent-sandbox/$f <<'SANDBOX_FILE_END' || exit 1" '
                $0 == open { on = 1; next }
                on && $0 == "SANDBOX_FILE_END" { exit }
                on' "$def" > "$TESTDIR/$f"
            cmp -s "$TESTDIR/$f" "$REPO_ROOT/src/assets/$f" || fail_with "$def does not carry $f as it is in src/assets"
        done
        assert_file_contains "$def" 'mkdir -p /home/agent /egress || exit 1'
        # The directory is made by the lines that write into it. In the Codex
        # image no shared step makes it, and a real build stopped there.
        [ "$(grep -n -x '    mkdir -p /opt/agent-sandbox || exit 1' "$def" | cut -d: -f1)" -lt \
          "$(grep -n -F 'cat > /opt/agent-sandbox/egress-proxy.js' "$def" | cut -d: -f1)" ] \
            || fail_with "$def writes the proxy before /opt/agent-sandbox is sure to exist"
        assert_file_contains "$def" 'chmod -R a+rX /opt/agent-sandbox || exit 1'
    done
}

@test "definitions: the runscript starts the relay, waits for it, and hands over" {
    local def
    for def in "$CLAUDE_DEF" "$CODEX_DEF"; do
        awk '/^%runscript$/ { on = 1; next } /^%/ { on = 0 } on' "$def" > "$TESTDIR/runscript"
        # What Apptainer set for this session must not become the bind list
        # of an Apptainer the agent starts (--sandbox-apptainer).
        assert_file_contains "$TESTDIR/runscript" 'unset APPTAINER_BIND SINGULARITY_BIND'
        assert_file_contains "$TESTDIR/runscript" 'if [ -S /egress/e.sock ]; then'
        assert_file_contains "$TESTDIR/runscript" 'node /opt/agent-sandbox/egress-relay.js /egress/e.sock'
        assert_file_contains "$TESTDIR/runscript" 'require("net").connect(3128, "127.0.0.1")'
        # It is a script a shell accepts.
        sh -n "$TESTDIR/runscript" || fail_with "$def: the runscript does not parse"
    done
    awk '/^%runscript$/ { on = 1; next } /^%/ { on = 0 } on' "$CLAUDE_DEF" | tail -1 \
        | grep -q -x '    exec /opt/agent-sandbox/entrypoint "\$@"' || fail_with "the Claude runscript does not end in the entrypoint"
    awk '/^%runscript$/ { on = 1; next } /^%/ { on = 0 } on' "$CODEX_DEF" | tail -1 \
        | grep -q -x '    exec "\$@"' || fail_with "the Codex runscript does not end in the command"
    # Codex is bound in by the launcher, and the image has the place for it.
    assert_file_contains "$CODEX_DEF" 'mkdir -p /opt/agent-sandbox/codex || exit 1'
}

@test "definitions: the runscript runs a command with no proxy, and stops when a relay cannot start" {
    # Run as a plain script: no socket at /egress/e.sock on this machine, so
    # no relay is wanted, and the command is the last thing it does.
    awk '/^%runscript$/ { on = 1; next } /^%/ { on = 0 } on' "$CODEX_DEF" > "$TESTDIR/runscript"
    [ ! -e /egress/e.sock ] || skip "this machine really has /egress/e.sock"
    run env APPTAINER_BIND=/a,/b sh "$TESTDIR/runscript" sh -c 'echo "ran with [${APPTAINER_BIND-unset}]"'
    assert_success
    [ "$output" = 'ran with [unset]' ] || fail_with "the runscript did not hand over cleanly"
}

@test "definitions: a %post section is a script a shell accepts" {
    local def
    for def in "$CLAUDE_DEF" "$CODEX_DEF"; do
        awk '/^%post$/ { on = 1; next } /^%/ { on = 0 } on' "$def" > "$TESTDIR/post.sh"
        sh -n "$TESTDIR/post.sh" || fail_with "$def: %post does not parse"
        # Sections, and nothing else, start a line with %.
        [ "$(grep '^%' "$def" | tr '\n' ' ')" = '%post %environment %runscript ' ] \
            || fail_with "$def: unexpected sections: $(grep '^%' "$def" | tr '\n' ' ')"
        refute_file_contains "$def" '{{'
        # The installers embed the file in a here-document of their own.
        refute_file_contains "$def" '__SANDBOX_ASSET_EOF__'
        [ "$(sed -n '/^Bootstrap: docker$/{n;p;}' "$def")" = 'From: node:24-slim' ] || fail_with "$def: not from the Dockerfile's base image"
    done
}

@test "images: a release's number is in nothing that an image is built from" {
    # It was in a comment, and every release had every image built again.
    local v f
    v=$(tr -d ' \r\n' < "$REPO_ROOT/VERSION")
    for f in "$CLAUDE_DF" "$CODEX_DF" "$REPO_ROOT"/src/assets/*.def.in "$REPO_ROOT"/src/assets/def-*.in; do
        refute_file_contains "$f" '@@VERSION@@'
    done
    for f in "$REPO_ROOT"/install/*.def; do refute_file_contains "$f" "v$v"; done
}
