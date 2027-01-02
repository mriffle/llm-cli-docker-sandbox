---
paths:
  - "src/lib/**"
  - "src/claude.sh"
  - "src/codex.sh"
  - "src/ps/lib.ps1"
  - "src/ps/claude.ps1"
  - "src/ps/codex.ps1"
  - "tests/integration/*-install.bats"
  - "tests/unit/lib.bats"
---

# Installing, upgrading, checking, uninstalling

The PowerShell installer mirrors this one: `powershell.md`, `written-twice.md`.

## What it prints, and where

- **stdout is a contract.** The `export PATH=…` line and nothing else, so that
  `eval "$(curl … | bash)"` works. Everything else goes to stderr; the docker build
  stream is the one that keeps leaking (`tee "$log" >&2` in `build_image`, and its
  like in `Invoke-Build`). PowerShell has a `-PrintPath` switch instead, since its
  success stream reaches `| iex` without stdout ever being redirected.
- **What comes before a question is not progress.** The list a purge shows, and
  the lines that say the way out of a failure, go through `warn_more`, not `say`,
  which `--quiet` shuts; in PowerShell straight to the error stream, not `Say`
  (`Show-PurgeVolumes`).
- **The installer asks its question of `/dev/tty`, never of its input**, which
  under `curl | bash` is the script. A test that pipes `y` answers nothing: use
  `no_terminal` for a question that goes unanswered, `--yes` for what follows a yes.
- Hash embedded assets with `asset_sha`, not `sha256_string`: `atomic_write`
  appends a newline that `$(cat <<EOF)` stripped, and nothing would ever compare as
  unchanged.

## PATH, and which launcher runs

- **`~/.bashrc` is not read by a login shell**, which a new Terminal window on
  macOS and every ssh session is. `login_rc_file` covers the second file, and the
  block guards itself, so both never stack an entry.
- **"Did I edit an rc file?" is not "is the launcher runnable?"** The second
  agent's install finds the marker and writes nothing. `PATH_NEEDS_RELOAD` goes by
  the *current* `$PATH`.
- **A manifest that remembers where the launcher is does not know what a
  typed name runs.** An older copy may be first on `PATH`, and then no release's
  fixes arrive. `shadowing_launcher` compares `command -v` with our own by `-ef`; an
  install warns, `--check` fails.

## The manifest

- **Where an install went is in its manifest, and the next run has to read
  it.** The flag wins, then (bash) the caller's `BIN_DIR` or `SRC_DIR`, then the
  manifest, then the default (`remembered_dir`, `Get-InstallDir`). A relative
  directory is made absolute before it is recorded (`from_here`). Codex's launcher
  finds its Dockerfile by the manifest's `dockerfile=` line, not by `src_dir=`, which
  a run for the other runtime moves.
- **What a file remembers is true of the day it was written.** v1.8.1 wrote
  directories into every manifest and never read them, so after a home had moved a
  plain upgrade went to the old path. A remembered directory is used only while it
  is a directory the account can write; otherwise the default is, and said. When
  code starts to read something an earlier release only wrote, ask what every copy
  already out there says.
- **A path read back from a manifest is a path only when it begins at the
  root.** v1.8.1 recorded `--prefix tools` as typed, and a later upgrade wrote into
  whatever project it was started in. A relative value is "not known"
  (`manifest_abs_or`), and nothing is removed by such a name.
- **A manifest written at the very end forgets what was done before a
  failure.** With `--runtime all` it is written after Docker's half as well.

## Deleting

A login is credentials: left behind with nothing that names them is as bad as
deleting the wrong thing. Do not make a purge cleverer than the rules below for
layouts nobody has (the owner's word).

- **`rm -rf` of a link removes the link.** A login kept on scratch space is one,
  and "removed" was said with the credentials still at the far end. The directory
  it leads to is deleted, then the link, and the list shows where it leads before
  the question. A link to the home directory, to where the logins are kept, or to
  anything above either is no login (`no_login_dir`). "Removed" is said only after
  looking. `remove_through` does the deleting, for the launcher as well. Links *inside* a login are not followed: a session can make those. A
  test needs a marker at the far end, or the lie passes.
- **What is deleted is what the user said yes to.** While the question waits a
  link can be put elsewhere, and with it what is deleted and what is left. The
  list is worked out again directly before the deleting, whole (`purge_look`),
  and where it differs nothing is deleted. Do not compare one thing at a time:
  that was tried, and each review found the next one.
- **A link that cannot be followed is not a plain directory, and not
  nothing.** A session can close its own login's directory, and scratch space may
  not be mounted here. `link_unread`: such a login is left, and said to be.
- **Two directories with two names can be one.** The download cache and the
  logins share a place when `XDG_CACHE_HOME` and `XDG_DATA_HOME` do, and two logins
  can be links into one. What shares its place with something else of the state
  directory is left, and said to be (`kept_beside`).
- **A purge that did not reach the logins must not read as one that did.** "No
  such volume" and "no Docker" are the same exit status. So Docker is asked for the
  list of volumes once, before anything is removed (`purge_find_vols`), and a list
  that fails is a Docker that does not answer: an install that is Docker's stops
  there. With no record of an install, logins are found by their names, in Docker and
  in the state directory: the manifest may be gone and the credentials not.
  Nothing is asked again before each removal, and a failure is judged by the
  list. In tests use `stopped_docker` and `hollow_docker`: `FAKE_DOCKER_INFO_RC`
  alone leaves a Docker that still deletes volumes.

## Checking a machine

- **Read a machine to explain a failure, never to predict one.** Whether an
  account can build is a trial build; whether a container is filtered,
  unprivileged and off the network is asked from inside one. `/proc/sys` and
  `/etc/apparmor.d` are read only after that has failed, and when they say nothing
  Apptainer's own error is shown.
- **A check made with the installed image answers for the image as well as
  the machine.** A damaged image is said to be the image, with the way out: remove
  the file and run the same command again. Not `--force`, which also puts every
  file back as shipped, a Codex user's `config.toml` among them. Before a message
  recommends a flag, read everything the flag does.
