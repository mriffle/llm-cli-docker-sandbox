---
paths:
  - "src/assets/launcher-common.sh"
  - "src/assets/claude-sandbox"
  - "src/assets/codex-sandbox"
  - "src/ps/assets/**"
  - "tests/integration/launcher.bats"
  - "tests/integration/docker-*.bats"
  - "tests/unit/launcher-*.bats"
---

# The launcher: paths, tmux, logins, and what the daemon answers

Git and tokens are in `git-and-tokens.md`, Apptainer in `apptainer.md`.

## The project and other mounts

- **One mount point is one project identity.** Both agents key memory, session
  lists and approvals on the working directory *string*. A fixed `/workspace`, as
  in v1.0.0, made every repository one project. The host path is mirrored
  (`C:\x` is `/mnt/c/x`). Never a constant mount path, and where a guard does send
  a project to `/workspace` it says so out loud.
- **Compare paths physically, on both sides.** Mount sources are resolved with
  `pwd -P`, so what they are compared with must be too, and a directory that does
  not exist yet through its parent. On macOS `/etc`, `/tmp` and `/var` are in
  `/private`, where such a refusal silently stops applying: it has happened
  twice.
- **A path is resolved to its last component, or it is not resolved.**
  `cd && pwd -P` resolves the directory a file is in, not a link at the file's own
  name: `--sandbox-rw ./out.log` led anywhere. `resolve_host_path` follows the
  file's links one at a time (BSD has no `readlink -f`); `Resolve-LinkPath` does
  directories as well, since `Resolve-Path` resolves none.
- **`pwd -P` keeps two leading slashes.** `//usr` matches no refusal's pattern.
  Every physical path goes through `one_root`.
- **`"${1%/}"/*` does not match when `$1` is `/`**, from bash 4.2 on (3.2 does, so
  macOS hides it). Ask `path_within`, put a path into a variable before matching
  on it, and remember that the root has more names than `/`.
- **The project mount is the one mount nobody had to ask for, and it had no
  refusal.** A start in the home directory, or above it, is refused by
  `home_refusal` / `Get-HomeRefusal`, before a tmux session exists, and by doctor,
  unless `SANDBOX_ALLOW_HOME=1` asks for it.
- **The launcher must not know how the image is laid out.** After a build that
  fails, the new launcher runs the old image. No path under
  `/opt/agent-sandbox` and no `--entrypoint` in any docker command; it only
  refuses to mount over that directory (`reserved_container_path`).

## What only the daemon can answer

- **The docker socket's group must be read from inside a container.** On Docker
  Desktop the host's `stat` gives the wrong number. `docker_socket_gid` asks in a
  throwaway container, and there is deliberately **no host-side fallback**: it
  would be used exactly where it is wrong. The socket's path comes from
  `docker context inspect` (rootless, Colima and OrbStack put it elsewhere; a
  `tcp://` or `ssh://` endpoint has none).
- **Whether a GPU reaches the session is the daemon's answer, not the host's.**
  `gpu_probe` runs `nvidia-smi -L` under `--gpus all` and the session's hardening;
  only a listed GPU counts. `nvidia_on_host` only decides whether to spend that
  start. To assert that a session got no `--gpus` use `refute_session_flag`: the
  probe carries it too.
- **Nested containers need four things, and which ones is the daemon's
  answer:** a seccomp profile, `/dev/fuse`, no masks over `/proc`
  (`systempaths=unconfined`), and on AppArmor hosts a named profile with `userns,`.
  Not `seccomp=unconfined`, which opens everything else Docker blocks. Not
  `apparmor=unconfined`, which does not work on Ubuntu 23.10 and later. The named
  profile is loaded by root, so the launcher prints the commands and never runs
  `sudo`. Whether it is loaded is asked by starting a container under it
  (`nest_probe`): the kernel's list is root-only and is the wrong host's. The
  probe goes all the way to a PID namespace with its own `/proc`
  (`unshare -Urpfm --mount-proc true`); one that stopped at the user namespace
  passed on WSL2 and failed on Ubuntu. Probe for what a feature is used for, not
  for its first step. A green run on WSL2 or Docker Desktop says nothing about
  AppArmor; only CI's `e2e` job does (`SANDBOX_E2E_REQUIRE_APPTAINER=1`).
- **Under rootless Docker the host's user ID is not the host's user**, and nothing
  of theirs can be written. It is not recommended, and the installer and doctor
  say so. Try what you recommend.
- **`docker run -t` needs a terminal on the other side, and a script has none.**
  `docker_tty_args` asks the two descriptors. The stand-in takes any option;
  `common_setup` sets `SANDBOX_FAKE_TERMINALS='0 1'`, and `tests/e2e/upgrade.bats`
  asks the real docker.
- **The agent must not be PID 1.** Neither Claude Code nor node reaps children it
  did not spawn. Both launchers pass `--init`.

## tmux

- **A tmux pane inherits the tmux server, not the shell that asked for it.** A
  setting given at launch was lost, and worse, one `SANDBOX_DOCKER=1` in the
  launch that started the server gave the docker socket to every later session.
  `tmux_env_prefix` writes every setting into the pane's command line, unset ones
  as empty values, from one list (`TMUX_FORWARD`), docker's own `DOCKER_HOST`,
  `DOCKER_CONTEXT` and `DOCKER_CONFIG` included. **Add a new setting to the list in
  the same commit**; `tests/unit/launcher-env.bats` looks. Assert on what the
  session was given (`FAKE_TMUX_SERVER_ENV` makes the stand-in run the pane), not
  on the text of the command.
  A token (`TMUX_TOKENS`) cannot go on a command line: with `--sandbox-git` the
  pane gets the names, empty, and the name of a file only the user can read
  (`tmux_tokens_put`), in a directory where nobody else can put another in its
  place, which `file_safe_dir` asks of every directory down to it, as ssh does.
  `tmux_tokens_take` reads and removes it first thing. A file that is gone stops the launch, since what answered in its
  place may be another account's. `--sandbox-git` may stand behind
  `--sandbox-tmux`: `tmux_wants_git` looks with the pane's own parser
  (`take_flags`), not for the word, which further on is the agent's.
- **A tmux session does not have the name it was given.** tmux makes `_` of a dot
  and of a colon, and finds nothing under the name that was asked for. A
  project's session is looked for by its own name, the one with the hash, before
  the plain one, and by the directory's physical path: a plain name that has come
  free is no sign that the project has no session.

## Logins

- **A second login is a second config volume, and nothing less.**
  `--sandbox-profile` swaps the config volume and shares `claude-local`. Swapping
  the credential file alone fails: Claude's login is split over
  `.credentials.json` and `.claude.json`, and a refresh replaces a symlink with a
  file. The volume is `<agent>-profile-<name>-<user>` and the name takes no dash,
  or `claude-config-bob-work` is ambiguous between two users. The profile is part
  of the tmux session name. The Codex image carries `/etc/codex/config.toml`,
  since a volume nobody seeded otherwise runs Codex with approvals on and a
  sandbox it cannot set up. The name is judged by one function in each language
  (`profile_valid`, `Test-ProfileName`) and `--purge` deletes only what that
  recognises.
- **Claude logins share what is recorded per project, by mounting directories
  of the default login's volume** (`projects`, `file-history`, `plans`,
  `paste-cache`) with `volume-subpath`. The default login's own volume, so nobody
  is migrated; whole directories, because the name of a project's directory is
  Claude's to compute; mounts, because Claude's Edit tool refuses a symlinked
  file. **Never mount the whole default volume into a profile's session**: that is
  one account's credentials inside another's. Docker refuses a subpath that does
  not exist, so `agent_profile_prepare` makes the four at every profile launch.
  Docker with an API older than 1.45 refuses the profile: running unshared would
  quietly give that login a second memory. Codex shares nothing: its memory
  needs its session database, it refuses a memory root that is a link, and the owner
  shelved it. In tests assert
  with `session_argv`: the preparing container does mount the default volume.
- **Who a profile is logged in as is the agent's answer, not a file's.**
  `claude auth status` / `codex login status`, with Claude's binary volume mounted
  too, or the entrypoint installs Claude Code before answering.
- **Two empty strings are equal.** `[ "$latest" != "$current" ] || return` skipped
  the first Codex install when the registry could not be reached. Test for
  "nothing installed" first.
