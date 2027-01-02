---
paths:
  - "tests/**"
  - "tools/test.sh"
  - ".github/workflows/**"
---

# Tests and CI

The tiers are in CLAUDE.md. This is how the suite keeps itself honest.

## Holding a Docker user's experience still

Both run v1.8.1 itself, from `tests/fixtures/v1.8.1` (never edit those):

- `tests/integration/docker-parity.bats` runs each scenario through v1.8.1's
  launcher and this tree's, in one staged world, and compares everything. Do not
  loosen it to let a change through. A change that is meant moves to
  `docker-differences.bats`, which takes exactly the one named difference out,
  insists it was there, and compares the rest whole (`same_except`).
- `tests/e2e/upgrade.bats` installs v1.8.1, uses it, installs this tree over it and
  starts sessions on the same volumes, with `script(1)` for the terminal.

## The staged machine

`tests/fixtures/fakebin` is first on `PATH`: `docker`, `apptainer`, `singularity`,
`curl`, `tmux`, `wsl.exe`, `git`, `gh`.

- **`git` and `gh` are faked because the real ones hold real secrets**: unfaked, a
  developer's own name and token land in the stand-in's records
  (`$FAKE_DOCKER_ARGV`, `$FAKE_DOCKER_ENV`), which a failed assertion dumps into the
  log. `common_setup` pins `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_NOSYSTEM`,
  `XDG_CONFIG_HOME` and `GIT_TERMINAL_PROMPT` too; a throwaway `HOME` is not enough.
- **The fake `apptainer` and `singularity` are commands that are not there** (exit
  127) unless a test sets `FAKE_APPTAINER=1` or `FAKE_SINGULARITY=1`. Otherwise every
  "Docker is missing" test would find an Apptainer, and a real one would show
  through.
- The launcher starts `apptainer` with almost none of its environment, and the fake
  is steered through it: `SANDBOX_FAKE_KEEP_ENV='FAKE_*'` lets those names through.
  `common_setup` also pins what would be read off the machine running the suite:
  `SANDBOX_SESSION_DIR`, `SANDBOX_FAKE_WSL_GPU`, `SANDBOX_FAKE_DEV_FUSE`,
  `SANDBOX_FAKE_NVIDIA_HOST`, `XDG_RUNTIME_DIR`, `SANDBOX_PROFILE`, the state,
  `BIN_DIR` and `SRC_DIR`, and it takes a real launcher off `PATH`.
  `SANDBOX_FAKE_MOUNTINFO` is where filesystems under `/sys` are read from.
- The fake records every invocation one after another: look at the last launch
  alone (`launch`, `session_n`, `proxy_n` in `apptainer-launcher.bats`).
- Production code carries the seams, all `SANDBOX_FAKE_*` but for
  `SANDBOX_OS_RELEASE` and `SANDBOX_PROC_VERSION`: `SANDBOX_FAKE_UID`,
  `SANDBOX_FAKE_UNAME_S`, `SANDBOX_FAKE_EUID`, `SANDBOX_FAKE_PWD` and so on.
- To look around in a real session the launcher started, leave a script at
  `claude-local/bin/claude`: a session's `PATH` begins there
  (`tests/e2e-apptainer/real-apptainer.bats`).

## Traps

- **A test that starts a launcher with no runtime named is a Docker launch
  on the machine it runs on.** In the real-Apptainer tier the real docker is on
  `PATH` and images are named for the user: give it a `docker` that cannot answer.
- **A throwaway `HOME` does not cover Docker's volumes**, which are named for the
  user. A test that purges with a real docker sets `SANDBOX_FAKE_USER`, or it
  deletes a developer's logins (`tests/unit/docs.bats` looks). Nor does it cover a
  developer's `SANDBOX_STATE_DIR`, `BIN_DIR` or `SRC_DIR`: every setup unsets them.
- **A test cannot see its own descriptors 1 and 2 from inside `$( )`.** Look at one
  under another number (`7<&1`, then `/dev/fd/7`). And bats' `run` is no terminal:
  `at_terminal` is for what only happens at one.
- **A `! command` in the middle of a test cannot fail it**: bash's `-e` does not
  count a negated command. Write `! command || false`, or `|| fail_with`.
- A test that nothing happened needs a half that shows it would have.

## CI

`.github/workflows/test.yml`, on push to `main` and on pull requests:
`generated-files-are-fresh`, `lint-and-test`, `macos` (bash 3.2 and BSD), `e2e` (real
Docker), `apptainer` (real Apptainer), `windows-smoke` (real PowerShell). On a
branch with no pull request start it by hand:
`gh workflow run test.yml --ref BRANCH`.

- `apptainer` is pinned to `ubuntu-24.04` with the Apptainer project's PPA: on
  26.04 Ubuntu's own package lacks the AppArmor profile it needs.
- Every job and every bats run is time-boxed (`SANDBOX_TEST_TIMEOUT`), or a wedged
  process hangs a job for six hours.
- CI sets `SANDBOX_REQUIRE_NODE=1`, `SANDBOX_E2E_REQUIRE_APPTAINER=1` and the like,
  which turn "cannot be tested here" from a skip into a failure.
- Windows runners have only Windows containers and WSL1, so a full install is not
  possible: the job asserts that the installer *refuses* correctly, and under a
  current pwsh what reaches docker, argument for argument, through a compiled
  stand-in. The PowerShell suite itself runs on the Linux runner, twice: under the
  vendored 7.4 and the runner's own. It skips on macOS.
