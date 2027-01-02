# Known faults that are still open

What is left of the whole-project review of 2026-09-03 (v1.2.0), checked item by
item against v1.10.0 on 2027-01-01. What had been fixed since, or was no longer
true, has been taken out. The original, with its evidence and suggested fixes, is in git:
`git show 6ed0700:CODE-REVIEW-AUDIT.md`. The item numbers are its own.

These are faults found by reading and by trying. None was reported by a user.
What was put off in the Apptainer work is listed in `APPTAINER-PLAN.md`,
section 12, and not here. When one is fixed, take it out in the same commit.

`common.sh` is `src/lib/common.sh`, `launcher-common` is
`src/assets/launcher-common.sh` and its PowerShell mirror in `src/ps/assets/`.

## Open: what a user can meet

Most likely first.

| Item | What happens | Who meets it |
| --- | --- | --- |
| N01 | Found 2027-01-01, in v1.11.0. An update fetches a base image that is over 30 days old (`--pull`), which does not touch a `node:24-slim` that is on the machine by itself. The rebuild for a new Codex release at launch has no `--pull` and starts from that one: the whole image is built again, on the older system, and its label and doctor go on saying the newer date. Measured with Docker 29.1. `tests/e2e/image-layout.bats` fails on such a machine ("a layer below the Codex install was rebuilt"). | Codex users who have a `node:24-slim` of their own, older than the one last fetched |
| F15 | fish and tcsh users: the `PATH` line is written to `~/.profile`, which those shells do not read, and the installer says new terminals will have it. And a second agent installed with another `--prefix` gets no line of its own. **Left, on the owner's word of 2027-01-01**: he doubts that anybody meets it. | fish and tcsh users |
| F09 | A Dockerfile that differs from ours and that we have no record of (a first build that failed and was then edited, or `--src-dir` at one's own) is replaced with no copy kept. The Dockerfile's own header calls `--src-dir` the way to customise it. **Left, on the owner's word of 2027-01-01**: customised Dockerfiles are not to be officially supported. | uncommon |
| A08 | PowerShell: `--sandbox-tmux` is handed to the agent and not refused with a word, and doctor ends 0 whatever it finds. | uncommon |
| A07 | PowerShell: a project reached through a junction or a `subst` drive is a second project, with a memory of its own. Whether `c:\users` and `C:\Users` differ too is not known. | uncommon |
| A25 | While a new Codex release cannot be installed, every launch tries the build again before it starts the old one. | uncommon |
| A27 | The installer looks for free space in the home directory, and not where Docker keeps its images. PowerShell does not look. | uncommon |
| A12 | After an uninstall, nobody is told that the `PATH` line is still in the shell's startup file. | everybody who uninstalls; harmless |
| A17 | PowerShell: adding to the user's `PATH` replaces any `%VARIABLE%` in it by its value of that day. | common, rarely felt |
| A22 | In the "How to fix" lists, a continued line gets a number of its own. | common, cosmetic |
| U04 | PowerShell: the install time is local time and is labelled `Z`. | everybody there, cosmetic |
| F03 | On Linux and macOS an account name that Docker does not take (`Bob`, `jdoe@example.com`) cannot install for Docker: the installer stops and says why. The owner's decision of 2027-01-01, until somebody meets it. PowerShell changes such a name into one that works. | rare |
| F12 | `--sandbox-tmux` hands its command to the user's own shell in `sh` syntax. With fish or csh the session ends at once. Left, with F15. | fish and csh users of tmux |
| F13 | WSL and PowerShell share one Docker and the same names. An uninstall on one side removes the other's image, and a build from PowerShell records no user ID, so a WSL session may then be unable to write the project. **Left for now, on the owner's word of 2027-01-01.** | people who use both routes |
| A01 | If Docker cannot start the small container that reads a volume's owner, the install stops with no message, and `--check` calls that volume present. | rare |
| A04 | PowerShell: a Hyper-V Docker Desktop is refused where the only WSL distributions are WSL1. | rare |
| A05 | `FORCE`, `QUIET`, `NO_BUILD`, `PURGE` and the like, exported in the shell, act as the installer's flags (bash). | rare |
| A02 | `--check` with no image left downloads `alpine` (bash). | rare |
| A13 | A question with no terminal to ask it on prints bash's own error, and not the advice to pass `--yes`. Nothing is deleted (bash). | rare |
| A24 | `SANDBOX_STATE_DIR` is in no help text and no page. `CODEX_SANDBOX_SRC` is in `MANUAL.md` alone. | rare |
| A27 | A session started in `/usr/local` hides the image's own programs there. | rare |
| U01 | A project in a directory with a `:` in its name does not start under Docker. | rare |
| U02 | After the clock was ahead and is put right, the notice of a new version stays away until that time has passed. | rare |

## Open: what only somebody working on this meets

| Item | What it is |
| --- | --- |
| A21 | `common_setup` does not unset `TMUX`, `SANDBOX_GIT`, `SANDBOX_NO_GIT`, `SANDBOX_DOCKER`, `SANDBOX_WORKDIR`, `CODEX_SANDBOX_SRC` or `DOCKER_*`. Run the suite outside tmux. (The owner does not want `TMUX` handled.) |
| A20 | `tests/helper.bash` is not linted. |
| A23 | `tools/build.sh` does not escape `&` or a vertical bar in what it substitutes. Only a fork with such a URL would notice. |
| A26 | The fake `docker run` goes by words found anywhere in its arguments, and cannot be made to fail for a config copy or a `chown`. |
| U03 | `tools/fetch-tools.sh` only warns where it has no checksum: shellcheck on Linux arm64, pwsh on arm64 and macOS, PSScriptAnalyzer. |
| A27 | `tests/unit/docs.bats`: the test of install URLs passes when it finds none. `extra_sha` is written to the manifest and read by nothing. The Codex launcher has its own copy of the hashing and label names. CI caches no tools. |
