# Install project tools

These are ready in every session:

- **Languages:** Python 3, Node.js, Rust, C and C++
- **Tools:** `git`, `gh`, `curl`, `jq`, `ripgrep`, `make`

Anything else a project needs, the agent installs **into the project's own directory**.
It has no root, so `apt-get install` does not work, and what it installs elsewhere is
gone when the session ends. In the project it stays.

## Tell the agent how

Copy this into `CLAUDE.md` (Claude Code) or `AGENTS.md` (Codex) in your project, and
change it to suit:

```markdown
## Toolchain conventions
- Python: use a venv (`python3 -m venv .venv`); bare pip installs are refused.
- Java: no system JVM. Install Temurin into ./.jdk:
    mkdir -p .jdk && curl -fsSL "https://api.adoptium.net/v3/binary/latest/21/ga/linux/x64/jdk/hotspot/normal/eclipse" | tar -xz -C .jdk --strip-components=1
  then export JAVA_HOME="$PWD/.jdk", PATH="$JAVA_HOME/bin:$PATH". Reuse existing ./.jdk.
- Other tools: static binaries go in ./.bin.
- Gitignore all of: .venv/ .jdk/ .bin/
- No root/sudo available; never attempt apt-get install.
```

:::{tip}
A virtual environment that you made *outside* the sandbox may not work inside, since its
Python is another one. Let the agent make its own, such as `.venv-sandbox`.
:::

## Change the image instead?

For something you need in every project, you can edit the image's definition and build
it yourself: see [the manual](https://github.com/mriffle/llm-cli-docker-sandbox/blob/main/MANUAL.md).
An upgrade puts the shipped file back and keeps yours beside it as a `.bak`. Try the
project's directory first; it is less to look after.
