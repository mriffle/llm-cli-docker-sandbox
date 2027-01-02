# Working in this repository

Docker sandboxes for running Claude Code and Codex CLI in full-autonomy mode,
delivered as four `curl | bash` / `irm | iex` installers. `README.md` is the
front door and `docs/` the user's guide (a Read the Docs site); this file is for
anyone changing the code.

Since v1.9.0 there is a second runtime, Apptainer, for machines where Docker
is not allowed: the installer sets it up (`--runtime apptainer`) and the
launcher starts sessions under it (`--sandbox-runtime=apptainer`).
`APPTAINER-PLAN.md` is its design and the record of how it was built and
reviewed: read the "Status now" at its top before touching anything with
"apptainer" in its name. Its section 12, "After v1.9.0", lists what is known
to be wanted and was put off, the owner's own follow-ups first: look there
before starting something new, and add to it what you put off.

Neither ever picks Apptainer by itself, and neither falls back from one
runtime to the other. No runtime named means Docker, on every machine, and
where Docker cannot be used that is an error which says Apptainer is there,
when it is.

## The one rule

**`install/` is generated. Never edit it directly.**

Edit `src/`, then rebuild. CI fails if the committed output does not match a
fresh build.

```bash
tools/fetch-tools.sh --with-pwsh   # vendor shellcheck, bats, pwsh into ./.bin (no root)
tools/build.sh                     # src/ -> install/
tools/test.sh                      # build + lint + unit + intg (+ e2e when docker is up)
```

A piped script cannot `source` a sibling, so `tools/build.sh` inlines the
shared library and embeds assets with two comment directives:

- `# @include lib/common.sh` — splice a file in verbatim (recursive)
- `# @embed assets/claude.Dockerfile AS ASSET_DOCKERFILE` — define a variable
  holding the file's contents

`@@VERSION@@`, `@@RAW_BASE@@` and `@@REPO_URL@@` are substituted everywhere.

An embedded asset cannot itself `@embed` (the heredoc delimiters would nest),
but `@include` works anywhere, including between the lines of a heredoc. That
is how the launchers carry `src/assets/seccomp-nested.json`, and how
`launcher-common.sh` takes in `src/assets/launcher-apptainer.sh`, which is
the whole of what a launch does under the Apptainer runtime. It is also how
the installer and the launcher share a rule: `src/lib/shared.sh` is included
by `src/lib/common.sh` and by `launcher-common.sh`, and `src/ps/shared.ps1`
by `src/ps/lib.ps1` and `launcher-common.ps1`, so a built installer has
that text twice, once of its own and once in the launcher it carries (see
"Rules that are written more than once"). Docker's
functions are not edited to serve two runtimes: `ensure_runtime` and
`start_session` choose, and each launcher supplies its own Apptainer hooks.
`seccomp-nested.json` is generated too: `tools/gen-seccomp.sh` derives it from
Docker's default profile at a pinned moby tag. Re-run it when bumping the tag;
never edit the JSON.

The two Dockerfiles carry one more kind of comment, `# @docker-only: <reason>`.
It is directly above a step that exists for Docker alone, and covers the
instructions up to the next blank line. The markers ship in the installed
Dockerfile on purpose.

**`install/claude.def` and `install/codex.def` are generated too**, and they
are what reads those markers. `tools/gen-def.sh`, which `tools/build.sh` runs
first, translates each Dockerfile into an Apptainer definition file: every
unmarked `RUN` becomes a step of `%post`, `ENV` and `ARG` become exports, a
marked block leaves nothing, and an instruction it does not know stops the
build. What only Apptainer needs is hand-written, in
`src/assets/<agent>.def.in` and the `def-*.in` fragments the two stubs share,
whose `# @from`, `# @steps`, `# @environment` and `# @file PATH` lines the
translator fills in. So a step is added to the Apptainer image by adding it to
the Dockerfile, and a `.def` is never edited. The installers embed the
generated file (`# @embed install/claude.def AS ASSET_DEF`: a path that starts
with `install/` names a file the build has just made). The translator is not
shipped. It runs here and in CI, on macOS too: bash 3.2 and BSD awk.

The Apptainer seccomp profiles (`src/assets/seccomp-apptainer-*.json`) come
out of `tools/gen-seccomp.sh` with the nested one. Never edit them either.

## Hard constraints

These are not style preferences. Each one has already broken the build.

- **bash 3.2.** macOS still ships it as `/bin/bash`. No associative arrays, no
  `${v,,}`, no `mapfile`, no `local -n`. Critically, **bash 3.2 cannot parse a
  here-document nested inside `$( )`** — which is why assets are emitted as
  `__asset_NAME() { cat <<EOF ... EOF }` and the substitution applied to the
  function call. `tools/check-portability.sh` parses `install/*.sh` with the
  real `bash:3.2` image whenever a docker daemon is reachable. bash 3.2 is
  also very slow where later versions are not: `${text/old/new}` over a 28 KB
  embedded asset took 38 s there and no time at all from 4.2 on, and two
  tests that did it took nine minutes of the macOS job. Change a large text
  with `sed`.
- **BSD userland.** Feature-detect `sha256sum` vs `shasum`, `stat -c` vs
  `stat -f`; no `sed -i`, no `readlink -f`. This applies to the tests too — the
  macOS CI job runs them.
- **No jq dependency.** The manifest is flat `key=value`, parsed in pure bash.
  The launchers were careful to avoid jq; the installers must not reintroduce it.
- **Truncation safety.** Everything before the final `{ main "$@"; }` must be
  definitions only, so a cut-short download does nothing. Tested at six cut
  points, and at every cut of that last line. The braces are the point: a bare
  `main "$@"` cut after `main` is a command, and ran a plain install with the
  caller's arguments dropped (`--uninstall` installed). A group that is not
  closed runs nothing.
- **shellcheck clean at `--severity=style`**, including the generated files and
  the launchers extracted from them.

## Tests

Six tiers, `tools/test.sh [build|lint|unit|intg|e2e|e2e-apptainer]`. `build`
checks that `install/` is what a fresh build gives, and `lint` is shellcheck,
the portability check and PSScriptAnalyzer. The other four:

| Tier | What it drives |
| --- | --- |
| `unit` | `src/lib/common.sh` sourced directly; the translator; the proxy's table |
| `intg` | the built installers and launchers against a scripted fake `docker` and `apptainer` |
| `e2e` | real Docker — real images, real UIDs, real volumes |
| `e2e-apptainer` | real Apptainer — real builds, sessions started by the launchers themselves, the proxy on the real network |

Two files exist to hold a Docker user's experience still while the code
around it changes, and both run v1.8.1 itself, from the released installers
kept in `tests/fixtures/v1.8.1` (never edit those):

- `tests/integration/docker-parity.bats` runs each scenario through v1.8.1's
  launcher and through this tree's, in the same staged world, and compares
  everything: each docker command argument for argument, the container's
  environment, the tmux commands, the output and the exit status. A change
  that is meant gets a test of its own saying what changed, and its scenario
  leaves that file; do not loosen the comparison to let one through.
  `docker-differences.bats` beside it is where those went for the second
  runtime (`--sandbox-help`, doctor's one line, a tmux pane's three more
  settings). It runs both launchers too, takes the one named difference out
  of this tree's record, insists that it was there, and compares the rest
  whole (`same_except`). A new intended difference goes there, with a
  filter that removes exactly it.
- `tests/e2e/upgrade.bats` installs v1.8.1, uses it, installs this tree over
  it, and starts sessions on the same volumes. It runs the launchers' own
  sessions, with `script(1)` standing in for the terminal `docker run -it`
  wants.

The fake `apptainer` and `singularity` are **commands that are not there**
(exit 127, nothing printed) unless a test sets `FAKE_APPTAINER=1` or
`FAKE_SINGULARITY=1`. `tests/fixtures/fakebin` is first on `PATH` in every
test, so without that rule every "Docker is missing" test would find an
Apptainer and gain the pointer to it, and on a machine with a real Apptainer
the fake is also what hides it. It follows that the product must never take
`command -v apptainer` for "Apptainer is here": the test is that
`apptainer --version` answers (`apptainer_version`).

The launcher starts `apptainer` with almost none of its own environment (six
names survive), and the fake is steered through its environment, so
`common_setup` sets `SANDBOX_FAKE_KEEP_ENV='FAKE_*'`, a seam that lets those
names through. It also pins what the launcher would otherwise read off the
machine running the suite: `SANDBOX_SESSION_DIR` (or sessions would be kept
under the real `TMPDIR` or `/tmp`), `SANDBOX_FAKE_WSL_GPU`, `SANDBOX_FAKE_DEV_FUSE`, and it
unsets `XDG_RUNTIME_DIR`. `SANDBOX_FAKE_MOUNTINFO` is what it reads to find the
filesystems under `/sys`. The fake records every invocation one after
another, so a test that launches twice must look at the last launch alone:
`launch` in `tests/integration/apptainer-launcher.bats` empties the records
first and splits them by invocation, and `session_n` and `proxy_n` find the
two that matter.

To look around inside a session the launcher started, for real
(`tests/e2e-apptainer/real-apptainer.bats`), the test leaves a script at
`claude-local/bin/claude`: a session's `PATH` begins with `~/.local/bin`,
which is that directory, so the launcher's own session runs the script with
everything else as it is for Claude Code.

The egress proxy's tests (`tests/unit/proxy.bats`) need `node`, which the
product never asks of a host. Without it they skip; CI sets
`SANDBOX_REQUIRE_NODE=1`, which makes that a failure.

The fake `docker`, `curl`, `tmux`, `wsl.exe`, `git` and `gh` live in
`tests/fixtures/fakebin`. The last two are not optional niceties: the launcher
reads the host's git identity and, with `--sandbox-git`, its credential store.
Left unfaked, a suite run on a developer box reads a **real** identity — and,
with `credential.helper=store`, a **real token** — straight into
`$FAKE_DOCKER_ARGV`, which `fail_with` dumps into the CI log. `common_setup`
pins `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_NOSYSTEM`, `XDG_CONFIG_HOME` and
`GIT_TERMINAL_PROMPT` for the same reason; a throwaway `HOME` alone does not
close it.
Production code carries deliberate test seams, all named `SANDBOX_FAKE_*`:
`SANDBOX_FAKE_UID`, `SANDBOX_FAKE_UNAME_S`, `SANDBOX_OS_RELEASE`,
`SANDBOX_PROC_VERSION`, `SANDBOX_FAKE_EUID`, `SANDBOX_FAKE_PWD`, and so on.

**Tests must not assume Linux.** Do not invent a `PATH` from scratch (use
`path_excluding` / `path_without` in `tests/helper.bash`); pin the platform with
`SANDBOX_FAKE_UNAME_S=Linux` when asserting Linux-only output; and remember
that both launchers mount the *physical* working directory (`pwd -P`), which on
macOS is the `/private/var` form and not the `/var` one — a test asserting on
bash's logical `$PWD` passes on Linux and fails there.

Sweep for hidden assumptions with:

```bash
SANDBOX_FAKE_UNAME_S=Darwin bats tests/unit tests/integration
```

## CI

`.github/workflows/test.yml` runs on push to `main` and on pull requests:
`generated-files-are-fresh`, `lint-and-test`, `macos` (bash 3.2 + BSD),
`e2e` (real Docker), `apptainer` (real Apptainer), `windows-smoke` (real
PowerShell). The `apptainer` job is pinned to `ubuntu-24.04` with the
Apptainer project's PPA: on `ubuntu-latest` (26.04) Ubuntu's own package
comes without the AppArmor profile it needs and can run nothing. On a branch
that has no pull request the workflow does not start by itself; run it by
hand with `gh workflow run test.yml --ref BRANCH`. Every job is
time-boxed, and `tools/test.sh` time-boxes each bats run, because a wedged
test process otherwise hangs a job until the six-hour limit
(`SANDBOX_TEST_TIMEOUT` overrides the default).

Windows CI cannot do a full install: GitHub's Windows runners offer only
Windows containers and WSL1, and these are Linux images. That job therefore
asserts the installer *refuses* correctly, and the PowerShell behavioural suite
runs under `pwsh` on the Linux runner: twice, under the vendored 7.4 and under
the runner's own, which is current. It skips on macOS. What can be asked of real
Windows without docker is asked there (`tests/windows/launcher.ps1`), under the
two PowerShells a Windows user meets. Under Windows PowerShell 5.1: that the
launchers and the installers refuse, in a window that stays open, and install
nothing. Under a current pwsh: what reaches docker, argument for argument,
through a stand-in compiled there, and the credential lookup with the real git.

**The PowerShell side needs PowerShell 7.3 or later, and refuses anything
older** (`Assert-PowerShell` in the installer and in the launcher, and the
`.cmd` shim where there is no `pwsh`). Write it for 7.3 and later and carry
nothing for an older one, with one exception: the whole text of an installer
and of a launcher must still *parse* under 5.1, because that is how the refusal
gets said. So no `? :`, `??` or `&&` there, and nothing runs before
`Assert-PowerShell`: above the last line a launcher only defines things. The
lint tier asks PSScriptAnalyzer about the syntax, and CI's Windows job runs a
real 5.1. (An installer saved to a file and run with `powershell -File` is
the one case not covered: it has no byte order mark, and 5.1 gives parse
errors in place of the refusal. `irm ... | iex` is what is documented.)
`SANDBOX_FAKE_PSVERSION` and `SANDBOX_FAKE_PWSH` let the Linux suite ask for
the refusal. The first can only make a PowerShell older than it is: a test
seam must never be a way past a refusal.

## Rules that are written more than once

An installer and a launcher are each one piped file, and there are two
languages. Half of what the reviews of the Apptainer work found was a rule
corrected in one of its places and not in the other.

**What the installer and the launcher both need is written once**, in
`src/lib/shared.sh` and `src/ps/shared.ps1`, which `tools/build.sh` splices
into both (`# @include`). Those two files hold definitions only, because
they arrive above a launcher's last line and inside an installer. In bash:
`APPTAINER_MIN`, `APPTAINER_FLAGS`, `apptainer_version`,
`singularity_version`, `sidecar_get`, `probe_field`, `sif_path`,
`mode_private`, `path_mode`, `own_dir`, `host_arch`, `apptainer_probe_script`,
`profile_valid`, `path_within`, `link_trail`, `kept_beside`, `docker_rootless`, `days_since`, `age_text`. In PowerShell: `Get-SandboxUser`, `Get-NameHash`,
`Get-VolumeUser`, `Get-ImageUser`, `Compare-SandboxVersion`,
`Get-PowerShellVersion`, `Get-PwshVersion`, `MinPowerShell`,
`Get-BatchFile`, `Test-ProfileName`, `Get-DaysSince`, `Get-AgeText`. **A rule that both sides need goes
there, and is never written out a second time**: `tests/unit/copies.bats`
fails when one of these names is defined anywhere else under `src/`, when
either side stops including its file, or when a file gains anything that
runs.

Still written twice, in different shapes, and held by nothing but each
side's own tests. Before changing one, open the other:
`state_dir` / `manifest_dir` (the one pair `copies.bats` still compares);
`private_dir`; deleting a login through a link (`led_to`, `link_unread`,
`no_login_dir`, `remove_through` in the installer, written out in
`apptainer_delete_profile` in the launcher); the login lock
(`apptainer_login_hold` and the installer's `apptainer_login_in_use`);
which option Apptainer refuses (`apptainer_doctor_why`,
`explain_no_container`); whether a container shares the host's namespaces
(`apptainer_ns_shared`, and inline in `protections_check`); cutting the
environment down before `apptainer` (`apptainer_env_scrub`,
`apptainer_clean`); Codex's latest version (twice in `codex-sandbox`, once
in `src/codex.sh`); and in PowerShell `Assert-PowerShell` and
`Assert-Programs`, whose messages differ on purpose.

**bash and PowerShell.** The PowerShell launcher and installer mirror the
bash ones for everything a Docker user on Windows meets. A fix to one of
these is a fix to both, with a test in `tests/integration/powershell.bats`
beside the one in the bash file:

| bash | PowerShell |
|---|---|
| `workdir_refusal`, `home_refusal`, `docker_tty_args`, `host_workdir`, `container_workdir`, `reserved_container_path` | `Get-WorkdirRefusal`, `Get-HomeRefusal`, `Get-TtyArgs`, `Get-HostWorkdir`, `Get-ContainerWorkdir`, `Test-ReservedContainerPath` |
| `resolve_host_path`, `host_mount_check`, `host_mount_note`, `host_mount_args` | `Resolve-HostPath` and `Resolve-LinkPath`, `Get-HostMountReason`, `Get-HostMountNote`, `Get-HostMountArgs` |
| `git_url_host`, `git_url_user`, `git_find_hosts`, `git_cred_settings`, `git_host_fill` (with `git_knows`, `git_asks_alike`), `git_repo_passed`, `git_repo_note`, `git_session_env` | `Get-GitUrlHost`, `Get-GitUrlUser`, `Get-GitOriginHosts`, `Get-GitCredentialSettings`, `Get-GitCredential` (with `Get-GitCredentialView`, `Get-GitAskDir`), `Get-GitRepoPassedOver`, `Write-GitRepoHelperNote`, `Get-GitEnvArgs` |
| `profile_valid`, `config_volume_name`, `profile_names`, `ensure_profile_volume`, `agent_profile_prepare`, `list_profiles`, `delete_profile` | `Test-ProfileName`, `Get-ConfigVolumeName`, `Get-ProfileNames`, `Assert-ProfileVolume`, `Initialize-AgentProfile`, `Show-Profiles`, `Remove-Profile` |
| `gpu_probe`, `gpu_args`, `nest_probe`, `nest_resolve`, `nest_args` | `Invoke-GpuProbe`, `Get-GpuArgs`, `Invoke-NestProbe`, `Resolve-NestArgs`, `Get-NestArgs` |
| `runtime_refusal`, `doctor`, `do_upgrade`, `update_check`, `launcher_main` | `Get-RuntimeRefusal`, `Show-Doctor`, `Invoke-Upgrade`, `Test-SandboxUpdate`, `Invoke-LauncherMain` |
| `codex_src_dir` (`codex-sandbox`) | `Get-CodexSrcDir` (`codex-sandbox.ps1`) |
| installer: `remembered_dir`, `shadowing_launcher`, `manifest_write`, `install_asset`, `build_image`, `do_install`, `do_check`, `do_uninstall`, `purge_find_vols`, `purge_no_docker`, `purge_unrecorded`, `purge_delete` | `Get-InstallDir`, `Get-OtherLauncher`, `Write-Manifest`, `Install-Asset`, `Invoke-Build`, `Install-Sandbox`, `Invoke-Check`, `Invoke-Uninstall`, `Find-PurgeVolumes`, `Stop-PurgeWithoutDocker`, `Invoke-PurgeUnrecorded`, `Remove-PurgeVolumes` |

## Bugs worth not reintroducing

- `useradd -u 1000` fails on `node:24-slim`: it already ships a `node` user at
  UID/GID 1000, the first non-root UID on most Linux hosts. The Dockerfiles
  rename the occupying identity instead of erroring.
- `curl … | sh` exits 0 when curl fails, because sh reads empty input. Download
  to a file and chain with `&&` so a failed download is fatal.
- Hash embedded assets with `asset_sha`, not `sha256_string`: `atomic_write`
  appends a newline that `$(cat <<EOF)` stripped, so the raw string never
  matches the file and nothing ever compares as unchanged.
- **`~/.bashrc` is not read by a login shell.** A new Terminal window on macOS
  and every ssh session read `~/.bash_profile`/`~/.bash_login`/`~/.profile`
  instead. Writing the PATH block only to `~/.bashrc` made "new terminals get
  it automatically" a promise the installer did not keep. `login_rc_file`
  covers the second file, and the block is self-guarding so having it in both
  never stacks a PATH entry.
- **"Did I edit an rc file?" is not "is the launcher runnable?"** Installing
  the second agent finds the marker already present and writes nothing — and
  used to say nothing, leaving the launcher un-runnable with no explanation.
  `PATH_NEEDS_RELOAD` keys off the *current* `$PATH`, not off having written.
- **stdout is a contract.** The installers emit the `export PATH=…` line, and
  nothing else, on stdout so that `eval "$(curl … | bash)"` works; every
  diagnostic goes to stderr. The docker build stream is the one that keeps
  trying to leak — `tee "$log" >&2` in `build_image`, and
  `| ForEach-Object { [Console]::Error.WriteLine($_) }` in `Invoke-Build`.
  PowerShell needs the explicit `-PrintPath` switch instead of an
  is-it-captured test: its success stream reaches `| iex` without the
  process's stdout ever being redirected.
- **The docker socket's group must be read from inside a container.** The host's
  own `stat` of `/var/run/docker.sock` answers for the host's filesystem, and on
  Docker Desktop that is not the file the container gets — the socket is re-owned
  inside the VM, so the host's GID is simply the wrong number and `--group-add`
  built from it yields "permission denied" with nothing to point at.
  `docker_socket_gid` mounts the socket into a throwaway container and asks
  `stat -c %g` there, and there is deliberately **no host-side fallback**: it
  would be consulted exactly when the probe failed, and it is wrong precisely on
  the platforms where that is likeliest. Unknown is reported as unknown. For the
  same reason the socket path comes from `docker context inspect`, not a hard-coded
  `/var/run/docker.sock`: rootless daemons, Colima and OrbStack all put it
  elsewhere, and a `tcp://` or `ssh://` endpoint has no socket to mount at all.
- **Compare paths physically, on both sides.** Mount sources are resolved with
  `pwd -P`, so anything they are compared against must be too. `--sandbox-ro`
  first checked a resolved source against the raw `$HOME`; on the macOS runner,
  whose temp tree is `/var/folders` = `/private/var/folders`, the home-directory
  refusal silently stopped applying. Likewise `/etc`, `/tmp` and `/var` on
  macOS resolve into `/private`, so a test that expects `/etc` to be treated
  as a system path passes on Linux and fails there. It happened again in
  M2: the Apptainer path refuses a mount that takes in the directory a
  session's files are kept in, and resolved that directory only if it
  existed, which before the first session it does not. The macOS job caught
  it; resolve the parent.
- **One mount point is one project identity.** Both agents key their
  per-project state on the working directory *string* — Claude Code's
  `~/.claude/projects/<cwd-slugified>/` (session transcripts *and* memory), the
  per-project approvals in `.claude.json`, and the `cwd` Codex writes into every
  session rollout. Mounting every project at a fixed `/workspace`, as v1.0.0
  did, made every repository on the host one project to the agent: a single
  shared memory store, a `--resume` list mixing them all, and approvals leaking
  between them. The launchers mirror the host path instead (`-v "$PWD:$PWD" -w
  "$PWD"`; on Windows `C:\x` becomes `/mnt/c/x`, matching WSL). Do not
  reintroduce a constant mount path — and if a guard ever sends a project back
  to `/workspace`, it must say so out loud, because a silent fallback rebuilds
  the collision invisibly.
- **A secret never goes on a command line.** `--sandbox-git` used to pass
  `-e SANDBOX_GIT_TOKEN=<token>`, and the docker CLI that carries that argv
  stays attached for the whole session. `/proc/PID/cmdline` is world-readable,
  so on a shared machine any user could read the token with `ps`. The launchers
  now export the variable and pass the bare `-e SANDBOX_GIT_TOKEN`, which docker
  fills from its own environment (`/proc/PID/environ` is owner-only). The fake
  `docker` resolves bare names into `$FAKE_DOCKER_ENV`, so tests assert "in
  the container" and "not in argv" separately.
- **A remote's URL can name the account, and git reads it before any
  setting.** `https://work@host/org/repo` asks the helpers for `work`.
  Up to v1.8.1 the launchers dropped the name and asked for the host alone:
  a store with two accounts answered with the first, and a session was
  handed the other account's token. `git_url_user` / `Get-GitUrlUser` take
  it from the origin of the directory the launch is made in, decoded as git
  decodes it, without a password, and never one with a control character
  in it: the URL is the project's to write, and the name goes into the
  request on a line of its own. Look for the control character before
  `$( )` has had the text: it drops a line break at the end, and `work%0A`
  was the name `work`.
- **`apt-get update` succeeds with a repository it could not reach.** It warns
  and exits 0, and the install that follows takes the package from wherever
  else has the name: with GitHub's repository out of reach, `gh` was Debian's,
  from 2023, in an image that then stays cached. `--error-on=any` in any step
  that adds a repository.
- **`gh` asks no git helper, and `GH_HOST` is for one kind of session only.**
  A session that can push has a `gh` that says nobody is logged in, unless it
  has `GH_TOKEN` as well. It gets that for github.com alone: with `GH_HOST`
  set, as an Enterprise host needs, `gh` refuses in every github.com clone.
  And the host's own `gh` reads `GH_TOKEN` for `*.ghe.com` hosts too, so the
  PowerShell launcher, whose process environment is what docker reads, sets
  it only after the last host has been asked about.
- **The launch directory is not always a repository.** `--sandbox-git` read
  `remote.origin.url` where it was started and nowhere else, so from a
  directory holding several clones it found no host and forwarded nothing: the
  agent was handed every repository and could push from none. `git_find_hosts`
  falls back to the repositories directly below, but only when the launch
  directory has no origin at all. A repository answers for itself, ssh origin
  included, and is never widened by what is checked out under it. Each further
  host gets its own numbered pair (`SANDBOX_GIT_USER_2` / `SANDBOX_GIT_TOKEN_2`)
  and a helper that names only that pair; one shared pair would offer the
  first host's token to the second. A host nobody typed is announced on stderr.
  In tests, build the tree with `fake_clone` and give the hosts different
  tokens through `FAKE_GIT_CRED_STORE`, or a mix-up between them cannot fail.
- **The agent must not be PID 1.** The entrypoint ends in `exec "$@"`, so
  without `--init` the agent *is* PID 1, and every process orphaned inside the
  container is reparented to it. Neither Claude Code nor node reaps children
  it did not spawn, so a long session piled up zombies. Both launchers pass
  `--init` (docker-init, i.e. tini, at PID 1); the e2e tier checks it reaps.
- **Claude Code must be installed natively, never with npm.** Until v1.3.2 the
  image ran `npm install -g`. That copy records `installMethod: "global"`, and
  its updater rewrites the npm copy in place, in the image layer, so an update
  worked for one session and was gone at the next `--rm` start. Only the native
  install lives in `~/.local`, the `claude-local` volume. Moving the image
  alone is not enough: Docker fills a volume from the image only while it is
  empty, so existing volumes never see the image's `~/.local`. The entrypoint
  runs `claude install` from a seed outside the volumes when
  `~/.local/bin/claude` is missing. It must act only on `claude`, because
  `docker_socket_gid` and `volume_owner_uid` run other commands in the same
  image. Also, `autoUpdates: false` in `.claude.json` is harmless once
  `installMethod` is `native` and `autoUpdatesProtectedForNative` is `true`:
  that combination only disables the legacy npm updater.

- **The launcher must not know how the image is laid out.** The installer
  writes the new launcher before it builds, so after a build that fails the
  new launcher runs against the old image, and Codex's launcher rebuilds from
  whatever Dockerfile is on disk. After v1.8.1 the sandbox's own files are
  under `/opt/agent-sandbox` (the entrypoint, the Claude Code seed, Codex)
  and no longer in the agent's home, and the launcher works with either
  because it names neither: no path under `/opt/agent-sandbox` and no
  `--entrypoint` in any docker command. It only refuses to mount over that
  directory (`reserved_container_path`, `workdir_refusal`).
- **A new volume takes its owner from the image directory it is mounted on.**
  So the directories that back volumes (`~/.claude`, `~/.local`, `~/.codex`)
  are made by the agent user, in a step that runs as the agent. Made by root
  the volume is root's, and the agent cannot save its login. Everything else
  in the Dockerfiles runs as root, which is what lets the Apptainer build
  share the steps, so this is the one place that must not be "tidied".
  `tests/e2e/upgrade.bats` compares each mount point's owner with v1.8.1's.
- **The Claude Code seed is a hard link, and only while one step makes both
  names.** The binary is 300 MB. `~/.local/share/claude/versions/<v>` and
  `/opt/agent-sandbox/claude-seed/claude` are one file because the same `RUN`
  creates both. A `chmod -R` or `chown -R` over either in a later step copies
  the file into that layer, and the image quietly grows by 300 MB. For the
  same reason the seed cannot be made first and `~/.local` filled from it
  afterwards. `tests/e2e/image-layout.bats` checks they are still one file.
- **A build argument reruns every `RUN` after its `ARG` line.** Until v1.8.1
  `ARG CODEX_VERSION` was at the top of the Codex Dockerfile, so each Codex
  release, which the launcher rebuilds for several times a week, reinstalled
  apt's packages and the Rust toolchain as well (52 s against 13 s, measured).
  It is now declared directly above the one step that uses it, and that step
  is the last one that makes a layer. Keep both true.
- **Docker fills a volume from the image whenever the volume is empty, not
  only the first time.** A test that empties a volume to imitate an old one
  gets the image's contents straight back at the next mount. Leave a file in
  it, as the npm-era tests do with `touch ~/.local/bin/uv`.

- **Whether a GPU reaches the session is the daemon's answer, not the host's.**
  Same lesson as the socket's group: the daemon may be Docker Desktop's VM, a
  remote machine, or a local engine without the NVIDIA toolkit. `gpu_probe`
  runs `nvidia-smi -L` under `--gpus all` *and the session's hardening*, and only
  a listed GPU counts. The host check (`nvidia_on_host`) is a gate on whether
  to spend that container start, never an answer. The suite pins it with
  `SANDBOX_FAKE_NVIDIA_HOST=no` in `common_setup`, because a developer box with a
  GPU would otherwise take a different path than CI. To assert that a session
  did *not* get `--gpus`, use `refute_session_flag`: the probe itself carries
  `--gpus`, so a bare `argv_lacks` fails for the wrong reason.
- **Nested containers need four things, and which ones is the daemon's
  answer.** `--sandbox-apptainer` exists because unprivileged Apptainer needs a
  user namespace and mounts inside it, and a hardened container is denied
  those by seccomp, by a missing `/dev/fuse`, by Docker's masks over `/proc`,
  and on AppArmor hosts by the profile.
  Do not reach for `seccomp=unconfined` or `apparmor=unconfined` as the fix:
  the first opens every other call Docker blocks, and the second does not even
  work on Ubuntu 23.10 and later, where an unconfined process gets no
  capabilities in a user namespace it creates. That host needs a named profile
  with `userns,`, loaded by root, so the launcher prints the commands and never
  runs `sudo`. Whether a daemon enforces AppArmor comes from `docker info`, and
  whether a profile is loaded from `nest_probe`, which starts a container
  under it: the kernel's profile list is root-only and answers for the wrong
  host. The probe is `unshare -Urpfm --mount-proc true`: `unshare` because the
  image has no `mount` binary, and all the way to a PID namespace with its own
  `/proc` because that is what broke. v1.7.0 was pushed with a probe that
  stopped at the user namespace and without `systempaths=unconfined`; it passed
  everything on WSL2, whose kernel mounts a fresh `/proc` under Docker's masks,
  and `apptainer exec --pid` then failed on CI's Ubuntu runner, whose kernel
  does not. Probe for what the feature is used for, not for its first step. The
  integration tier
  stages every AppArmor case through the fake `docker`
  (`FAKE_DOCKER_APPARMOR*`, `FAKE_DOCKER_USERNS_RESTRICTED`), which encodes how
  those hosts are understood to behave. The one real check is the `e2e` CI job:
  its runner is `ubuntu-latest` (26.04 when this was written, so not the 24.04
  most users will have), it loads the profile exactly as the README says
  to, and `SANDBOX_E2E_REQUIRE_APPTAINER=1` turns "this daemon cannot nest"
  from a skip into a failure. A WSL2 or Docker Desktop box has no AppArmor, so
  a green local run says nothing about that path.
- **Apptainer under `no-new-privileges` must not find subuid ranges.** With
  an `/etc/subuid` entry for the user it maps IDs through the setuid
  `newuidmap`, which cannot gain privilege, and `apptainer build` and
  `--fakeroot` fail with a `newgidmap` error. The image's Apptainer step empties
  both files, so it maps the agent to root in the namespace directly.
- **A second login is a second config volume, and nothing less.** Both agents
  keep a login in one directory (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`) and offer
  no other seam, so `--sandbox-profile NAME` swaps the config volume and shares
  only `claude-local`. Do not try to swap the credential file alone: Claude's
  login is split between `.credentials.json` and `.claude.json`, which also
  holds MCP servers and per-project trust, and a token refresh is reported to
  replace a symlinked `.credentials.json` with a real file. Three things that
  each looked optional and are not:
  the volume is `<agent>-profile-<name>-<user>` with no dash allowed in the
  name, because user names go into volume names unchanged and
  `claude-config-bob-work` is ambiguous between two users; the profile is
  part of the tmux session name, or a second login started in the same
  directory attaches to the first one's session; and the Codex image carries
  `/etc/codex/config.toml`, because a volume nobody seeded (every new profile)
  otherwise runs Codex with approvals on and a sandbox it cannot set up here.
  The naming rule is one function in each language (`profile_valid`,
  `Test-ProfileName`, in the two shared files), and `--purge` only deletes
  what it recognises: change the two together. `common_setup` unsets `SANDBOX_PROFILE`, since a
  developer who lives in a profile exports it.
- **Claude logins share what is recorded per project, by mounting directories
  of the default login's volume.** A directory has one memory whichever
  account opens it: a profile's session gets `projects`, `file-history`,
  `plans` and `paste-cache` mounted out of `claude-config-$USER` with
  `--mount ...,volume-subpath=DIR`. The choices behind that, each of which has
  a tempting alternative:
  the store is the default login's own volume, not a new one, so nothing is
  migrated and someone who never names a profile is untouched; it is whole
  directories, not one project's memory, because the per-project directory
  name is Claude's to compute (it follows the git repository) and memory sits
  beside the transcripts; and it is mounts, not symlinks, because Claude's own
  Edit tool refuses a symlinked file and Codex refuses a symlinked memory root.
  **Never mount the whole default volume into a profile's session**: that puts
  one account's credentials inside another account's session. The container
  that prepares the store mounts it whole, on its own, and that is the only
  place. Docker refuses a subpath that does not exist, and none of the four
  exists until Claude Code has needed it (`plans/` on a login that never
  planned), so `agent_profile_prepare` creates them on every profile launch;
  nothing cheaper can tell. `volume-subpath` needs API 1.45, and an older
  docker refuses the profile outright, before anything is created: running
  unshared would quietly give that login a second memory, hidden again the
  day docker is upgraded. Codex shares nothing: its memory needs its session
  database, and the user shelved it. In tests, assert on the session's own
  arguments with `session_argv`; the preparing container mounts the default
  volume, so a bare `argv_lacks` on that volume fails for the wrong reason.
- **Who a profile is logged in as is the agent's answer, not a file's.**
  `--sandbox-list-profiles` runs `claude auth status` / `codex login status`
  against each volume and passes the output on. Parsing `.claude.json` or
  `auth.json` would read a private format that changes; and for Claude the
  binary volume has to be mounted too, or the entrypoint installs Claude Code
  before answering.
- **A tmux pane inherits the tmux server, not the shell that asked for it.**
  The server keeps the environment of whichever shell started it, so the
  launcher re-run inside a pane read its settings from some earlier launch.
  That failed in two directions, and until v1.8.1 only the profile was handled
  in both. A setting given at launch was lost (`SANDBOX_NO_GIT=1` still handed
  over the git identity, `SANDBOX_WORKDIR` was ignored). Worse, a setting in
  the environment of the launch that *started* the server stuck to every later
  session: one `SANDBOX_DOCKER=1` gave the docker socket, and one
  `SANDBOX_GIT=1` a push token, to sessions in other projects that asked for
  neither. Only the variable form sticks; a flag sets a shell variable the
  launcher never exports. `tmux_env_prefix` now writes every setting into the
  pane's command line, the unset ones as empty values, from one list
  (`TMUX_FORWARD`), which includes docker's own `DOCKER_HOST`,
  `DOCKER_CONTEXT` and `DOCKER_CONFIG`: the image was checked against the
  daemon the launching shell sees. `tests/unit/launcher-env.bats` fails when
  a launcher reads a `SANDBOX_*` name that is neither on the list nor excused
  there, so **add a new setting to the list in the same commit.** The suite
  missed all of this because the fake `tmux` only recorded the command. It
  now runs it, when `FAKE_TMUX_SERVER_ENV` is set, in the environment a real
  pane would have: the caller's settings removed, the server's applied. Assert
  on what the session was given, not on the text of the command.
  A token (`TMUX_TOKENS`: `GH_TOKEN`, `GITHUB_TOKEN` and `gh`'s two for an
  Enterprise host) had the same fault until after v1.9.0, and cannot take the
  same road: a command line is everybody's to read. With `--sandbox-git` the
  pane's command line has the names, empty, so that the server's are never
  used, and the name of a file that only the user can read;
  `tmux_tokens_put` writes it, in a directory where nobody else can put
  another in its place (`file_safe_dir` asks that of every directory down to
  it, as ssh does), and `tmux_tokens_take`, the first thing
  `launcher_main` does, reads and removes it. A file that is gone stops the
  launch: what would answer in the token's place may be another account's.
  And `--sandbox-git` may stand behind `--sandbox-tmux`, where only the
  pane's launch reads it: the launch outside has to look for it there
  (`tmux_wants_git`), or that order gets the server's token. It looks with
  the parser the pane will use (`take_flags`), not for the word: further on
  the same word is the agent's.
- **`( body ) || exit 1` does not stop a `set -e` body.** A subshell on the
  left of `||` runs with `-e` ignored, whatever the body sets, so
  `( set -e; false; echo reached ) || exit 1` prints `reached` and exits 0.
  Bare, under the shell's own `set -e`, an `a && b` body does not stop
  either. Both built an Apptainer image with nothing in it and reported
  success. The translator closes each `RUN` body and tests `$?` on a line of
  its own, and `tests/unit/images.bats` runs both kinds of failing body
  through the generated script. The same trap is in bash itself: a function
  called on the left of `||` or in an `if` runs without `-e`.
- **An image step that both formats need must not rely on a Docker-only step
  having run.** The proxy is written into `/opt/agent-sandbox`, and in the
  Codex image the only step that made that directory was Docker's marked
  install. The fake `apptainer` builds nothing, so only the real build found
  it. Anything under `src/assets/*.def.in` gets built for real before it is
  believed (`tools/test.sh e2e-apptainer`).
- **Ready means everything is in place, the way out included.** The proxy
  wrote its `ready` file when it was listening and opened its lifeline
  afterwards. A launcher that died in between left a proxy blocked for ever
  in `open()` on a fifo with no writer: on the host's network, and never
  exiting. The second version opened the fifo first, without blocking, and
  waited for the kernel to say it had closed. Linux says nothing for a fifo
  that never had a writer, and on macOS nothing arrived at all: the table
  test waited on a proxy that never exited, and the job ran to its time
  limit with no output. The proxy now reads the fifo four times a second,
  and end of file is the answer. The table test ends whatever it started
  and fails after a minute, naming the check it had reached.
- **Read a machine to explain a failure, never to predict one.** v1.7.0's
  lesson, applied to the Apptainer installer: whether an account can build an
  image is a trial build, and whether a container is filtered, unprivileged
  and off the network is a container asked from inside. `/proc/sys` and
  `/etc/apparmor.d` are read only after one of those has failed, to say why,
  and when they say nothing Apptainer's own error is shown.
- **Scrub an environment by un-exporting, never by unsetting.** The launcher
  cuts its environment down in the same shell that then uses its own
  variables. `unset` on every exported name took away any launcher variable
  the caller happened to have exported under the same name (`IMAGE`, `AGENT`,
  anything). `export -n` leaves the shell variable and stops it travelling.
  And never `env -i NAME=value`: that puts every value, the git token among
  them, on a command line.
- **Ctrl-C goes to every process in the terminal's foreground, not to the
  agent alone.** bash starts a background command in the launcher's own
  process group, so the proxy died of an interrupt meant for the session,
  and the session carried on without a network. The proxy is started under
  `setsid`. The relay inside the session died of the same interrupt, and
  node resets every signal to its default at startup, so starting it with
  the signal ignored does nothing: `egress-relay.js` handles SIGINT and
  SIGQUIT itself. Found by a real session, not by the fake.
- **bash runs a trap only after the foreground command ends.** A
  `trap ... TERM` on the launcher would wait for the session to finish
  before doing anything. So TERM and HUP have no trap: the launcher dies at
  once, its EXIT trap runs, and that ends the session by the process ID the
  session's subshell left in its directory. INT and QUIT are trapped to
  nothing, because those are the session's.
- **One fatal signal is often followed by another.** A terminal that closes
  sends SIGTERM and then SIGHUP. The launcher's EXIT trap had begun cleaning
  up after the first and was killed by the second, leaving the session's
  directory behind (the next launch swept it, as designed, but it need not
  come to that). `apptainer_cleanup` ignores HUP, TERM, INT and QUIT while
  it runs.
- **A lock inside the directory it guards cannot be made with the
  directory.** A sweep that found a new session directory before its lock
  existed would take the lock and delete a session that was starting. The
  lock is a file beside the directory (`s.<host>.XXXXXXXX`, and the same with `.d`), the
  sweep goes by lock files alone, and a launcher checks its lock file is
  still there after locking it.
- **Apptainer's options split their values.** `--bind` at commas and colons,
  `--env` at commas, `--home` at a colon, `--security` at commas. Binds go as
  `--mount type=bind,"source=...","destination=..."`, which is read as a
  line of CSV (a quote in a path is doubled); variables as
  `APPTAINERENV_NAME`; the filter is copied into the session directory,
  whose path the launcher controls and refuses if it has a comma or a colon.
- **Under Apptainer, a bind's source must not be inside a directory a
  session can write.** Apptainer resolves the source on the host and follows
  a link there; Docker's `volume-subpath` refuses one. The four directories
  Claude logins share were in the default login's own directory, as they are
  in its volume under Docker. A default session replaced `plans` with a link
  to the user's home, and the next `--sandbox-profile` session had that home
  read-write. They are now in `claude-shared/`, which no session is given
  whole, and every Claude session, the default one too, gets the four bound
  out of it. Two smaller cures were tried on a real Apptainer and fail: a
  check for a link before the launch (a running session puts the link back
  between the check and the mount), and binding each directory over itself
  so that it cannot be renamed from inside (a `--sandbox-apptainer` session
  makes a mount namespace without that mount and renames it there). The
  fake `apptainer` follows no links and mounts nothing, so only
  `tests/e2e-apptainer/real-apptainer.bats` shows this; the integration
  tier holds the rule itself, that no session's bind has a source inside a
  login's directory. The installer has the same duty: it seeds Codex's
  `config.toml` into a login's directory, and must not write through the
  name (`agent_apptainer_post_build`).
- **An Apptainer session must never have the user's terminal open.** Docker's
  `-it` gives a container one of its own; `apptainer run` leaves it on the
  user's, in the launcher's own process group, and no system-call filter
  makes that safe. `kill(0, SIGSTOP)` from inside stopped the launcher as
  well, the user's shell came back with its prompt, and a process the session
  had put in a session of its own (`setsid`) read what was typed there, a
  `sudo` password included: the kernel stops a background reader only when
  the terminal is its own controlling one. So a session gets a terminal that
  `script(1)` makes (`apptainer_on_pty`), or, with input or output
  redirected, none at all (`apptainer_off_tty`: `setsid`, and a pipe of the
  launcher's own in front of whatever the caller gave it). `/dev/tty` cannot
  be hidden with a bind:
  Apptainer skips one under `/dev` whose two ends differ. Anything else that
  runs a login's files (`apptainer_aux`) gets no terminal either.
- **A descriptor is not a pipe unless it is one.** Docker's client copies
  bytes between the caller's files and the container; Apptainer hands the
  descriptor over, and a process may open its own descriptor again through
  `/proc/self/fd`, held to the file's mode and not to how it was opened. With
  `< prompt.txt >> run.log` a session wrote to the first and emptied the
  second, and one started from a script that bash was reading on its input
  added lines to that script, which ran on the host. The first version of
  `apptainer_off_tty` piped terminals and let files through. The second let
  the caller's pipes through, as being "no more when opened again than they
  were", and that is wrong: a pipe's reading end opened again for writing is
  its writing end, so `cat job.sh | bash` and a here-document were the same
  hole. `fd_passes` lets through `/dev/null` and a closed descriptor, and
  everything else is copied. What copies the session's input (`copy_in`) is
  ended with the session, or it would take the next of the caller's input
  from whatever the caller runs afterwards.
- **An EXIT trap is not a promise.** SIGKILL has none, and a terminal that
  closes sends SIGHUP twice, from the kernel and from the shell in it: bash
  ends at once on the second, trap or no trap. A session that no longer hears
  of the hang-up itself then outlived its launcher. `apptainer_watch` is a
  process that waits on the lifeline and does the cleanup whichever way the
  launcher went. It works only while nobody else holds the lifeline's writing
  end, and every part of a pipeline and every `$( )` is a shell that inherits
  it: hence `6>&- 8>&- 9>&-` on the one and `let_go` in the other. And ending a session means SIGKILL when SIGTERM
  is ignored. So is every program of the host's that the launcher starts once
  the lifeline is open, and one of them is not the launcher's to vouch for:
  `git credential fill` runs the user's own helper, and a helper that leaves
  a process behind (the cache's daemon) held the lifeline and the login's
  lock for as long as it lived. `git_session_env` is called without them.
- **What waits for the launcher to be gone must not be in the launcher's
  process group.** `apptainer_watch` was a plain background command, and what
  kills a launcher outright often kills its group: `timeout -s KILL`,
  `kill -9 %1`, a scheduler that ends a job by group. The watcher died with
  the launcher, and the session, which is in a session of its own, went on
  with the project mounted and nobody to end it. Job control is switched on
  for that one command (`set -m`), which is how bash gives a background
  command a group of its own. The test of a killed launcher had killed one
  process ID; it kills a group now, in both tiers.
- **Read-only does not reach a mount under a mount.** Apptainer binds the
  host's `/sys` writable, and in it the control groups that are the user's
  own: `cgroup.kill` ended processes outside the container's PID namespace.
  Binding `/sys` over itself read-only leaves `/sys/fs/cgroup` as it was;
  every filesystem under it is bound in turn (`apptainer_sys_args`). The same
  was true of `--sandbox-ro`, and was missed when `/sys` was fixed: a
  filesystem mounted below the path was writable in the session, where
  Docker's read-only bind is read-only all the way down. Each is bound in
  turn there too (`apptainer_binds_below`), but for one that is below the
  project or a `--sandbox-rw` path given inside the read-only one. What is
  mounted there after the session has started arrives as it is on the host,
  and nothing here can change that: an automounter's directory under the
  path is said, and the README says the rest.
- **git runs what the repository it is started in tells it to.** The launcher
  asked `git credential fill` from the project, whose `.git/config` a session
  writes, so a `credential.helper` or `core.askPass` left there ran on the
  host, as the user, at the next `--sandbox-git` or `--sandbox-doctor`. That
  was so under Docker too, up to v1.8.1. `git_host_fill` asks from `/` and
  hands over the user's own settings that depend on the project (`includeIf`),
  by their scope. `git config --get` runs nothing and stays where it was. The
  PowerShell launcher mirrors it. Tests of this need the real git. The first
  version left out everything the repository sets, and with it
  `credential.<url>.username`, which is how somebody with two accounts on one
  host says whose a project is: the session was given the other account's
  token, and nothing said so. That one is data and not a command, and goes
  into the request (`git config --get-urlmatch`). A helper that is passed over
  is said to be (`git_repo_passed`, `git_repo_note`), or whoever set it on purpose sees only
  "no credential stored". On Windows the place to ask
  from is not the root of the drive, which is the project for somebody who
  works there, but the system's directory, with `GIT_CEILING_DIRECTORIES` on
  its parent: `C:\` is above it (`Get-GitAskDir`). A test of "the planted
  helper did not run" needs a second half showing that it would have: with a
  helper of the user's own answering first, the first version of that test
  passed wherever git was asked.
- **"Contains" is half of a refusal.** The check that keeps the state
  directory out of a session refused a path that takes it in, and not one
  inside it. A session started in `claude-shared/` put a link there, and the
  next session followed it to the user's home. And a name is half of a
  directory: a home mounted in two places has two that no `pwd -P` brings
  together, so `path_within` compares with `-ef` as well. And a check is good
  for the moment it is made: a session in a directory above can put a link at
  the project's path while the next one starts, so the paths are resolved
  again directly before it does (`apptainer_mount_recheck`). And the state
  directory is half of where the logins are: one kept on scratch space, by a
  home with a quota, is a link there, and a bind follows it. A session
  started at the top of that scratch space read another login's credentials
  and left a link for the next session's bind. `state_far_ends` gives where
  each link among the state directory's own entries leads, and
  `apptainer_mount_refusal` judges every far end both ways round; one that
  cannot be followed is judged by what the link says. The stand-in follows
  no link: the real tier has the session. And the far end is the last of
  the places such a bind goes through: a second link on the way, or a
  directory on the way that is itself a link, sends the bind wherever
  whoever can write its directory says. `link_trail` takes the path a step
  at a time, as the kernel does, and gives every link it meets with the far
  end; each is judged by the directory it is in.
- **NFS takes a shared lock only on a file open for reading**, and an
  exclusive one only on a file open for writing. The login lock was opened
  with `>>`, so on an NFS home no session held it, and a login in use could be
  deleted. Open a lock file with `<>`.
- **PowerShell gives `$null` to a .NET string as an empty one, and what an
  empty environment variable is changed in 7.5.** Up to .NET 8
  `SetEnvironmentVariable(name, "")` removed the variable; from .NET 9 it sets
  it to nothing. `Get-GitCredential` "removed" `GIT_DIR` that way, and git
  stopped at the empty one for anybody whose configuration has an
  `includeIf "gitdir:"`. The vendored pwsh is 7.4, so everything passed here;
  the macOS job failed, because its runner has a newer one, and was taken for a
  peculiarity of macOS until the test was run under 7.5 on Linux. When a test
  fails on one runner alone, compare the versions of its tools first. Remove a
  variable with `Set-ProcessVariable NAME $null`.
- **PowerShell before 7.3 does not pass a quote inside an argument.** Windows
  PowerShell 5.1 and PowerShell 7.0 to 7.2 put an argument on a program's
  command line without escaping the quotes in it, so the quote ends the
  argument and the rest becomes arguments of its own. The launcher passes
  git's `user.name` to docker, and reads it in the project, whose `.git/config`
  a session writes: under a real 5.1, one planted name became `--privileged`
  and `-v C:\Users:/host`. There is no fixing that from a script, so those
  versions are refused. A session can still ask for the old way
  (`$PSNativeCommandArgumentPassing = 'Legacy'`), and can make an error of a
  program's non-zero exit (`$PSNativeCommandUseErrorActionPreference`), and
  the launcher runs in the session that typed its name: both entry functions
  set the two for themselves. A batch file cannot show any of this, because it
  cannot say where one argument ends: the stand-in on Windows is a compiled
  program, and the test starts every process with a command line it wrote
  itself.
- **A batch file is not a program, and 7.3 does not make one safe.** PowerShell
  escapes an argument for a program's own reading of its command line. A
  `docker.cmd` is run by cmd.exe, which reads `&`, `|`, `>` and quotes by rules
  of its own first: with one on `PATH`, a planted git name ran a command on
  the host under 7.6. The launcher and the installer refuse a `docker`, `git`
  or `gh` that resolves to a `.cmd` or `.bat` (`Assert-Programs`). pwsh on
  Linux has no such resolution, so only `tests/windows/launcher.ps1` shows
  this, on CI's Windows runner.
- **cmd.exe reads a batch file by position, and opens it again after every
  command.** An upgrade replaces the `.cmd` shim while a cmd.exe is in the
  middle of the old one: the one the upgrade was typed in, and any that has a
  session open. That cmd.exe reads on in the new file from the byte it had
  reached in the old. Every release up to v1.8.1 had reached byte 392
  (Codex: 390), where the first new shim had the last letter of a comment:
  `'m' is not recognized`, and then the launcher started a second time with
  the same words, a `-p` job run twice. And an `m.bat` in the project would
  have been run. So the line `exit /b %ERRORLEVEL%` begins at that byte, the
  `pwsh` line is the line before it (this release's cmd.exe resumes at the
  same byte), and **nothing above that line may change its length, in any
  release**: what varies, the version, is below the last `exit`.
  `tests/unit/shim.bats` holds the byte; `tests/windows/launcher.ps1` swaps
  the file under a running cmd.exe, from v1.8.1's own installer
  (`tests/fixtures/v1.8.1/*.ps1`). A batch file started from a batch file
  without `call` never comes back, which is how a planted file can hide
  what happens after it: count what ran, not the exit code.
- **CI's Windows runner checks the repository out with Windows line
  endings, and nothing else does.** The PowerShell installer hashed its
  embedded files as they stood in the script and wrote them with line
  feeds, so on such a checkout `-Check` called a fresh install "out of
  date" and every run rewrote it. Nobody saw it (the documented `irm | iex`
  fetches line feeds, and so does a clone under WSL) until a test of
  `-Check` ran on that runner: it passed on a real Windows machine under
  three PowerShells and failed in CI. `Get-AssetSha` hashes what will be
  written. When a Windows test passes here and fails there, look at the
  bytes of the checkout first.
- **No function may have a name that the script's last line begins with.**
  A PowerShell installer ended in `Invoke-Installer` and had a function
  `Invoke-Install`: cut three bytes short, the download installed without
  the version check. The bash installers end in `{ main "$@"; }` for the
  same reason. It is `Install-Sandbox` now, and every cut of the last line
  is tried.
- **cmd.exe looks in the current directory before `PATH`, and the current
  directory is the project.** The `.cmd` shim ran `where pwsh` and `pwsh`
  by bare name, so a `pwsh.bat` that a session had left in the project ran
  on the host at the next launch from cmd.exe. In v1.8.1 too. The shim sets
  `NoDefaultCurrentDirectoryInExePath` and asks `where $PATH:pwsh`. It
  cannot help a name typed at cmd.exe itself (a planted `claude-sandbox.bat`
  runs before the shim is found); `WINDOWS.md` says so. Only
  `tests/windows/launcher.ps1` shows this.
- **A `.ps1` typed in a window runs in that window's process.** The launcher
  put the git credential into the environment for docker to read, and it was
  still there afterwards, for everything started from that window. In v1.8.1
  too. `Clear-GitSecrets` takes it out again in a `finally`, and puts back a
  value the window had before.
- **`(Get-Location).Path` is PowerShell's name for a directory, not the file
  system's.** On a network share it begins `Microsoft.PowerShell.Core\FileSystem::`,
  and on a drive made with `New-PSDrive` it is `Name:\...`: docker was
  handed that. `ProviderPath` is the path. The test of UNC paths had passed
  because `SANDBOX_FAKE_PWD` gave it a bare one.
- **On Windows a link is not always a link to .NET.** `ln -s` in a Linux
  container, on a bind mount of a Windows drive, makes a link of WSL's own
  kind (reparse tag `0xA000001D`). .NET gives it no `LinkTarget`, so
  `Resolve-LinkPath` took it for an ordinary file or directory, the refusals
  judged its name, and docker's Linux side followed it: round 2's fix for
  links did not hold for the one kind of link a session can make. Windows
  cannot read where such a link leads, so it is refused. It is told from a
  cloud folder's placeholders, which are reparse points too and must go on
  working, by the name-surrogate bit of its tag (`Test-DeadLink`). The test
  writes the reparse point itself, so it needs neither WSL nor docker.
- **Windows PowerShell 5.1 reads a script without a byte order mark in the
  machine's old code page.** The launcher has dashes in its messages, and the
  last byte of one is a closing quote there: up to v1.8.1 the installed
  launcher did not parse in a 5.1 window, where typing its name runs the `.ps1`
  and not the `.cmd`. It refuses 5.1 now, and has to parse there to say so:
  `Get-LauncherText` puts the mark in.
- **`exit` in a script piped into `iex` closes the window it was typed in.**
  The installer is run as `irm ... | iex`, so every refusal it had, and
  `-Check`, took the window and the message with it. `Stop-Installer` exits
  everywhere but in a window; there it leaves the code in `$LASTEXITCODE` and
  throws, and `Invoke-Installer` catches. The first version asked the wrong
  question, "was this started with `-File` or `-Command`?", and so took a
  script that runs the installer through `iex` for a window: the script went
  on after a refusal and the process answered 0. The question is whether a
  script file is running anywhere above (`Get-PSCallStack`), and failing
  that, whether the process has a keyboard and nothing to run. For the same
  reason the installer's `$ErrorActionPreference` is set inside
  `Invoke-Installer`: outside a function it would be the window's from then
  on. Do not write a bare `exit` in `src/ps/lib.ps1` or the two installers.
  A pwsh at a real keyboard is not in the suite (its line editor waits on a
  terminal's answers); `-NoExit` stands in for the window there.
- **`pwsh -File script.ps1` reads the script's arguments as parameters,
  and splits a word that begins with a dash at its colon.** That is how the
  `.cmd` shim starts the launcher, so from cmd.exe `--sandbox-ro=C:\data`
  arrived as `--sandbox-ro=C` and `\data`, and `--mcp-config=https://...`
  the same. In v1.8.1 too. There is no switch that turns the reading off. A
  launcher that is the file the process was started for takes its words
  from the process's own argument list (`Get-TypedWords`); typed in a
  window or run from a script it gets what it always got. pwsh on Linux
  splits the same way, so the Linux suite shows it.
- **In a batch file, a `)` in `%*` ends the parenthesised block it is in.**
  The shim ran pwsh inside `if ... ( ... )`, so `Bash(git:*)` as an argument
  ended the block: a false "no pwsh" message and a lost exit code. pwsh is
  on a line of its own now, reached with labels and `goto`. Only
  `tests/windows/launcher.ps1` shows it.
- **In PowerShell, writing out the items of a list unrolls an item that is
  itself a list.** Typed in a window, `Read,Write` is one word holding two.
  `foreach ($w in $Given) { $w }` made two words of it, so
  `--sandbox-ro d1,d2 -p x` mounted `d1` and handed the agent `d2`: round
  4's own fix for words from cmd.exe did that to words typed in a window.
  `, $w` keeps the item whole.
- **A window hands `-Name:Value` to a script without parameters as two
  words**, `-Name:` and `Value`. `Invoke-Upgrade` reads both forms.
- **The first upgrade to a release is made by the old launcher and the new
  installer.** Every PowerShell launcher up to v1.8.1 handed what followed
  `--sandbox-upgrade` to the installer by position (below), and the first
  position is `-Prefix`. Fixing the launcher fixed every hop but that one:
  `claude-sandbox --sandbox-upgrade -Force`, typed in a project under
  v1.8.1, made this release's installer put the launcher into
  `<project>\-Force`, add that to `PATH` and remember it, and the name went
  on running v1.8.1. The installer refuses a directory that is one of its
  own options (`Assert-DirGiven`), and a test drives v1.8.1's launcher from
  the fixtures against this tree's installer. When a fix is in the thing an
  upgrade replaces, ask what the thing that is not yet replaced will do to
  the new half.
- **`return ,$list` and `@(...)` do not go together.** The comma makes the
  list one object, so that an empty or single one survives the return, and
  `@()` around the call then holds that one object: two profile volumes were
  one name, and `-Purge` deleted neither. Write the items out and let the
  caller collect them.
- **An array splatted at a script block is positional.** `& $block @words`
  gave `-Check` to the first parameter that takes a value. `Invoke-Upgrade`
  sorts the words into a hashtable of names first.
- **PowerShell reads a program's output in the console's encoding, and git
  writes UTF-8.** On a console in an older code page a helper's path with an
  accent in it was handed back to git as other letters. `Invoke-Git` sets the
  console to UTF-8 for the call and puts it back; where there is no console
  there is nothing to set.
- **A Windows account name is not a docker name.** An image's name takes no
  capital, and neither an image's nor a volume's takes a space, so `Bob` could
  not install and `John Smith` could not start. `Get-ImageUser` and
  `Get-VolumeUser`, one text for the installer and the launcher, change only a
  name docker refuses: every name that worked keeps its volumes, which hold
  the logins. "A name docker refuses" is judged on the whole image name: the
  first version judged the account's part alone, and moved `-a`.
- **The filters refuse two requests of `ioctl`, and must go on refusing
  them.** While a session was on the user's terminal, `ioctl(TIOCSTI)` let it
  type a command there and exit, and the user's shell ran it, outside every
  protection. A terminal of its own ends that too; this is the second lock. Docker's
  default profile allows `ioctl` whole, so the Apptainer profiles are that
  profile with two requests refused, `TIOCSTI` and `TIOCLINUX`, in all four
  files. The rules look odd for a reason: the kernel reads the request as 32
  bits and seccomp compares 64, so "not equal" is passed by `0x100005412`;
  only a masked comparison is right, libseccomp has no masked "not equal",
  and an unconditional rule for a call replaces its conditional ones. Hence
  35 rules that each allow, generated and checked by `ioctl_rules` in
  `tools/gen-seccomp.sh`. Do not "simplify" them to one. The fake
  `apptainer` applies no filter: `tests/e2e-apptainer/real-apptainer.bats`
  compiles a probe in a session, and asks on a pipe so that nothing is ever
  injected (the filter's answer is EPERM, the kernel's own ENOTTY).
- **node's interface list is not the machine's addresses.**
  `os.networkInterfaces()` leaves out every interface that is not up and
  running, and the kernel goes on delivering to their addresses: `docker0`
  with no container on it is one on most developer machines. The proxy took
  "this machine's own addresses" from that list, so a service listening on
  every address was reached at 172.17.0.1 from a session that had not been
  given `--sandbox-host-services`. The proxy now asks the kernel as well
  (`routesToSelf` in `egress-proxy.js`): a datagram socket pointed at the
  address, nothing sent, and the source address the kernel picked read back.
  An answer it cannot get is a refusal, and so is everything until it has
  heard that loopback is local. The table's made-up interface list had
  `docker0` in it, which is how the test passed; `table route` in
  `tests/unit/proxy.bats` now runs the real proxy against a real interface
  that is down, in a network namespace where one can be made, and says in a
  note when it could not. The source address alone is not enough: for a
  second address in one subnet the kernel's own route names the first one, so
  "sent from elsewhere" is checked again by binding a socket to the address.
- **Passing over a repository's settings is not the same as git not seeing
  them.** `git_host_fill` hands git the user's own credential settings and
  leaves the repository's out. Two things went with them that are not
  commands. A helper with an empty value is how a repository says "no helper
  here": left out, the user's own helper answered, and a token was forwarded
  where v1.8.1 forwarded none. It is handed over now, under its own key and
  in its place, since an empty value runs nothing. And the user's own helper
  may read a setting of the repository's for itself (Git Credential Manager
  reads `credential.namespace`): asked from `/` it no longer finds it. That
  cannot be handed over, since nobody knows what a helper does with a
  setting, so every one that is passed over is named (`git_repo_passed`).
  Both launchers.
- **What the project's git config says is printed by the launcher, and a
  session writes it.** The origin's host is in every message of
  `--sandbox-git`, and with a newline in the URL the rest of it came out as a
  line that began `sandbox:`. A host with a control character or a space in
  it is no host (`git_url_host`), and doctor shows a name without its control
  characters (`shown`). The session is still given the name whole.
- **An `apptainer` is Apptainer when it says so.** The version was the first
  number in what `apptainer --version` printed, so a link of that name to
  SingularityCE passed the refusal D11 asks for. The line has to begin with
  `apptainer`, or be a bare number, which names nothing else.
- **A manifest written at the very end forgets what was done before a
  failure.** `--runtime all` sets up Docker and then Apptainer, and the
  Apptainer half builds an image, which can fail. The launcher, the Docker
  image and both volumes were then there with no manifest: `--check` said
  "not installed" and `--uninstall` found nothing. The manifest is written
  after Docker's half as well (`manifest_write docker`).
- **A test that starts a launcher with no runtime named is a Docker launch
  on the machine it runs on.** The real-Apptainer tier has the real docker on
  `PATH`, and an image is named for the user, not for the throwaway home: on
  a developer's machine one such test would have started a container from
  their own image on their own logins. It is given a `docker` that cannot
  answer.
- **`--containall` is a request, and a site's `apptainer.conf` can refuse
  it.** Three settings there take a protection away whatever a container is
  started with, and Apptainer only warns: `allow pid ns = no` (its own
  configuration file suggests it for clusters) and `allow ipc ns = no` leave
  a session in the host's namespaces, among the user's own processes, which
  it can signal; `mount hostfs = yes` mounts every filesystem of the host
  into it. The installer's check, doctor and every launch passed such a
  machine, because none of them asked. `hostfs` is now in `--no-mount`, in
  `APPTAINER_FLAGS`; the other two cannot be overridden, so a
  container is asked what its namespaces are and they are compared with the
  launcher's own (`apptainer_ns_check`, at every launch, since the file is
  the site's to change; `protections_check`; doctor). No answer is not a
  pass. The fake `apptainer` has no site configuration: the real tier puts
  one in front of the real one with `apptainer -c` (`site_apptainer`).
- **`apptainer build` gives `%post` the host's `/tmp`.** Under Docker a `RUN`
  step's `/tmp` is the build container's, and the Dockerfiles' steps were
  written for that: they download to fixed names (`/tmp/rustup-init.sh`,
  `/tmp/claude-install.sh`) and run them. On a machine that others use, two
  builds collided there, anybody could stop every build by making the names
  first, and where the kernel does not protect files in a sticky directory
  whoever made one could change what the installing user then ran. Both
  builds bind a directory of their own over `/tmp` and `/var/tmp`
  (`BUILD_BINDS`). The Dockerfiles stay as they are (rule 8 of the plan's
  section 5.10); the manual's hand build does the same.
- **A request has every number the kernel takes for it.** The filter held
  `PTRACE_SETOPTIONS` and `PTRACE_SEIZE` to "no seccomp events", and allowed
  every request below them outright. x86 still has `PTRACE_OLDSETOPTIONS`,
  request 21, which the kernel treats as `PTRACE_SETOPTIONS`. It is held to
  the same bit now, and "everything from 22 to 0x41ff" is twelve masked
  rules, because libseccomp will not compare one argument twice.
  `check_ptrace` in `tools/gen-seccomp.sh` evaluates the rules for every
  request, upper bits included. Do not shorten them. The tests read a few
  rules of the many, and a hand edit of another passed them all:
  `tests/unit/seccomp.bats` holds each file's checksum. A profile changes by
  running the generator, and its sum there in the same commit.
- **A filter's answer is only as good as nothing outranking it.** `clone3`
  is under `SCMP_ACT_TRACE`, which says "not implemented" while no tracer is
  attached. Every filter on a process is run and the lowest answer wins, and
  "ask a listener" (`SECCOMP_RET_USER_NOTIF`) is lower than TRACE: a filter
  of the session's own with a listener, answered "carry on", would run the
  call. The ptrace rules had closed the tracer and left this. `seccomp` is
  allowed only without `SECCOMP_FILTER_FLAG_NEW_LISTENER` now, in the two
  session profiles (the nested ones allow `clone3` anyway). When a rule
  relies on an action's rank, list what ranks below it and does not end the
  call. The fake applies no filter: the real tier's probe asks for a
  listener and expects EPERM.
- **A test cannot see its own descriptors 1 and 2 from inside `$( )`.**
  There, 1 is the substitution's pipe and 2 wherever errors were sent. The
  stand-in recorded a session's three descriptors that way, and so did the
  test that compared them with the caller's: only 0 was ever compared, and a
  session handed the caller's own output pipe passed. Look at a descriptor
  under another number (`7<&1`, then `/dev/fd/7`). The same review found the
  terminal path's whole environment scrub untested, because every test goes
  through bats' `run`, which is no terminal: `at_terminal` exists for that.
- **`"${1%/}"/*` does not match when `$1` is `/`.** The expansion is empty,
  and bash from 4.2 on does not match a quoted empty string followed by
  `/*` against a path (3.2 does, so macOS hid it). The purge's guard
  against deleting through a link that leads above the home directory did
  not know the root. It asks `path_within` now, which is one function for
  the launcher and the installer. Put a path into a variable before
  matching on it. And the root has more names than `/`: after `cd //`,
  `pwd -P` says `//`, which is how a link's far end is read. `path_within`
  asks whether the directory is the root (`-ef /`), not what it is called.
- **A session's home is only as usable as the filesystem it is kept on.**
  Its home and `/tmp` are directories under `$TMPDIR` or `/tmp` on the
  host, and where that is mounted `noexec` nothing in them can be run:
  what `npm install -g` and `cargo install` put there fails with
  "permission denied" and nothing said why. `path_noexec` reads the mount
  table; the launch and doctor say so and name `SANDBOX_SESSION_DIR`.
- **A check made under one filter says nothing of another.** The launch
  asked a container whether it was under the filter, under the ordinary
  one; `--sandbox-apptainer` swaps the nested one in afterwards, and the
  probe for nesting only asked whether a namespace can be made, which it
  can all the more with no filter. A nested file that said `{}` started an
  unfiltered session, and doctor said "ok". The nesting probe asks for
  `Seccomp:` in the same container (`apptainer_nest_probe`, `NEST_FILTER`).
  When a protection has two forms, each form is checked where it is used.
  And a damaged file has more forms than `{}`: one that is gone, empty or
  not JSON starts no container at all, which was reported as a machine that
  will not nest. A container that never answers was not started, and that
  is the filter's failure; only one that answered and then could not make a
  namespace is the machine's.
- **`flock` fails for more than one reason.** 1 is "somebody else has it";
  anything else is a filesystem that gives no locks. The session lock took
  every failure for the first: five tries, "cannot create a session
  directory", no reason, and five files left. The login lock already told
  the two apart.
- **A file that is there is not a filter that is in force.** Apptainer takes
  a seccomp file that says `{}` for "no filter" and starts the container
  without a word. The file is in the user's own directory, and a launch
  looked only at its being there. The container that is asked for its
  namespaces at every launch is started with the session's filter and asked
  for `Seccomp:` too.
- **A container that cannot read `/proc` can answer nothing, the filter's
  state included.** The launch asks a container for its namespaces and its
  `Seccomp:` line together. On a site that mounts no `/proc` in a container
  all three come back empty, and the empty `Seccomp:` was read first: "the
  filter's file may be damaged", with an upgrade recommended that could not
  help. The filter is judged only where the namespaces could be read; the
  rest is "a container could not be asked". The stand-in had answered
  `seccomp=2` for a container with no `/proc`, which no real one can.
- **A session's own files must not be inside what a session is given.**
  `SANDBOX_SESSION_DIR` pointed into a login's directory put the files a
  session is ended by, the script its terminal runs and its copy of the
  filter where the session writes. `apptainer_session_dir_check` refuses a
  place inside the state directory, or inside what a login's link leads to.
- **An interface is not a network.** The installer's check and doctor took
  "no network of its own" for "no interface but `lo`". A machine with a
  tunnel module loaded (`sit`, `ipip`, `ip_gre`) has that module's idle
  device in every new network namespace, down and with no address, and was
  refused with nothing its user could do. The question is what connects and
  what is routed: `route=none`, and no route in `/proc/net/route` or, off
  `lo`, in `/proc/net/ipv6_route`. A count that is missing from the answer
  is not a pass; a list the container could not read counts as empty, and
  the connection that was tried is what stands behind it.
- **The kernel answers "which address would you send from" with whatever it
  has.** A range routed to the machine answered "from `::1`" only while the
  machine had no other IPv6 address; with a global one the kernel names
  that, and no socket binds in the range, so both of the proxy's questions
  said "elsewhere". For IPv6 the kernel's route list is read as well
  (`localRoute6`: the local flag in `/proc/net/ipv6_route`). The table's
  namespace had no global address, which is how the test passed. And that
  list does not say which table a route is in: a transparent proxy's
  `local ::/0`, which only the packets it marks ever take, made every IPv6
  address the machine's own, and every name with one was refused. A local
  route to everything names no address. And the first question has an answer
  the list of "no route" errors did not have: `EINVAL`, for a destination
  under a `blackhole` route. Taken for "no answer", one such address among a
  name's refused the whole name.
- **A tmux pane works a path out again unless it is handed the path.** The
  state directory comes from `XDG_DATA_HOME` and `HOME`, and in a pane those
  are the tmux server's. Under Apptainer the pane is given the directory the
  launch resolved, as it is given the launching shell's `PATH`.
- **Without the site's binds a container has no `/etc/hosts` worth the
  name.** `--no-mount bind-paths` takes the host's away, the image's is
  empty, and a session has no DNS: `localhost` did not resolve, and node,
  Python and Java could not reach a project's own server by that name. Each
  container with a session's options is given one that names its loopback
  (`apptainer_hosts_file`).
- **A mode is not the string `700`.** A directory made under a set-group-ID
  parent is 2700, and `chmod 700` leaves that bit: such a login was "open to
  other users" at every launch and in every `--check`, for ever. And a
  directory reached through a link has the link's mode, 777, unless the
  link is followed (`stat -L`). `mode_private`, for the launcher and the
  installer alike.
- **Doctor must refuse what a launch refuses.** It printed `project mount X
  -> X` for a directory that every launch from there was refused for, and
  ended 0. Whatever a launch checks before it starts, doctor asks the same
  function (`apptainer_mount_refusal`). The same went for four more that a
  launch refuses and doctor only printed: a `SANDBOX_WORKDIR` that is
  refused, a `--sandbox-ro` path that is not there, a setting of the other
  runtime's, and `--sandbox-no-gpu` where every container is given the GPU.
  Under Apptainer each fails the report (`DOCTOR_REFUSED`). Docker's report
  ends as v1.8.1's did. The round after found three more of what the launch
  itself asks for: `--sandbox-apptainer` with no Apptainer in the image or
  on a machine that will not nest, `--sandbox-gpu` with no GPU, and one path
  given to both mount flags. Each time the cause was the same: doctor worked
  out again, in its own words, what the launch had decided. After v1.9.0
  each thing a launch is refused for before a session starts is one
  function, named `*_refusal`, that prints what the launch says or nothing
  (`apptainer_refusal`, `image_refusal`, `terminal_refusal`,
  `session_dir_refusal`, `login_dirs_refusal`, `nest_refusal`,
  `container_refusal`, `gpu_refusal`; `apptainer_gpu_look` and
  `host_mount_look` for the two that decide more than yes or no). The launch
  stops at the first that says something, and doctor's status is theirs: its
  rows show the detail with the same small tests (`sif_missing`,
  `sif_too_old`). Three are not asked that way: doctor fails for a missing
  `script` or `setsid` wherever it is run (`terminal_lacks`), where
  `terminal_refusal` is the launch's alone; both read what one probe for
  nesting left (`NEST_FILTER`, `NEST_ERR`), and `nest_probe_refusal` is the
  launch's words for it; and a filesystem without locks is found by taking
  one, in `apptainer_session_begin`, which ends doctor's report there with
  the launch's message. **A new refusal is a new such function, called by
  both, with a line in the test that sweeps them** ("wherever a launch is
  refused…" in `apptainer-launcher.bats`). Two things met on the way: a
  function that asks whether there is a terminal cannot ask inside `$( )`,
  where its output is a pipe, so the caller asks and hands the answer over;
  and a helper must not take a name the Docker path has (`image_has_apptainer`
  did, and a Docker launch then said Apptainer's words: the parity file
  caught it within the minute). And a third: a function whose answer is
  read from its output must not have its error stream read with it. The
  first version ended each `*_refusal` in `2>&1`, to catch `lwarn`, and so
  caught whatever a program it ran said there: with a missing library in
  the caller's `LD_PRELOAD`, the loader's complaint was a reason, and every
  launch was refused. They write with `rline`, to their output alone.
- **In node, `socket.connect`'s error comes to its callback.** The proxy
  read the source address in that callback without looking at the argument,
  so a question that had failed was answered "from elsewhere", which lets
  through. And a destination the kernel would reach *from loopback* is the
  machine's own whatever its address: an IPv6 range routed to the machine
  answers from `::1`, and passed both of the other questions.
- **A tmux server has the `PATH` it was started with too.** `module load
  apptainer` after the server was started: the launch found `apptainer`,
  said "started", and the pane's own launch did not. Under Apptainer the
  pane is given the launching shell's `PATH`. Docker's pane is as it was.
- **A path is resolved to its last component, or it is not resolved.**
  `resolve_host_path` resolved a directory with `cd && pwd -P` and, for a
  file, only the directory it is in. So `--sandbox-ro ./notes.txt`, where a
  session had put a link at that name, was judged as a file in the project
  and mounted as whatever the link named: `--sandbox-rw ./out.log` got past
  the refusal that `--sandbox-rw ~/.bashrc` meets, and under Apptainer a
  link to a login's credentials got past the refusal of the state
  directory. In v1.8.1 too. The file's own links are followed now, one at a
  time (there is no `readlink -f` on BSD), and what is judged, mounted and
  named is the file itself. PowerShell's `Resolve-Path` resolves no link at
  all, so there it was directories as well (`Resolve-LinkPath`, junctions
  included).
- **Where an install went is in its manifest, and the next run has to read
  it.** `--prefix` and `--src-dir` were honoured by the run that was given
  them and by no other. The documented upgrade, the plain install command,
  wrote the new launcher to the default directory and left the old one
  where `PATH` found it first: this release's launcher fixes would not have
  reached anybody who installed with `--prefix`. And a run for the second
  runtime rewrote `src_dir=` to the default, after which Codex's launcher
  looked for its Dockerfile in the wrong place. In both installers the
  flag wins, then the manifest, then the default (`remembered_dir`,
  `Get-InstallDir`); in bash the caller's own `BIN_DIR` or `SRC_DIR` comes
  between the flag and the manifest, since v1.8.1 read them. A directory
  given by a relative name is made absolute before it is recorded
  (`from_here`), or the next run would read it back against wherever it was
  started. And Codex's launcher finds its Dockerfile by the manifest's
  `dockerfile=` line, not by `src_dir=`, which a run for the other runtime
  with another `--src-dir` moves.
- **What a file remembers is true of the day it was written.** Reading the
  manifest's directories back, above, was a change with a cost nobody
  counted: v1.8.1 wrote `bin_dir=` and `src_dir=` into every manifest, a
  default install's too, as absolute paths, and never read them. So after a
  home directory had moved (a cluster's homes migrated, an account renamed)
  the plain upgrade, which v1.8.1 took in its stride, put the launcher and
  the Dockerfile under the old path or stopped at "cannot create". A
  remembered directory is used only while it is still a directory, and one
  the account can write (the old home is often left mounted read-only for a
  while, and the first version stopped at it); otherwise the default is, and
  one line names both (`remembered_dir`, `gone_dirs_note`; `Get-InstallDir`
  asks by making a file, `Test-DirWritable`). A directory the caller names,
  by flag or by variable, is used as named, there or not. When code starts to read something an earlier
  release only wrote, ask what every copy of it already out there says.
- **`rm -rf` of a link removes the link.** A login kept on scratch space, by a
  home with a quota, is a link in the state directory. `--uninstall --purge`
  listed it, removed the name, said "removed" and deleted the manifest: the
  credentials stayed at the far end with nothing left that named them. The
  same in `--sandbox-delete-profile` under Apptainer, and for Codex's
  `codex-bin`. Where the thing to delete is a link to a directory, the
  directory is what is deleted, then the link, and the list shows where it
  leads before the question (`remove_through`, `led_to`; the launcher's
  `apptainer_delete_profile` has its own copy). "Removed" is said only after
  looking: `rm -rf` answers 0 for a link whose target it never touched. A
  link to the home directory, to the directory the logins are kept in, or to
  anything above either is no login and is refused (`no_login_dir`). This is the top-level name only: a link *inside*
  a login's directory is still not followed, which is `rm -rf`'s own rule and
  the right one, since a session can make those. Tests of a deletion need a
  marker at the far end, or the lie passes.
- **A path read back from a manifest is a path only when it begins at the
  root.** v1.8.1 recorded `--prefix tools --src-dir src` as typed, and never
  read them. Once the installer went back to what the manifest remembers, a
  plain upgrade started in some project overwrote that project's own
  `src/Dockerfile` and wrote a launcher into its `tools/`; `-Uninstall` under
  PowerShell deleted them; and Codex's launcher built the project's
  Dockerfile as the user's image. A relative value is taken for "not known"
  (`remembered_dir`, `manifest_abs_or`, `codex_src_dir`, `Get-InstallDir`,
  `Get-CodexSrcDir`): the default is used and said, and nothing is removed
  by such a name. When a release starts reading something an earlier one
  only wrote, look at everything the earlier one could have written there.
- **What comes before a question is not progress.** The list a purge shows
  went through `say`, which `--quiet` shuts, so `--purge --quiet` asked
  "Delete them?" of nothing, and then deleted what a login's link led to
  without its ever having been named. Such lines go through `warn_more`,
  and in PowerShell straight to the error stream, not through `Say`.
- **A purge that did not reach the logins must not read as one that did.**
  With Docker stopped, `--uninstall --purge` listed the volumes, passed over
  each as "not there", removed the install's record and ended 0; the next one
  said "not installed", and the credentials had nothing left that named them.
  "No such volume" and "no Docker" are the same exit status from
  `docker volume inspect`, and one of them that goes wrong once passed over a
  login without a word: the deleting asks nothing before it removes, and
  judges a failure by the list. So the purge asks for the list of volumes, once,
  before anything is removed (`purge_find_vols`, `Find-PurgeVolumes`), and a
  list that fails is a Docker that does not answer. Asked first whether it
  was there and then for the list, one that went away in between ended the
  bash installer half done without a word, and PowerShell said "No login was
  found". A purge whose install is Docker's stops before anything is removed, and one
  with no record finds logins by their names. In a test
  `FAKE_DOCKER_INFO_RC` fails `docker info` alone and the stand-in goes on
  deleting volumes: a Docker that is not there is `stopped_docker`, and one
  that answers `info` alone is `hollow_docker` (`tests/helper.bash`).
- **Two directories with two names can be one.** The download cache is
  `$XDG_CACHE_HOME/agent-sandbox/apptainer` and the logins are in
  `$XDG_DATA_HOME/agent-sandbox/apptainer`: with both variables at one place,
  or `SANDBOX_STATE_DIR` in the cache, Claude's purge removed "the cache" and
  with it Codex's login, unlisted. Likewise two logins that are links into one
  place on scratch space: deleting Claude's there deleted Codex's. One rule
  for all of it, `kept_beside`: what shares its place with something else of
  the state directory is left, and said to be. Do not make the purge cleverer
  than that for layouts nobody has.
- **A throwaway `HOME` does not cover Docker's volumes.** They are named for
  the user, and a purge looks in Docker whichever runtime is set up. The
  real-Apptainer tier purged under the developer's own name with the real
  docker on `PATH`: on a machine with a real install it would have deleted
  their logins. A test that purges with a real docker sets
  `SANDBOX_FAKE_USER` (`tests/unit/docs.bats` looks). Nor does it cover a
  developer's own `SANDBOX_STATE_DIR`, `BIN_DIR` or `SRC_DIR`, which name a
  real install wherever `HOME` is: every setup unsets them.
- **A link that cannot be followed is not a plain directory, and not
  nothing.** `led_to` answers nothing for it, and `rm -rf` of the name then
  takes the link and leaves the login, "removed". A session can close its
  own login directory (`chmod 000`). And where the far end cannot even be
  seen (below a closed directory, or on scratch space this machine does not
  mount) it is no directory to `-d`: the purge's list passed it over without
  a word. `link_unread` is every link that leads to no directory from here;
  the purge and `--sandbox-delete-profile` leave such a login and say so.
- **A manifest that remembers where the launcher is does not know what a
  typed name runs.** Somebody who installed with `--prefix` under a release
  that forgot it has since upgraded into the default directory, and has two
  launchers: the manifest names the new one, and `PATH` finds the old one
  first. Every upgrade said "Done", `--check` said "launcher current" and
  "PATH ok", and none of a release's launcher fixes reached them. The
  installer asks `command -v` and compares the file it finds with its own
  by `-ef` (`shadowing_launcher`); it warns after an install, and `--check`
  fails. `common_setup` takes any directory holding a real launcher off
  `PATH`, or a developer who has the sandbox installed would get that
  warning in every installer test.
- **A git that cannot be told whose a setting is cannot be asked safely
  from outside the project, either.** `git_host_fill` hands the user's own
  credential settings to a git started in `/`, through `GIT_CONFIG_COUNT`.
  git before 2.31 ignores that, and before 2.26 has no `--show-scope` to
  sort the settings with. Such a git answered from the user's unconditional
  settings alone: the account chosen by `includeIf "gitdir:"` was lost, and
  a repository that had cleared the helpers was given a token, both without
  a word, where v1.8.1 had been right. Ubuntu 20.04 has git 2.25. What the
  git can do is asked once (`git_knows`: a setting that exists only in the
  environment, asked for with its scope). One that cannot is asked only
  where its credential settings are the same in the project as outside it
  (`git_asks_alike`), which is where nothing is lost; otherwise nothing is
  forwarded and the launch and doctor say that git 2.31 is needed. The tests
  put a wrapper in front of the real git that takes away what an old one
  lacks, so they run on CI's.
- **Nothing that came out of the project goes into `eval`, in the manual
  either.** MANUAL.md's hand-run recipe asked git from `/`, correctly, and
  piped the answer through `sed` into `eval`. The account's name in the
  request is read from the project's configuration, and a helper may hand
  back the name it was given: a name of `x; some command` ran on the host.
  The recipe reads the answer a line at a time, as the launcher does, and
  `tests/unit/docs.bats` takes it out of the manual and runs it against
  such a name.
- **`pwd -P` keeps two leading slashes.** POSIX leaves a path that begins
  with exactly two to the implementation, and bash keeps them: after
  `cd //usr` the physical directory is `//usr`. No refusal's pattern matched
  that spelling: `--sandbox-rw "/$HOME"` mounted the home directory,
  `//usr` was mirrored where `/usr` falls back to `/workspace`, and
  `//usr/share` was a second identity for one project. In v1.8.1 too. Every
  physical path goes through `one_root`.
- **Whether a directory is yours is one question, not three.** A session's
  files are kept in `/tmp/agent-sandbox-<uid>`, a name anybody on the machine
  can make first, and one that was there already was checked with `-L`, then
  `-d`, then `-O`. The last two follow a link: another user's directory at
  the first test could be a link to one of ours by the third, and where the
  kernel follows such a link (`fs.protected_symlinks=0`) the session's own
  files, the script its terminal runs among them, were then wherever that
  user pointed the link next. `own_dir` asks once, of the name itself (one
  `stat`, in the C locale, since GNU stat names the kind of file in the
  user's language), for the session directory and for the installer's build
  directory. No test can stage the moment between two questions: what is
  held is that the function asks once and that nothing asks the old way.
- **The installer asks its question of `/dev/tty`, never of its input.**
  Under `curl | bash` the input is the script. So a test that pipes `y` or
  `n` into it answers nothing: three purge tests did, one of them held
  "and leaves it" only because nothing was ever deleted, and at a
  developer's terminal each waited at the keyboard. A test of a question
  that goes unanswered runs under `no_terminal` (`tests/helper.bash`); one
  of what follows a yes passes `--yes`.
- **A check made with the installed image answers for the image as well as
  the machine.** The installer checks a machine with the image that is
  there when its record says it is current. One that was damaged since was
  reported as a machine that cannot start a container, with a pointer to
  Docker. It is said to be the image, with the way out: remove the file and
  run the same command again. Not `--force`, which the first version of the
  message recommended: that also puts every installed file back as it
  shipped, a Codex user's `config.toml` among them, which is why it was
  taken out of the launcher's messages a round earlier. Before a message
  recommends a flag, read everything the flag does. And the lines that say
  the way out go through `warn_more`, not `say`, which `--quiet` shuts.
- **`docker run -t` needs a terminal on the other side, and a script has none.**
  The launcher always said `-it`, so a session could not be started from a
  pipe, cron or CI, and one with its output in a file wrote a carriage return
  at each line's end. It was known from the first review and nobody saw it in
  the tests: the stand-in takes any option. `docker_tty_args` asks the two
  descriptors. `common_setup` sets `SANDBOX_FAKE_TERMINALS='0 1'`, so a test
  of anything else is at a terminal; `tests/e2e/upgrade.bats` asks the real one.
- **The project mount is the one mount nobody had to ask for, and it had no
  refusal.** `--sandbox-rw ~` was refused, and a session started in `~` was
  given it. `home_refusal` / `Get-HomeRefusal`, for both runtimes, before a
  tmux session exists, and doctor asks it too.
- **Under rootless Docker the host's user ID is not the host's user.** The
  image is built with it so that the project can be written, and there it is
  a subordinate ID: nothing of the user's can be written. The docs and the
  installer recommended such a Docker up to v1.10.0, and nobody had run one
  (`docker:dind-rootless` is one). Try what you recommend.
- **A tmux session does not have the name it was given.** tmux makes `_` of a dot
  and of a colon, and looks nothing up under the name that was asked for. In
  `next.js` the launcher could not attach to the session it had just started.
  The stand-in took any name, and its `attach-session` any target; both do as
  tmux does now.
  And a project's session is looked for by its own name, the one with the hash,
  before the plain one, and by the directory's physical path: a plain name that
  has come free is not a sign that the project has no session.
- **What decides on a rebuild must not change without a reason to.** The
  release number was in a comment of the Dockerfile and the `.def`, so each
  release built every image again: seconds under Docker, all of it under
  Apptainer. Nothing an image is built from names the release
  (`tests/unit/images.bats`). An image that a release leaves alone is noted as
  good for it (`good_for` beside the `.sif`), or the launcher calls it old.
- **Docker fetches a base image once.** Without `--pull` the system in an image
  is as old as its first build, and `--force` replayed the same layers. It is
  asked for again when the image says it is over 30 days old (`base_is_old`,
  the label `sandbox.base_fetched`), at an install or update and never at a
  launch. `docker image inspect`'s own date is no help: a build out of the cache
  gets a new one. `--pull` alone is enough, since a newer base makes every step
  on it run again, and it lets the accounts of one machine go on sharing layers.
- **Two empty strings are equal.** `[ "$latest" != "$current" ] || return`
  skipped the Codex install when the registry could not be reached and
  nothing was installed yet: both were empty. Test for "nothing installed"
  before comparing versions.
- **In pwsh, `"$_"` of a native stderr line is not its text.** An empty stderr
  line comes through `2>&1` as an ErrorRecord that stringifies to
  `System.Management.Automation.RemoteException`. Docker prints one just before
  its `Run 'docker run --help'` footer, so it passed for the failure's reason.
  Use `$_.Exception.Message`.

## Independent reviews with Astra

The work here is mostly Claude's, and so are its usual reviewers. For a judgement
that is not, another vendor's model reviews it: Astra 6.3 at medium effort,
through the Codex CLI. For a code review of a change, an audit of one part, or a
usability test; when the owner asks for one, or has agreed to it (it is his
Codex account that pays). It is an addition to the tests and to CI, and takes the
place of neither.

- **Start the `astra-review` agent** (`.claude/agents/astra-review.md`, a
  Sonnet), one for each session. Give it the question, what to look at, and what
  the work says it does. Do not give it your opinion of the work, or where you
  expect the trouble: that is what makes the answer worth having. Where the
  agent is not on offer (a session begun before the file was there), start a
  general-purpose agent on Sonnet and tell it to follow that file.
- It writes a brief, runs the session, checks every finding against the code
  itself, and reports what holds. **You** then decide with the owner what is
  done about it. Nothing Astra says is acted on unread.
- `tools/astra-review.sh` is the only way a session is started. It makes a clone
  under `.reviews/` (not committed), pins the model and the effort, and gives
  the session our test tools and nothing else of the machine: it cannot read
  the home directory or the logins in it, nothing it runs has a network, and it
  cannot ask for more. It can look things up with Codex's own web search, which
  works from OpenAI's side. Before a session the script asks from inside the
  sandbox whether that holds, and afterwards it reads in the session's own
  record which model answered, at what effort, and what it was held to. A
  review it cannot prove is not one. When an update of Codex changes any of
  this the script stops; mend it, and never loosen it.
- What is in the repository, and with `--uncommitted` what is in the working
  tree, is sent to OpenAI. Nothing else may go into a brief.
- No container starts in there: neither docker nor Apptainer. What needs one is
  run outside, by the agent, with our own tiers.
- **Tests and tools that a session writes come back as proposals**
  (`tools/astra/standing.md` has the form). `tools/astra-review.sh check` tries
  each: that it applies, passes lint, passes, and *fails with the code it guards
  broken*. That makes it ready to be read. It goes into `tests/` or `tools/` only
  when the owner has said so, in a commit like any other.
- The briefs to start from and the standing instructions are in `tools/astra/`.
  When a review was poor because of what it was told, or a proposal keeps
  failing for one reason, mend them there.

`tools/astra-review.sh prepare NAME` makes the clone with no session, and
`tools/astra-review.sh sandbox RUN_DIR -- COMMAND` runs a command where a
session would be: both cost nothing. The script is held by
`tests/unit/tools.bats`, against a stand-in for `codex`.

## Docs

The user's guide is the site in `docs/` (Sphinx, MyST Markdown, Furo), which Read
the Docs builds from `.readthedocs.yaml`; `docs/README.md` says how to build it
here. `README.md` is its front door and stays short: what goes into detail goes
into a page. `MANUAL.md` is the hand-build reference, and `WINDOWS.md` a pointer to
the site, kept because the launchers' messages name it.

- **A task page is for somebody who wants one thing done**: what they get, a
  figure, the command, what to know. Edge cases go to the page in `reference/`,
  and how a protection is built to the second half of `understand/security.md`.
- **Nobody edits a command before pasting it.** Each is whole for the reader's agent
  and engine: write it in an `{agent-tabs}` block (`docs/_ext/agent_tabs.py`), and no
  "for Codex, use ..." beside it. Where tabs hold tabs, the outer set has
  `:class: choice`, which makes it a switch above a box. No `cd ~/some-project` in a
  block: the `cd` fails, and the agent starts where the reader was.
- **Figures** are `docs/figures/*.svg`, in the colours of `palette.json` beside
  them and no others, or they cannot follow the reader's light or dark setting.
- Build with `-W`: Read the Docs fails on a warning.

`tests/unit/docs.bats` checks that all of it stays honest: documented flags exist,
URLs resolve, versions are stamped, and MANUAL.md's Dockerfiles match the
shipped ones. Update the docs in the same commit as the behaviour they describe.
