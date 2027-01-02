---
paths:
  - "src/assets/*.Dockerfile"
  - "src/assets/*.def.in"
  - "src/assets/def-*.in"
  - "src/assets/codex.config.toml"
  - "tools/gen-def.sh"
  - "tests/unit/images.bats"
  - "tests/e2e/image-layout.bats"
---

# The images: Dockerfiles, definition files, volumes, rebuilds

A step is added to both images by adding it to the Dockerfile. A `.def` is never
edited: `tools/gen-def.sh` makes it, and stops at an instruction it does not know.

- **A Docker-only step** has `# @docker-only: <reason>` directly above it, which
  covers the instructions up to the next blank line. The markers ship in the
  installed Dockerfile on purpose.
- **What only Apptainer needs** is hand-written in `src/assets/<agent>.def.in` and
  the `def-*.in` fragments, whose `# @from`, `# @steps`, `# @environment` and
  `# @file PATH` lines the translator fills in.
- The translator is not shipped. It runs here and in CI, on macOS too: bash 3.2
  and BSD awk. The Dockerfiles do not bend to Apptainer (rule 8 of
  `APPTAINER-PLAN.md`, section 5.10), and MANUAL.md's copies match them.

## Steps that fail without saying so

- `useradd -u 1000` fails on `node:24-slim`, which ships a `node` user at 1000, the
  first non-root UID on most hosts. Rename the occupying identity.
- `curl … | sh` exits 0 when curl fails, because sh reads empty input. Download to
  a file and chain with `&&`.
- **`apt-get update` succeeds with a repository it could not reach**, and the
  install takes Debian's `gh` from 2023, in an image that stays cached.
  `--error-on=any` in any step that adds a repository.
- **`( body ) || exit 1` does not stop a `set -e` body.** On the left of `||`, or in
  an `if`, `-e` is ignored whatever the body sets; that holds for functions in our
  bash too. Bare, `a && b` does not stop either. Both built an empty image and
  reported success. The translator closes each `RUN` body and tests `$?` on a line
  of its own.
- **An image step that both formats need must not rely on a Docker-only step
  having run**, a directory it made for instance. The stand-in builds nothing:
  build anything under `*.def.in` for real before believing it
  (`tools/test.sh e2e-apptainer`).
- **`apptainer build` gives `%post` the host's `/tmp`**, and the steps download to
  fixed names there and run them: two users' builds collide, or one is fed by
  another. Every build binds a directory of its own over `/tmp` and `/var/tmp`
  (`BUILD_BINDS`), the manual's too.
- **Apptainer under `no-new-privileges` must not find subuid ranges**, or it maps
  IDs through the setuid `newuidmap`, which cannot gain privilege. The image's
  Apptainer step empties `/etc/subuid` and `/etc/subgid`.

## Volumes and owners

- **A new volume takes its owner from the image directory it is mounted on.** So
  `~/.claude`, `~/.local` and `~/.codex` are made by the agent user, in a step that
  runs as the agent; made by root, no login can be saved. Everything else runs as
  root, which is what lets Apptainer share the steps. Do not "tidy" this one.
- **Docker fills a volume from the image whenever the volume is empty, not
  only the first time.** A test that empties one to imitate an old one leaves a
  file in it (`touch ~/.local/bin/uv`).
- **Claude Code must be installed natively, never with npm.** An npm copy updates
  itself in the image layer, gone at the next start. Only the native install is
  in `~/.local`, the volume. Existing volumes never see the image's `~/.local`, so
  the entrypoint runs `claude install` from a seed outside the volumes when
  `~/.local/bin/claude` is missing. It acts only on `claude`, since probes run other
  commands in the same image. `autoUpdates: false` is harmless beside
  `installMethod: native` and `autoUpdatesProtectedForNative: true`.
- **The Claude Code seed is a hard link, and only while one step makes both
  names.** It is 300 MB. A later `chmod -R` or `chown -R` over either name copies it
  into that layer, and so does making the seed first and filling `~/.local` from
  it. `tests/e2e/image-layout.bats` checks.

## What is built again, and when

- **A build argument reruns every `RUN` after its `ARG` line.** `ARG CODEX_VERSION`
  is directly above the one step that uses it, and that step is the last that
  makes a layer, because the launcher rebuilds for each Codex release.
- **What decides on a rebuild must not change without a reason to.** Nothing an
  image is built from names the release (`tests/unit/images.bats`). An image a
  release leaves alone is noted as good for it (`good_for` beside the `.sif`).
- **Docker fetches a base image once.** It is asked for again (`--pull`) at an
  install or update when the image says its base is over 30 days old
  (`base_is_old`, the label `sandbox.base_fetched`), and never at a launch.
  `docker image inspect`'s own date is no help: a build out of the cache gets a new
  one. `--pull` alone is enough there, and lets the accounts of a machine share
  layers.
- **A name like `node:24-slim` stands for another image every week or two.** So an
  install or a refresh asks the registry what it stands for (`current_bases`), builds
  on exactly that, and writes it on the image (`sandbox.base_images`); every build in
  between, the launcher's for a new Codex among them, is on the same (`base_args`). By
  the name alone, the launcher took an old copy of the user's own, or what had been
  published since, and built the whole image at a launch. Never `docker pull` in place
  of this: that moves the user's own copy, which their other projects use.
