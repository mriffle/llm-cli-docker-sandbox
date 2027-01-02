# Working in this repository

Docker sandboxes for running Claude Code and Codex CLI in full-autonomy mode,
delivered as four `curl | bash` / `irm | iex` installers. `README.md` is the
front door and `docs/` the user's guide (a Read the Docs site); this file is for
anyone changing the code.

There is a second runtime, Apptainer, for machines where Docker is not allowed:
the installer sets it up (`--runtime apptainer`) and the launcher starts sessions
under it (`--sandbox-runtime=apptainer`). Nothing ever picks Apptainer by itself,
and nothing falls back from one runtime to the other. No runtime named means
Docker, on every machine, and where Docker cannot be used that is an error which
says Apptainer is there, when it is.

What is known to be wrong and still open is in `CODE-REVIEW-AUDIT.md`. What was
decided about Apptainer, and what was put off, is in `APPTAINER-PLAN.md` ("Status
now" at its top, sections 2, 5.10 and 12): look there before starting something
new, and add to it what you put off.

## Read the file for what you are changing

Most of what this project knows was learned by breaking it. It is in
`.claude/rules/`, one file for each area. **Before you change something in the
left column, read the file on the right, all of it.** Claude Code may load one by
itself when a file it covers is opened, and does not when you only search or use
`sed -i`, so do not wait for it.

| Changing | Read |
| --- | --- |
| The launcher: mounts and paths, tmux, login profiles, GPU, nested containers, the docker socket | `.claude/rules/launcher.md` |
| `--sandbox-git`, credentials, tokens, `gh`, anything that runs git on the host | `.claude/rules/git-and-tokens.md` |
| Apptainer: starting and ending a session, binds, locks, doctor's refusals | `.claude/rules/apptainer.md` |
| The egress proxy, the relay, a seccomp profile | `.claude/rules/proxy-and-filters.md` |
| A Dockerfile, a `.def.in`, the entrypoint, when an image is rebuilt | `.claude/rules/images.md` |
| An installer: the manifest, `PATH`, `--check`, `--uninstall`, `--purge`, upgrades | `.claude/rules/installing.md` |
| Anything under `src/ps/`, or a `.cmd` shim | `.claude/rules/powershell.md` |
| A test, a stand-in, the CI workflow | `.claude/rules/tests.md` |
| A function that has a twin: bash and PowerShell, installer and launcher | `.claude/rules/written-twice.md` |

When something goes wrong in a way the next person would repeat, add it to the
file of its area: the rule as the title, why in a sentence or two, and the obvious
fix that does not work, if there is one. The story belongs in the commit message.
Not here: this file is read in every session and stays short.

## The one rule

**`install/` is generated. Never edit it directly.**

Edit `src/`, then rebuild. CI fails if the committed output does not match a
fresh build.

```bash
tools/fetch-tools.sh --with-pwsh   # vendor shellcheck, bats, pwsh into ./.bin (no root)
tools/build.sh                     # src/ -> install/
tools/test.sh                      # build + lint + unit + intg (+ e2e when docker is up)
```

A piped script cannot `source` a sibling, so `tools/build.sh` puts each installer
together from comment directives:

- `# @include lib/common.sh` splices a file in verbatim (recursive), also between
  the lines of a heredoc.
- `# @embed assets/claude.Dockerfile AS ASSET_DOCKERFILE` defines a variable with
  the file's contents. An embedded asset cannot itself `@embed`. A path that starts
  with `install/` names a file the build has just made.
- `@@VERSION@@`, `@@RAW_BASE@@` and `@@REPO_URL@@` are substituted everywhere.

Generated as well, and never edited:

- `install/claude.def` and `install/codex.def`, Apptainer's form of the
  Dockerfiles: `tools/gen-def.sh` translates those, leaving out what is marked
  `# @docker-only`, and fills in the `# @from`, `# @steps`, `# @environment` and
  `# @file` lines of `src/assets/<agent>.def.in`.
- `src/assets/seccomp-*.json`: `tools/gen-seccomp.sh`, from Docker's default profile
  at a pinned moby tag.

Where things are: `src/lib/common.sh` is the bash installer and `src/ps/lib.ps1`
the PowerShell one; `src/assets/launcher-common.sh` and
`src/ps/assets/launcher-common.ps1` are the launchers;
`src/assets/launcher-apptainer.sh` is the whole of what a launch does under
Apptainer. What an installer and a launcher both need is written once, in
`src/lib/shared.sh` and `src/ps/shared.ps1`. Docker's functions are not edited to
serve two runtimes: `ensure_runtime` and `start_session` choose.

## Hard constraints

These are not style preferences. Each one has already broken the build.

- **bash 3.2.** macOS still ships it as `/bin/bash`. No associative arrays, no
  `${v,,}`, no `mapfile`, no `local -n`. Critically, **bash 3.2 cannot parse a
  here-document nested inside `$( )`**, which is why assets are emitted as
  `__asset_NAME() { cat <<EOF ... EOF }` and substitution is applied to the call.
  `tools/check-portability.sh` parses `install/*.sh` with the real `bash:3.2` image
  when docker is up. `${text/old/new}` over a large text takes it half a minute:
  use `sed`.
- **BSD userland**, in the tests too. Feature-detect `sha256sum` vs `shasum`,
  `stat -c` vs `stat -f`; no `sed -i`, no `readlink -f`.
- **No jq dependency.** The manifest is flat `key=value`, parsed in pure bash.
- **Truncation safety.** Everything before the final `{ main "$@"; }` is
  definitions only, so a cut-short download does nothing. The braces are the
  point: a bare `main "$@"` cut after `main` ran a plain install with the caller's
  arguments dropped. No function may have a name that the last line begins with.
- **shellcheck clean at `--severity=style`**, including the generated files and
  the launchers extracted from them.
- **PowerShell 7.3 or later**, and the whole text must still parse under 5.1, which
  is how the refusal gets said.

## What we do not build

**No code for a case that nobody will meet.** The owner's rule, and it goes before a
reviewer's word. Before you fix or guard against something, say who runs into it, in
an ordinary setup, doing what. If that takes a user who changes their own files in the
seconds a question is open, or a layout nobody has, leave it: the code costs every
reader from then on, and a fix for a rare case is where the next bug comes from.

- Fix what plausible users meet, and what silently loses a login or opens the
  sandbox to a session. Use one simple rule, not a branch for each case.
- Leave the rest, and tell the owner in a line what was left and why.
- **The other half of it: a suggestion that makes the code simpler or better is
  considered on its merits**, however minor it was called. Something done once in
  place of three times, a helper that can go, a test for what was just mended:
  those are worth taking when they are easy.
- When a second fix in the same place is called for, stop: take the first out, and
  ask whether any of it is wanted.

## What holds everywhere

- **The project is hostile.** A session writes its `.git/config`, its file names
  and its links, and the launcher runs on the host. Nothing read from it is run,
  put into `eval`, or printed with its control characters.
- **A secret never goes on a command line.** Anybody on the machine can read one.
- **One mount point is one project identity.** The agents key memory and approvals
  on the directory's path: never a constant mount path, and no silent fallback to
  one.
- **Compare paths physically, on both sides**, links followed to the last
  component. macOS keeps `/tmp`, `/var` and `/etc` in `/private`.
- **Ask the thing itself, where it runs.** The daemon, the container, the session's
  own filter: not the host's view of it, and not a file that says so. Read a
  machine to explain a failure, never to predict one. No answer is not a pass.
- **stdout is a contract**: an installer prints the `export PATH=…` line there and
  nothing else.
- **"Removed" and "done" are said after looking.** `rm -rf` of a link, a volume
  Docker did not answer for, a purge that found nothing: each was reported as a
  success with a login left behind.
- **In bash, `-e` is off inside anything on the left of `||` or in an `if`**, a whole
  function included. And two empty strings are equal: test for "nothing there"
  before comparing.
- **What is in the field stays there.** Names of volumes hold logins and never
  change; an old launcher runs the new installer, a new launcher the old image, and
  an old manifest says things nobody ever read.
- **A Docker user notices nothing** of a change that is not about Docker:
  `docker-parity.bats` compares every launch with v1.8.1's.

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

`unit` and `intg` take a quarter of an hour: run one file, or
`.bin/bats -f PATTERN FILE`, while you work, and all of it before a pull request. The
stand-ins build nothing, mount nothing, follow no link and apply no filter: what
turns on one of those is tested for real or is not tested.

- **Show that a new test fails** with the change taken out. A test that nothing
  happened needs a half that shows it would have.
- **Tests must not assume Linux.** Do not invent a `PATH` from scratch (use
  `path_excluding` / `path_without` in `tests/helper.bash`); pin the platform with
  `SANDBOX_FAKE_UNAME_S=Linux` when asserting Linux-only output; expect the
  *physical* directory (`pwd -P`). Sweep with
  `SANDBOX_FAKE_UNAME_S=Darwin .bin/bats tests/unit tests/integration`.

CI (`.github/workflows/test.yml`) runs on push to `main` and on pull requests:
`generated-files-are-fresh`, `lint-and-test`, `macos`, `e2e`, `apptainer`,
`windows-smoke`. It takes about half an hour.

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
  itself, and reports what holds. Nothing Astra says is acted on unread.
- **We choose which findings to take.** Each is measured by "What we do not build"
  above, whatever weight Astra gives it, and a finding can be true and still be
  left. What would simplify or improve the code is looked at too, the minor ones
  included. "I would hold the release" is its opinion, not a gate. A review is over when
  nothing worth fixing is left, not when Astra has nothing more to say: asked to go on
  until it signs off, that is what signing off means. A fresh session is for a large
  fix, not for each small one.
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
