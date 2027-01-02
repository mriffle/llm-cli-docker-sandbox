---
paths:
  - "src/assets/launcher-common.sh"
  - "src/ps/assets/launcher-common.ps1"
  - "tests/fixtures/fakebin/git"
  - "tests/fixtures/fakebin/gh"
  - "docs/reference/git.md"
  - "docs/tasks/git.md"
  - "MANUAL.md"
---

# git, credentials and tokens

The project's `.git/config` is written by sessions. Everything read from it is
hostile input to a program that runs on the host, outside the sandbox. The
functions are `git_*` in `launcher-common.sh` and `Get-Git*` in
`launcher-common.ps1`: both, always. Tests of what git runs need the real git.

- **A secret never goes on a command line.** `/proc/PID/cmdline` is
  world-readable and the docker client stays for the whole session. Export the
  variable and pass the bare `-e SANDBOX_GIT_TOKEN`. The stand-in resolves bare
  names into `$FAKE_DOCKER_ENV`, so a test asserts "in the container" and "not in
  argv" separately.
- **git runs what the repository it is started in tells it to.** A
  `credential.helper` or `core.askPass` a session left in the project ran on the
  host. `git_host_fill` asks `git credential fill` from `/` and hands over the
  user's own settings that depend on the project (`includeIf`), by their scope.
  `git config --get` runs nothing and stays where it was. Two things of the
  repository's still count: `credential.<url>.username` is data and goes into the
  request (left out, a session got the other account's token), and a helper that
  is passed over is named (`git_repo_passed`, `git_repo_note`). On Windows the place
  to ask from is the system's directory with `GIT_CEILING_DIRECTORIES`, not the
  root of the drive, which may be the project (`Get-GitAskDir`). A test that a
  planted helper did not run needs a half showing that it would have.
- **Passing over a repository's settings is not the same as git not seeing
  them.** A helper with an *empty* value means "no helper here": it is handed
  over, in its place, since an empty value runs nothing. A setting the user's own
  helper reads for itself (`credential.namespace`) cannot be handed over, so
  every one passed over is named.
- **A git that cannot be told whose a setting is cannot be asked safely
  from outside the project, either.** git before 2.31 ignores `GIT_CONFIG_COUNT`,
  and before 2.26 has no `--show-scope` (Ubuntu 20.04 has 2.25). What it can do is
  asked once (`git_knows`). One that cannot is asked only where its credential
  settings are the same inside the project and outside (`git_asks_alike`);
  otherwise nothing is forwarded, and the launch and doctor say why.
- **Nothing that came out of the project goes into `eval`, in the manual
  either.** A helper may hand back the account name it was given, and the
  project gives it. MANUAL.md's recipe reads the answer a line at a time;
  `tests/unit/docs.bats` runs it against such a name.
- **What the project's git config says is printed by the launcher, and a
  session writes it.** A newline in the URL made a line of its own that began
  `sandbox:`. A host with a control character or a space is no host
  (`git_url_host`); doctor shows a name without its control characters
  (`shown`), and the session is given it whole.
- **A remote's URL can name the account, and git reads it before any
  setting.** `https://work@host/...` asks for `work`; dropping the name forwarded
  the other account's token. `git_url_user` takes it from the origin of the
  launch directory alone, and decodes it as git does, without a
  password, and never one with a control character. Look for that before `$( )`
  has had the text: it drops a line break at the end, and `work%0A` was `work`.
- **The launch directory is not always a repository.** `git_find_hosts` falls back
  to the repositories directly below, but only when the launch directory has no
  origin at all: a repository answers for itself, an ssh origin included, and is
  never widened. Those below give hosts only, never an account. A host nobody
  typed is announced on stderr. Each
  further host gets its own numbered pair (`SANDBOX_GIT_USER_2`) and a helper that
  names only that pair, or the second host is offered the first one's token. In
  tests use `fake_clone` and give hosts different tokens
  (`FAKE_GIT_CRED_STORE`), or a mix-up cannot fail.
- **`gh` asks no git helper, and `GH_HOST` is for one kind of session only.**
  It needs `GH_TOKEN`, and gets it for github.com alone: with `GH_HOST` set, as
  an Enterprise host needs, `gh` refuses in every github.com clone. The host's
  own `gh` reads `GH_TOKEN` for `*.ghe.com` too, so the PowerShell launcher sets
  it only after the last host has been asked about.

A token in a tmux pane goes through a file: see `launcher.md`.
