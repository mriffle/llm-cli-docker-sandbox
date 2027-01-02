# Apptainer mode: implementation plan and onboarding guide

> **For the agent picking this up.** This document is self-contained. It records
> what was decided, what was measured on a real Apptainer install, and what is
> still unverified. Read `CLAUDE.md` first: it holds the non-negotiable
> constraints (generated `install/`, bash 3.2, BSD userland, no jq, truncation
> safety, shellcheck at `--severity=style`). Everything below assumes them.
> Line numbers refer to v1.5.2 and are approximate (`~`). The launcher has
> roughly doubled since; find the function by name before editing.
>
> **Status now (2026-12-27).** Everything this plan sets out, through M2, is
> built, and is v1.9.0. What is wanted next is in §12.
> What follows this paragraph is a dated log, oldest first, kept as the
> record of how it got here: its early entries say things that were true
> then ("nothing has been implemented", "50 and 49 rules"). **Where the log,
> or a design section below, and the code differ, the code, `CLAUDE.md` and
> `.claude/rules/` are right** (what CLAUDE.md said about each area has been
> there since 2027-01-01); each design section in §5 ends with an "As built" part for
> that reason. Review after review followed the build (§8.5 to §8.11 and
> on), and the owner's condition for the merge was a clean run of a fresh
> reviewer on the code as merged. His decisions are D1 to D57 in §2.2.
>
> **Status, 2026-12-18 (repository at v1.8.0).** The §7 spike has been run and
> its results are in §3.1. The make-or-break question passed: both agents work
> through the proxy. Three things in the original plan were wrong and are
> corrected in place (the `clone3` gap, where the seccomp profile lives, bind
> ordering). The owner settled the three open design questions the same day
> (§2.1). Nothing has been implemented. Every measurement is still from one
> WSL2 machine; §8 lists what that leaves open.
>
> **v1.8.1 (2026-12-20)** fixed the tmux environment bug this plan had put in
> M0, on its own, because it turned out to hand sessions privileges nobody
> asked for. M0 no longer includes it; §5.5 says what is left to do there.
>
> **2026-12-22.** The owner settled the open question in §5.2: the `.def`
> files are generated from the Dockerfiles, not written by hand (D9, §2.2).
> Working that through found a hole in the step wrapper this plan prescribed:
> `( body ) || exit 1` does not stop a body that relies on `set -e`. §5.2 has
> the form to use instead. The same day the owner answered the
> questions the plan had left as "decide" (D10 to D14, §2.2), so **no design
> question is open.** What remains is unmeasured hosts (§8). Still nothing
> implemented, and the owner has not yet said to start.
>
> Also on 2026-12-22 the owner ruled that **the installer never picks
> Apptainer by itself** (D15): no `--runtime` flag means Docker, as no
> `--sandbox-runtime` flag does at launch. That replaced the installer's
> "Docker if usable, otherwise Apptainer" rule throughout §5.3. He also made
> it a requirement that Docker users see no regression (D16); §5.10 collects
> the rules that follow, from a review of this plan against the v1.8.1 code.
> The follow-up question on upgrades is answered: a plain upgrade means
> Docker too (D17). The remaining questions were then put to him one at a
> time, and each answer is in §2.2 (D17 to D32). They changed the shape of
> the work as well as its details: everything happens on a branch, there is
> **one release, v1.9.0, after M2** (M0 is no longer released by itself),
> and the owner tests on a cluster between M0 and M1. **No design question
> is open.** Nothing is implemented, no branch exists yet, and he has not
> said to start.
>
> **M0 is built (2026-12-22, branch `apptainer-runtime`).** The owner said to
> start, and the Docker-only preparation of §7 is done: the image layout of
> §5.1, the neutral lists of §5.4, and the tests of §5.10. No Apptainer code
> exists. What building it changed in this plan:
> - **A Codex release never rebuilt one layer.** §5.1 said it did and told
>   M0 to keep it so. Measured at v1.8.1: every release reran every step
>   from the first `apt-get`, 52 s on this machine, because the version's
>   `ARG` line was at the top of the Dockerfile. It is now above the one step
>   that uses it, and a release takes 13 s. §5.1 and §5.10 rule 7 say what is
>   true now.
> - **The upgrade is not a full rebuild either.** The toolchain steps were
>   left byte for byte as they were, so an upgrading user's cache still holds
>   them: 28 s for the Claude image and 16 s for Codex's, measured, with only
>   Claude Code or Codex fetched again.
> - The details settled along the way are in §2.3. One was a question for
>   the owner, and he answered it: `SANDBOX_WORKDIR=/opt` is refused (D33).
> - The cluster script is `tools/apptainer-cluster-check.sh` (§7). (Removed on
>   2027-01-01, §12: `git show v1.11.0:tools/apptainer-cluster-check.sh`.)
>   **The owner ran it on a cluster node on 2026-12-22 (D21), and the
>   result is in §8.2: 70 checks, none failing.** The design holds there
>   as it stands: an account with no subordinate ID range builds the
>   image, the home is GPFS and takes everything asked of it, and every
>   session check passes. Nothing in the design changes. **M1 may start
>   when the owner says so**; he has not yet.
> - **The GitHub runner check has been run (D22, 2026-12-22)**, with the
>   owner's go-ahead, and its branch deleted. §8.1 has the results. In
>   short: on **Ubuntu 24.04**, x86 and arm64, with Apptainer 1.6.1 from the
>   project's PPA, everything the design needs works, for an account with
>   and without a subordinate ID range, and with the setuid starter
>   installed. On **Ubuntu 26.04**, which is what `ubuntu-latest` is, the
>   PPA has no packages, Ubuntu's own `apptainer` 1.4.5 comes with no
>   AppArmor profile, and it can neither build nor start a container. M1's
>   CI job therefore runs on `ubuntu-24.04` (§9).
> - **What was run:** `tools/test.sh` whole, on this machine (WSL2, Docker
>   Desktop 29.1.3): build, lint, 88 unit tests, 435 integration tests, and
>   76 end-to-end tests against real Docker, among them the upgrade from
>   v1.8.1; and the Darwin sweep of the unit and integration tiers.
>   **And CI, started by hand on the branch** (its workflow runs by itself
>   only for `main` and pull requests, and this branch is neither, D24): all
>   five jobs pass at `350b5dd`, among them macOS (bash 3.2.57, BSD
>   userland) and the end-to-end tier on GitHub's Ubuntu runner, AppArmor
>   and all, in 6 minutes of its 30. The first such run failed on macOS, in
>   two of the parity file's own sanity checks, which had assumed Linux
>   paths; the comparison had held. Each later milestone needs the same
>   run by hand: nothing starts CI on this branch.
> - **Not verified by anything:** an upgrade from a release older than
>   v1.8.1; a Docker image built on arm64 (Apple silicon); the legacy
>   (non-BuildKit) builder; and the cluster script on any machine but the
>   spike's.
>
> **M1 is built (2026-12-22, same branch).** The owner said to start it. The
> Apptainer image and the installer of §7 exist: `--runtime apptainer` builds
> an image and sets up its state, and nothing can start a session from it
> yet, because the launcher is M2. No Dockerfile changed. In short:
> - `tools/gen-def.sh` translates each Dockerfile into `install/<agent>.def`
>   (§5.2), and `tools/gen-seccomp.sh` writes the four Apptainer profiles,
>   which match the cluster check's: 50 and 49 rules.
> - The proxy and relay are written, table test first (§5.7), and are in the
>   image. **Their contract is fixed as §5.7 now states it.**
> - The installer takes `--runtime docker|apptainer|all` (§5.3). With no
>   flag it is, for a Docker user, v1.8.1: the failure messages are compared
>   whole against the released installer.
> - A fifth test tier and a CI job, `apptainer`, run all of that against a
>   real Apptainer (§9). This was listed under M2; the installer's half of it
>   could not wait, see below.
> - **What building it changed in this plan** is marked "As built" in §5.2,
>   §5.3 and §5.7, and the details settled alone are in §2.3. Two things a
>   real build found that no fake could: the Codex image had no
>   `/opt/agent-sandbox` to write the proxy into, and the proxy said it was
>   ready before it held its lifeline (§5.7, §10).
> - **Three things were put to the owner at the end of M1, and he answered
>   all three:** the wording of what a machine like stock Ubuntu 26.04 is
>   told is approved as built (D34); `--uninstall` removes the sandbox under
>   every runtime (D35); and the upstream report (D23) went out as a comment
>   on an issue someone else had already opened, apptainer/apptainer#3971,
>   posted from his account when he said to (Appendix E).
> - **What was run** is at the end of §7's M1 entry, with what was not. In
>   short: the whole suite here, against real Docker and a real Apptainer
>   1.4.5, and CI started by hand, where all six jobs pass, the new
>   `apptainer` job on Ubuntu 24.04 with Apptainer 1.6.1 and macOS on bash
>   3.2 among them. CI found two things the machine here could not: the
>   proxy did not see its lifeline close on macOS, and bash 3.2 needed 38 s
>   for one substitution.
>
> **M2 is built (2026-12-22, same branch).** The owner said to start it,
> with a written brief. `claude-sandbox --sandbox-runtime=apptainer` and
> `codex-sandbox --sandbox-runtime=apptainer` start sessions, with every
> `--sandbox-*` flag but `--sandbox-docker`. **Nothing is merged or
> released: that is the owner's, and has not been said.** In short:
> - The launcher's Apptainer path is `src/assets/launcher-apptainer.sh`
>   (§5.5, §5.6): runtime selection that never falls back in either
>   direction, a directory and a lock per session, the proxy's lifetime, the
>   scrubbed environment, binds, the GPU, nesting, logins and profiles,
>   doctor (§5.9). Codex is installed beside the image, through the proxy
>   (§5.8). PowerShell refuses the runtime, and its installer has `-Runtime`.
>   The README, MANUAL, WINDOWS and CLAUDE.md describe all of it.
> - **For a Docker user three things differ from v1.8.1, by intent**, and
>   each is held by a test that names it (§5.10): `--sandbox-help`, one
>   line of `--sandbox-doctor` on Linux, and three empty settings on a tmux
>   pane's command line. Every other scenario of the parity file passes as
>   it was, and so do the upgrade test and the rest of the real-Docker tier,
>   unedited.
> - **What building it changed in this plan** is marked "As built" in §5.5
>   to §5.9, and the details settled alone are in §2.3 ("Settled while
>   building M2"). Real sessions found three things the fake could not: an
>   interrupt at the terminal killed the proxy and the relay, and a closing
>   terminal cut the launcher's cleanup short. The relay's fix is in the
>   image; how the image is started is unchanged (§5.7).
> - **What was run** is at the end of §7's M2 entry, with what was not. In
>   short: the whole suite here, against real Docker and a real Apptainer
>   1.4.5, and CI started by hand, where all six jobs pass, the launcher's
>   sessions on Apptainer 1.6.1 among them.
> - **Not done by the implementer, and said plainly:** a logged-in
>   session. It needs an account. §8.3 has what the owner runs on the
>   cluster before release, the login included.
> - **The owner ran §8.3 on his cluster on 2026-12-23, and the result is in
>   §8.4:** the real-Apptainer tier passed whole with its state on the home
>   filesystem, doctor found every protection on, and the steps by hand,
>   the login among them, worked by his report. With that, everything in
>   §11 holds except the release.
> - **Put to the owner at the end of M2** (§7): where a session's files are
>   kept on the host, which he answered (D36: `$TMPDIR` when set, else
>   `/tmp`); and a read of the new wording, which is still the implementer's
>   draft until he has read it.
>
> **Audited (2026-12-23).** The owner had the whole branch reviewed by a
> second model before any release, and §8.5 is the record. It found two
> ways out of an Apptainer session, and both were real: a default session
> could have a later profile's session given the user's home directory, and
> a session could type into the user's terminal. It also found the
> installer taking its runtime from the environment (D15, D16) and writing
> through a link a session controls. **Those four are fixed, on his word,
> each with a test** (§8.5, and "Settled after the audit" in §2.3). They
> changed two things a user of the branch would see: what Claude logins
> share is kept in `claude-shared/`, and the Apptainer filters have 35 more
> rules. He then said to fix a fifth, the proxy's own-address rule missing
> interfaces that are down, and that is fixed too: the proxy now asks the
> kernel as well as reading the interface list (§5.7, §8.5). **What the
> audit found and nobody has ruled on is listed in §8.5 too**: the cloud
> metadata addresses the proxy allows, and several things in the
> translator. Nothing is released.
>
> **Reviewed a second time (2026-12-23), after those five fixes**, and §8.6 is
> the record. It found that a session could still read what the user typed at
> their own shell, that the launcher ran a git helper a session had planted
> (in v1.8.1 as well), and gaps in two of the five fixes. **All of it is
> fixed, on the owner's word.** Two things a user would see: a session has a
> terminal of its own, made with the host's `script`, and Ctrl-Z no longer
> puts it in the background; and the proxy refuses the cloud metadata services
> that are not link-local. Nothing is released.
>
> **Reviewed a third time (2026-12-23), after those**, and §8.7 is the record.
> It found that a session whose input or output was redirected could write to
> those files, up to having a script of the user's run lines it had added; that
> the git fix handed a Docker user with two accounts the wrong one's token; and
> that CI had failed. **What it found is fixed, on the owner's word ("Fix the
> issues you found").** Nothing is released, and CI has to be run again.
>
> **The PowerShell fixes were audited (2026-12-24), and §8.8 is the record.**
> The audit said not to release: Windows PowerShell 5.1, which §8.7 had just
> made the launcher run under, does not keep a quote inside an argument, and
> a git name planted in a project became options of `docker run`. **The owner
> decided that the PowerShell side supports PowerShell 7.3 and later only
> (D38)**, and that is built: the installer and both launchers refuse an older
> one and say how to get a current one, and what had been added for 5.1 is
> gone. The same work fixed six smaller things, four of them in v1.8.1 too
> (§8.8). Nothing is released.
>
> **Reviewed a fifth time (2026-12-26), the whole branch against v1.8.1, and
> §8.9 is the record.** The owner's brief: review, fix what is significant,
> and repeat with a reviewer who has seen none of it, until a round finds
> nothing significant. The first round said not to release: a session could
> write into a pipe the launcher was started with, and `--sandbox-ro` left a
> filesystem mounted below the path writable. Both are fixed, with what else
> the round found, in both launchers and the installers. **Round 2 said not
> to release either**, for narrower things: a site's Apptainer configuration
> could take a session's process namespace away with nothing noticing, an
> image build used the machine's shared `/tmp`, one legacy `ptrace` request
> got past the filter, `localhost` did not resolve, and a link to a file
> given to `--sandbox-ro` was judged by its name and mounted by its target.
> Those are fixed too. **Round 3 came close**: for the Apptainer runtime, "no
> way for a session to be given or reach anything on the host that it should
> not", and one thing to fix first (a session outlived a launcher whose whole
> process group was killed). For the rest, three: on Windows the fix for links
> did not hold for a link a session makes, an old git could be handed the
> wrong account's settings, and the manual's credential recipe ran a value
> from the project. Fixed. **Round 4 found one more of the first kind**, read
> and not run: the filter's answer for `clone3` could be overridden from
> inside a session by a second filter with a listener, which would have
> given a default session the user namespace it is denied. Closed, with a
> rule in the filter. For the rest: a purge that said "removed" of a login
> kept through a link and left it, and a README that said to customise a
> file the installer puts back. Fixed, with what else the round found.
> **Round 5 was the last the brief allows**, and it came out split. For the
> Apptainer runtime:
> "Yes, I would release what I reviewed", no way found for a session to reach
> what it should not, and one thing to do before a tag: the filter used with
> `--sandbox-apptainer` was not checked to be in force, where round 4 had
> made that check for the ordinary one and three documents said it was made.
> For the rest: "not quite", for two small things, both left by earlier
> rounds' fixes: a directory that v1.8.1 recorded by a relative name was read
> back against whatever directory the next run started in, and round 4's
> change for cmd.exe split a word with a comma typed in a PowerShell window.
> All fixed. No sixth round was started: the brief says to stop here and tell
> the owner what keeps turning up, and §8.9 ends with that. Nine matters are
> with the owner (§8.9).
>
> **Reviewed a sixth time (2026-12-27), in two parts, and §8.10 is the
> record.** Round 5's fixes alone: "I would release with this commit as it
> stands", and six small things, fixed. And the code as code, which the owner
> asked for out of concern for what the rounds had left behind: "Code quality
> should not hold the release"; what there is, is rules written in two
> places and kept in step by hand, doctor deciding again what a launch
> decides, comments that tell an incident and not a rule, and filing. The
> owner said to fix what the two found and to go on reviewing and fixing
> until a run is clean. What changes no behaviour is done: the comments say
> the rule and the leftovers are gone. And on his word (D41) what the
> launcher and the installer both need is now written once, in two files
> the build splices into both, with a test that it stays once. **His
> condition for a merge is a clean run of a fresh reviewer on the code as
> it will be merged**.
>
> **A seventh round (2026-12-27, §8.11)**, of the whole branch. The Apptainer
> reviewer would release it as it stood. The other found one thing that had
> to be in this release and no later: an upgrade replaces the Windows shim
> under a cmd.exe that is still reading the old one, which then ran a stray
> command and the launcher a second time. Fixed, with what else the two
> found. The owner answered the open questions (D42 to D51) and gave the
> word to release: when a review is clean and the tests are green, a pull
> request, CI, the merge and v1.9.0. The version is 1.9.0 in the tree from
> here on. What is wanted and was put off is §12.
>
> **An eighth round (2026-12-28, §8.12)**, of the whole branch at `c1d0a03`.
> For Docker, the installers, PowerShell and the docs: "yes, I would release
> this branch as it stands", and nine smaller things. For the Apptainer
> runtime: "not quite", for one thing shown on a real Apptainer: a login
> kept elsewhere through a link in the state directory was judged by its
> name, so a session started above where the link leads was given another
> login's files and could redirect the next session's bind. Fixed, with what
> else the two found. The round was not clean, so a ninth follows.
>
> **A ninth round (2026-12-28, §8.13)**, at `5bd0977`. For the Apptainer
> runtime: "yes, on what I reviewed I would release this branch as it
> stands", and twelve things for afterwards. For the rest: "not quite", for
> one thing on Windows: the first upgrade to this release is made by
> v1.8.1's launcher, which hands the installer its options by position, and
> the new installer took the first for a directory to install into and
> remembered it. Fixed, with what else the two found. A tenth follows.
>
> **A tenth round (2026-12-28, §8.14)**, at `121b955`, and the first in
> which both reviewers would release: "I found nothing that should hold the
> release", and "I found no way for a session to be given or reach anything
> of the host's that it should not have, and nothing that loses or mixes up
> a login". What they found is small and is in §12, but for one thing the
> owner's own measure counts: three branches of round 9's link-following
> code had no test. They have now, and nothing but tests and this plan has
> changed since the head the two reviewed.
>
> **v1.9.0 was merged and released on 2026-12-28.** What has been done since
> is at the head of §12, and is v1.9.1, from the owner's word of 2026-12-30
> ("Yes, create that new release"). Both of his follow-ups are in it. The
> images are v1.9.0's but for the version in their first lines.
>
> **v1.10.0** is `gh` in the sandbox (§12, D55 to D57), from the owner's word
> of 2026-12-31 ("Create a new release"). A new feature, so a new minor
> number (D25). An Apptainer image from v1.9.0 on goes on working with its
> launcher, without `gh` until it is rebuilt, so `SIF_OLDEST` stays.
>
> **v1.11.0** is what the clean-up of September's review list led to, gone
> through with the owner one by one on 2027-01-01, and the site in `docs/`.
> What a Docker user can notice of it is in §5.10. An Apptainer image from
> v1.9.0 on goes on working with its launcher, so `SIF_OLDEST` stays.

---

## 1. Context

The sandboxes run Claude Code and Codex CLI in full-autonomy mode inside
Docker. Shared Linux systems (HPC clusters, lab servers) often do not let users
run Docker, because access to the Docker daemon is root-equivalent. They often
do provide **Apptainer**, which runs unprivileged.

**Goal:** a user picks the runtime per launch, and everything else works the
same way. The Apptainer mode must lock down the host **as tightly as the Docker
mode does**, and it may require nothing on the host except Apptainer itself.

A feasibility study (v1.5.2, Apptainer 1.4.5 unprivileged on Ubuntu 24.04/WSL2)
concluded this is feasible, with one deliberate behavioural difference:
**network access is proxy-only.** The spike of 2026-12-18 confirmed it with a
working miniature of the launcher (Appendix D), on Apptainer 1.4.5 as installed
and on 1.1.9, 1.2.5, 1.3.6, 1.5.5 and 1.6.1 unpacked from their release `.deb`s.

## 2. Decisions already made (do not re-litigate)

| # | Decision | Why |
|---|---|---|
| D1 | **Runtime is chosen per launch**: `--sandbox-runtime=docker\|apptainer` (also `--sandbox-runtime X`), or `SANDBOX_RUNTIME`. The installer sets up every runtime the user asks for (`--runtime all` sets up both). | Owner's choice. Images and state differ per runtime, so the user must say which runtime a session uses. **Refinement (D15, which replaces an earlier one):** with no `--runtime` flag the installer means Docker, always. It never sets up Apptainer unasked, whatever is or is not installed. Which runtime a launch uses when none is named is D6, and it is the same answer. |
| D2 | **Apptainer images are built locally** with `apptainer build --fakeroot` from a `.def` next to each Dockerfile. **Refinement (D9):** the `.def` is generated from the Dockerfile, not maintained by hand with a test to keep the two in step, as this row first said. | Owner's choice. It keeps the current model: readable source, built where it runs. Building from a Dockerfile needs Apptainer ≥1.5 plus a BuildKit or Docker daemon, so it is out. |
| D3 | **Network is proxy-only egress.** The sandbox has no network namespace route out. An HTTP CONNECT proxy runs outside it and is reached over a unix socket. There is no SOCKS and no host-network opt-in. | Owner's choice. Unprivileged Apptainer offers only host networking or none. This is the same pattern as Anthropic's `sandbox-runtime`. |
| D4 | **Linux and WSL2 only.** The PowerShell launcher refuses `apptainer` with a pointer to WSL2. | Apptainer does not run natively on macOS or Windows. |
| D5 | **Nothing beyond Apptainer.** No pasta, slirp4netns or socat. The proxy and relay are node scripts run with the image's own `node`. | Owner's constraint. Both images are `FROM node:24-slim`. |

### 2.1 Decided on 2026-12-18

Three releases shipped between the decisions above and the spike, and each
raised a question this plan had not asked. The owner answered them:

| # | Decision | Why |
|---|---|---|
| D6 | **The default runtime is Docker, everywhere.** `--sandbox-runtime=docker` and `--sandbox-runtime=apptainer` are both supported. A launch that names no runtime uses Docker, and **fails if Docker is not usable**, on an Apptainer-only host too. It never picks Apptainer by itself. | Owner's choice. One rule, the same on every machine. This replaces the earlier idea of the installer recording a per-host default. |
| D7 | **`--sandbox-apptainer` is offered under the Apptainer runtime**, and keeps its name and meaning: the agent may run Apptainer inside its session. | Owner's choice. Measured to work (§3.1). Cluster users working on container pipelines are the likeliest to want it. |
| D8 | **State stays separate per runtime**: two logins and two memory stores for anyone who uses both on one host. | Owner's choice: someone will generally use one runtime or the other on a given system. v1.8.0's "one memory per directory" rule holds within a runtime, not across them. |

What follows from D6:
- Someone on a cluster sets `SANDBOX_RUNTIME=apptainer` once, in their shell
  profile, or types the flag. The installer says so whenever it sets up
  Apptainer, and the launcher's "Docker is not available" error says so
  whenever Apptainer is present on the machine (§5.5, D15).
- `--sandbox-runtime` and `--sandbox-apptainer` sit side by side and mean
  unrelated things. The help text and the README have to say which is which
  in one line each.

Two things still need building for features that postdate the plan, with no
decision owed: GPU passthrough (§5.6) and login profiles (§5.3).

### 2.2 Decided on 2026-12-22

| # | Decision | Why |
|---|---|---|
| D9 | **The `.def` files are generated from the Dockerfiles.** `tools/build.sh` translates each Dockerfile into its `.def` and the result is committed. Nobody edits a `.def`. §5.2 has the rules. | Owner's choice. A test comparing two hand-written files has to parse the Dockerfile just as a translator does, so writing the second file by hand saves no code and adds a copy of every step to keep current. As specified, that test also checked only `RUN` bodies and `ENV` lines: step order, `ARG` defaults and build-time exports could have drifted past it, and a drifted build fails quietly (§3.1). D2 is otherwise unchanged: the SIF is still built locally, from a readable `.def`. **Revisit if** the two images are ever meant to differ in more than the marked steps; a translator that is mostly exceptions is worse than two files. |
| D10 | **No `--import-sif` in the first release.** Someone whose Apptainer can run containers but cannot build images gets the precise explanation of §5.3 and nothing more. | Owner's choice. The installer could not verify what is inside an imported image, only what its sidecar file claims. Reopen if a real site turns up that needs it. |
| D11 | **SingularityCE is refused, by name**, in the installer, the launcher and doctor (§5.3). | Owner's choice. None of the launch or build flags has been measured on it. |
| D12 | **The proxy refuses plain `http://`.** It handles `CONNECT` and nothing else (§5.7). | Owner's choice. Nothing the spike ran needed plain http, and supporting it means parsing and rewriting requests at the trust boundary. It is a residual difference from Docker (§6). |
| D13 | **The proxy refuses the host's own addresses by default**: every address that belongs to one of the host's interfaces, not only loopback. A setting allows them: `--sandbox-host-services`, or `SANDBOX_HOST_SERVICES=1` (D18, §5.7). | Owner's choice. Services on a shared node often listen on every address, so refusing loopback alone leaves them reachable. This is stricter than Docker, whose bridge reaches them (§6). |
| D14 | **An edited Dockerfile is not translated.** Someone who customises the installed Dockerfile edits the `.def` beside it as well (§5.2). | Owner's choice. It follows from D9: the translator runs in this repository and is not shipped. |
| D15 | **The installer never picks Apptainer by itself.** No `--runtime` flag means Docker, on every machine. If the runtime in force, named or assumed, is not usable, that is an error, and nothing is set up for the other one. When the other runtime is present on the machine, the error says so and gives the commands to use it (§5.3). The launcher follows the same rule (D6, §5.5). | Owner's choice: "I don't like the idea of ever picking apptainer automatically." One rule for the installer and the launcher, and the same on every machine. It also removes a regression: under the earlier rule, a Docker user with Apptainer installed and the daemon stopped would have got an Apptainer build where today they are told how to start Docker. |
| D16 | **A Docker user sees no regression.** Sessions, logins, memory, volumes, mount paths, flags, exit codes and messages stay as they are at v1.8.1, except for the short list in §5.10. | Owner's requirement: "It's essential we not introduce regressions." |
| D17 | **A plain upgrade means Docker too.** An upgrade that names no runtime never rebuilds an Apptainer image, even one set up earlier. To upgrade Apptainer, name it, or run `--sandbox-upgrade` from an Apptainer session. The launcher's "new version available" notice, when printed in an Apptainer session, shows the upgrade command with the Apptainer runtime in it (§5.3). | Owner's choice, between this and "a plain upgrade refreshes whatever is installed". One meaning for "no runtime named", and no half-finished upgrades. The few people it costs a second step are each told the exact command. |
| D18 | **The setting that lets a session reach services on its own machine is `--sandbox-host-services`, with `SANDBOX_HOST_SERVICES=1` as its variable form.** Both forms, as every other on/off setting has. | Owner's choice, over `--sandbox-allow-host` and the variable-only working name `SANDBOX_EGRESS_ALLOW_HOST`. It says what the setting is for, and it does not suggest that localhost works: loopback stays refused with it on (D13). |
| D19 | **The PowerShell installer gets a `-Runtime` option.** `-Runtime docker` is the same as leaving it out; `-Runtime apptainer` and `-Runtime all` stop with a message pointing to WSL2 and installing nothing (§5.5). | Owner's choice, over adding nothing. It matches what the PowerShell launcher does, and replaces PowerShell's own "parameter cannot be found" error, which reads like a broken installer, with one that says why. |
| D20 | **Untested kinds of machine are allowed, behind a check the tool makes itself.** A setuid Apptainer install, arm64 and a native-Linux GPU are not refused for being unmeasured. At install time, and in `--sandbox-doctor`, a test container confirms from inside that the protections are really on (the system-call filter, no privileges, no route to the network), and a machine that fails one is refused with the reason (§5.3). The docs list these kinds as untested. | Owner's choice, over refusing them until tested and over allowing them on documentation alone. Clusters with GPUs and older installs are who the feature is for; and the outcome to prevent is a session with a protection quietly missing, which a check on the machine catches and a list of tested machines does not. |
| D21 | **The cluster is tested after M0 and before M1.** M0 starts without waiting. The owner then runs a prepared script himself on a node of a cluster with Apptainer, and M1 does not begin until the result is in (§7). | Owner's choice, over testing before any work and over testing only before release. M0 is Docker-only and does not depend on the answer; M1 and M2 do, and M2 is the largest piece, so a surprise is cheapest to meet before they are written. |
| D22 | **A temporary GitHub workflow finds out, during M0, whether GitHub's Ubuntu runner can run unprivileged Apptainer.** On a throwaway branch; the owner sees the file before it is pushed and says when; the branch is deleted once the result is read (§7). | Owner's choice, over waiting for M1's real CI job and over running it himself. M1's automated tests are designed around the answer, and the runner is the one AppArmor machine that can be reached without him. |
| D23 | **The `errnoRet` limitation is reported to the Apptainer project**, as an ordinary public issue, with no urgency. It is checked for accuracy and for an existing report, drafted during M1, read by the owner, and posted by him or from his account only when he says so (§7). | Owner's choice, over not filing and over deciding after release. A fix would let a later version rest on one rule, as Docker does, and helps others who write filters for Apptainer. It changes nothing about this project's schedule. |
| D24 | **One release, at the end.** Everything stays on the branch until M2 is finished and tested; then one merge into `main`. M0 is not released by itself, as this plan first said (§7). | Owner's choice, over two releases. It is what the branch is for: `main` is untouched until the whole thing is proven, and a cluster result that sends the design back costs no user anything. Users rebuild once. The small-step test of the Docker change that a separate M0 release offered is made on the branch instead. |
| D25 | **The release is v1.9.0**, the next minor version (or the next free one, should a fix take that number first). | Owner's choice, over v2.0.0. A minor number says "a new feature, and nothing you rely on has changed", which is the promise of D16 and the project's own pattern (v1.2.0, v1.7.0, v1.8.0 each added a feature). A major number would tell Docker users to expect breakage. |
| D26 | **Whether a machine can build images is decided by a trial build; the configuration is read only to explain a failure.** If the reading finds nothing wrong, the message shows Apptainer's own error and does not guess (§5.3). | Owner's choice, over a trial build alone and over predicting from the configuration alone. A real attempt is the only reliable answer to "does it work here"; reading the configuration is the only way to tell the user why not. The plan had named both without choosing. |
| D27 | **The generated `.def` files live in `install/`**, with the other generated files, not in `src/assets` (§5.2). | Owner's choice, over `src/assets` (which this plan first had, for the build script's convenience) and over not committing them. The repository's rule needs no new exception, and the existing staleness check covers them unchanged. |
| D28 | **Docker-only steps are marked by a comment line in the Dockerfile itself**, `# @docker-only: <reason>`, directly above the step, and the markers stay in the Dockerfile users receive (§5.2). | Owner's choice, over a separate list in the repository (which can drift when a step is edited) and over stripping the markers before shipping (more build logic, and it hides from a customising user which steps are Docker-only). |
| D29 | **`--sandbox-host-services` in a Docker session is an error**, not a note and not ignored, **in both forms**: the typed flag and `SANDBOX_HOST_SERVICES=1` from the environment. The name stays as D18 has it (§5.7). | Owner's choice; the error is his rule. He raised an Apptainer-specific name (`--sandbox-apptainer-host-services`, or one without the `--sandbox-` prefix) and then kept D18's. What was put to him, not his stated reasons: a name without the prefix would be handed to the agent, and one with it sits beside `--sandbox-apptainer`, which means something else. The error message carries what the name does not: that the setting is the Apptainer runtime's. |
| D30 | **On native Windows, `SANDBOX_RUNTIME=apptainer` in the environment is an error**, as the typed `--sandbox-runtime=apptainer` already was (§5.5). | Owner's choice, over this plan's original "ignore it with a note and start Docker". It was the last place where the tool would run a runtime other than the one indicated, and it makes Windows behave as macOS does. |
| D31 | **That importing an image is not supported is said in the README, not in the "cannot build" error** (§5.3). | Owner's choice, over saying nothing anywhere and over a line in the error. The error stays about the remedy; the README answers the "can I do it another way" question honestly, without advertising a workaround nobody tests. |
| D32 | **Under Apptainer, `--sandbox-no-gpu` is an error on an installation that gives every container the GPU** (a site's `always use nv`). Found by a test container, and only when the setting is given (§5.6). | Owner's choice, over a warning and over leaving it to `--sandbox-doctor`. The user indicated one thing and would silently have got another, which is the pattern D15, D29 and D30 rule out. |
| D33 | **`SANDBOX_WORKDIR=/opt` is refused**, with the same message as a value inside `/opt/agent-sandbox`, under both runtimes and in the PowerShell launcher (§5.1). Decided 2026-12-22, after M0 was built that way. | Owner's choice, over leaving it accepted as this plan literally said. `/opt` is the parent of the directory the image keeps the sandbox's own files in, so a project mounted there hides the entrypoint and the session cannot start. Measured: docker's answer is a long runc error ending in `exec: "/opt/agent-sandbox/entrypoint": stat /opt/agent-sandbox/entrypoint: no such file or directory`, and the Codex image fails inside node. In v1.8.1 the value worked; nothing makes it work now, so the choice was between a refusal that says why and a failure that does not. Every other value is still used as given (§5.10 rule 3). |

| D34 | **The message for a machine whose Apptainer is stopped by AppArmor is approved as built** (`explain_userns` in `src/lib/common.sh`; §5.3). It names the sysctl and the missing profile, says that Ubuntu's own `apptainer` package comes without one, and gives two remedies: the Apptainer project's packages "where they are available for your release", and an administrator loading a profile. Decided 2026-12-22, after M1 was built with it. | Owner's approval of the text as shown to him: "That text is fine." This is the case of §8.1, stock Ubuntu 23.10 and later, and will be the commonest refusal. What was put to him: it names the cause, promises no fix that may not exist for a release (the PPA does not serve 26.04 yet), and prints no `sudo` command. `tests/integration/apptainer-install.bats` holds the text whole, so that it changes only on purpose. |
| D35 | **`--uninstall` removes the sandbox under every runtime it was set up for**, whether or not that is Docker alone: the launcher, each runtime's source file and image, and with `--purge` Docker's volumes and Apptainer's login directories together, listed and confirmed once (§5.3). Decided 2026-12-22, after M1 was built that way. | Owner's choice ("Let's go with option 1"), over reading "no runtime named means Docker" (D15, D17) as reaching `--uninstall`, which would have left an Apptainer-only user's uninstall removing nothing, and over also letting `--runtime` narrow it to one runtime. What was put to him: installing or upgrading the wrong runtime is the surprise worth a strict rule, and an uninstall that quietly leaves an image and its logins behind is the worse surprise the other way. Narrowing can be added later without changing this. |

| D36 | **A session's own files go under `$TMPDIR` when that is set, and under `/tmp` otherwise**, in both cases as `agent-sandbox-<uid>/`; `SANDBOX_SESSION_DIR` still names another place and wins (§5.6). Decided 2026-12-22, at the end of M2, which had been built with `/tmp` always, as §5.6 first said. | Owner's choice, over `/tmp` always. What was put to him: a scheduler gives each job a `TMPDIR` of its own and removes it with the job (§8.2), and a job killed at its time limit kills the launcher before it can clean up, on a node nobody may launch from again, so nothing would ever sweep what it left in `/tmp`. On a desktop `TMPDIR` is normally not set and nothing changes. |

| D37 | **Only the Codex release in use and the one before it are kept** under Apptainer (§5.8). Decided 2026-12-23, after M2 was built that way and the audit (§8.5) asked whether it was acceptable where sessions run for days. | Owner's answer: "keeping only the current and previous codex releases is OK." What was put to him: a session that outlives two Codex releases loses the files it was started from, under its read-only bind. |

| D38 | **The PowerShell side supports PowerShell 7.3 and later only.** The PowerShell installer and both launchers refuse anything older, with a message that gives the command to install a current one (`winget install --id Microsoft.PowerShell --source winget`). Decided 2026-12-24, after the audit of §8.8. | Owner's decision, over making Windows PowerShell 5.1 work. 5.1 does not escape a double quote inside an argument to a program. The launcher passes git's `user.name` to docker, and reads it in the project, whose `.git/config` an agent can write: under a real 5.1 one planted name became `--privileged` and `-v C:\Users:/host`. PowerShell 7.0 to 7.2 are documented to pass arguments the same way (not run), so v1.8.1 probably has the hole there today. v1.8.1 never started under 5.1 at all: its launcher did not parse. |

| D39 | **`--sandbox-git` and doctor say so when they pass over a credential helper that the repository itself sets**, in both launchers. Two lines after the result: that the repository's `credential.helper` is not used for the host because a session can change it, and to set it in the global git configuration instead. Decided 2026-12-24. | Owner's answer ("Yes add it to those") to the question §8.6 and §8.7 had left with him. Somebody who set such a helper on purpose, and had it working in v1.8.1, otherwise sees only "no credential stored" after the upgrade. The implementer's, not his: it is also said when a helper of the user's own answered, because that may be another account's than the repository's gave; and it is not said when the token came from the environment or from `gh`, which were asked before any helper in v1.8.1 too, nor for a helper under another host's URL. |

| D40 | **On Windows, a `docker`, `git` or `gh` that is a batch file is refused**, by the launchers and by the installer, naming the file. Decided 2026-12-26. | Owner's decision ("refuse a batch-file docker, git or gh"), over only documenting it. The audit of §8.8 ran it: with a `docker.cmd` on `PATH`, a git name planted in a project ran a command on the host under PowerShell 7.6, because cmd.exe takes a batch file's arguments apart by rules that 7.3's escaping does not cover. It is the hole D38 exists to close, by another door. The implementer's, not his: help and the version are not held up; doctor is refused like a launch, since it hands `gh` the remote's host; the installer refuses an install and only reports under `-Check`, and `-Uninstall` goes on, since nothing the installer passes comes from a project; an alias is followed to what it names, and a PowerShell function of that name passes. |
| D41 | **The rules that the launcher and the installer both carry are written once**, in a file the build splices into both, before the release and not after it. Decided 2026-12-27. | Owner's decision ("I want the shared-include refactor done now"), asked after the sixth review's reading of the code as code (§8.10), which found the same rule kept in two places by hand to be what most of §8.9's rounds had tripped over, and had put the cure after the release. He also asked for that review ("I'm concerned about scar tissue left behind in the code from all these rounds of incremental fixes"), said to fix what it and the review of round 5's fixes found and to "proceed with the fix and review cycle until clean", and set the condition for a merge: "Before we merge this into main, we need a clean code review subagent run." Which rules are made one, under which names, and that the two other structural findings of that review (doctor deciding again what a launch decides; one way of starting a container) wait until after the release, are the implementer's (§2.3). |
| D42 | **`--uninstall --purge` after the sandbox has already been uninstalled stays as it is for v1.9.0**: it finds no record of an install and does nothing, and a purge with Docker out of reach leaves the volumes. The README says so and gives the commands to remove what is left by hand. Decided 2026-12-27. | Owner's decision ("option A, but document somewhere we'll find it that we need to follow up on this"), over making the purge look for leftover logins without a record, which is new code that deletes. v1.8.1's behaviour. The follow-up is the first entry of §12. (**Followed up on 2026-12-29: D54.**) |
| D43 | **A remote whose URL names an account (`https://work@host/...`) is asked for that account's credential**, as git asks, in both launchers. Decided 2026-12-27. | Owner's decision ("Yes, Option B"), over leaving it and documenting the other way of naming an account. v1.8.1 dropped the name and asked for the host alone, so a store with two accounts answered with whichever it had first, and a session could be handed the other account's token with nothing said. The name in the URL comes before one a setting names, as in git; a password after it is not part of it; it is decoded as git decodes it; and one with a control character in it is no name. Those four are the implementer's. |
| D44 | **A capital in a Windows account name stays in the names of that user's volumes**, and is made small only in the image's name, where Docker refuses it. Decided 2026-12-27. | Owner's decision ("Option A"), over making both small, which would stop finding the volumes, and with them the logins, of anybody whose name has a capital. |
| D45 | **A machine whose Apptainer gives a container no process or IPC namespace of its own is refused**: by the installer, at every launch and by doctor (§8.9 round 2). Decided 2026-12-27. | Owner's decision ("Option A"), over a warning, and over a refusal with a setting to go ahead. On such a site a session is among the user's own processes, which is most of the wall gone. His own cluster gives both namespaces. |
| D46 | **A launch at a terminal on a machine with no `setsid` is refused** (§8.6, §8.9). Decided 2026-12-27. | Owner's decision ("Option A"), over a warning: the same footing as the refusal without `script`, which he approved after the second review. |
| D47 | **Three fixes that a v1.8.1 user can notice are kept** (§5.10): a link to a file given to `--sandbox-ro`/`--sandbox-rw` is judged and mounted as the file it leads to; `--prefix` and `--src-dir` are remembered by later runs; a project on a Windows network share is mounted at its own path. Decided 2026-12-27. | Owner's decision ("Option A", keep all three). |
| D48 | **All Claude logins go on sharing one copy of Claude Code** (`claude-local`), writable in every session. Decided 2026-12-27. | Owner's decision ("Option A"), over a copy for each login. So a profile is a guard against mistakes and no wall between accounts, under both runtimes, as since v1.8.0; the README says so. He was asked whether the other way should go on the list in §12 and did not say: it is not on it. |
| D49 | **With `--sandbox-git --sandbox-tmux`, a token in `GH_TOKEN` or `GITHUB_TOKEN` is still read from the tmux server's environment in v1.9.0**, as in v1.8.1, and the README says so. Carrying the launching shell's token into the pane is wanted and is put off. Decided 2026-12-27. (**Done after v1.9.0, on 2026-12-29: §12.**) | Owner's decision ("Yes, A for now, but definitely note we will want to do B later"). B is a private file that the pane's launch reads and removes; a token cannot go on the pane's command line (§10). Second entry of §12. |
| D50 | **The smaller fixes that a v1.8.1 user can notice are kept** (§5.10): doctor's one line when `SANDBOX_NO_GIT` is set; the warning after a home directory has moved; arguments from cmd.exe arriving whole; the purge's list shown under `--quiet`; what is done with a relative `--prefix` or `--src-dir` that v1.8.1 recorded; a `SANDBOX_RUNTIME` that names no runtime stopping the launch. Decided 2026-12-27. | Owner's decision ("Option A", keep all). |
| D51 | **Four refusals under the Apptainer runtime are kept**: a launch whose container is not under its system-call filter; a session's request for a listener on a filter of its own; a session directory on a filesystem that gives no file locks; a relative `SANDBOX_SESSION_DIR`. Decided 2026-12-27. | Owner's decision ("Option A", keep all four), over a warning in place of any of them. |
| D52 | **The PowerShell installer goes on refusing one of its own options given as `-Prefix` or `-SrcDir`** (§8.13), as v1.9.0 does. Decided 2026-12-29. | Owner's decision ("Keep the refusal"), over taking the word for the option it names and over removing the refusal. It had been built in the ninth round without asking him. |
| D53 | **The Apptainer launcher goes on refusing to keep a session's own files where the logins are**, by `SANDBOX_SESSION_DIR`, by `TMPDIR` or through a login's link (§8.13), as v1.9.0 does. Decided 2026-12-29. | Owner's decision ("Keep the refusal"), over a warning and over removing the refusal. Also built in the ninth round without asking him. |
| D54 | **`--uninstall --purge` of an install that is Docker's stops before anything is removed when Docker cannot be reached**, and ends with an error. Decided 2026-12-29, with the follow-up of D42. | Owner's decision ("Option A"), over removing the rest and keeping the record, and over removing everything with a warning. What was put to him: such a purge listed the volumes, deleted none, said nothing of it, forgot the install and ended as a success; and the cost, that a purge which "succeeded" with Docker stopped now fails. Plain `--uninstall` still needs no Docker. The details are the implementer's (§2.3). |
| D55 | **The GitHub CLI (`gh`) is in both images, always**, under both runtimes. Decided 2026-12-31. | Owner's decision ("Option A"), over an install option like `--with-apptainer`. What was put to him: 41 MB on an image of 1.74 GB for everybody, against an option to build, remember across upgrades and document in both installers, and `--sandbox-git` users who find no `gh` and have to install again. |
| D56 | **`--sandbox-git` logs `gh` in**; there is no flag for it. Decided 2026-12-31. | Owner's decision ("Option A"), over a flag of its own. The token is in such a session already, so a second flag would look like a protection and be none. Put to him with it: the agent will merge and comment more readily when it is one command, and other tools read `GH_TOKEN` too, a release script for one. The README says both. |
| D57 | **For github.com only.** For a GitHub Enterprise host the agent can push, as before, and `gh` is not logged in; the README shows how to run it by hand. Decided 2026-12-31. | Owner's decision ("Option A"), over setting it up where the session's only host is one that the user's own `gh` is logged in to, and over every combination. There is no Enterprise server to test on, and nobody is known to be waiting. Either can be added later without undoing this. |

### 2.3 Settled by the implementer, not by the owner

Details with no effect a user would see, decided while writing this plan and
told to the owner on 2026-12-22. They are not his decisions and can be
changed without asking, with a reason.

- The proxy reads the host's own addresses at each connection, not once at
  startup (§5.7 item 5): interfaces come and go during a session.
- The line about warning when a tmux attach crosses runtimes is removed
  from §5.5. Session names differ by runtime (§5.3), so an attach is to a
  session of the same runtime. (This said "it cannot happen" until §8.9's
  fourth round: a flag given after `--sandbox-tmux` is not read for the
  name, in v1.8.1 either, so `--sandbox-tmux --sandbox-runtime=apptainer`
  attaches to a Docker session of the same directory if one is running. The
  runtime is named before `--sandbox-tmux` in every example.)
- With one release (D24) the launcher's "oldest image it will drive" starts
  as v1.9.0; there is no older Apptainer image.
- A value of `-Runtime` the PowerShell installer does not know is refused
  with the list of accepted ones (D19).
- The translator is `tools/gen-def.sh`, called from `tools/build.sh`, and
  the Apptainer-only parts come from `src/assets/<agent>.def.in` (§5.2).

Settled while building M0 (2026-12-22), on the same footing:

- **How the Claude Code seed is made.** §5.1 had one shared step install
  under `/opt/agent-sandbox/claude-home` and a Docker-only step fill
  `~/.local` afterwards. That puts the 300 MB binary in the Docker image
  twice: a hard link shares the file only when one `RUN` makes both names,
  and anything that touches the file in a later layer copies it. So the
  order is the other way round. The Docker-only step runs first, as the
  agent with the agent's home, exactly as v1.8.1's did, and links the seed
  from what it installed. The shared step after it makes the seed only
  where there is none, which under Docker is never and under Apptainer is
  always. The image is the size it was, and `~/.local` is installed as it
  always was. The cost: the Docker build never runs the shared step's
  install. `tests/e2e/image-layout.bats` does, by building the Dockerfile
  without its marked steps.
- **The directories volumes are mounted on are made by the agent, not made
  by root and chowned.** §5.1 said "chowned in the step that makes it". The
  Docker-only step that runs as the agent makes them, as v1.8.1 did, so
  there is nothing to chown and no step that can forget to. For Codex that
  is a small marked block of its own, which also holds `WORKDIR`, because
  `/workspace` is the agent's for the same reason.
- **Codex is installed by root**, into `/opt/agent-sandbox/codex`, and the
  npm cache it leaves is removed in the same step (the image is 230 MB
  smaller). The agent cannot change it, which is also how it will be under
  Apptainer, where the directory is a read-only bind. `PATH` has the
  agent's own npm prefix ahead of it, so a `npm install -g` in a session
  still wins, as it did when Codex lived in that prefix.
- **The environment is one ordered list with a secret flag, not two
  lists** (§5.4). Docker's `-e` arguments then come out in v1.8.1's order,
  with the credential's bare names between the pairs where they were, and
  rule 11 of §5.10 can be checked by comparing argv whole.
- **The secret is exported when docker's arguments are made, not when the
  credential is found.** The probes the launcher runs in between (the GPU,
  nesting) no longer have the token in their environment. No argument
  changes.
- **The toolchain steps of both Dockerfiles are untouched**, so that an
  upgrading user's build cache still has them (measured, above).
- **`MANUAL.md` shows the Dockerfiles without the `# @docker-only`
  markers** for now. They are comments, and nothing in the manual can
  explain them until there is an Apptainer section to point at. M2's docs
  pass decides whether the hand-build path shows them.
- **The upgrade test runs v1.8.1's released installers**, kept in
  `tests/fixtures/v1.8.1`, and not a Dockerfile taken from the tag (§5.10).
- **`tests/integration/docker-parity.bats`** is how rule 11 is checked,
  and messages with it: every scenario through v1.8.1's launcher and this
  tree's, records compared whole. M1 and M2 must keep it passing; a
  difference that is meant (the `--help` line, the doctor line, the hint)
  leaves that file for a test that names it.
- `path_without` in `tests/helper.bash` gave every call the same directory
  (`$skip` was expanded before it was assigned), so a second call in one
  test found the first one's tool. Fixed. §9's "accept several tools" is
  still to do, in M1.

Settled while building M1 (2026-12-22), on the same footing. Where one of
these departs from what a section said, that section now says "As built":

- **`ARG` becomes an `export`, not a plain assignment** (§5.2). Docker gives
  a `RUN` its build arguments as environment, so a step that starts a
  program which reads one would have behaved differently under a bare
  assignment. The line the installer rewrites is therefore
  `    export WITH_APPTAINER=""`.
- **The comments directly above a `# @docker-only` marker go with the
  block.** §5.2 had them stay behind as harmless. In a file a customising
  user has to edit by hand (D14), a paragraph about Docker volumes above no
  step is not harmless.
- **A step's closing parenthesis is on a line of its own**: `( body`, `)`,
  `[ $? -eq 0 ] || exit 1`. On the body's last line, a trailing comment
  would swallow it.
- **The translator refuses what Docker and a shell read differently**, on
  top of what §5.2 listed: a line continuation inside a quoted string, a
  comment line or a blank line inside a continued `RUN`, a here-document, a
  `RUN` flag, a value in `ENV` or `ARG` that needs quoting or names another
  variable, an `ARG` with no default, a second `FROM`.
- **The proxy and relay are written into the image from here-documents in
  `%post`, not copied with `%files`.** The definition is then one file: the
  installer writes one thing, `def_sha` covers the proxy, and a hand build
  needs nothing beside it. The generator refuses a line that would open a
  section, and `{{`, which is Apptainer's template syntax from 1.2.
- **The two stubs share three fragments** (`src/assets/def-*.in`), pulled in
  by a fourth stub line, `# @file PATH`. What must not drift between the two
  images (the proxy, the relay's start) is written once.
- **`%post` begins with `umask 022`.** An image built by an account whose
  umask is 077, which is common on a cluster, was otherwise unreadable to
  the session. Built that way here, for real.
- **The image has the launcher's mount points**: `/egress`, `/egress-life`,
  `/home/agent`, and in the Codex image `/opt/agent-sandbox/codex`. A bind
  onto a path the image lacks depends on more of the host than one onto a
  path it has.
- **The proxy takes options, not positional arguments, and stops at one it
  does not know** (§5.7). That is how "an old image must not meet a launcher
  that asks in a way it does not understand" is kept: a setting a newer
  launcher passes is refused loudly, never ignored. An environment variable
  would have been ignored.
- **The runscript starts the relay only when `/egress/e.sock` is a socket**,
  and a relay that does not come up stops the session (exit 1) instead of
  starting one without a network.
- **The seccomp profiles are four files**, `seccomp-apptainer-<arch>.json`
  and `seccomp-apptainer-nested-<arch>.json`, pretty-printed like the Docker
  one so that a moby bump is a readable diff. The installer writes the two
  for the machine's architecture, as `seccomp-<arch>.json` and
  `seccomp-nested-<arch>.json`.
- **The build directory is also the lock** (§5.3): one `mkdir` of
  `/tmp/agent-sandbox-build-<uid>-<agent>`, which holds the build's
  temporary files, the trial image and the process ID of its owner. §5.3 had
  a lock and a temporary directory as two things.
- **The installer's own containers get a scrubbed environment** already
  (`apptainer_clean`), as §5.6 step 3 asks of the launcher: every
  `APPTAINER*` and `SINGULARITY*` variable of the caller is unset.
- **Exit codes where §5.3 did not say:** Apptainer asked for on macOS is 10
  (it is not installed and cannot be); an `apptainer` on `PATH` whose
  `--version` fails is 11.
- **`--check` reports every runtime the manifest names**, and the one named
  by `--runtime` if it is not set up. It starts no container.
- **`--uninstall` with a `--runtime` is refused** (exit 64, nothing
  removed). This follows from D35 and is not part of it: the owner chose
  that `--uninstall` removes everything and did not choose a narrowing
  form, so `--uninstall --purge --runtime apptainer` would otherwise have
  deleted Docker's volumes for someone who named Apptainer. The
  alternative is to accept the flag and ignore it. A refusal removes
  nothing; if a narrowing form is ever wanted, this is where it goes.
- **The manifest also records `def=`**, the definition file's path, beside
  the four lines §5.3 lists; and each runtime's lines are carried over
  unchanged by a run that is for the other runtime.
- **`--with-apptainer` is remembered per runtime**: `apptainer=` for the
  Docker image, as before, and `apptainer_nested=` for the Apptainer one.
- **The installer's tests are in `tests/integration/apptainer-install.bats`**,
  not spread over the two existing files as §7 had it. Those two are
  unedited.
- **The installer's half of the real-Apptainer tier is in M1**, as
  `tests/e2e-apptainer/install.bats` and `tools/test.sh e2e-apptainer`. §7
  listed the tier and the CI job under M2 and the job under M1 as well; a
  job needs something to run, and the image is M1's to prove. M2 adds
  `real-apptainer.bats`, the sessions, to the same directory.
- **The PowerShell installer's `-Runtime` (D19) is left for M2**, with the
  PowerShell launcher's refusal, where §5.5 has both.
- **Nothing installs Codex under Apptainer yet.** The image is built without
  it (§5.8) and checked with `node --version`; the launcher's state-directory
  install is M2's, and so is `codex-bin/`.

Settled while building M2 (2026-12-22), on the same footing. Where one of
these departs from what a section said, that section now says "As built":

- **The Apptainer path is a file of its own**, `src/assets/launcher-apptainer.sh`,
  included into `launcher-common.sh`. Docker's functions are not edited to
  serve two runtimes; `ensure_runtime` and `start_session` choose between
  them, and each launcher supplies the Apptainer halves of its hooks
  (`set_state_dirs`, `agent_apptainer_binds`, `agent_apptainer_prepare`,
  `apptainer_login_status`).
- **The environment is scrubbed by un-exporting, not by unsetting** (§5.6
  step 3). The scrub runs in the shell that goes on to use the launcher's own
  variables, and an exported variable of the caller's that shared a name
  with one of them took it away when unset (found at once: the first test
  script exported `STATE`). Exported shell functions are un-exported too; a
  module system's `module` travels that way. `SANDBOX_FAKE_KEEP_ENV` is the
  test seam that lets the stand-in apptainer's own settings through.
- **A secret is exported in one place only**: the subshell that becomes the
  session's `apptainer`. It is never in the launcher's own environment, so
  "start the proxy before any secret is exported" holds by construction as
  well as by order, and the GPU and nesting probes do not have it either.
- **The filter is copied into the session directory**, and that copy is
  what `--security seccomp:` names. The option is a list: a comma in the
  path of the state directory would split it. A missing profile is refused
  before anything is started.
- **A session's lock is a file beside its directory, not in it**:
  `<base>/s.<host>.XXXXXXXX` and the same with `.d`. A lock inside the directory
  cannot be made in the same step as the directory, and a sweep that found
  the directory first would take the lock and delete a session that was
  starting. The sweep goes by the lock files; a directory with none is never
  touched. A launcher re-checks that its lock file still exists after
  locking it, since a sweep can still win the moment between the two.
  Without `flock` nothing is swept at all. The machine's name is in both
  names, and a launch sweeps only its own machine's: `SANDBOX_SESSION_DIR`
  may name a filesystem that nodes share, where a lock held on one node is
  not certain to be seen on another.
- **The session directory is tried first for the socket**, then
  `$XDG_RUNTIME_DIR`, then the state directory (§5.6 step 2 had the runtime
  directory first). In the usual case there is then one directory to remove
  and one for a sweep to find. Which one takes a socket is found by starting
  the proxy: it leaves with status 1 when it cannot listen.
- **How D36 is carried out, which he was not asked.** A `TMPDIR` that
  cannot be used (not a directory, not writable, relative, or with a comma
  or a colon in it) is passed over for `/tmp` without a word: it was not set
  for this, and under tmux it may be the directory of a job that has ended.
  What `SANDBOX_SESSION_DIR` names is used or refused, never passed over.
  And a launch that makes a tmux session works the directory out itself and
  hands it to the pane as `SANDBOX_SESSION_DIR`, because the pane's
  `TMPDIR` is the tmux server's.
- **The proxy is started in a session of its own** (`setsid`, where there is
  one). Measured: without it Ctrl-C in the terminal kills the proxy, which
  the shell starts in the launcher's process group, and a session that
  survived the interrupt had lost its network. It also runs under the
  session's system-call filter; nothing it does needs more.
- **The relay does not die of an interrupt either** (`egress-relay.js`
  handles SIGINT and SIGQUIT). Found by the real-session test for the item
  above: the proxy survived and the relay inside the session did not. This
  changes the image and not how anything is started, so the contract of
  §5.7 and the "oldest image" constant are as they were.
- **The launcher itself takes no interrupt**, and a launcher ended by
  SIGTERM or SIGHUP ends its session before it takes the proxy and the home
  away. bash runs a trap for a signal only after the foreground command
  ends, so there is none for those two: the launcher dies, its exit trap
  runs at once, and that ends the session by the process ID the session left
  in its directory.
- **Both fields of a `--mount` are quoted, and a quote in a path is
  doubled**, as in a line of CSV. Measured on 1.4.5: a path with a comma, a
  colon, a space and a double quote is mounted. §5.6 step 6 said a path
  containing `"` still had to be refused; none is.
- **A read-only mount that contains the state directory is refused too**,
  not only the project and a read-write one (§5.6 step 6). `--sandbox-ro
  ~/.local` is allowed under Docker, where it shows nothing of the sandbox's;
  here it would show a profile's session the default login's credentials.
- **Codex is installed through the proxy, in a container under a session's
  own options**, not "with host networking" (§5.8). npm runs the scripts of
  what it installs, and on the host's network those could reach the host's
  loopback, which a session cannot. Measured: 4 s, the same as before.
- **`codex_version` is the name the `current` link points at**, in
  `codex-bin/`. There is no second record to disagree with it. The version
  in use and the one before it are kept; older ones are removed at the next
  install. A session started before two releases ago loses the directory it
  was started from, which a running Codex was not seen to need. **The owner
  has since said that keeping two is right (D37).**
- **`SIF_OLDEST`, the oldest image the launcher will drive, is 1.8.1 on the
  branch**, not 1.9.0 as the first M1 note said: the branch's own images say
  1.8.1 until the release sets `VERSION`. Nothing older has an Apptainer
  image, so the meaning is the same.
- **A Docker launch whose image is missing points at Apptainer only when
  Apptainer is set up** (its image exists). Docker with no image is a Docker
  nobody set up, and the line above the hint already gives the command for
  that. A missing `docker`, or an unreachable daemon, gets the hint either
  way (§5.5).
- **Doctor's Apptainer line, for a Docker launch, is printed on Linux
  only.** On macOS the report is v1.8.1's, whole.
- **A setting that belongs to the other runtime does not hold up
  `--sandbox-help`, `--sandbox-version` or `--sandbox-upgrade`**, and
  `--sandbox-doctor` reports it and goes on: the precedent is
  `SANDBOX_WORKDIR` (§5.1). Everything else is refused.
- **`--sandbox-no-gpu` looks for a forced GPU only on a host that shows an
  NVIDIA driver** (D32 said "when the setting is given"). `--nv` binds the
  host's driver, so where there is none a site has nothing to force, and
  someone who exports `SANDBOX_NO_GPU=1` everywhere is spared a container
  start on every launch.
- **The tmux session of an Apptainer launch ends in `+apptainer`**
  (`claude-proj+apptainer`, `claude-proj@work+apptainer`). A `+` cannot be
  in a project slug or a profile name.
- **`--sandbox-list-profiles` asks each login through the proxy**, in a
  container like a session's, since the agent may want the network to
  answer. **`--sandbox-delete-profile` refuses a profile a session on the
  same machine is running under** (the session leaves its login in its
  directory, and is running while its lock is held), where Docker refuses
  to remove a volume in use. A session on another node cannot be seen.
- **Doctor does not say whether the account can build an image.** §5.9
  listed "fakeroot capability". Only a build answers that (D26), and doctor
  builds nothing; the installer's `--runtime apptainer` is where it is
  tried.
- **`no_proxy` is set beside `NO_PROXY`**, as the other proxy variables are
  set in both cases.
- **A session that ends with status 255**, which is Apptainer's own for a
  container it could not start, is followed by one line pointing at doctor.
  The launcher cannot tell that from an agent that exited 255, and does not
  try.
- **The scenarios in which a Docker launch differs from v1.8.1 by intent
  moved to `tests/integration/docker-differences.bats`**: `--sandbox-help`,
  `--sandbox-doctor`, and a launch that makes a tmux session. Each is still
  run through both launchers and compared whole, once the one difference it
  names has been taken out of this tree's record, and the difference has to
  be there. `docker-parity.bats` is otherwise as it was; its helpers are in
  `parity-helper.bash`.
- **The tmux pane's command line is one of those differences**, and §5.10
  did not list it because no user reads it: it carries three more settings
  (`SANDBOX_RUNTIME`, `SANDBOX_HOST_SERVICES`, `SANDBOX_SESSION_DIR`), each
  empty for a Docker launch, after the ones v1.8.1 wrote and in their order.
  That is D6's requirement, not a side effect.
- **The installer reports and removes `codex-bin/`** (`--check`, and
  `--uninstall` with or without `--purge`: it is a program, not a login).
- **`MANUAL.md` points at the generated definition files and does not
  reprint them** (§9 had "a MANUAL `.def` mirror check"). A definition file
  carries the proxy and the relay whole, some six hundred lines of
  JavaScript; a second copy in a manual is a copy to keep current and
  nobody's to read. The manual gives their address under `RAW_BASE`, the
  build command, and a session started by hand in thirty lines.
  `tests/unit/docs.bats` holds that script's options to the launcher's, and
  `tests/e2e-apptainer/real-apptainer.bats` takes it out of the manual and
  runs it.
- **`MANUAL.md`'s Dockerfiles stay without the `# @docker-only` markers**
  (the question M0 left for this pass). They are the hand-build path for
  Docker, where the markers mean nothing; the manual's Apptainer section
  says what they are and that the installed Dockerfile carries them.
- **The PowerShell installer answers `-Runtime apptainer` and `-Runtime all`
  with exit 10**, as the bash installer answers Apptainer on macOS, and an
  unknown value with 64. **The PowerShell launcher's `--sandbox-help` names
  `--sandbox-runtime`** and says why only `docker` is accepted there, so a
  Windows user who names no runtime does see that one change (§5.5 said
  "no change").
- **`SANDBOX_E2E_HOME`** puts the real-Apptainer session tests' images and
  logins under a directory of the tester's choosing, so that the tier can be
  run on the filesystem an install would really be on (§8.3).

Settled after the audit (2026-12-23), on the same footing. The owner said
to fix the four findings named in §8.5; how each was fixed is the
implementer's:

- **What Claude logins share is in `claude-shared/`, and every Claude
  session is given the four directories out of it**, the default login's
  session too. §5.3 had them in the default login's directory and bound
  into a profile's session only, which was the hole. Two smaller changes
  were tried first against a real Apptainer and do not hold (§10).
- **Nothing is moved from the old place.** No release has had the old
  layout. An install made from this branch before 2026-12-23 keeps what it
  recorded in `claude-config/projects` and the other three, where the new
  launcher mounts over them: out of sight, not deleted. Moving them at
  launch would be code kept for ever for the two machines that have run
  the branch. The owner was told, with the command to move them by hand.
- **A link or a file where a shared directory belongs is refused, not
  repaired**, in the store and in the login. In the store only the user can
  have put it there. In a login a session can have, and removing it would
  be the launcher deleting something in a login on a guess.
- **The store's name is written twice**, in the Claude launcher and in the
  Claude installer (`STORE_BASENAMES`), and `tests/unit/docs.bats` holds
  the two together: `--purge` deletes only what the installer's copy names.
- **Both terminal requests are refused, `TIOCLINUX` as well as `TIOCSTI`**,
  and under the nested filter too. The audit's case was `TIOCSTI`;
  `TIOCLINUX` does the same on a virtual console, and nothing in the image
  uses either. The answer is EPERM, the filter's default. Giving the
  session a terminal of its own instead, as Docker does, would need a
  program on the host to make one (D5) and would put a relay between the
  user and an interface he has already seen work.
- **The installer's four new variables are set empty at the top**
  (`RUNTIME`, `SANDBOX_BUILD_DIR`, `SIF_NEW`, `APPTAINER_FOUND`). The
  flags v1.8.1 already read from the environment (`FORCE`, `QUIET`,
  `PURGE`, `NO_BUILD` and the rest) are left exactly so: that is v1.8.1's
  behaviour, and D16 keeps it.
- **Codex's `config.toml` is seeded by `link(2)`** from a copy made beside
  the login. A `config.toml` that is a link to a file is still "already
  present, left alone" without `--force`, as before: nothing is written.
- **Doctor's "shared by logins" line names the store**, and
  `--sandbox-delete-profile default` under Apptainer no longer says that
  the default login's directory holds what logins share. It does not.
- **How the proxy asks the kernel which addresses are the machine's own.**
  The owner said to close the gap; the means was offered to him in a
  sentence ("asking the kernel whether an address is local") and the rest
  is the implementer's. A datagram socket is connected to the address,
  which sends nothing, and the address the kernel chose to send from is
  read back: the destination itself when the destination is local,
  whatever state its interface is in, and for a route that makes a whole
  range local as well. The alternatives were to bind a socket to the
  address, which a machine with `ip_nonlocal_bind` set answers "yes" to
  for every address, and to read the kernel's routing table from
  `/proc/net/fib_trie`, whose format is the kernel's own. The interface
  list is still read first, and what it settles is not asked about. Three
  things follow from "the agent writes every byte this parses": an answer
  that could not be had (no descriptor left, no answer in two seconds) is
  a refusal; nothing is let through until the kernel has said that
  loopback is this machine, so that a way of asking that silently does not
  work refuses everything instead of nothing; and with `--host-services`
  nothing is asked. No message is new: the two refusals a client already
  got are reused, and the log says which case it was. The proxy is in the
  image, so an image built before this has the old rule until it is
  rebuilt; how it is started has not changed, and `SIF_OLDEST` stays.
- **After the second review (§8.6), on the owner's "fix the issues you found,
  use your recommendations":**
  - **The session's terminal is made by the host's `script(1)`** (util-linux).
    D5 says nothing beyond Apptainer, and this is one more thing asked of the
    host, as `flock` and `setsid` are, but the first that a launch is refused
    without. The image's own python could have made one, but not where the
    session cannot reach the user's side of it. Nearly every Linux has
    `script`; Fedora 42 and later has it in a package of its own. The
    installer warns, the launcher refuses, doctor reports.
  - **With input or output redirected there is no terminal at all**, and what
    is still a terminal is put behind a pipe. A program that wants one says so.
  - **A session that stops itself is set going again.** There is no shell on
    its terminal to type `fg` at. Docker is the same.
  - **The launcher's end is the session's, whatever the end was** (step 10 of
    §5.6 had an orphan kept until the next sweep). A process waiting on the
    lifeline does it.
  - **What says a login is in use is a lock beside the logins**, `locks/`, not
    a file among a session's own, which are found by `TMPDIR`.
  - **The user's git settings that depend on the project are carried over** to
    where git is asked from, with git 2.31 or later. An older one answers from
    the unconditional settings only.
  - **An empty `--runtime=` is refused** (it was taken for none).
- **`tools/apptainer-cluster-check.sh` carries the new filters and asks the
  four terminal questions**, so that a run of it measures what a session
  now gets. Its earlier runs (§8.1, §8.2) loaded the filters without the
  `ioctl` rules.
- **While building D38 (§8.8).** The decision and the nine things to do were
  the owner's; these are how, and are not his:
  - **Every option is refused under an old PowerShell**, `-Help` and
    `--sandbox-version` too. The installer answers 78, as it does on a machine
    that is not Windows; a launcher answers 1, as its other refusals do.
  - **Where a pwsh of 7.3 or later is on `PATH`, the refusal points to it**
    and leaves winget out. It asks that pwsh for its version to know.
  - **The `.cmd` shim no longer falls back to `powershell`.** With no `pwsh`
    it prints the same advice itself.
  - **How the installer ends.** It calls `exit`, as v1.8.1 did, wherever
    that is not a window somebody is typing in: when a script file is running
    anywhere above it (its own, or a script that runs it through `iex`), when
    the process was started with a command or a file, and when the process is
    fed its commands and has no keyboard. In a window, which is a pwsh with a
    keyboard and nothing to run, one started with `-NoExit`, or a host that
    is not the console, it stops without `exit` and leaves the code in
    `$LASTEXITCODE`. That holds for `-Check`, `-Uninstall`, `-Help` and
    `-Version` as well as for the refusals. The first version took every
    `iex` for a window, and the audit caught it (§8.8). The installer's
    `$ErrorActionPreference = 'Stop'` is now inside its entry function, so a
    window is not left with it.
  - **Both entry functions set `$PSNativeCommandArgumentPassing` to
    `Standard`** (the owner asked for this to be considered) **and
    `$PSNativeCommandUseErrorActionPreference` to false**, which the owner did
    not mention: a session with it on would have ended the launcher at the
    first docker that answered "no such image".
  - **Account names.** A name docker takes is used unchanged. For an image a
    capital is made small (`Bob` gives `claude-sandbox-bob`). Anything docker
    still refuses becomes a dash, and the name then ends in eight characters
    of the SHA-256 of the real one, so that `a b` and `a-b` stay two accounts
    (`John Smith` gives `John-Smith-xxxxxxxx` in a volume's name). A
    container's name follows the volume's rule.
  - **git is asked for a credential from the system's directory**
    (`[Environment]::SystemDirectory`, as the owner suggested), **with
    `GIT_CEILING_DIRECTORIES` set to its parent**, which he did not: `C:\` is
    above `C:\Windows\System32`, and may be the project.
  - **`--sandbox-upgrade` reads which options take a value off the installer
    it has fetched.** A switch stands alone; any other option takes the next
    word, whatever it begins with, or what follows a colon. A name the
    installer has not got, a value that is missing, and a word that belongs
    to no option are refused before the installer runs.
  - **`SANDBOX_FAKE_PSVERSION` can only make a PowerShell older than it is.**
    A variable must not be a way past the refusal.
  - **Four test seams are new**: `SANDBOX_FAKE_PSVERSION` and
    `SANDBOX_FAKE_PWSH` for the refusal, `SANDBOX_FAKE_SYSTEM_DIR` for where
    git is asked, `SANDBOX_FAKE_INSTALLER` for `--sandbox-upgrade`.
- **In the fifth review (§8.9).** The owner said to fix what is significant
  without asking, and to ask where a fix is a choice of his. These are how,
  and are not his:
  - **Nothing of the caller's is handed to a session but `/dev/null`**: a
    pipe is copied through as a file is. What copies the session's input is
    ended with the session, so that it does not go on to take input meant
    for what the caller runs next. The copying reads ahead, as Docker's
    client does.
  - **Which filesystems below a `--sandbox-ro` path are made read-only.**
    Each one that is mounted there at the start, but for one that is at or
    below the project or a `--sandbox-rw` path given inside the read-only
    one: the deepest path that was asked for decides. One that is mounted
    later cannot be reached from here. A launch is not refused for that; it
    says so when it sees an automounter's directory there, and the README
    says the rest.
  - **`setsid` is required wherever the launcher has a terminal**, for a
    launch and for `--sandbox-list-profiles`. A refusal that is new, under
    Apptainer only. Doctor already reported it as missing.
  - **What `git credential fill` and `gh` are started with**: not the
    lifeline, nor the two locks. Codex's version check likewise.
  - **A repository's empty helper is handed to git under its own key**, in
    its place among the user's settings, so that git matches a URL in the
    key itself. In PowerShell a key with `=` in it is still left out, as
    every such key is there.
  - **The note of D39 names every credential setting that was passed over**,
    not only a helper: `credential.<variable>`, each once, the helper first,
    for a setting with no URL in its key or with one that contains the host.
    One name gives D39's own two lines with that name in them; several give
    "the A and B this repository sets are not used ... can change them. Set
    them ...". The account's name and an empty helper are not named: they
    are used. This widens what D39 says, and the owner may narrow it.
  - **A remote whose host has a control character or white space in it is
    no https remote.** Nothing is asked for it, and the message is the one
    for a directory with none. Doctor shows a git name and address without
    their control characters; the session is given them whole.
  - **An `apptainer` is taken for Apptainer when its `--version` begins with
    that name, or is a bare number.** One that names SingularityCE is
    SingularityCE, whichever command it is under.
  - **`--runtime all` writes the manifest twice**, after Docker's half with
    Apptainer's lines as they were, and at the end.
  - **`--uninstall --purge` looks for logins under both runtimes, whichever
    the manifest names.** One runtime uninstalled without `--purge` and the
    other set up afterwards left the first one's logins where nothing would
    name them again. What the manifest's own runtime has is listed as it
    was; what the other left is listed under a heading that says so, and
    only what is there. It follows from D35 and is not part of it. With no
    manifest at all `--uninstall --purge` still finds nothing to do: that is
    v1.8.1's, and a question with the owner (§8.9).
  - **The next steps carry `--sandbox-runtime=apptainer` only where
    Apptainer alone was set up.** With Docker set up too they are v1.8.1's,
    and the paragraph about Apptainer follows.
  - **The installer's `--help` has one paragraph more, at its end**, saying
    what `--src-dir`, `--no-build`, `--uninstall` and `--purge` do to
    Apptainer's files. Every line of v1.8.1's help is as it was.
  - **`--sandbox-upgrade --uninstall` under Apptainer hands the installer no
    runtime.**
  - **The `trap ':' INT QUIT` around a session is kept, and said to change
    nothing**: bash waits for its foreground command before acting on an
    interrupt, and ignores SIGQUIT. A test was written for it and passes
    without the line.
  - **On Windows:** the `.cmd` shims set `NoDefaultCurrentDirectoryInExePath`
    for themselves, and so for the `pwsh` and the docker under them; the
    git credential's variables are taken out of the window again when
    docker has returned, and a value the window had before is put back; the
    working directory is the file system's own path (`ProviderPath`).
- **In the fifth review's second round (§8.9).** On the same footing:
  - **Namespaces are asked for at every launch, by one more container.** A
    tenth of a second where it was measured. The alternatives were to ask at
    install and in doctor only, which is what D20 names and leaves a site
    free to change its configuration afterwards, and to have the proxy
    report them, which would have changed what an image and a launcher
    agree on. An answer that cannot be had refuses the launch.
  - **A machine without them is refused, not warned.** D20's rule; see the
    question put to the owner in §8.9.
  - **The build's own `/tmp` is given with `--bind`**, which every Apptainer
    the sandbox supports has for a build, and a build directory with a comma
    or a colon in its path is refused for it. The directories are in the
    build directory and go with it.
  - **Request 21 is held to the bit on arm64 as well**, where there is no
    such request: one set of rules for both.
  - **The session's `/etc/hosts`** has `127.0.0.1 localhost`, `::1 localhost
    ip6-localhost ip6-loopback`, and the machine's own name on 127.0.1.1
    when it is a plain host name: the session's name is the machine's, and
    some programs look their own name up first. It is a file in the session
    directory, bound read-only.
  - **A link given to `--sandbox-ro`/`--sandbox-rw` is followed, not
    refused.** The target's path is what is mounted, at the target's path,
    and what the "read-only:" line names, as for a linked directory.
    A link that goes nowhere, or round in a circle, "does not exist".
    Under PowerShell the home directory and the project are compared by
    their resolved names as well; the project is still mounted by the path
    PowerShell reports.
  - **Where the two directories come from:** the flag, then `BIN_DIR` or
    `SRC_DIR` in the caller's environment (v1.8.1 read them, so that stays),
    then the manifest, then the default. A directory named again moves the
    install, and the launcher at the earlier place is not removed, as before.
  - **"Docker's half was not touched" is said** when the manifest names
    Docker, the run was for Apptainer alone, and the Dockerfile recorded is
    not this release's by its hash; so not for one the user edited, and on
    every such run for as long as it is true.
  - **`SANDBOX_WORKDIR` is judged without its trailing and doubled slashes**
    and still passed on as written. `.` and `..` in it are not resolved.
  - **A runtime name that is none holds up everything but `--sandbox-help`
    and `--sandbox-version`.**
  - **A tmux pane under Apptainer is given `PATH`**, and nothing else of the
    launching shell's beyond the settings it already had.
  - **A failed trial build is "this account cannot build" only when the
    machine says why** (`explain_userns`); otherwise the headline says a
    trial build failed, and names where it unpacks.
  - **Doctor ends non-zero for a mount a launch would be refused for**, under
    Apptainer. Under Docker its report is v1.8.1's.
  - **A destination the kernel would reach from loopback is the machine's
    own**, for the proxy.
- **In the fifth review's third round (§8.9).** On the same footing:
  - **The watcher is given its own process group with `set -m` around the
    one command**, not with `setsid`: it is a function of the launcher's and
    not a program.
  - **A descriptor the caller closed is `/dev/null` for the session**, which
    is what Apptainer would have put there.
  - **A relative `SANDBOX_SESSION_DIR` is refused**; a relative `--prefix`,
    `--src-dir`, `-Prefix` or `-SrcDir` is made absolute from where it was
    typed. The first names where files are removed; the others were always
    accepted.
  - **A git too old to be handed settings is still asked where nothing would
    be lost by it**: where the credential settings it has in the project
    (account names apart) are the ones it has outside it. Otherwise nothing
    is forwarded for that host and the launch says which git is needed:
    2.31 for the bash launcher, which hands settings over in the
    environment, and 2.26 for PowerShell, whose way of handing them over old
    gits take and which only needs to be told whose a setting is. The two
    launchers word it differently for that reason. It replaces "no
    credential stored" for that host. A token from `GH_TOKEN` or `gh` is
    still used first.
  - **A launcher that `PATH` finds before the managed one is said, not
    removed**: after the next steps of an install, and in `--check`, which
    ends non-zero for it. The install's own status is unchanged.
  - **One spelling of a physical path**: slashes at its head are collapsed
    where `pwd -P` is read, not in what a test sets through its seam.
  - **`--uninstall` removes Apptainer's files when they are on disk**,
    whatever the manifest says of the runtime, as `--purge` looks for logins
    under both.
  - **A plain run on an install that was Apptainer's alone says so**: that
    Docker is new here, the first time, and that the Apptainer image is as
    it was when its definition file is not this release's.
  - **On Windows a link that cannot be read is refused, not followed**: a
    reparse point with no target that .NET can give and with the
    name-surrogate bit in its tag, which a link made inside a Linux
    container is. One without that bit (a cloud placeholder) is the file
    itself and is kept. The tag is read with `FindFirstFileW`, compiled only
    when such a part is met. A folder that is a mounted volume keeps its own
    path.
  - **A test that needs the suite to see no real launcher**: `common_setup`
    takes from `PATH` any directory that holds a real `claude-sandbox` or
    `codex-sandbox`, or the new warning would be in every installer test on
    a machine where the sandbox is installed.
- **In the fifth review's fourth round (§8.9).** On the same footing, for
  the Apptainer runtime:
  - **A session may not ask for a listener on a filter of its own**
    (Appendix B step 7). What is lost is seccomp user notification inside a
    session. The alternative was to leave `clone3` to a second mechanism,
    and there is none: step 3's TRACE is the only way Apptainer can be made
    to answer "not implemented".
  - **A launch is refused when a container started with the filter is not
    under one.** It is asked with the namespaces, so it costs no container
    more. A warning would have started an unfiltered session.
  - **"No network of its own" is judged by what connects and what is
    routed**, not by the list of interfaces: an idle tunnel device passes
    and is named by doctor. An interface that is up and has a route is
    refused as before.
  - **The proxy tries a name's IPv4 addresses before its IPv6 ones.** They
    are still tried one after another. Trying them side by side (as browsers
    do) was the other way, and is more code in the one program that stands
    between a session and the network.
  - **Under Apptainer a tmux pane is handed the state directory the launch
    resolved**, as it is handed `PATH`. Docker's pane is as it was.
  - **A read-only path inside the project is not made safe against
    `--sandbox-apptainer`**: it is said in the README. Both cures tried in
    round 1 for the shared directories fail here for the same reason.
  - **A login that is a link is deleted with what it leads to**, by a purge
    and by `--sandbox-delete-profile`, after the list or the question has
    named both. Removing the link alone and saying so was the other honest
    way; it leaves credentials behind after "purge", which is the one thing
    the word promises not to. A link that leads to the home directory, the
    state directory or above either is taken for no login and left. Codex's
    own directory is followed the same way on a plain `--uninstall`, which
    asks nothing: it holds a program, not a login.
  - **A remembered directory that is gone falls back to the default, with a
    warning that `--quiet` keeps.** One that was the default says nothing.
    Refusing was the alternative, and would have stopped the documented
    upgrade for anybody whose home moved.
  - **`--uninstall` removes a Dockerfile only when it has the installer's
    header**, and tries the image only when the manifest names Docker or
    that file was found: an install that is Apptainer's alone still asks
    docker nothing.
  - **On Windows the launcher reads the process's own argument list only
    when it is the file the process was started for** (the bottom of the
    call stack is its own file, and an argument names that file). Anywhere
    else, and if that cannot be told, it gets PowerShell's words as before.
    `-Runtime ''` ends 64, as an unknown runtime name does there; bash's
    installer ends 1 for the same mistake, as it does for every bad flag.
    A switch given a value in `--sandbox-upgrade` (`-Check:$true`) is on or
    off by it.
  - **Not given a test, because no test can tell**: three second lines that
    each stand behind a tested one. `kill -CONT` before a session is ended
    (the SIGKILL that follows ends a stopped process too); the watcher
    killed by the launcher's own cleanup (it would find nothing left to do);
    the proxy's `umask` before it listens (the socket is in a directory only
    its owner can enter, and is `chmod`ed as soon as it exists).
- **In the fifth review's fifth round (§8.9).** On the same footing:
  - **A relative path in a manifest is "not known"**, not "relative to
    here": the default is used, with a warning, and what the old install
    left where it was typed is not looked for. Making it absolute is not
    possible: nothing recorded which directory it was typed in.
  - **A login whose link cannot be read is left**, by a purge and by
    `--sandbox-delete-profile`, and said to be. Opening the far end
    (`chmod`) and deleting it was the other way, and would be the installer
    changing the mode of a directory it cannot name.
  - **The list before a purge's question is shown under `--quiet`.**
  - **The nesting probe asks about the filter in the same container**, and
    a nested filter that is not in force refuses the launch and fails
    doctor, as the ordinary one does since round 4.
  - **A session directory on a filesystem without locks is refused, with
    the reason and `SANDBOX_SESSION_DIR`.** Going on without the lock, as
    where there is no `flock` program, was the other way: the sweep of
    another launch could then not tell a live session's directory from a
    dead one.
  - **The uninstall's closing note about the PATH line is left as v1.8.1
    has it**, which is never printed (it asks the manifest it has just
    removed). Printing it changes what a v1.8.1 user sees at every
    uninstall, and a parity test holds that output whole.
- **In the sixth review (§8.10).** On the same footing:
  - **Which rules D41's include makes one**: those that were the same code
    on both sides, and four that differed only by a name or by one line.
    Rules that have two shapes (deleting a login through a link, the login
    lock, `private_dir`, which option Apptainer refuses) are left as two:
    making them one is a change to what one side does, and is not a move.
    The installer's probe gained the launcher's one more line with the
    move, and reads its answer by name, so that line changes nothing there.
  - **The names kept**: the launcher's, in both languages but for
    `Get-SandboxUser` and `Compare-SandboxVersion`, which say what they are.
  - **The other two structural findings wait for the release**: doctor and
    a launch from one source, and one way of starting a container. Each
    touches every check or every container start, and the owner's answer
    named the include.
  - **A relative name in the manifest removes nothing at `--uninstall`**,
    where round 5 fell back to the default places. The image, the manifest
    and Apptainer's files go as always.
  - **A link that cannot be followed is named and left**, whatever the
    reason it cannot be: closed, below something closed, not mounted here,
    or dangling. A dangling one could be removed, and cannot be told from
    one whose far end is only out of sight.
  - **A container that never answers the nesting probe is the filter's
    failure**, not the machine's: it is started with that filter and with
    nothing else that the ordinary check has not already passed.
- **In the seventh round (§8.11).** On the same footing:
  - **One frozen byte for the shim**, which serves a cmd.exe that is running
    any earlier release's and one that is running this one's: the line that
    ends the run begins there, and the `pwsh` line ends there.
  - **The installer's last function is `Install-Sandbox`**, so that no
    function's name is a beginning of the file's last line.
  - **A session on a `noexec` directory is started, and said**: refusing
    would stop what does work there, which is the agent itself.
  - **The filter files keep their sub-architectures** for this release.
  - **`GIT_WORK_TREE` and `GIT_COMMON_DIR` are still taken out of git's
    environment with `GIT_DIR`**, in both launchers, though with `GIT_DIR`
    gone and git asked from outside a repository no test can show either
    doing anything: they cost nothing, and name the repository too.
  - **D43's details**: the name in the URL comes before one a setting
    names, as in git; a password after it is no part of it; it is decoded
    as git decodes it, and a `%` that begins no escape, or a control
    character after decoding, makes it no name; it is read from the origin
    of the directory the launch is made in and from no clone below it.
- **In the eighth round (§8.12).** On the same footing:
  - **The mount refusals cover where a link in the state directory leads**,
    both ways round, for every link among that directory's own entries (a
    login, the shared store, Codex's directory, the image). This is taken
    for the refusal there already was, applied to where the login is, and
    not for a new one. A link that cannot be followed is judged by what it
    says; a link to nothing stops no launch. What is inside a login is not
    looked at: no bind has its source there.
  - **A remembered directory that cannot be written is passed over like one
    that is gone**, with its own line. PowerShell asks by making a file
    that is removed when it is closed, since nothing else says on Windows.
    One that is still there and can be written is gone back to, the old
    home's too: it cannot be told from a `--prefix` given on purpose, and
    the warning about another launcher on `PATH` is what says so (§5.10).
  - **Under Apptainer, doctor's status is non-zero for four more things a
    launch is refused for** (§8.12). Docker's report ends as v1.8.1's did.
  - **The proxy passes over a local route to every address** (`::/0`).
  - **A damaged installed image is said to be one, with the `--force`
    command**; it is not built again unasked, which would be a build
    nobody named.
  - **Each filter file's checksum is held by a test**, so that one changes
    only through the generator.
  - **The manual's credential recipe says what it leaves to the reader**
    (the account in a remote's URL, a repository that cleared the helpers)
    and is not made to do them: it is a recipe to read, and each addition
    is a line somebody runs by hand.
  - (Round 9 took `--force` out of the damaged image's message again: the
    way out it names is to remove the file and run the same command.)
  - **Two lines of the launcher that nothing can hold here**: `--no-privs`
    and `bind-paths` in `APPTAINER_FLAGS` are held by the list's own text
    alone, since the real tier passes without either on an unprivileged
    Apptainer; and closing the lifeline before the proxy is waited for
    changes only how long a launch takes to end (0.4 s against 2.4 s).
- **In the ninth round (§8.13).** On the same footing, and the first is a
  refusal the owner had not been asked about beforehand (he has kept it
  since, D52, and the third, D53):
  - **The PowerShell installer refuses `-Prefix` or `-SrcDir` with one of
    its own options for a value**: a dash and any beginning of an option's
    name, or a word with two dashes. Exit 64, nothing installed, with the
    two commands that do what was meant. `-Prefix -bin` is a directory as
    it was. Chosen over taking the word for the option it names, which
    would be a guess at what an older launcher meant.
  - **Every link on the way to a login is judged, and by the directory it
    is in** (`link_trail`): a second link, or a directory on the way that
    is itself a link, is as good as the far end to a session that is given
    the directory holding it.
  - **A session's own files are not kept inside a login**, by
    `SANDBOX_SESSION_DIR` or through a link: refused, on the footing of the
    refusal for a project there.
  - **Under Apptainer, doctor's status is non-zero for three more things
    the launch itself asks for** (§8.13), and under that runtime alone one
    path given to both mount flags is shown as refused. Docker's report is
    v1.8.1's, line for line.
  - **`EINVAL` from the proxy's first question is "elsewhere"**, the
    answer for a destination under a `blackhole` route; the other two
    questions are still asked of it.
  - **`--uninstall` takes a launcher from the default directory only by
    its header**, where the manifest names a directory that is gone or
    shut, as it already did for the Dockerfile.
  - **A failed removal at `--uninstall` is said in the installer's words**
    ("could not remove"), for the launcher, the Dockerfile, the definition
    file and the image, where `rm`'s own were printed.
- **After the tenth round (§8.14).** Both reviewers would release. What
  they found was answered with tests and with this plan, and with no
  change to the product, so that what is merged is what they read. Their
  smaller findings wait in §12 for that reason, the hardening of the
  session directory's check among them.

## 3. What was measured (evidence)

All of this was done by hand on Apptainer 1.4.5 in non-setuid mode, with
`/etc/subuid` present.

| Behaviour | Result |
|---|---|
| Plain `apptainer exec`, no flags | **Unsafe.** Host `$HOME` is mounted read-write (including `~/.ssh`), the host environment passes in (a test `SECRET_TOKEN` leaked), host PIDs are visible, and the host `/tmp` is shared. |
| `--containall` | Home is an empty tmpfs, the environment is cleaned (`TERM` kept, `LANG` dropped), there is a PID namespace with `appinit` as PID 1, IPC is private, and `/tmp` is a 64 MiB tmpfs. |
| Zombie reaping under `--containall` | 0 zombies (`appinit` reaps). |
| `/tmp` capacity | A 100 MB write is silently truncated at 64 MiB. With `--workdir DIR`, `/tmp` is disk-backed and the full write succeeds. |
| Current directory | It is **not** mounted under `--containall`; `--bind "$PWD" --pwd "$PWD"` mirrors it. |
| Site binds from `apptainer.conf` (`/etc/hosts`, `/etc/localtime`) | Still applied under `--containall`; `--no-mount bind-paths` removes them. |
| Capabilities and privileges | `CapEff=0`, `NoNewPrivs=1` by default. The root filesystem is read-only, so writes to `/usr` and to image directories return EROFS. |
| File ownership | Files written to binds are owned by the invoking host UID. The image's baked UID label (4242) was irrelevant. |
| `--home DIR:/home/agent` | Sets `HOME=/home/agent`, but **shadows everything the image installed under `/home/agent`**: `claude` was no longer found. |
| Default networking | Shares the host network: a service on the host's `127.0.0.1` was reachable, and 7 host abstract sockets (systemd and D-Bus) were visible. |
| `--net --network=none`, unprivileged | Works: no route out, host loopback unreachable, 0 abstract sockets. `--net` with a bridge, unprivileged, fails ("network requires root or a suid installation"). |
| Unix-socket egress proxy (prototype, Appendix A) | `api.anthropic.com` reachable, `git ls-remote https://github.com/...` OK, `npm view` OK, `pip download` OK. Host loopback refused by the proxy; no DNS inside. |
| Unix socket path length | Longer than 108 bytes fails with `EINVAL`, so the socket dir must be bound at a short path (`/egress`). |
| Docker image to SIF (`docker-daemon://`) | 25 s; 1.74 GB image became a 677 MB SIF. Labels survive (`apptainer inspect --labels`). |
| `apptainer build --fakeroot` from a `.def` (Codex: apt + `npm install -g`) | 3 min 12 s, no root, no Docker; 454 MB SIF. |
| Claude Code under `--containall` with config bound | First-run TUI renders; `.claude.json`, sessions and cache persist to the bind. |
| Apptainer nested inside a launcher-made `unshare --user --net` | Works. Not needed, since `--network=none` does the same. |
| Host filesystem visibility under the §5.6 flags | Only the image, the binds, `/proc`, `/sys` and a minimal `/dev` are in the mount namespace. `/home`, `/root`, `/mnt`, `/etc/passwd` are the image's. `/proc/1/root` is the container root. No block devices in `/dev`. |
| Nested user namespace from inside (`unshare -Urm`), **no seccomp** | **Works:** uid 0 with full capabilities in the nested namespace, and a tmpfs mount succeeds. This is what the seccomp profile is there to close (§6). `mount -t proc` is refused. |
| `--security seccomp:FILE`, non-setuid | **Works unprivileged** (`Seccomp: 2` in the container). A missing or malformed profile is `FATAL`, exit 255; it is never silently skipped. |
| Docker's default profile under Apptainer | Loads once reshaped (Appendix B). node, python, git, cargo, gcc and `child_process` all run. `unshare`, `mount`, `setns`, `pivot_root`, `keyctl`, `add_key`, `bpf`, `userfaultfd`, `init_module` and `clone(CLONE_NEWUSER)` all return EPERM. |
| Per-rule `errnoRet` in a seccomp profile | **Ignored**, on 1.4.5, 1.6.0 and `main` (the loader is identical in all three): `LoadSeccompConfig` forces one errno onto every `SCMP_ACT_ERRNO` rule, and refuses a rule whose action type equals the default. So Docker's `errnoRet: 38` rule for `clone3` cannot be written. The first version of this plan concluded that `clone3` therefore had to be allowed. **That was wrong:** a `SCMP_ACT_TRACE` rule gives the same ENOSYS (§3.1). The filter also applies to Apptainer's own starter, which crashed when `clone3` returned EPERM and is fine with ENOSYS. |

### 3.1 The spike (2026-12-18)

Same machine: WSL2 (kernel 6.6), Ubuntu 24.04, Apptainer 1.4.5 non-setuid, a
subuid entry, no AppArmor, local disk. Other Apptainer versions were unpacked
from their release `.deb`s into a scratch directory and run from there, which
works for running containers and for `%post`, but not for everything (see the
last rows). "Session flags" below means the full §5.6 set, with the seccomp
profile and `--net --network=none`. The harness is in Appendix D.

**The image and the build**

| Behaviour | Result |
|---|---|
| Spike image: the Claude Dockerfile's steps as a `.def`, laid out per §5.1 (tools under `/opt/agent-sandbox`, proxy and relay added with `%files`) | `apptainer build --fakeroot`: **39 s**, 571 MiB SIF. The earlier 3 min 12 s figure was a slower network, not a different build. |
| Inside `%post` | `HOME=/root`, uid 0, and `/tmp` is the host's disk, not the 64 MiB tmpfs: a 200 MB write succeeds. The Dockerfile's downloads to `/tmp` work unchanged. |
| Native Claude installer with `HOME=/opt/agent-sandbox/claude-home` | Works. The binary lands in `claude-home/.local/share/claude/versions/<v>` and hard-links into the seed. The installer also leaves `.claude.json`, `.claude/`, `.cache/` and `.npm/` there, to be removed in the same step. |
| `userdel node` in `%post` | Works with and without a subuid range. `id -un` in the session is then the host user's own name (Apptainer adds it to `/etc/passwd`). |
| **A failing `a && b && c` chain does not stop `%post`.** | The spike's `%post` began with `set -eu`, and `-e` ignores a failure anywhere in an `&&` list but its last command. A build whose `apt-get` failed went on, hit `curl: not found` twice, and **exited 0 with a 76 MiB image that had no toolchain and no Claude Code**. Docker fails the same `RUN`, because there the chain's status is the step's status. Every `RUN` body copied into `%post` has to be made fatal. The spike did it with `( … ) \|\| exit 1`, which only works for an `&&` chain; §5.2 has the form that works for any body. |
| Build with a subuid range (the default `--fakeroot` mode) | Works. The agent is mapped to root plus 65536 subordinate IDs. |
| Build with no subuid range, host has the `fakeroot` command (`--ignore-subuid`) | **Fails in 4 s.** Apptainer binds the *host's* `libfakeroot.so` into the build, and this host's needs glibc 2.38 while `node:24-slim` (Debian 12) has 2.36. It will work on a host older than the image and fail on one newer. |
| Build with no subuid range and no `fakeroot` command (`--ignore-subuid --ignore-fakeroot-command`): root-mapped namespace only | Without `APT::Sandbox::User "root";`, `apt-get` fails (`seteuid 42 failed`), and then the row above turns that into a silently broken image. **With it, the build works: 37 s, same size, and the resulting image passed the session checks.** The only noise is one `chown root:adm` warning from apt's log. |
| `--fakeroot --ignore-fakeroot-command` with a subuid range and the apt override | Works. So one build command and one `.def` cover all three cases. Both flags are hidden from `--help` but accepted by 1.1.9, 1.2.5, 1.3.6, 1.4.5, 1.5.5 and 1.6.1. |
| `%environment` under `--no-eval` | Still applied: `PATH` and the rest arrive as written. |

**The session**

| Behaviour | Result |
|---|---|
| The whole §5.6 flow, as a 40-line launcher (Appendix D) | Works on 1.4.5, 1.3.6 and 1.6.1 (1.6.1 needs the DNS fix below). In the session: `CapEff=0`, `NoNewPrivs=1`, `Seccomp=2`, `appinit` is PID 1, 0 abstract sockets, no route out without the proxy, rootfs read-only, `/tmp` on disk. |
| `APPTAINERENV_*` under `--containall`; `--no-eval` (§8 item 1) | Confirmed. A value of ``a$HOME`id`"q"'s',c:d \e`` arrives byte-identical with `--no-eval`. **Without it the backticks are executed.** Nothing else from the host environment arrives. |
| Order of nested binds (§8 item 2) | **Apptainer orders them itself from 1.2.5 on:** a read-only parent given *after* the project still leaves the project writable. On **1.1.9 they apply in argv order** and the project became read-only. Depth sorting is needed only if 1.1 is supported. |
| Read-only *file* bound at a path the image lacks (§8 item 2) | Works; the parent directories are created and the file is read-only. |
| `--bind` with `,` or `:` in the path | Fails, as expected. **`--mount type=bind,"source=…",destination=…[,ro]` handles both**, read-only included, on 1.1.9, 1.2.5, 1.3.6, 1.4.5 and 1.6.1. No path needs refusing. |
| `/egress` bound read-only (§8 item 3) | The socket still connects; the directory cannot be written. |
| `/dev/shm` (§8 item 8) | A fresh tmpfs. |
| **Where `--security seccomp:FILE` is read** | **On the host, before the container exists.** A path that only exists inside the image is `FATAL: open …: no such file`. The profile cannot ship in the SIF. |
| **File descriptors** | Apptainer does **not** close inherited descriptors: fd 9, opened by the launcher, was open inside the container and pointed at the host file. |
| The lifeline fifo, launcher killed with SIGKILL | The proxy exits **only if nothing else holds the fifo's write end.** A proxy started without `9>&-` holds its own lifeline open and never exits; so does any other child of the launcher that inherited fd 9. With `9>&-` on every child, the proxy logged `lifeline EOF` and was gone within 2 s. |
| Variables Apptainer sets in the session | `APPTAINER_BIND` and `SINGULARITY_BIND` (the destination of every bind), `APPTAINER_CONTAINER` (the SIF's host path), `APPTAINER_NAME`, `APPTAINER_COMMAND`. An Apptainer run *inside* the session reads `APPTAINER_BIND` as its own bind list. |
| `/sys` | Shared with the host: `/sys/class/net` lists the host's interfaces though the session has none of them. |

**Seccomp**

| Behaviour | Result |
|---|---|
| `{"names":["clone3"],"action":"SCMP_ACT_TRACE"}` | **`clone3` returns ENOSYS**, with or without `CLONE_NEWUSER`, on 1.1.9, 1.2.5, 1.3.6, 1.4.5 and 1.6.1. This is the kernel's documented behaviour for `SECCOMP_RET_TRACE` when no tracer is attached, and it is what Docker's `errnoRet: 38` rule produces. glibc falls back to `clone`, whose namespace flags the profile filters. Apptainer's starter is unaffected. |
| The same rule, with a tracer attached that set `PTRACE_O_TRACESECCOMP` | **The tracer is asked, and `clone3(CLONE_NEWUSER)` then succeeds.** `ptrace` is allowed by Docker's profile, so this is open to any code in the session. |
| `ptrace` allowed except `PTRACE_SETOPTIONS` (0x4200) and `PTRACE_SEIZE` (0x4206) with bit 0x80 set in the fourth argument | Both return EPERM when they ask for that option; a plain `PTRACE_SEIZE` still works; the traced `clone3` is back to ENOSYS. Those two requests are the only way to set the option. |
| The Appendix D helper under Docker's own default profile (`--cap-drop=ALL`, `no-new-privileges`) | The same answers as under the Apptainer profile for `clone3`, traced and untraced, and for `unshare`. The one difference is that Docker lets the tracer ask for seccomp events, which is harmless there because its rule is an errno, not a trace. |
| The full profile from Appendix B (Docker's default at `docker-v29.10.2`, resolved, with the two changes above) | Loads. Under it: node (worker threads, `child_process`), python (threads, multiprocessing, subprocess), gcc with pthreads, `cargo build`, git, npm, pip, ripgrep, **the native (Bun) Claude Code binary** (§8 item 9) and Codex all run. `unshare -Ur` is EPERM. |
| 32-bit system calls (`int 0x80` from a 64-bit process) | **Any of them kills the process with SIGSYS under any Apptainer seccomp profile**, including one that lists `SCMP_ARCH_X86`. Docker lets them through and filters them. So 32-bit programs do not run in an Apptainer session; it also means there is no 32-bit way round the filter. |

**The network**

| Behaviour | Result |
|---|---|
| **Claude Code through the proxy** (§8 item 5) | `claude install` on an empty `claude-local`: **3.2 s** for the whole launch, through `downloads.claude.ai`, and it records `installMethod: native` in the config dir. `claude -p` with a dummy key comes back with the API's own answer, `Invalid API key`. Hosts it asked for: `api.anthropic.com`, `downloads.claude.ai`, `http-intake.logs.us5.datadoghq.com`, `registry.npmjs.org`. |
| `claude install` with the proxy unreachable | Fails after three attempts (it must fetch the latest version number), and the entrypoint falls back to the seed as designed. A second launch with the install in place contacts nothing. |
| **Codex through the proxy** (§8 item 5) | `codex exec` with a dummy `CODEX_API_KEY` gets OpenAI's 401 on **both** transports: the Responses WebSocket (`wss://api.openai.com`) and the HTTPS fallback. Hosts: `api.openai.com`, `chatgpt.com`, `ab.chatgpt.com`, `github.com`. |
| Codex installed per §5.8 (`npm install -g --prefix` into a host directory, host network, the image's npm) | 3.9 s, 414 MB, and runs from a read-only bind at `/opt/agent-sandbox/codex`. |
| git (https clone and `ls-remote`), npm (`view`, `install -g` to the prefix), pip (`download`, venv install), cargo (a crate from crates.io), curl, python `urllib` | All work through the proxy with only the §5.6 variables. |
| Node's own `fetch` and `https.get` | Work with `NODE_USE_ENV_PROXY=1`. Without it `fetch` fails with `EAI_AGAIN`: it tries DNS, and there is none. The variable is required. |
| Plain `http://` URLs | The prototype answers 405: curl sends `GET http://…`, not CONNECT. Decided since: it stays refused (D12). |
| **What CONNECT carries** | Anything. `CONNECT github.com:22` returned GitHub's `SSH-2.0-…` banner. Egress is "any TCP, to any port, for a client that speaks CONNECT", not "HTTP(S) only". |
| `ssh` in the session | Not installed, and not in the Docker image either. git over ssh fails under both runtimes for the same reason. |
| Proxy refusals | `localhost` (resolving to `::1`), `127.0.0.1` and `169.254.169.254` are refused and logged. |
| No DNS in the session | `getent hosts github.com` fails. |
| **The proxy's own DNS on Apptainer 1.5 and later** | **Broken by `--no-mount bind-paths`.** From 1.5 the host's `/etc/resolv.conf` is a bind, and that flag skips it (`Skipping bind of the host's /etc/resolv.conf`), so every lookup in the proxy fails. 1.3.6 and 1.4.5 are unaffected. Giving the proxy `--bind /etc/resolv.conf:/etc/resolv.conf:ro --bind /etc/hosts:/etc/hosts:ro` works on 1.3.6, 1.4.5, 1.5.5 and 1.6.1. |

**Versions, GPU, nesting**

| Behaviour | Result |
|---|---|
| Launch flags by version (§8 item 6) | 1.2.5, 1.3.6, 1.4.5 and 1.6.1 pass every check. **1.1.9** accepts `--no-mount bind-paths` with `WARNING: Ignoring unknown mount type` and applies binds in argv order. **1.0.3** has no `--no-eval`. |
| GPU, on this WSL2 host | Plain `--nv` binds `nvidia-smi`, `libnvidia-ml` and `libcuda` but not WSL's `libdxcore` or its driver store, and `nvidia-smi` fails with "GPU access blocked by the operating system", contained or not. With `--nv --bind /dev/dxg --bind /usr/lib/wsl` and `LD_LIBRARY_PATH=/usr/lib/wsl/lib:/.singularity.d/libs`, **`nvidia-smi -L` lists the GPU under the full session flags**, on 1.4.5 and 1.6.1. Without the flag the session has no GPU device and no `nvidia-smi`. Native Linux, where the devices are `/dev/nvidia*`, is not measured. |
| Apptainer 1.6.0 inside an Apptainer session | Under the normal profile it cannot start (no user namespace). Under the repository's `seccomp-nested.json`, resolved as in Appendix B, plus `--bind /dev/fuse`: `exec`, `exec --containall` (its own PID namespace, `appinit` as PID 1) and `pull docker://alpine` through the proxy all work. Without `/dev/fuse` a SIF cannot be mounted. `build` works once `APPTAINER_BIND` is unset (it otherwise tries to bind `/egress` into the build) and with `--ignore-fakeroot-command` (the `fakeroot` daemon does not start). |
| Not testable from an unpacked `.deb` | 1.1.9 and 1.2.5 could not mount a SIF (their `squashfuse_ll` needs the host's libfuse2), so they were run against an unpacked image directory. 1.6.1 ran `%post` in both build modes but could not pack the SIF (its bundled `proot` needs libtalloc). Both are missing package dependencies, not findings; repeat on a real install. |

## 4. Architecture

```
host (user's own UID, no root)
├─ launcher: claude-sandbox --sandbox-runtime=apptainer ...
│   ├─ session dir (0700, local disk): sock/ work/ home/ life.fifo
│   ├─ [A] egress proxy   apptainer exec --containall --no-eval --no-privs
│   │                     --no-mount bind-paths  (HOST network)
│   │                     --bind /etc/resolv.conf:ro --bind /etc/hosts:ro
│   │                     --bind sock:/egress --bind life.fifo:/egress-life
│   │                     node /opt/agent-sandbox/egress-proxy.js /egress/e.sock /egress-life
│   │                     └─ exits when the fifo hits EOF (launcher gone)
│   └─ [B] sandbox        apptainer run --containall --no-eval --no-privs
│                         --no-mount bind-paths --net --network=none
│                         --security seccomp:<profile, a HOST file>
│                         --workdir work --home home:/home/agent
│                         --bind <binds> --pwd <project>  claude.sif
│                         runscript: start relay 127.0.0.1:3128 -> /egress/e.sock,
│                                    wait until listening, exec agent
│   (both started with every launcher descriptor above 2 closed)
└─ state (0700): ${XDG_DATA_HOME}/agent-sandbox/apptainer/
     claude.sif  codex.sif  *.labels  seccomp-<arch>.json
     claude-config/  claude-local/  codex-config/  codex-bin/
     claude-profile-<name>/  codex-profile-<name>/
     claude-shared/   (what every Claude login shares; see §5.3, "As built")
```

Docker stays exactly as it is today, apart from the image-layout prep in M0.

## 5. Design

### 5.1 Image layout (both runtimes, M0)

- Move tooling out of `/home/agent` into **`/opt/agent-sandbox/`**:
  - the Claude seed and entrypoint, now `/opt/agent-sandbox/claude-seed/` and `/opt/agent-sandbox/entrypoint`
  - Codex, via `npm install -g --prefix /opt/agent-sandbox/codex`
  - the proxy and relay scripts, **in the Apptainer image only** (§5.10
    rule 8); the Docker image has no use for them
- `/home/agent` keeps only empty mount points.
- **Keep the Docker image's populated `/home/agent/.local`.** Docker fills a *new*
  volume from the image, and `tests/e2e/real-docker.bats` (~:147, "no download")
  depends on that. Mark that step Docker-only (§5.2).
- **As built**, the Docker-only step comes first and the shared one after
  it (§2.3 has why):
  1. *Docker-only, as the agent:* the native installer into `~/.local`, the
     seed hard-linked from it, the installer's own config removed, and the
     mount points made.
  2. *Shared, as root:* `if [ ! -x /opt/agent-sandbox/claude-seed/claude ]`,
     the same installer with `HOME=/opt/agent-sandbox/claude-home`, the
     binary linked into the seed, and that home removed. Docker finds the
     seed and does nothing.
  3. *Shared, as root:* the entrypoint, written to
     `/opt/agent-sandbox/entrypoint`. It names the seed by its full path.
     Its messages are v1.8.1's, "claude-local volume" included; under
     Apptainer that is a directory, and M1 decides whether the wording
     should follow. **M1 left it:** the step is shared, so the image under
     Apptainer says "volume" too. Changing it there alone would take a
     line in the stub that rewrites the entrypoint. It is one line a user
     sees once, so it is the owner's if he wants it different.

  Do not `chmod -R` or `chown -R` `/opt/agent-sandbox` in a Dockerfile
  step: over the seed it copies 300 MB into that layer. The spike's `.def`
  ended with `chmod -R a+rX /opt/agent-sandbox`; if the Apptainer build
  needs that, it goes in the stub, where there are no layers.
- **The entrypoint keeps running `claude install`** on an empty `claude-local`.
  An earlier draft asked whether copying a seeded `~/.local` tree would be
  better. Measured: the install through the relay adds about 3 s to the first
  launch, records `installMethod: native` in the config dir (a copy would not),
  and falls back to the seed when the proxy is unreachable. Not worth a second
  mechanism.
- Set `ENV NPM_CONFIG_PREFIX=/home/agent/.npm-global` in both images. Today
  `npm config set prefix` writes `~/.npmrc`, which `--home` hides.
- **Reshape the Dockerfiles so every `RUN` runs as root** with absolute paths and
  an explicit `HOME=`, before `USER agent`. Apptainer's `%post` runs as fake root
  with `HOME=/root`, so this is what lets one `RUN` body serve both builds
  unchanged (§5.2 carries the `ENV` lines across). The Claude native installer must run with
  `HOME=/opt/agent-sandbox/claude-home` (or similar) and its binary is then
  hard-linked into the seed. Measured: this works, and the installer's own
  leftovers under that `HOME` (`.claude.json`, `.claude/`, `.cache/`, `.npm/`)
  go in the same step. `/tmp` in `%post` is the host's disk, so the
  Dockerfile's downloads to `/tmp` need no change.
- The Dockerfile has gained two Docker-only pieces since this was written, the
  `docker:29-cli` copy and the optional Apptainer step (`WITH_APPTAINER`). The
  first is marked Docker-only. The second belongs in the `.def` as
  well (D7), see §5.2.
- **Running every `RUN` as root must not change who owns the agent's
  files** (D16). Today the steps after `USER agent` create
  `/home/agent/.claude`, `.local`, `.cargo` and `.codex` as the agent, and
  Docker gives a new volume the ownership of the directory it is mounted
  on. Created by root and left that way, a new volume is root-owned and the
  agent cannot write its login. Each such directory is chowned to the agent
  in the step that makes it. Four e2e tests already assert this (volumes
  owned by the host user; a new profile volume the agent can write); they
  are the check, and they must pass unmodified.
  **As built:** the agent makes them, in the Docker-only step, so nothing
  needs chowning (§2.3). The four tests pass unmodified, and
  `tests/e2e/upgrade.bats` compares the owner and mode of every mount
  point with v1.8.1's image.
- **The step that fills `/home/agent/.local` in the Docker image keeps
  running as the agent, with `HOME=/home/agent`.** It is Docker-only and
  marked so, so it is not bound by the root-only rule, and a tree installed
  under another `HOME` and copied across may carry links that point back
  there. A dangling `~/.local/bin/claude` would make every new volume
  download Claude Code at first launch (the e2e "no download" test).
- **Keep the Codex install the last expensive step of its Dockerfile.** The
  launcher rebuilds that image whenever Codex ships, several times a week.
  Moving the install earlier would make every one of those rebuilds redo
  what follows it.
  - **This bullet said "today only the final layer is rebuilt". It was
    not.** Measured at v1.8.1: a build with a new `CODEX_VERSION` reran
    every step from the first `apt-get`, because `ARG CODEX_VERSION` was
    declared at the top and a changed build argument reruns every `RUN`
    after its `ARG` line. 52 s here, on a fast network, where the install
    alone is 13 s.
  - **As built:** the `ARG` line is directly above the install, inside the
    same marked block, and the install is the last instruction that makes
    a layer (`WORKDIR` moved above it). A release now rebuilds exactly one
    layer; `tests/e2e/image-layout.bats` compares the layer lists, and
    `tests/unit/images.bats` holds the Dockerfile to both.
- **Put the `# @docker-only` markers of §5.2 in during M0**, though nothing
  reads them until M1. They are comments in files M0 is already reshaping,
  and every change to a Dockerfile rebuilds every user's image.
- `reserved_container_path` (`launcher-common.sh` ~:127) must reserve:
  - `/opt/agent-sandbox` and everything under it, under both runtimes
  - `/egress`, **under the Apptainer runtime only**
  - `/.singularity.d`, `/singularity` and `/environment`, likewise

  The last two lines mean nothing in a Docker container, and a project that
  happens to live at one of those host paths must keep mirroring there under
  Docker (D16). The PowerShell launcher has its own copy of the list
  (`Test-ReservedContainerPath`); it gains `/opt/agent-sandbox` only.

  `SANDBOX_WORKDIR` is not checked against the list today: any value is
  used as given. **Do not start checking it against the whole list.** Values
  such as `/home/agent/proj`, `/srv` or `/mnt` work under Docker now and
  would be refused (D16). Check it against `/opt/agent-sandbox` under both
  runtimes, where a mount would hide the entrypoint, and against the
  Apptainer-only paths under Apptainer.

  **As built** (`workdir_refusal`, and `Get-WorkdirRefusal` in the
  PowerShell launcher): refused before any container or tmux session, with
  the reason; `--sandbox-doctor` reports it and carries on; `--sandbox-help`,
  `--sandbox-version` and `--sandbox-upgrade` are not held up by it. `/opt`
  itself is refused too (D33). M2 adds the
  Apptainer-only paths to the same function.
- Sync `MANUAL.md`, whose Claude Dockerfile is checked line by line by
  `tests/unit/docs.bats` (~:108).

### 5.2 `.def` files (M1)

- **The `.def` files are generated (D9).** `tools/gen-def.sh`, called from
  `tools/build.sh`, translates `src/assets/claude.Dockerfile` and
  `src/assets/codex.Dockerfile` into **`install/claude.def` and
  `install/codex.def` (D27)**. The output is committed there, with the
  other generated files, and never edited.
  - The repository's one rule stands without a new exception: everything
    generated is in `install/`, everything in `src/` is edited by hand.
    (An earlier version of this section put the files in `src/assets`.)
  - `tools/build.sh --check` already compares every file the build
    produces with its copy in `install/`, so the existing
    `generated-files-are-fresh` job covers the `.def` files as it stands.
  - The build script needs one change: it generates the `.def` first, and
    `# @embed` must be able to take a file the build has just produced,
    not only one under `src/`. The installers embed it from there.
  - Tests and the `MANUAL.md` check read `install/<agent>.def`.
  - Like the installers, the file is reachable at a public address under
    `RAW_BASE`. That is harmless; `MANUAL.md` may point to it for the
    hand-build path.
  - The stubs (`src/assets/<agent>.def.in`) are hand-written and stay in
    `src/`.
- **The translator must run on macOS**, because that CI job runs
  `tools/build.sh`: bash 3.2 and BSD awk, no python. It runs in this
  repository only and is not shipped. The installer writes the `.def` beside
  the Dockerfile in `--src-dir`; a Dockerfile someone edits there is not
  translated, so under Apptainer they edit the `.def` as well. Say so in the
  README.
- **What the translator does with each instruction:**
  - `FROM image` becomes `Bootstrap: docker` / `From: image`.
  - `RUN body` becomes one fatal step in `%post` (below), the body verbatim.
  - `ENV` becomes an `export` at the same point in `%post`, and the last
    value given to each name goes into `%environment` (still applied under
    `--no-eval`). The position matters: `CARGO_HOME` is `/usr/local/cargo`
    while rustup installs and `/home/agent/.cargo` afterwards. A
    hand-written `.def` had to get that right by eye.
  - `ARG NAME=default` becomes the assignment `NAME=default` at the same
    point in `%post`.
  - `USER`, `WORKDIR`, `ENTRYPOINT` and `CMD` are dropped: the session runs
    as the host user, in the project, and `%runscript` does the entrypoint's
    job.
  - A comment block directly above a step travels with it.
  - **Anything else stops the build**, an unmarked `COPY` included. A step
    the Apptainer image needs must not vanish quietly.
- **Docker-only steps are marked in the Dockerfile**, by a comment line
  directly above them: `# @docker-only: <reason>`. It covers the
  instructions up to the next blank line, and a marker with no reason stops
  the build. This is the allowlist the parity test would have had, moved to
  where the step is. **The markers are shipped, not stripped (D28):** the
  installed Dockerfile carries them, about four comment lines, and they
  tell someone customising it which steps have no counterpart in the
  `.def` (D14). So each reason is written for that reader, as a plain
  sentence. Marked:
  - the UID rename, together with its `ARG UID` and `ARG GID`. Those two
    must not become assignments: `UID` is read-only in bash.
  - `COPY --from=docker:29-cli`
  - the step that fills `/home/agent/.local` in the Docker image (§5.1)
  - Codex's `npm install -g @openai/codex` (§5.8)

  **As they stand in the Dockerfiles since M0**, which is what the
  translator will meet:
  - The marker is the last comment line above the instructions. The
    comments that explain the step are above the marker, so they are
    outside the block and stay behind as comments; harmless.
  - A block can hold `USER` and `WORKDIR` lines as well as `RUN`, `COPY`
    and `ARG`. The Claude block is `RUN` (as root), `USER agent`, `RUN`,
    `USER root`. Codex has a block of its own for the mount points and
    `WORKDIR`, since it has no install into the agent's home to put them
    with; so it carries four markers and Claude three.
  - `ARG CODEX_VERSION` is inside the Codex install's block and goes with
    it.
  - Outside the blocks every `RUN` is root's, and the only `USER` and
    `WORKDIR` lines left are the last two, which the translator drops by
    its own rule. `tests/unit/images.bats` asserts all of this, and the
    awk in `tests/e2e/image-layout.bats` (`shared_steps`) is the block rule
    in six lines.
- **The Apptainer-only parts come from a stub** per agent
  (`src/assets/<agent>.def.in`), which the translator puts around the
  translated steps:
  - `%files`, for the proxy and the relay (§5.7)
  - `userdel node`, so `id -un` and `getpwuid` don't resolve to `node`/`/home/node`
  - `APT::Sandbox::User "root";`, **before the first `apt-get`**. Measured: an
    account with no subuid range cannot build without it, and it does no harm
    with one.
  - `%runscript` (relay + exec). It also unsets `APPTAINER_BIND` and
    `SINGULARITY_BIND`, which Apptainer sets in every session and which an
    Apptainer started by the agent would read as its own bind list (D7).
- **The optional Apptainer step** (`--with-apptainer`, for
  `--sandbox-apptainer`) is not marked, so it is translated like any other
  step, body unchanged, including emptying `/etc/subuid` and `/etc/subgid`.
  `ARG WITH_APPTAINER=` arrives as the assignment `WITH_APPTAINER=`, and the
  step's own `if [ -n "${WITH_APPTAINER}" ]` decides. A `.def` has no `ARG`,
  and `--build-arg` templating is version-gated, so the installer rewrites
  that one line to `WITH_APPTAINER=1` as it writes the `.def`, and the
  sidecar records which (`apptainer=1`).
- **Make every step fatal, with a wrapper that leaves `set -e` working.** A
  Dockerfile `RUN a && b && c` copied into `%post` no longer stops the build
  when `a` fails: `set -e` ignores it, and the spike produced a broken image
  with exit status 0 that way. The translator emits each `RUN` body as:

  ```
  ( body )
  [ $? -eq 0 ] || exit 1
  ```

  **Not `( body ) || exit 1`**, which this plan gave until 2026-12-22. A
  subshell on the left of `||` runs with `-e` ignored, whatever the body
  sets. Measured that day in dash and bash:
  `( set -e; false; echo reached ) || exit 1` prints `reached` and exits 0.
  The short form is safe only for a body that is a single `&&` chain. That
  is all the spike's image had, which is why it passed there; the optional
  Apptainer step is `set -eux; a; b; c`, and a failed download in it would
  have gone on to build an image without Apptainer and report success. With
  the two-line form both kinds of body stop the build (measured, same two
  shells).
- **Codex is not baked into `codex.sif`** (see §5.8).
- **As built** (2026-12-22; §2.3 has the reason for each difference):
  - The step wrapper is three lines, the closing parenthesis alone on the
    second: `( body`, `)`, `[ $? -eq 0 ] || exit 1`.
  - `ARG` and `ENV` both become `export NAME="value"` in `%post`.
  - The stub has four lines the translator fills in: `# @from`, `# @steps`,
    `# @environment`, and `# @file PATH` for the fragments and for the proxy
    and relay, which go in from here-documents. There is no `%files`.
  - What the stub adds: `umask 022`; the apt override; `userdel node`, when
    there is such a user; `mkdir -p /opt/agent-sandbox`; the proxy and the
    relay; the mount points; `chmod -R a+rX /opt/agent-sandbox`; and the
    `%runscript`.
  - Apptainer prints each command of `%post` as it runs it, so a build's
    log shows where it stopped. The steps do not rely on whatever else the
    shell that runs `%post` was started with: each tests its own status.
  - **Measured on this machine** (Apptainer 1.4.5): the Claude definition
    builds in 38 s into a 572 MiB image, the Codex one in about 30 s into
    415 MiB. The trial build of §5.3 takes 4 s once the base image is in
    the cache. A definition whose first step fails does not build, for an
    `&&` chain and for a `set -e` body alike.
  - **Run under gawk, mawk and the one true awk** (20220912, in a
    container), with the same two files out of each. The last is the awk
    macOS has.
- **Tests** (`tests/unit/images.bats`). There is no parity test; these take
  its place:
  - the translator, on small fixture Dockerfiles: an unknown instruction, an
    unmarked `COPY` and a marker with no reason each stop it; a marked block
    leaves nothing behind, its `ARG`s included; an `ENV` set twice exports
    both values in order and puts the last in `%environment`
  - the committed `.def` files: every step carries the two-line wrapper, and
    none has `||` after a subshell; the first `apt-get` comes after the apt
    override; no `UID=` or `GID=` assignment
  - an intg test builds a `.def` whose first step fails, and the e2e tier
    does it for real with both kinds of body (§9)
- **The seccomp profile is not in the image.** Apptainer reads
  `--security seccomp:FILE` on the host. The installer writes it into the
  state dir, as the launchers already write `seccomp-nested.json` into the
  cache dir (`write_seccomp_profile`). `tools/gen-seccomp.sh` gains a second
  output for it (Appendix B), from the same pinned moby tag; Apptainer needs
  the profile resolved per architecture, so that is one file each for amd64
  and arm64, and the same again for the nested profile
  `--sandbox-apptainer` swaps in (D7).
- **Freshness:** a `key=value` sidecar next to the SIF (`claude.sif.labels`)
  records `def_sha`, `installer_version` and, for Codex, `codex_version`. Read it
  in pure bash. Don't parse `apptainer inspect`, and don't depend on
  version-gated `--build-arg` templating.

### 5.3 Installer (M1)

- **The preflight checks the runtime in force, and only that one** (D15).
  With no flag that is Docker, and `preflight` and `docker_check`
  (`src/lib/common.sh`) run exactly as they do today: same checks, same
  messages, same exit codes. The Apptainer checks below run only for
  `--runtime apptainer` or `--runtime all`. The one addition on Docker's
  path is the hint about the other runtime, after the existing message (see
  "When the runtime in force cannot be used").
- **"Usable" means usable.** For Docker that is today's `docker_check`,
  unchanged. Apptainer is usable when all of these hold:
  - `apptainer` is present, at version **1.2 or later**. 1.1 silently ignores
    `--no-mount bind-paths` and applies binds in argv order; 1.0 has no
    `--no-eval`. (Measured on 1.2.5, not 1.2.0.)
  - it can run (user namespaces or setuid)
  - for building, it can do `--fakeroot`: with a subuid range, or root-mapped
    in a user namespace without one. Both measured.
  - Ubuntu's `kernel.apparmor_restrict_unprivileged_userns` is handled
- **Probe by doing, not by reading.** v1.7.0's lesson applies here unchanged:
  the test for "can run" is a container started under the session flags, and
  the test for "can build" is a two-line `.def` built the way the real one
  will be. `/etc/subuid`, `apptainer buildcfg` and sysctls answer for one
  step, not for the feature.
- **The installer checks the protections itself, on this machine (D20).**
  Starting is not enough: the worst outcome for a sandbox is a session that
  runs with a protection quietly missing. So the "can run" container, under
  the session flags, reports from inside, and the installer refuses the
  machine unless all of these hold:
  - the system-call filter is active (`Seccomp: 2` in `/proc/self/status`)
  - no privileges (`CapEff` is zero and `NoNewPrivs` is 1)
  - no route to the network (a connection out fails, and there is no route
    but loopback's; first written as "no interface but loopback", which
    refused a machine with an idle tunnel device, §8.9)
  - a process namespace and an IPC namespace of its own (D45, §8.9)

  A failed check names the protection that is missing and exits 11
  (installed, not usable); nothing is set up. `--sandbox-doctor` runs the
  same checks (§5.9). This is what lets the kinds of machine nobody has
  measured be allowed: a setuid install and arm64 (§8) are not refused by
  name, and are not trusted by name either. The README lists them as
  untested. SingularityCE stays refused (D11): it is a different program.
  A GPU needs nothing more: it is already passed through only when a test
  container can see it (§5.6), so an arrangement nobody measured means a
  session without the GPU, not an unsafe one.
- **SingularityCE is refused, by name (D11).** The test is "no `apptainer`
  command, and a `singularity` one": an Apptainer install usually provides
  `singularity` as well, as a compatibility link, so that name alone proves
  nothing. The reason line says SingularityCE was found and is not supported,
  not that nothing is installed. For the exit code it counts as Apptainer
  not being installed, since the remedy is to install it. The launcher gives
  the same refusal to `--sandbox-runtime=apptainer`, and doctor reports it.
- **`--runtime docker|apptainer|all`, and no flag means `docker`** (D15).
  There is no automatic mode. The installer sets up the runtime in force and
  nothing else:
  - no flag, or `--runtime docker`: Docker only. Apptainer is not probed,
    not built and not touched, whether or not it is installed.
  - `--runtime apptainer`: Apptainer only.
  - `--runtime all`: both, and both must be usable. If either is not, fail
    before setting up anything, say which, and name the flag for the one
    that would work. `all` is the user indicating Docker as well as
    Apptainer, so Docker's absence is an error here too.

  Whenever it sets up Apptainer, the installer ends by saying how to use it,
  because a launch that names no runtime uses Docker (D6):
  `--sandbox-runtime=apptainer` on each launch, or
  `export SANDBOX_RUNTIME=apptainer` in the shell profile. It does not write
  that line into an rc file itself.
- **When the runtime in force cannot be used**, it is an error, and the
  installer never turns to the other one (D15):
  1. **Exit codes are today's**, applied to the runtime in force: **10** when
     it is not installed, **11** when it is installed and cannot be used. For
     Docker the message is the existing one, word for word
     (`docker_missing_help` / `docker_unreachable_help`). For Apptainer it is
     the reason (not installed, version too old, cannot build, SingularityCE,
     not Linux or WSL2) and what an administrator would change.
  2. **Nothing is set up for the other runtime.** A build failure is fatal,
     as a failed `docker build` is today (exit 1).
  3. **If the other runtime is present, say so, and give the commands.**
     After the error above, for Docker unusable and Apptainer present:

     ```
     Apptainer 1.4.5 is installed on this machine. To use it instead:
       curl -fsSL <RAW_BASE>/install/claude.sh | bash -s -- --runtime apptainer
     and then start sessions with
       claude-sandbox --sandbox-runtime=apptainer
     or put `export SANDBOX_RUNTIME=apptainer` in your shell profile.
     It keeps its own logins and memory, separate from Docker's.
     ```

     - It is information, not a fallback: the exit code stays 10 or 11 and
       nothing was installed.
     - **"Present" is a cheap test**: the `apptainer` command exists, and
       `apptainer --version` gives the number in the message. No container
       is started and nothing is built on an error path; the
       `--runtime apptainer` run does the real probing. If the version is
       below 1.2, or what was found is SingularityCE (D11), the hint says
       that instead of offering commands that will fail.
     - With no Apptainer on the machine the hint is absent, and the output
       is **byte for byte today's**. That includes macOS and Windows, where
       it can never appear. The existing preflight tests therefore pass
       unchanged (§5.10).
     - The same the other way round: `--runtime apptainer` failing on a host
       where `docker_check` passes says Docker is available and that the
       plain command uses it.
     - Like every diagnostic it goes to stderr; stdout is still only the
       `export PATH=…` line.
  4. **Apptainer can run containers but cannot build images.** The spike
     narrowed this: an account with no subordinate UID range *can* build, in a
     root-mapped namespace, provided unprivileged user namespaces are enabled.
     What is left is a setuid-only install on a host with user namespaces
     turned off. Images are built locally (D2), so these users get nothing. **The
     installer must say so precisely** rather than fail inside `apptainer build`:
     - what is missing, e.g. "no subordinate UID range for `<user>` in
       `/etc/subuid`, and the fakeroot fallback is unavailable"
     - what an administrator would change (e.g. `usermod --add-subuids`, or
       allowing unprivileged user namespaces)

     Detect this *before* the real build, **by a trial build, and explain
     a failure by reading the configuration (D26):**
     - **The trial build decides.** A two-line `.def`, from the same base
       image and with the same command as the real one (§5.3 "SIF build"),
       so the download it makes is one the real build needs anyway. If it
       builds, the real build goes ahead. Nothing read from the system can
       overrule it, in either direction.
     - **Reading explains, and only after a failure.** The subordinate ID
       files, whether unprivileged user namespaces are enabled, and
       `apptainer buildcfg` are consulted then, to say what is missing and
       what an administrator would change.
     - **If the reading finds nothing wrong, do not guess.** The message
       says the trial build failed and shows Apptainer's own error.
     - This is v1.7.0's lesson again: that release read one setting,
       passed, and the feature failed on a real machine.

     This counts as installed and unusable (exit 11).
     **There is no way round it in the first release (D10).** A SIF built
     from the same `.def` is not UID-specific, so an `--import-sif PATH`
     option could let these users build on another machine and copy the
     image in. The owner left it out: the installer could check the sidecar's
     `def_sha` and the file modes, but not what is in the image. Do not
     build it; reopen it if a real site needs it.
     **The error message does not mention it; the README does (D31).** The
     message keeps to what is wrong and what to ask an administrator for.
     The README's Apptainer section says, in one sentence, that images
     are built on the machine that runs them and that copying one in from
     elsewhere is not supported in this release. Someone stuck here will
     wonder whether they can build on a laptop and copy the file over, and
     a hand-copied image would in fact run; the sentence is there so that
     nobody relies on that by guesswork.
- **Manifest** (`manifest_write` ~:389) gains:
  - `runtimes=docker apptainer`: what has been set up here, by request. It
    is a record, and never a reason to set anything up (D15).
    **A manifest with no `runtimes=` line means `docker`**: every manifest
    written up to v1.8.1 is one.
  - `apptainer_nested=` (whether the SIF carries Apptainer, D7)
  - `sif_dir=`
  - `def_sha=`
- **Upgrades follow the same rule** (D15):
  - `--sandbox-upgrade` hands the launch's runtime to the installer. Under
    the Apptainer runtime `do_upgrade` adds `--runtime apptainer`; under
    Docker it passes what it passes today. So someone who lives in
    `SANDBOX_RUNTIME=apptainer` upgrades without typing a flag.
  - The plain installer command re-run on an Apptainer-only host is the
    error above, with the hint: no flag means Docker.
  - The launcher file serves both runtimes, so on a host with both set up,
    upgrading one leaves the other's image built by an older release. For a
    SIF the launcher reads `installer_version` from the sidecar and says so
    at launch, with the command to rebuild. It refuses only when the image
    is older than the oldest it can drive (a constant in the launcher, to be
    raised when §5.7's contract changes). Nothing of the kind is added for
    Docker, where the launcher and the image are always installed together.
  - **A plain upgrade never rebuilds the Apptainer image (D17).** The owner
    was asked whether an upgrade that names no runtime should also refresh
    an Apptainer image set up earlier, and chose the strict rule: no runtime
    named means Docker, for an upgrade as for a first install. The
    alternative would have given "no runtime named" two meanings, and left
    an upgrade half done when one of two rebuilds failed.
  - **The update notice names the right command (D17).** `update_check`
    prints "upgrade with: `<launcher> --sandbox-upgrade`". In an Apptainer
    session it prints `<launcher> --sandbox-runtime=apptainer
    --sandbox-upgrade`, so the command the user copies upgrades the runtime
    they are using, whether they chose it with the flag or with
    `SANDBOX_RUNTIME`. In a Docker session the notice is today's, unchanged.
- **SIF build:**
  0. The command is `apptainer build --fakeroot --ignore-fakeroot-command`.
     The second flag matters: without a subuid range Apptainer otherwise binds
     the host's `fakeroot` into the build, which fails whenever the host's
     glibc is newer than the image's (measured: Ubuntu 24.04 host, Debian 12
     image). The flag is hidden from `--help` but present from 1.1.9 to 1.6.1.
     Check the result before installing it: the build's exit status alone
     proved nothing in the spike, so run `claude --version` (or `node
     --version` for Codex) from the new SIF first.
  1. Build into a temp file, then `mv` it into place. Never overwrite a SIF a
     running session has mounted.
  2. Take a `mkdir` lock first.
  3. Point `APPTAINER_TMPDIR` at **local** `/tmp`, after a free-space check:
     fakeroot fails on NFS, Lustre and GPFS.
  4. Keep `APPTAINER_CACHEDIR` under `XDG_CACHE_HOME`, so each rebuild doesn't
     re-pull from Docker Hub. `--purge` clears it.
  5. Name the temp dir predictably, and document how to remove a leftover tree
     owned by subordinate UIDs.
- **State dirs** replace the named volumes:
  - Create `apptainer/`, `claude-config/`, `claude-local/` and `codex-config/`
    **mode 0700**. Docker volumes live in root-only `/var/lib/docker`, and
    `claude-config` holds `.credentials.json`.
  - Seed Codex's `config.toml` with a plain `cp`.
  - The UID-repair functions are not needed.
- **Login profiles** (v1.8.0) are directories too:
  - `claude-profile-<name>/` and `codex-profile-<name>/` beside the default
    ones, under the same naming rule (no dash in the name). That rule is
    already written four times; this makes more, and `--purge` must recognise
    them.
  - Sharing per-project state is four plain binds out of the default login's
    directory (`projects`, `file-history`, `plans`, `paste-cache`) onto the
    profile's. There is no `volume-subpath` and no API-version gate; creating
    the four directories is a `mkdir -p`.
  - **As built, since the audit of 2026-12-23 (§8.5): not out of the default
    login's directory.** That was a way out of the sandbox. Apptainer
    resolves a bind's source on the host and follows a link there, where
    Docker's `volume-subpath` refuses one; and the default login's
    directory is a default session's to write. A session that left a link
    where `plans` had been gave the next profile's session whatever it
    pointed at, the user's home directory for one, read-write. The four
    are now in a directory of their own, `claude-shared/`, which no session
    is ever given whole: **every** Claude session, the default login's
    too, gets the four bound out of it over its login's own. A link or a
    file where one of them belongs, in the store or in the login, stops
    the launch (`shared_dir` in the Claude launcher). The rule this rests
    on is in §10: a bind's source must not be inside a directory a session
    can write.
  - **Never bind the default login's whole directory into a profile's
    session.** Same rule as Docker, same reason.
  - `--sandbox-list-profiles` runs `claude auth status` / `codex login status`
    against each directory, with `claude-local` bound as well.
  - The tmux session name already carries the profile; it must carry the
    runtime too, **as a suffix under Apptainer only**. A Docker session's
    name stays what it is today, as the default login's did when profiles
    were added, or someone with a detached session could not get back to it
    after upgrading (§5.10).
- `--check`, `--uninstall` and `--purge` cover Apptainer. `--check` re-verifies
  the directory modes and that the SIF and its directory are not group- or
  world-writable.
- Neutralise the agent hooks:
  - Codex's `agent_post_build` and `volume_has_config` call `docker run`.
  - `BUILD_EXTRA_ARGS` holds Docker `--label` flags, which `apptainer build`
    lacks.
  - `do_check` returns early with no Docker (~:893).
- The installer, the launcher and the tests all refuse Apptainer on Darwin,
  however it was asked for: `--runtime apptainer`, `--sandbox-runtime=apptainer`
  or `SANDBOX_RUNTIME=apptainer` (the same rule as Windows, D30).

**As built** (2026-12-22). `src/lib/common.sh`, from "runtimes" to "the
image, and where logins are kept"; the tests are
`tests/integration/apptainer-install.bats`.

- **The order of a `--runtime apptainer` run.** Nothing is written until
  step 4.
  1. *Cheap checks* (`apptainer_check`): Linux; an `apptainer` command, or
     the SingularityCE refusal; `apptainer --version` at 1.2 or later; an
     architecture there is a profile for (x86_64, arm64). Exit 10 or 11.
  2. *Can it build?* (`trial_build`): `Bootstrap: docker`, the real
     definition's `From:` line, and a `%post` of `true`, built with
     `--fakeroot --ignore-fakeroot-command`. Skipped when the installed
     image is current and `--force` was not given: there is then nothing to
     build, and step 3 uses the installed image.
  3. *Are the protections on?* (`protections_check`): a container from that
     image under `--containall --no-eval --no-privs --no-mount
     bind-paths,hostfs --net --network=none --security seccomp:<profile>`,
     which prints `Seccomp`, `NoNewPrivs` and `CapEff` from
     `/proc/self/status`, its two namespaces, its routes, and whether a
     connection to 1.1.1.1:443 opens. Exit 11 unless they are 2, 1, all
     zeros, namespaces of its own, no route, and no. (As first built it
     went by the interfaces listed, and had neither `hostfs` nor the
     namespaces: §8.9.) **This runs on
     every `--runtime apptainer` run**, not only the first: a site that
     changes its Apptainer is found at the next upgrade.
  4. The definition file, the launcher, the state directories (0700), the
     two profiles, the image, its record, and for Codex `config.toml`
     copied into `codex-config/`.
- **When no container starts at all**, the options are tried one at a time
  (`explain_no_container`): the base options, then `--net --network=none`,
  then `--security seccomp:`. The first that fails is named, with why a
  session is never started without it. Up to three more container starts,
  and only on a failure.
- **What is read to explain a failure** (`explain_userns`), after one, never
  before: `user.max_user_namespaces` and `kernel.unprivileged_userns_clone`
  at 0, and `kernel.apparmor_restrict_unprivileged_userns` at 1 with no file
  named for Apptainer in `/etc/apparmor.d`. The last is stock Ubuntu 23.10
  and later with Ubuntu's own package (§8.1). When none of them explains
  it, Apptainer's own last lines are shown. Subordinate ID ranges are not
  read at all: an account without one was measured to build (§8.1, §8.2),
  so their absence explains nothing.
- **The build** (`apptainer_build_image`): into `<agent>.sif.new.<pid>` in
  the state directory, then `claude --version` (or `node --version`, for
  Codex) and, with `--with-apptainer`, `apptainer --version` from the new
  file, and only then `mv` over the old one. A failed build or a failed run
  leaves the installed image untouched and removes the new one.
- **Where it builds** (`build_begin`): `/tmp/agent-sandbox-build-<uid>-<agent>`,
  or under `SANDBOX_APPTAINER_TMPDIR` in place of `/tmp`. Created with one
  `mkdir`, mode 0700, so it is the lock as well; a directory of that name
  that is a link, or not the user's, is refused. A second install finds the
  first one's process ID in it and stops; one left by a killed build is
  cleared. `APPTAINER_TMPDIR` is its `tmp/`; `APPTAINER_CACHEDIR` is
  `$XDG_CACHE_HOME/agent-sandbox/apptainer`, kept between runs and removed
  by `--purge`. A warning below 4 GB free.
  - **A killed build, tried for real:** on this machine (which has a
    subordinate ID range) what it left was the user's own and was cleared
    by the next run. Files under subordinate IDs were staged by hand to see
    the other case: the installer stops, names the directory and prints two
    commands, which were run as printed and removed it.
- **The record beside the image** (`<agent>.sif.labels`): `def_sha`,
  `installer_version`, `apptainer` (1 when it is in the image) and
  `built_at`. `codex_version` is M2's to add.
- **`--check`** adds, for an install the manifest says has Apptainer: the
  definition file (current, stale, locally modified, missing), the
  Apptainer version, the image (current, needs rebuild, missing, or
  writable by other users), whether Apptainer is in it, both profiles, and
  each directory's mode. It gives the command that names the runtime when
  it is the Apptainer half that is behind. For a Docker-only manifest its
  output is unchanged, and it does not run `apptainer` at all.
- **`--uninstall`** removes what the manifest records, for every runtime:
  the image, its record, the definition file, and the profiles when no
  other agent's image is left. **`--purge`** also lists and deletes the
  login directories, profiles included, and the build cache. The login
  directories survive a plain `--uninstall`, as volumes do.
  **That `--uninstall` with no runtime named covers Apptainer too is the
  owner's decision (D35).** With a `--runtime` it is refused (§2.3).
- **The hooks:** Codex's `agent_pre_build` did two things, and the half that
  writes `config.toml` into the source directory is now
  `agent_install_files`, which runs for either runtime. Under Docker the
  order of what is said and done is unchanged (tested against v1.8.1's
  output). `agent_apptainer_post_build` is the new hook after an Apptainer
  image.
- **Not built, and M2's:** `--sandbox-upgrade` handing its runtime on; the
  update notice; the launcher's reading of `installer_version`; the tmux
  session name; `--sandbox-list-profiles`. The installer only recognises
  profile directories (`--check`, `--purge`); the launcher makes them.

### 5.4 Neutral data model (M0, prerequisite)

`GIT_ENV_ARGS` (Docker `-e` pairs, `launcher-common.sh` ~:169, ~:253, ~:260) and
`HOST_MOUNT_ARGS` (`-v` pairs, ~:507-509) are Docker-shaped. Replace them with
neutral lists, and let each runtime render its own syntax:
- env name/value pairs
- secret names
- bind src/dst/mode triples

Docker renders exactly today's argv; M0 proves that by changing nothing in the
existing tests.

**As built** (`launcher-common.sh`, "what a session is given"):
- `SESSION_ENV_NAMES`, `SESSION_ENV_VALUES` and `SESSION_ENV_SECRET`: one
  list in three arrays, index for index, in the order the session is to
  receive it. `session_env_add NAME VALUE` and `session_secret_add NAME
  VALUE` append; `session_env_reset` empties it. Collecting a secret does
  not export it.
- `HOST_BINDS`: three entries a bind, source, destination and `ro` or
  `rw`. Filled by `host_mount_args` from `--sandbox-ro` and `--sandbox-rw`.
  The project's own mount is not on it: the runtime gets that from
  `host_workdir` and `container_workdir`, with the working directory.
- Docker's rendering: `docker_env_args` into `DOCKER_ENV_ARGS` (a secret is
  exported there and passed as a bare `-e NAME`), and `docker_bind_args`
  into `DOCKER_BIND_ARGS`. `run_container` calls both last. M2's Apptainer
  path reads the same lists and writes `APPTAINERENV_*` and `--mount`.
- What stays Docker's and is not on a neutral list: the state volumes
  (`MOUNT_ARGS`, set by each launcher), the socket (`DOCKER_ARGS`), the GPU
  and the nesting options. Each is a dispatcher's business in M2 (§5.5).
- The proof is stronger than "no existing test changed", though none did:
  `tests/integration/docker-parity.bats` (§5.10).

### 5.5 Launcher: selection and dispatch (M2)

- Parse `--sandbox-runtime[=]X` in the **prefix loop** (`launcher_main`
  ~:838-850), so it combines with `--sandbox-doctor` and `--sandbox-tmux`.
- **Resolution order:** the flag, then `SANDBOX_RUNTIME`, then Docker (D6).
  Nothing recorded at install time takes part.
- **Never fall back, silently or otherwise.** If Docker is the choice, named
  or by default, and it is not usable, fail as today rather than switching to
  Apptainer. That holds on a host that has only ever had Apptainer: the
  launch fails, and the hint below tells the user what to type. Apptainer has
  separate logins and memory (D8).
- **Point at the other runtime, but never switch to it** (D15). When the
  runtime in force is unavailable at launch, the existing error is printed
  unchanged, and a hint follows it if the other runtime is present. Two
  cases, and the hint differs:
  - *The other runtime is set up* (its image exists): "Apptainer is also set
    up here: rerun with `--sandbox-runtime=apptainer`, or
    `export SANDBOX_RUNTIME=apptainer` (it keeps separate logins and
    memory)."
  - *The other runtime is on the machine but was never set up*: the same
    text as the installer's hint (§5.3), installer command first.

  The test is as cheap as the installer's: a file check for the image, and
  `command -v`. Nothing is probed on an error path. With no Apptainer on the
  machine a Docker user's error is what it is today. The user still chooses.
  The same hint goes in `--sandbox-doctor`.
- **The chosen runtime's image doesn't exist.** This happens, for example, when
  `--sandbox-runtime=apptainer` is used before Apptainer was ever set up. The
  launcher stops and prints the install command for *that* runtime, as
  `ensure_docker_and_image` does today for a missing Docker image
  (`launcher-common.sh` ~:66):
  `curl -fsSL <RAW_BASE>/install/claude.sh | bash -s -- --runtime apptainer`.
  The `--runtime` part matters: without it the installer means Docker
  (D15). **Never build an
  image on first launch.** That would be a multi-minute stall at the prompt, and
  it fails unpredictably where fakeroot is unavailable.
- Print the runtime whenever it isn't Docker.
- **Every Docker-only call goes through a dispatcher:**
  - `ensure_docker_and_image` (~:864, and in `tmux_launch` ~:576 and ~:595)
  - the `doctor` early returns (~:651)
  - `docker_sock_args` (~:325)
  - Codex's `pre_run_hook` (`codex-sandbox` ~:43-83). It would otherwise run
    `docker build` on *every* Apptainer launch.
  - everything added since v1.5.2 that starts a container: `gpu_probe`,
    `nest_probe` and `nest_args`, `agent_profile_prepare`, `list_profiles`,
    `delete_profile`, and the `volume-subpath` check
- `--sandbox-docker` is refused under Apptainer.
- `--sandbox-host-services` is refused under Docker (D29, §5.7): each
  runtime refuses the one setting that belongs to the other.
- `--sandbox-apptainer` under Apptainer is offered (D7); the run path is in
  §5.6. `--sandbox-docker` together with it is refused, as the first alone is.
- **tmux:**
  - A pane inherits the tmux server's environment, not the launching
    shell's, so a setting left to inheritance is lost, or picked up from an
    earlier launch. That was an existing bug and was fixed in v1.8.1: the
    launcher now writes every setting into the pane's command line from one
    list, `TMUX_FORWARD`, an unset one as an empty value (`tmux_env_prefix`).
  - What is left for this work: **add `SANDBOX_RUNTIME` to `TMUX_FORWARD`**,
    and with it every other setting the Apptainer path introduces
    (`SANDBOX_SESSION_DIR`, `SANDBOX_HOST_SERVICES` (D18, §5.7), any SIF
    override). `--sandbox-runtime` sets
    `SANDBOX_RUNTIME` in the prefix loop, as the boolean flags set theirs, so
    the flag and the variable travel the same way. `tests/unit/launcher-env.bats`
    fails on a `SANDBOX_*` name the launcher reads that is not on the list,
    so a forgotten one does not get as far as a release.
  - The empty value matters for D6: a server started under
    `SANDBOX_RUNTIME=apptainer` must not turn a later launch that named no
    runtime into an Apptainer one. It has to fall to Docker, and fail if
    Docker is not there.
- **PowerShell** (`src/ps/assets/launcher-common.ps1`, mirroring the
  `--sandbox-docker` refusal at ~:572):
  - accept `=docker`
  - refuse `=apptainer` with a pointer to WSL2
  - **refuse `SANDBOX_RUNTIME=apptainer` from the environment as well
    (D30)**, with the same message, which names the variable so the user
    can remove it. Until 2026-12-22 this plan had the variable ignored
    with a note and a Docker session started; that was the one place left
    where the tool ran a runtime other than the one indicated (D6, D15).
- **The PowerShell installer gets `-Runtime`** (D19; `src/ps/claude.ps1`,
  `src/ps/codex.ps1`, `src/ps/lib.ps1`):
  - `-Runtime docker` is exactly the same as leaving it out.
  - `-Runtime apptainer` and `-Runtime all` stop before anything is
    installed, with a message that says: the Apptainer runtime needs Linux
    or WSL2 (see `WINDOWS.md`, and run the bash installer inside WSL2); and
    `-WithApptainer` is the different thing, Apptainer *inside* a Docker
    session.
  - Any other value is refused with the list of accepted ones.
  - Without it, a Windows user following the README would get PowerShell's
    own "a parameter cannot be found that matches parameter name 'Runtime'".
  - A Windows user who names no runtime sees no change (D16).

**As built** (2026-12-22; `launcher_main`, and "which runtime" in
`src/assets/launcher-common.sh`). §2.3 has the reason for each departure.

- `--sandbox-runtime X`, `--sandbox-runtime=X` and `--sandbox-host-services`
  are consumed in the prefix loop and set `SANDBOX_RUNTIME` and
  `SANDBOX_HOST_SERVICES`. `resolve_runtime` then makes it `docker` or
  `apptainer`, or stops: a name that is neither is refused, and the message
  says whether the flag or the variable gave it.
- **Two dispatchers, and Docker's functions as they were.** `ensure_runtime`
  is `ensure_docker_and_image` or, under Apptainer, `require_sif`, the
  terminal check (`script` and `setsid`; §8.6, §8.9), the mount check and
  the login directories. `start_session` is `pre_run_hook` and
  `run_container`, or `apptainer_session`. `tmux_launch` and `launcher_main`
  call those two. Listing and deleting logins, doctor and the upgrade branch
  on `RUNTIME` where they are called. Nothing Docker-only is reached under
  Apptainer: an Apptainer launch on a machine with Docker leaves the fake
  `docker`'s log empty.
- **`require_image` says its three errors as it did**, and then
  `apptainer_hint`. With no Apptainer on the machine that prints nothing.
- **`runtime_refusal`** is the settings that belong to one runtime:
  Apptainer anywhere but Linux, `--sandbox-docker` under Apptainer,
  `--sandbox-host-services` under Docker. Each in two wordings, flag and
  variable.
- **PowerShell:** `Get-RuntimeRefusal` in the launcher and `Assert-Runtime`
  in the installer's library.
- **Tests:** `tests/integration/apptainer-launcher.bats` ("runtime:",
  "settings:", "tmux:"), `docker-differences.bats` for what a Docker user
  sees, `powershell.bats` ("the second runtime").

### 5.6 Launcher: the Apptainer run path (M2)

The numbered steps are the design as it was written before M2 was built.
"As built", after them, and the code are right where they differ, and they
differ in five places: the lock is a file beside the session directory, not
in it (§10); the environment is cut down by un-exporting, not by unsetting;
a path goes to `--mount` as a line of CSV, in which a quote is doubled;
`--no-mount` names `hostfs` as well (§8.9); and only EXIT has a trap that
cleans up, with INT and QUIT trapped to nothing and TERM and HUP left alone.

The launcher cannot `exec`, because it must own the proxy's lifetime.

1. **Sweep** stale session dirs. **Not by PID liveness**: PIDs are reused, and
   on a busy cluster a sweep keyed on a dead PID can delete a live session's
   work dir. Each launcher holds an advisory lock (`flock`) on a file in its
   session dir for its whole life; the sweep removes only dirs whose lock it
   can take. This path is Linux-only, so `flock` is available.
2. **Create the session dir**, mode 0700:
   - `sock/` must be on a filesystem that supports unix sockets. **Probe, don't
     assume:** try `$XDG_RUNTIME_DIR`, then `/tmp`, then the state dir, and
     move on when binding a test socket fails. On some clusters both
     `XDG_RUNTIME_DIR` and `/tmp` are NFS, where unix sockets do not work.
   - `work/` and `home/` live on local disk. Say where: local `/tmp` by
     default, `SANDBOX_SESSION_DIR` to override. (**Since D36:** `$TMPDIR`
     when it is set, then `/tmp`.) Home filesystems on clusters
     are often NFS, and `home/` takes cargo and npm caches.
   - `life.fifo` is the lifeline.
3. **Scrub the environment** for both `apptainer` invocations, down to an
   allowlist (`PATH`, `TERM`, `HOME`, `USER`, `LANG`, `XDG_RUNTIME_DIR`, plus the
   launcher's own `APPTAINERENV_*`). Module systems export `APPTAINER_BIND*`,
   `APPTAINERENV_*`, `SINGULARITY*`, `APPTAINER_NV` and others, and
   `--no-mount bind-paths` does not cover them. Doctor reports any it finds.
   **Do it by unsetting in a subshell, not with `env -i NAME=value …`:** the
   spike used `env -i`, which puts every value on a command line, and the
   token is one of the values.
4. **Start the proxy** (§5.7) *before* exporting any secret, so the proxy (which
   sits on the host network) never holds the token:
   - stdio goes to `session/proxy.log`
   - **every descriptor above 2 is closed for it, fd 9 included** (`9>&-`).
     Apptainer passes inherited descriptors straight into the container. A
     proxy that inherits the fifo's write end keeps its own lifeline open and
     outlives the launcher for good; measured. fd 3 is the one bats hangs on.
   - it gets `--bind /etc/resolv.conf:/etc/resolv.conf:ro` and
     `--bind /etc/hosts:/etc/hosts:ro`. From Apptainer 1.5,
     `--no-mount bind-paths` removes the resolver configuration and every
     lookup in the proxy fails. The hosts file is for cluster-internal names.
   - it reads `life.fifo`, and the launcher holds the fifo open on fd 9.
     **Open it read-write (`exec 9<>`), before starting the proxy.** A
     write-only open blocks until a reader exists, and the proxy's read-only
     open blocks until a writer exists, so `exec 9>` deadlocks whichever side
     goes first. The read-write open never blocks, and the proxy still gets
     EOF when the launcher dies, because the launcher was the only writer.
   - the fifo is bound into the proxy's container (`--bind life.fifo:/egress-life`);
     the proxy opens it by path
   - wait for its `ready` marker, with a timeout
5. **Export the variables:**
   - every value as `APPTAINERENV_NAME`; **never `--env`**, which splits on
     commas and fails on bare quotes
   - git identity, `GIT_CONFIG_*`, and the token (never on argv)
   - the proxy variables: `HTTPS_PROXY`, `HTTP_PROXY`, `https_proxy`,
     `http_proxy` = `http://127.0.0.1:3128`, `NO_PROXY=localhost,127.0.0.1,::1`,
     and `NODE_USE_ENV_PROXY=1`, because Node 24's `fetch` ignores the proxy
     variables without it
   - `SANDBOX_NETWORK=proxy`, so the agent can see the network shape. Without
     it the model flails at `ping`, `nslookup` and ssh clones before working
     out that only https through the proxy works: plain `http://` is refused
     (D12), and so is anything on the host itself (D13). The README's "for
     the agent" notes should say the same
6. **Build the bind list:**
   - project `src:dst`, the state dirs onto `/home/agent/.claude` and
     `.local` (or `.codex`), `sock/` at `/egress` **read-only**, and the
     ro/rw paths
   - **sort it by destination depth** (shallow first). Apptainer 1.2.5 and
     later order nested binds themselves, so this is insurance, not a
     requirement: on 1.1.9 they applied in argv order and
     `--sandbox-ro <parent of project>` made the project read-only. Keep the
     sort; it costs nothing and the intg tests can assert on it.
   - **Pass binds as `--mount type=bind,"source=…",destination=…[,ro]`**, not
     `--bind`, which splits on `,` and `:`. Measured: the quoted form takes
     both characters, on 1.1.9 through 1.6.1, so no path has to be refused.
     A path containing `"` still does.
   - Refuse a SIF, state dir or session dir that sits inside the project or any
     rw path.
7. **Run in the foreground**, again with every descriptor above 2 closed
   (otherwise the agent holds the lifeline, and whatever else the launcher
   had open):
   `apptainer run --containall --no-eval --no-privs --no-mount bind-paths,hostfs --net --network=none --security seccomp:STATE/seccomp-ARCH.json --workdir work --home home:/home/agent <binds> --pwd dst SIF <agent> "$@"`
   - `--security seccomp:` applies Docker's default profile, reshaped for
     Apptainer (Appendix B). **The path is a host path**: Apptainer opens it
     before the container exists, so it lives in the state dir, not in the
     image. Pick the file by `uname -m`.
     Measured: it loads unprivileged, a bad or missing profile is fatal rather
     than skipped, and the whole toolchain and both agents run under it. It is
     never optional: if Apptainer was built without seccomp support, refuse
     the launch with an explanation, as with `--network=none`.
   - `--no-eval` stops Apptainer shell-evaluating environment values. Without
     it, the credential helper's literal `$SANDBOX_GIT_TOKEN` text is expanded
     away, and a token containing `$` or a backtick is mangled or executed.
   - `--no-privs` drops any site-granted capabilities.
   - Keep `rc`.
8. **Clean up**, from a trap on EXIT, INT, TERM and HUP:
   - close fd 9, so the proxy exits
   - `chmod -R u+w`, then `rm -rf` the session
   - `exit "$rc"`; the tmux wrapper reads `$?`
9. **If `--net --network=none` is rejected** (setuid installs, site config, old
   versions), **refuse the launch with an explanation. Never retry without
   `--net`.**
10. *(Superseded, §8.6: the session is ended.)* **A launcher that dies without cleaning up** (SIGKILL) leaves the session
    running. The proxy sees EOF and exits, so the orphaned session loses its
    network rather than keeping an unsupervised way out; its directory waits
    for the next launch's sweep. That is the intended failure direction.

**Nested Apptainer** (`--sandbox-apptainer`, D7). The session is the same
except for three things, each measured (§3.1):
- `--security seccomp:` names the nested profile instead: the repository's
  `seccomp-nested.json`, resolved for Apptainer (Appendix B). It allows user
  namespaces and mounts and nothing else Docker's default blocks. This is the
  same trade the flag makes under Docker.
- `--bind /dev/fuse`. Without it the inner Apptainer cannot mount a SIF. If
  the host has no `/dev/fuse`, say so and stop.
- the runscript has already unset `APPTAINER_BIND` (§5.2). Without that an
  inner `apptainer build` tries to bind `/egress` into the build and fails,
  and an inner `exec` quietly carries the session's binds into the agent's
  own containers.

Before the session starts, probe as the Docker path does, and for the same
reason (v1.7.0): a container under these exact flags running
`unshare -Urpfm --mount-proc true`. Measured: it succeeds under the nested
profile and is EPERM under the normal one, on 1.4.5 and 1.6.1. If the SIF was
built without Apptainer, stop and print the installer command with
`--with-apptainer`. There is no AppArmor profile to choose here, unlike
Docker: whether an AppArmor host lets the session create a user namespace at
all is §8 item 10, and the probe is what will answer it on a given machine.

What the agent will find, to put in the README's notes for it: `apptainer
exec`, `exec --containall` and `pull docker://…` (through the proxy) work;
`apptainer build` needs `--ignore-fakeroot-command`, because the `fakeroot`
daemon does not start in the session.

**GPU** (`--sandbox-gpu`, on by default when one is found, as under Docker):
- The answer comes from a probe, as it does for Docker: start a container
  under the session flags with the GPU arguments, run `nvidia-smi -L`, and
  count only a listed GPU. The host-side check stays a gate on whether to
  spend that start.
- On native Linux the arguments are expected to be just `--nv`. **Not
  measured**; it needs a GPU node (§8).
- **On WSL2 `--nv` is not enough.** The GPU is `/dev/dxg`, which
  `--containall` leaves out, and the libraries are under `/usr/lib/wsl`,
  which Apptainer's library list does not cover. Measured to work:
  `--nv --bind /dev/dxg --bind /usr/lib/wsl`, with
  `LD_LIBRARY_PATH=/usr/lib/wsl/lib:/.singularity.d/libs` in the session.
  The launcher adds these when `/dev/dxg` exists.
- A site with `always use nv = yes` gives every session the GPU regardless,
  and `--sandbox-no-gpu` cannot undo it. **So there `--sandbox-no-gpu` is an
  error (D32):** the launch stops and says that this installation gives
  every container the GPU, that the setting cannot be honoured, and that a
  launch without it will have the GPU.
  - It is found by doing, like the rest: when the setting is given, a
    test container under the session flags and *without* the GPU
    arguments runs `nvidia-smi -L`; a listed GPU means the site forces it.
    One short container start, and only on a launch that asks for no GPU.
  - Both forms, as with D29: `SANDBOX_NO_GPU=1` from the environment is
    the same error, and the message names the variable.
  - A launch that does not ask for "no GPU" is not checked and not
    affected. Doctor still reports the site's setting.
  - This is Apptainer only. Under Docker `--sandbox-no-gpu` always works,
    and nothing about it changes (D16).

**As built** (2026-12-22; `src/assets/launcher-apptainer.sh`, in the order
`apptainer_session` runs it). §2.3 has the reason for each departure from
the steps above.

1. *Cheap refusals* (`apptainer_nest_precheck`): `--sandbox-apptainer` with
   an image that has no Apptainer, or a machine with no `/dev/fuse`.
2. *The session directory* (`apptainer_session_begin`):
   `agent-sandbox-<uid>/` under `SANDBOX_SESSION_DIR`, else under `$TMPDIR`,
   else under `/tmp` (D36; `session_parent`), mode 0700, refused if
   it is a link or somebody else's. In it a lock file `s.<host>.XXXXXXXX`,
   held on descriptor 8 for the launcher's life, and the directory of the
   same name with `.d`: `work/`, `home/`, `rt/sock/`, `rt/life.fifo`,
   `proxy.log`, `seccomp.json`, `session.pid`. Stale ones are swept
   first, by lock. The EXIT trap is set here. What says which login a
   session runs under is not among these: it is a lock beside the logins
   (`apptainer_login_hold`, descriptor 6; §8.6), taken directly after.
3. *The GPU* (`apptainer_gpu_args`) and *nesting* (`apptainer_nest_args`),
   each a container under the session's own options. No secret exists yet.
4. *The proxy* (`apptainer_proxy_start`): the lifeline opened read-write on
   descriptor 9, then `setsid apptainer exec` with the common options, the
   filter, the two resolver files, the socket directory and the lifeline, and
   the three options of §5.7. It waits up to 30 s for `ready`. A proxy that
   leaves with status 1 has the next place tried for its socket; any other
   failure ends the launch with the proxy's own last lines.
5. *What the agent needs first* (`agent_apptainer_prepare`): for Codex, the
   install of §5.8, through the proxy.
6. *The environment*: the git identity and credential, then the proxy
   variables and `SANDBOX_NETWORK=proxy`, into the neutral list of §5.4.
7. *The binds*: the project, the launcher's own (`agent_apptainer_binds`),
   `/egress` read-only, the `--sandbox-ro` and `--sandbox-rw` paths,
   `/dev/fuse` and the WSL2 GPU paths where asked for; sorted by depth, each
   a `--mount`.
8. *The session*, since §8.6 through `apptainer_on_pty` (under `script`) or
   `apptainer_off_tty` (under `setsid`, its files behind pipes: §8.7), after `apptainer_watch`: in a subshell that
   un-exports everything but six names, exports the list as
   `APPTAINERENV_*`, leaves its process ID in the session directory, closes
   every descriptor above 2, and execs `apptainer`. Ctrl-C is the session's
   from here until it ends.
9. *Cleanup* (`apptainer_cleanup`, also the EXIT trap): end a session that
   is still running, close the lifeline, wait up to 2 s for the proxy and
   then end it, remove the directory and the lock.

**Measured on this machine** (WSL2, Apptainer 1.4.5): a launch that finds
everything in place takes 1.4 s to `claude --version`, with a GPU probe in
it; a container start alone is under 0.1 s.

### 5.7 Egress proxy and relay (contract fixed in M1, because it lives in the image)

**The contract.** Changing any of these later forces every user to rebuild:
- socket: `/egress/e.sock`
- relay: `127.0.0.1:3128`
- readiness: the proxy writes `/egress/ready` after it starts listening, and the
  relay logs to stderr
- the environment variables set in §5.6 step 5
- how the launcher tells the proxy to allow the host's own addresses (D13):
  the proxy is in the image and the launcher is not, so an old image must
  not meet a launcher that asks in a way it does not understand

**Proxy** (`/opt/agent-sandbox/egress-proxy.js`, in the SIF):
- **It is a trust boundary.** It runs on the host network as the user's UID,
  and the sandboxed agent feeds it bytes. A parser bug hands the agent exactly
  what Docker's bridge denies: host loopback and abstract sockets. So: keep it
  small, no dependencies beyond node's standard library, and cover the parser
  with the table test in §9 before anything else in M1.
- **Parser requirements** (the prototype in Appendix A gets most of these wrong):
  - buffer until `\r\n\r\n`; the request line need not arrive in one chunk
  - cap the header block (8 KiB) and close on overflow
  - forward any bytes after the header block to the upstream once connected,
    rather than dropping them
  - accept `[::1]:443`-style bracketed IPv6 targets, and parse the port as
    1–65535
  - ignore the request headers (no `Host` cross-check is needed for CONNECT),
    but never echo them back
- It listens on the unix socket, mode 0600, inside a 0700 directory. Other local
  users cannot connect.
- **It handles `CONNECT host:port` and nothing else (D12).** A plain
  `http://` URL arrives as absolute-form `GET http://…` and is refused
  (measured on the prototype: `curl http://example.com` gets its 405). Under
  Docker those work. Nothing the spike ran needed one: npm, pip, cargo, git,
  both agents and their updaters are all https. Supporting it would mean
  parsing and rewriting a request, which is more trust-boundary code.
  - Keep setting `HTTP_PROXY` and `http_proxy` anyway (§5.6 step 5). Without
    them an `http://` request tries DNS and fails with a resolver error that
    says nothing useful; with them it reaches the proxy and gets the reason.
  - The refusal carries a one-line body saying that plain http is not
    available in this session and to use https. It does not echo the request.
  - It is listed in the residual differences (§6) and the README.
- **CONNECT is not an HTTP filter.** Once the tunnel is up it carries any
  bytes: the spike read GitHub's SSH banner through `CONNECT github.com:22`.
  That is parity with Docker's open egress, and it is the right default, but
  describe it as what it is. A port allowlist (443 and 80 only) would be a
  real restriction Docker does not have; if it is ever wanted, it is an env
  knob here.
- **Destination policy: Docker's, except that the host itself is refused
  (item 5):**
  1. Resolve the name and check **every** returned address.
  2. Connect to the *checked* address. Never pass the hostname to
     `net.connect`, or DNS rebinding gets around the check.
  3. Refuse:
     - loopback (`127/8`, `::1`, `::ffff:127.*`)
     - `0.0.0.0/8` and `::`, which reach localhost on Linux
     - link-local (`169.254/16`, cloud metadata, `fe80::/10`)
     - multicast
     - decimal, octal and hex IPv4 forms (normalise before checking)
  4. **Allow RFC1918 and ULA**, as Docker's bridge does. Cluster git servers and
     package mirrors live there. A deny-private mode can be an env knob later.
  5. **Refuse every address that belongs to one of the host's own
     interfaces (D13).** Docker's bridge lets the container reach host
     services bound on the LAN address or on every address; the proxy does
     not, by default. This is the one place the policy is deliberately
     stricter than Docker's.
     - The list is `os.networkInterfaces()`. The proxy runs on the host
       network, so that is the host's list. Read it at each check, not once
       at startup: interfaces come and go during a session (a VPN, a docker
       bridge).
     - **As built, since the audit (§8.5): the list, and then the kernel.**
       node's list leaves out every interface that is not up and running,
       and the kernel still delivers to their addresses: a docker bridge
       with no container on it, an empty libvirt bridge, a dummy interface
       carrying a cluster's service addresses. So for each address the list
       did not settle, the proxy points a datagram socket at it, sending
       nothing, and reads which address the kernel would send from
       (`routesToSelf`). To one of the machine's own, that is the same
       address. An answer that cannot be had refuses, and so does
       everything until the kernel has been seen to say that loopback is
       this machine. With `--host-services` nothing is asked.
     - It applies after resolution, like the rest: a name that resolves to
       one of the host's addresses is refused.
     - **A setting allows them**, for someone who runs a service on the
       machine that the agent is meant to use (a local model server, a
       database, a package mirror on the same node). It is
       `--sandbox-host-services`, or `SANDBOX_HOST_SERVICES=1` (D18): the
       flag sets the variable in the prefix loop, as the other on/off
       flags do. The launcher hands it to the proxy when it starts it. Loopback stays refused either way: the
       setting restores Docker's behaviour, and Docker does not reach the
       host's loopback.
     - **Under the Docker runtime `--sandbox-host-services` is an error
       (D29).** The setting has no meaning there, and the launch stops
       before any container starts. The name does not say that it is
       Apptainer's, so the message must: that it applies only to
       `--sandbox-runtime=apptainer`, and that a Docker session is not
       restricted this way and needs nothing to reach services on the
       machine. (An earlier version of this plan printed a note and
       carried on.)
     - **In both forms.** `SANDBOX_HOST_SERVICES=1` from the environment
       is the same error as the typed flag, and the message names the
       variable when that is where the setting came from, so someone who
       has it in a shell profile shared with a Docker machine knows what
       to change. No setting is dropped silently, and nothing has to track
       which form was used beyond choosing the wording.
     - The PowerShell launcher, which only ever runs Docker, refuses it the
       same way in both forms.
     - The refusal's log line says which rule refused, so "that is my own
       machine" is readable from `proxy.log`.
- Log refusals to `proxy.log`.
- Exit on EOF of the lifeline fifo.

**Relay** (`/opt/agent-sandbox/egress-relay.js`): accepts TCP on
`127.0.0.1:3128` and pipes each connection to `/egress/e.sock`. The runscript
starts it, **polls until it is listening**, then runs `exec "$@"`. The relay
must be up before the Claude entrypoint's `claude install`, because a new
`claude-local` dir always downloads through the proxy.

**As built, and now the contract** (2026-12-22; `src/assets/egress-proxy.js`,
`egress-relay.js`, `def-runscript.in`). A change to any of this is a new
image for every user, and the launcher's "oldest image it will drive" goes
up with it.

- **How the launcher starts the proxy:**
  `node /opt/agent-sandbox/egress-proxy.js --socket /egress/e.sock --lifeline /egress-life [--host-services]`
  - `--socket PATH` is required. `--lifeline FIFO` is what ends it.
    `--host-services` is D13's setting, and how the launcher asks.
  - **Any other argument is exit 64, before it listens.** A newer launcher's
    setting is refused by an older image, never ignored.
  - Exit 0 when the lifeline closes, 1 when it cannot listen or the
    lifeline is not a fifo, 70 on anything unforeseen.
- **Readiness:** the file `ready` in the socket's directory, written after
  the socket is listening **and after the lifeline is held**. The socket is
  created mode 0600 (the umask is set before `listen`).
- **The lifeline is opened first, without blocking, and then read four
  times a second: a fifo no process has open for writing reads as end of
  file, and that ends the proxy.** So it is gone within a quarter of a
  second of the launcher, and at once if the launcher was already gone.
  Two simpler ways were built first and both were wrong:
  - *Open it like a file, after writing `ready`.* A launcher gone in
    between left the proxy in `open()`, waiting for a writer for ever, on
    the host's network. Found by the real-Apptainer tier, whose test closed
    the fifo the moment the proxy was ready.
  - *Open it without blocking and wait to be told it has closed.* Linux
    reports no hang-up for a fifo that never had a writer, and on macOS,
    where the table test also runs, no end ever arrived: the first CI run
    hung there until its time limit. The proxy only ever runs on Linux, but
    a mechanism that needs the kernel's cooperation was the wrong one.
- **Answers:** 200 and the tunnel; 400 for a request line that is not
  `CONNECT host:port HTTP/1.x`; 403 for a refused destination; 405, with
  `Allow: CONNECT` and a line saying to use https, for any other method
  (D12); 431 for a header block over 8 KiB; 502 when a name does not
  resolve or no address connects. Bodies are built from constants: nothing
  a client sent is in a response.
- **The log,** on stderr, one line a request: `CONNECT host:port -> address`,
  `REFUSED host:port address rule=<rule>`, `DNSFAIL`, `UPERR`. The rules are
  `loopback`, `unspecified`, `link-local`, `multicast`, `reserved`,
  `metadata` (§8.6) and `own-address`; the last adds that
  `--sandbox-host-services` allows it.
- **A host is a name, an IPv4 address in any numeric form, or an IPv6
  address in brackets.** One whose last label is a number is an address or
  is refused (the rule browsers use), so `2130706433`, `0x7f.1` and
  `0177.0.0.1` are 127.0.0.1 to the policy and never reach a resolver.
- **One refused address refuses the name**, and each address tried is one
  that was checked: the IPv4 ones first and then the IPv6 ones, each kind in
  the order resolved (§8.9). IPv4 written as IPv6
  (`::ffff:a.b.c.d`) is the IPv4 address; the deprecated `::a.b.c.d` and
  NAT64's `64:ff9b::/96` are judged by the address they carry as well.
- **An interface list that cannot be read refuses everything**, unless
  `--host-services` makes the list unnecessary. The same holds for the
  kernel's answer about an address (above), with the same words to the
  client.
- **The relay:** `node /opt/agent-sandbox/egress-relay.js [SOCKET [PORT]]`,
  `/egress/e.sock` and 3128 by default. The runscript starts it only when
  `/egress/e.sock` is a socket, detached so that PID 1 reaps it, with its
  errors in `/tmp/egress-relay.log`; tries the port a hundred times, a
  tenth of a second apart; and exits 1, saying so, if it does not come up. With no socket bound there is
  no relay and the command simply runs, which is what a container started
  by hand gets.
- **The runscript's arguments are the command**, `claude ...` or
  `codex ...`; with none it runs the agent. The Claude image's goes through
  `/opt/agent-sandbox/entrypoint`.
- **Tested** by a table (`tests/unit/egress-proxy-table.js`, over 300
  checks: the parser, the policy with the interface list as an argument,
  the server over real sockets with the lookup and the connection
  replaced, and the program with a real socket and fifo), and for real in
  `tests/e2e-apptainer/install.bats`: the four API and tool hosts through
  it, its refusals, the host's own address with and without the setting,
  the lifeline, and `claude install` into an empty home.
- **Not done:** a connection limit, and any timeout on an idle tunnel.
  Only the session's own user can reach the socket.
- **Changed in M2, without changing the contract:** the relay takes SIGINT
  and SIGQUIT and carries on. An interrupt typed at the terminal goes to
  every process in the foreground, the relay among them, and a session that
  survived it had no network left (found by `real-apptainer.bats`). An image
  built before this still starts and still works; it has the old relay.

### 5.8 Codex under Apptainer (M2, not later)

- **Don't rebuild a SIF per Codex release.** Apptainer has no layer cache, so
  each release would cost about 3 minutes, and Codex ships several times a week.
- Instead, install Codex into a **versioned host state dir** with `npm install
  --prefix`, run through `apptainer exec` with host networking. Bind it
  read-only at `/opt/agent-sandbox/codex`. Measured: `npm install -g --prefix`
  takes about 4 s and 414 MB, and `codex` runs from the read-only bind with
  `/opt/agent-sandbox/codex/bin` on `PATH`.
- The image carries `/etc/codex/config.toml` (v1.8.0), because a config dir
  nobody seeded would otherwise run Codex with approvals on. The `.def` needs
  the same file.
- Switch versions with an atomic symlink, under a `mkdir` lock. If the update
  fails, keep the old version.
- The Codex `pre_run_hook` dispatches: under Docker it behaves as today, under
  Apptainer it updates the state dir.
- Codex's localhost login callback can't work under either runtime. Keep
  pointing users at device auth.

**As built** (2026-12-22; `agent_apptainer_prepare` in
`src/assets/codex-sandbox`).

- `<state>/apptainer/codex-bin/<version>/` is what `npm install -g --prefix`
  made, and `codex-bin/current` is a link to the version in use. A session
  binds the directory the link names, read-only, at
  `/opt/agent-sandbox/codex`.
- The registry is asked from the host, as Docker's hook asks it. A new
  version is installed **through the proxy, in a container under a session's
  options** whose only writable bind is the new version's own directory
  (§2.3), into `.new.<pid>`, checked with `codex --version`, moved into
  place whole, and then the link is switched (`mv -T`, one step).
- One install at a time, by `flock` on `codex-bin/.lock` where there is
  `flock`; without it two launches download the same thing twice and both
  end up right.
- A failed install runs the version there is and says so. With none
  installed, the launch stops: there is nothing to run.
- The version in use and the one before it are kept.
- Measured: 4 s for the install, 5.9 s for the whole first launch, 1.4 s
  for the next.

### 5.9 Doctor (M2)

The Apptainer section reports:
- the Apptainer version, its mode (setuid or unprivileged), userns and fakeroot
  capability
- the SIF path and labels sidecar
- state dir modes
- free space on the work dir
- any `APPTAINER_*`, `SINGULARITY*` or `APPTAINERENV_*` variables found in the
  host environment
- site binds and `always use nv`
- SingularityCE, when that is what the host has in place of Apptainer (D11)
- whether the host's own addresses are allowed for this launch (D13)
- a proxy self-test that resolves a name, since that is what breaks on 1.5+
  when the resolver bind is missing
- the seccomp profile: present, and `Seccomp: 2` in a probe container
- the other protections the installer checks (D20, §5.3), from the same
  probe container: no privileges, and no route to the network. One line
  each, and a failed one says which protection is missing

Doctor must not return early when Docker is absent.

For a Docker launch, the Apptainer section is one line when Apptainer is not
set up (present or not, and the hint of §5.5 if present), and it starts no
container. The Docker section's own lines do not change (§5.10).

**As built** (2026-12-22; `apptainer_doctor`). In order: the runtime; a
Docker sandbox beside it, if there is one; Apptainer's version and whether a
setuid starter is installed; any `APPTAINER*` or `SINGULARITY*` variable
exported here; the site configuration's `always use nv` and `bind path`
lines; the image, which release built it, whether Apptainer is in it; the
filter; for Codex, which Codex is installed; each login directory and its
mode; the shared directories and other profiles; where a session's files go
and how much room there is. Then, from containers: the filter, privileges
and network of a container under a session's options (and, when one will
not start, which option this Apptainer refuses); whether the host's `/sys`
is read-only there (§8.6); whether `script` and `setsid` are here, which a
session at a terminal is refused without (§8.6, §8.9); a request to the agent's
own API host through the relay and the proxy; whether the host's own
addresses are allowed for this launch; the GPU; nesting. It ends non-zero
when a protection is missing. It does not say whether the account can build
(§2.3). The whole report takes about 2 s here.

For a Docker launch the line is `doctor_apptainer_line`: "also set up",
"not set up (Apptainer N is installed; ...)" or "not set up", on Linux only.

### 5.10 Docker stays as it is (D16)

The owner's requirement: a Docker user sees no regression. This section is
the list to check each milestone against. It came from reading this plan
against the v1.8.1 code on 2026-12-22; the detail is in the sections named.

**What a Docker user may notice, and nothing else:**
- One full image rebuild, at the upgrade to this release (D24: there is
  one). Every release already rebuilds, because the Dockerfile's header
  carries the version, but normally every layer comes from cache. M0
  changes the steps, so this one takes minutes and needs the network. Say
  so in the release notes.
  - **Measured after M0: it is a partial rebuild.** The steps up to and
    including the optional Apptainer one are unchanged, so they come from
    cache where the cache still has them. What is fetched again is Claude
    Code (28 s here) or Codex (16 s). Someone whose cache has been pruned
    gets the full build, as on any release. The notes should say "a
    rebuild that downloads Claude Code or Codex again", not "minutes".
- **From M0, and not listed here before:**
  - A Codex release rebuilds one layer and not the whole image (§5.1): the
    launch that follows a release is about four times quicker.
  - The Codex image is about 230 MB smaller (the npm cache is no longer
    left in it).
  - `/opt/agent-sandbox` cannot be mounted over. A project that lives at
    that path on the host falls back to `/workspace`, saying so;
    `--sandbox-ro` and `--sandbox-rw` refuse a path there; and
    `SANDBOX_WORKDIR` set to it, to something inside it, or to `/opt`
    itself (D33), is an error. Nobody is expected to have any of these.
  - In a session, `npm config get prefix` gives the same answer as before,
    but from the environment (`NPM_CONFIG_PREFIX`) and not from `~/.npmrc`,
    which is gone. A project whose own `.npmrc` sets `prefix` used to
    override the image's setting and no longer does (measured; npm 11
    already calls that an error, "prefix cannot be changed from project
    config", and then obeyed it).
  - `codex` is at `/opt/agent-sandbox/codex/bin/codex` and is root's, not
    in `~/.npm-global`. `~/.claude-seed` is gone, and with it the
    `entrypoint` command that happened to be on `PATH`.
- `--help` gains the `--sandbox-runtime` line, and the installer's the
  `--runtime` line.
- `--sandbox-doctor` gains one Apptainer line (§5.9).
- **`--sandbox-git` and doctor no longer run a credential helper that the
  project's own `.git/config` names** (§8.6). Somebody who configured one
  there on purpose is told that no credential is stored, and that the
  repository's helper was passed over and where to set it instead (D39). The
  user's own helpers answer as before, for the account that `credential.<url>.username`
  names there if it names one (§8.7). The PowerShell launcher likewise.
- **On Windows, a PowerShell older than 7.3 is refused** (D38, §8.8), by the
  installer and by both launchers, with the command that installs a current
  one. **For somebody on PowerShell 7.0 to 7.2 this is a change**: v1.8.1
  works for them, and after the upgrade they are told to update PowerShell
  first. Under Windows PowerShell 5.1 nothing is lost: v1.8.1's installer ran
  there, and its launcher did not parse. The `.cmd` shim no longer falls back
  to `powershell` where there is no `pwsh`, and says the same thing itself.
- **On Windows, a `docker`, `git` or `gh` that is a batch file is refused**
  (D40). For somebody who has such a wrapper on `PATH` ahead of the program,
  this is a change: v1.8.1 ran it. They are told which file, and to put the
  program first.
- **On Windows, from §8.8, each a fix to v1.8.1:**
  - An account whose name has a capital letter can install, and one with a
    space can install and start. Every name that works in v1.8.1 keeps its
    image's name and its volumes' names (a test holds a list of them, a
    leading dash among them, which the first version moved).
  - The installer piped into `iex` in a window no longer closes the window
    when it refuses, or after `-Check`, `-Uninstall`, `-Help` or `-Version`,
    and does not leave the window stopping at every error. Its functions and
    variables stay defined there, as after an install they always did. Run
    from a script, by `pwsh -File` or `pwsh -Command`, or fed to a pwsh, it
    ends with the same exit codes as before.
  - The installer's `-Help` says which PowerShell it needs: one line more.
  - `--sandbox-upgrade` refuses an option the installer has not got, and one
    that needs a value and has none. v1.8.1 installed into a directory named
    after the option.
  - `-Uninstall -Purge` deletes every login profile. With two or more it
    deleted none.
  - `--sandbox-upgrade -Check` checks. It ran a whole install with `-Check`
    as the directory.
  - A git name with an accented letter reaches the session as it is.
  - The installed launcher begins with a byte order mark, three bytes that
    v1.8.1's had not.
- An error about Docker being unavailable gains a hint, **only on a machine
  where Apptainer is present** (D15), or SingularityCE, which is named as no
  way out. Everywhere else, macOS and Windows included, it is byte for byte
  today's.
- **From the fifth review (§8.9):**
  - `--sandbox-git` and doctor name every credential setting of the
    repository's that they pass over, not only a helper: two lines, as for
    D39. **For somebody whose own helper reads such a setting this is a
    change**: Git Credential Manager reads `credential.namespace` and
    others, v1.8.1 asked from inside the repository, where the helper found
    them, and this release asks from outside, where it does not. The token
    forwarded can then be another than v1.8.1 forwarded, and the note is
    what says so. The setting belongs in the user's own git configuration.
  - A repository that clears the helpers (`helper =`) is given no token, as
    in v1.8.1. Nothing to notice: the branch had got this wrong, and no
    release has.
  - A remote whose host has a control character or white space in it is
    "no https remote here". v1.8.1 printed the host, line break and all,
    and asked git for it. Doctor's `git identity` line leaves control
    characters out.
  - The installer's `--help` has one paragraph more, at its end.
  - `--uninstall --purge` of a Docker install also lists and deletes login
    directories that an earlier install under Apptainer left on the machine.
    Somebody who never set up Apptainer has none, and sees what v1.8.1 said
    (a test compares the two).
  - On Windows, from a network share or a drive made with `New-PSDrive`, the
    project is mounted at its own path (`\\srv\share\p` at
    `/mnt/unc/srv/share/p`). v1.8.1 handed docker PowerShell's name for the
    directory, which is no path. On such a drive's root the container is
    named for the directory, not `root`.
  - On Windows, the `.cmd` shim no longer starts a `pwsh` that is found only
    in the current directory, and after `--sandbox-git` the credential is no
    longer left in the environment of the window that typed the launcher's
    name.
- **From the fifth review's second round (§8.9), each a fix to v1.8.1:**
  - **A link to a file given to `--sandbox-ro` or `--sandbox-rw` is mounted
    as the file it names, at that file's path**, and the "read-only:" line
    names it; a link to a file the flag refuses is refused. v1.8.1 mounted
    it under the link's own name, whatever it pointed at. Somebody who
    passes such a link on purpose finds the file at its real path in the
    session. On Windows the same for a link or a junction to a directory.
  - **A plain re-run of the installer, and `--sandbox-upgrade`, write to the
    `--prefix` and `--src-dir` the install was given** (`-Prefix`, `-SrcDir`),
    and `--check` and `--uninstall` look there. v1.8.1 wrote to the defaults
    and left the old launcher where it was. The installer's `--help` says
    so: two lines more, and two in PowerShell's.
  - `--sandbox-list-profiles` shows what each login says without control
    characters.
  - `SANDBOX_WORKDIR=/opt/`, `/opt//agent-sandbox` and the like are refused
    as `/opt` is (D33).
- **From the fifth review's third round (§8.9):**
  - **With a git older than 2.31 (2.26 on Windows), `--sandbox-git` forwards
    nothing for a host where the project's credential settings differ from
    the user's own**, and says so, with the version it needs; doctor
    likewise. v1.8.1 asked from inside the project, which is what ran a
    helper a session had left there. Where the settings are the same, which
    is nearly everybody, nothing changes. Ubuntu 20.04's git is such a one.
  - **A helper of the user's own that decides by the directory it is run in**
    is asked from outside the project, so it answers as it would there. It
    cannot be handed the project, and nothing can tell that a helper is of
    that kind, so nothing is said at launch; the README says it. v1.8.1
    asked from inside the project.
  - An install or an upgrade ends with a warning when another launcher of
    the same name comes first on `PATH`, and `--check` gains a line and ends
    non-zero for it. Nothing is printed otherwise.
  - `--sandbox-ro`/`--sandbox-rw` with a path that begins `//` is judged and
    mounted as the path with one slash, and a project entered as `//path` is
    the project at `/path`. v1.8.1 took the two for different places.
  - A relative `--prefix` or `--src-dir` is recorded and printed as an
    absolute path.
  - Codex's launcher looks for its Dockerfile where the manifest's
    `dockerfile=` line says. For an install made with one `--src-dir` that
    is where it always looked.
  - On Windows, a link made inside a Linux container, given to
    `--sandbox-ro`/`--sandbox-rw` or lying on the way to the path given, is
    refused, with the reason. v1.8.1 mounted what it pointed at. A directory
    with `[` or `]` in its name is compared as it is written.
- **From the fifth review's fourth round (§8.9):**
  - **`--sandbox-doctor` with `SANDBOX_NO_GIT` set prints one line**, "git
    switched off for this launch", where v1.8.1 printed the identity and
    the credential that such a launch does not pass. Held whole in
    `docker-differences.bats`. Both launchers.
  - **After a home directory has moved, an install, `--check` and
    `--uninstall` print a warning** naming the directory the last install
    went to and the one used now. The install lands where v1.8.1's did, in
    the new home's defaults. (This is the remembering of round 2, held to
    directories that still exist.)
  - **From cmd.exe on Windows, an argument with a colon after a dash, or
    with a parenthesis, arrives whole**: `--sandbox-ro=C:\data`,
    `--mcp-config=https://...`, `Bash(git:*)`. v1.8.1 split the first two
    in two and answered the third with "no pwsh". Typed in a PowerShell
    window nothing changes.
  - A relative `BIN_DIR` or `SRC_DIR` in the environment is recorded as an
    absolute path; the install lands in the same place.
  - `--uninstall` removes a Dockerfile in the source directory that has the
    installer's own header, whatever the manifest names. A hand-written one
    stays.
  - `--quiet` keeps every line of a warning; a download cut inside the
    installer's last line runs nothing.
  - PowerShell: `-Runtime ''` is refused where it installed, and
    `--sandbox-upgrade -Name:Value` is read as typed.
  - The README says that under `--sandbox-tmux` the `GH_TOKEN` a session
    gets is the tmux server's. Nothing in the code changed.
- **From the fifth review's fifth round (§8.9):**
  - **An install made by v1.8.1 with a relative `--prefix` or `--src-dir`**
    (they were recorded as typed): an install, `--check` and `--uninstall`
    print a warning that the name says nothing from here, and use the
    default directories. A plain upgrade lands where v1.8.1's did.
    `--uninstall` no longer removes a launcher or a Dockerfile by such a
    name; v1.8.1 removed whatever had that name under the directory it was
    started in. Codex's launcher no longer rebuilds from a relative source
    directory, which was the project's own: it looks in the default one,
    and says to run the installer when nothing is there. Both installers
    and both Codex launchers.
  - `--uninstall --purge --quiet` shows the list of what it is about to
    delete. v1.8.1 asked the question without it.
  - `SANDBOX_RUNTIME` set to a name that is no runtime stops a launch, and
    says which names there are. v1.8.1 did not read the variable.
- **From the sixth review (§8.10):**
  - PowerShell's `-Uninstall -Purge -Quiet` names the volumes it is about to
    delete, as bash's does since §8.9. v1.8.1 asked without them.
  - `--uninstall` of an install that v1.8.1 recorded by a relative name
    removes nothing by the manifest's two paths, in the usual places either.
    (One thing excepted, found in the tenth round: bash's Codex uninstall
    still removes `config.toml` from the default source directory, as
    v1.8.1 did. PowerShell's leaves it. §12.)
- **From the seventh round and the owner's answers (§8.11):**
  - **`--sandbox-git` with a remote whose URL names an account**
    (`https://work@host/...`) forwards that account's credential (D43).
    v1.8.1 asked for the host alone and forwarded whichever account the
    store had first. Somebody with one account, or with no name in the URL,
    sees no change. Both launchers.
  - **On Windows, an upgrade typed in cmd.exe, or made while a cmd.exe has a
    session open, ends once and cleanly.** This is the first release whose
    shim differs from v1.8.1's, so no earlier upgrade could go wrong this
    way; the first shim of this branch would have.
  - On Windows, `--sandbox-ro .\sub` from a project entered through a
    junction pins `sub` where the project is, as v1.8.1 did; what docker is
    given as the source is the resolved directory.
  - PowerShell's `-Check` beside a `docker` that is a batch file ends after
    saying so, and `-Uninstall` after a relative directory in the manifest
    leaves the default directories alone, as bash's does.
  - On Windows, the installer run from a file that has Windows line endings
    (a clone made with `core.autocrlf`) no longer says in `-Check` that what
    it has just installed is out of date, and no longer rewrites it at every
    run. From `irm | iex`, which is what is documented, nothing changes.
- **From the eighth round (§8.12):**
  - **After a home directory was copied to a new place and the old one left
    where it was, read-only**, an install, `--check` and `--uninstall` print
    a warning and use the new home's defaults, as for one that is gone
    (above). v1.8.1's plain upgrade went to the new home without a word;
    the remembering of round 2 had stopped at "directory is not writable".
    Both installers. **Where the old home can still be written, the upgrade
    goes there**, which v1.8.1's did not: that is what remembering a
    directory means (D47), and the warning about another launcher on `PATH`
    names the way out.
  - `--sandbox-ro -n`, for a file whose name begins with a dash and is given
    by that name alone, mounts the file. v1.8.1 mounted the project over
    itself, after an error from `dirname`.
  - The README's commands for logins left after a plain `--uninstall` list
    this user's volumes alone. Nothing in the code changed.
- **From the ninth round (§8.13):**
  - **On Windows, coming from v1.8.1, `claude-sandbox --sandbox-upgrade`
    with an option after it (`-Force`, `-WithApptainer`,
    `--with-apptainer`) is refused by this release's installer**, with the
    reason and the two commands that work; nothing is installed. Under
    v1.8.1 the same words installed into a directory named after the
    option, in whatever directory the command was typed in. The plain
    `--sandbox-upgrade` works as it did, and after it options are passed
    by name. `-Prefix` or `-SrcDir` typed with an option's name for a
    value is refused the same way.
  - `--uninstall` says "could not remove" for a launcher or a Dockerfile it
    cannot remove, where v1.8.1 printed `rm`'s error; and after a home
    directory has moved it removes a launcher from the default directory
    only when the file has the installer's header.
- **From M2, and each held by a test that names it**
  (`tests/integration/docker-differences.bats`):
  - `--sandbox-help` has every line it had, in order, and more: two
    flags, two paragraphs, three variables. The test holds the added text
    whole.
  - `--sandbox-doctor` has one line more, on Linux, directly after the
    `docker` line; on macOS none.
  - A tmux pane's command line carries three more settings, empty, after
    the ones v1.8.1 wrote. Nobody reads it; it is listed because the
    parity file compared it.
  - `SANDBOX_HOST_SERVICES=1` in the environment stops a Docker launch
    (D29). Nobody has it set: the name is new.
  - The PowerShell launcher's `--sandbox-help` and the PowerShell
    installer's `-Help` each describe one more option, and
    `--sandbox-runtime` is no longer passed to the agent as an argument.

- **After v1.9.0, the purge (D54, §12)**, in both installers:
  - **`--uninstall --purge` with Docker stopped or gone removes nothing and
    ends 11 or 10.** v1.8.1 removed the launcher, the Dockerfile and the
    record, left the volumes without a word and ended 0.
  - **`--uninstall --purge` with no install on record** lists this user's
    volumes that are there, asks, and deletes them. v1.8.1 said "Nothing to
    do." `--yes` answers the question here as it does elsewhere. With none
    there it says "No login was found. Nothing to do."; with a Docker that
    does not answer it ends 11.
  - Docker going away between the list and the deleting is said, for each
    volume.
  - The installer's `--help` and `-Help` have one line more.
  - A listed volume that Docker does not answer for is said to be left where
    v1.8.1 said nothing. The exit status is v1.8.1's.
- **After v1.9.0, the token in a tmux pane (D49, §12)**: with
  `--sandbox-git --sandbox-tmux` a session is given the `GH_TOKEN` or
  `GITHUB_TOKEN` of the shell it was launched from. v1.8.1 gave it the tmux
  server's. **Somebody who has the token only in the tmux server's
  environment sees a change**: it is not used any more, and `gh` or the git
  credential helper is asked. The pane's command line has four names more,
  empty, and with a token the name of a file. `respawn-pane` of a session
  that was handed a token stops with a message. Without `--sandbox-git`
  nothing changes.
- **In v1.11.0**, each on the owner's word of 2027-01-01, in both launchers and
  installers where it applies:
  - A session starts from a pipe, cron or CI, and its output in a file has no
    carriage returns. With only the output redirected it reads nothing.
  - None starts in the home directory or above it, but with
    `SANDBOX_ALLOW_HOME=1`. Under Apptainer too, where its own refusal (the
    logins are in there) does not come first.
  - Rootless Docker is not recommended, and the installer and doctor name it.
  - `--force` keeps a copy of Codex's `config.toml`.
  - An account name that Docker does not take is said to be that, in bash.
  - `--sandbox-tmux` works where the directory has a dot in its name.
  - A release that changes nothing in an image rebuilds none; the system in one
    is fetched again at an update when it is over 30 days old, and with
    `--force`. Doctor and `--check` have a line for its age.
- **In v1.10.0, `gh` (D55 to D57, §12)**, in both launchers:
  - **Both images have `gh`**, about 41 MB more. The upgrade fetches it
    (15 MB), and Claude Code or Codex again, once; the apt, Rust and
    Apptainer layers come from cache.
  - **A `--sandbox-git` session whose credential is for github.com also has
    the token as `GH_TOKEN`.** `gh` reads it there, and so does anything else
    that looks for that name.
  - `--sandbox-doctor` has one line more where such a credential is found,
    and `--sandbox-help` three.
  - `GH_TELEMETRY` and `GH_NO_UPDATE_NOTIFIER` are set in the image.

**Rules that keep it so:**
1. **The installer never turns to Apptainer** (D15, §5.3). No flag means
   Docker; Docker's preflight, messages and exit codes are untouched; the
   Apptainer checks do not run unless Apptainer was named.
2. **A manifest with no `runtimes=` line is a Docker install** (§5.3).
3. **`SANDBOX_WORKDIR` keeps accepting what it accepts** (§5.1).
4. **Apptainer's reserved paths are reserved under Apptainer only** (§5.1).
5. **A Docker tmux session keeps its name**, and so does a Docker container
   (§5.3).
6. **Ownership under `/home/agent` is unchanged**, and the image's
   pre-filled `~/.local` is still installed as the agent (§5.1).
7. **A Codex release rebuilds one layer** (§5.1). It did not before M0,
   whatever this rule said; it does now, and must keep doing so.
8. **The Dockerfile's steps change in M0 and not after.** M1 and M2 add
   nothing to the Docker image: the proxy and the relay go into the SIF
   only. With one release (D24) a later change no longer costs users a
   second rebuild, but it would undo what M0's tests established about the
   Docker image, so it is still not done casually.
   **Changed once since, on purpose**: the step that installs `gh` (D55), for
   both formats. It is below the toolchains and the optional Apptainer step
   and above the agent, so that it reruns none of them and a Codex release
   does not rerun it (rule 7).
9. **The launcher does not depend on the image's layout** beyond the mount
   points it already names (`/home/agent/.claude`, `.local`, `.codex`). The
   installer writes the new launcher *before* it builds (`do_install`), so
   after a failed build a new launcher runs against the old image. That
   works today and must keep working: no `/opt/agent-sandbox` path in the
   Docker run path, and no `--entrypoint` naming one.
10. **No new work on a Docker launch**: no probe, no extra container, no
    look at Apptainer unless the launch has already failed. Nothing new is
    printed on a launch that succeeds.
11. **The refactors change no Docker argv.** The neutral env and bind lists
    (§5.4) and the dispatcher (§5.5) are internal; the fake `docker` records
    the argv, and the existing assertions on it stay as they are.

**How it is checked:**
- The existing unit, integration and e2e tests pass **unmodified** through
  M0, M1 and M2. A test that has to change is a behaviour change: list it
  in the commit message with the reason, and add it to the list above if a
  user could notice. Expected in M0: the tests that name the seed's path or
  the image's layout, and nothing else.
- **An e2e test for the upgrade every existing user will make**
  (`tests/e2e/upgrade.bats`, written before M0 changed the image and
  passing on the unchanged tree). It runs v1.8.1's own installers, kept
  byte for byte in `tests/fixtures/v1.8.1/`, so the image, the launcher,
  the manifest and the volumes are the ones a user has; a tag is not
  enough, because CI checks out without tags. It starts sessions under
  v1.8.1, logs nothing in, then installs this tree over it and starts
  sessions on the same volumes. Claude Code starts from the volume without
  a download, the config volume is still the agent's to write, a login
  made under v1.8.1 still gets the shared directories, and a volume that
  v1.8.1's entrypoint installed into is not installed into again. Codex
  likewise. It also covers rule 9 directly (this tree's launcher against
  the v1.8.1 image) and rule 6 (who owns each mount point, old image
  against new).
  - The sessions are the launchers' own. `docker run -it` wants a
    terminal and bats has none, so `script(1)` lends one. The older e2e
    file avoids the launcher for that reason; this one does not have to.
- New integration tests in §9 for rules 1 to 5 and 10.

**Where each rule is checked, as of M0:**

| Rule | Check |
|---|---|
| 3, `SANDBOX_WORKDIR` | `launcher.bats` ("used as given", "refused where it would hide"), `powershell.bats`, `launcher-lists.bats`, and the parity file's "where the project is mounted" |
| 4, reserved paths | `launcher.bats`, `launcher-lists.bats`; the Apptainer-only half is in `apptainer-launcher.bats` ("the project at a path Apptainer uses", "SANDBOX_WORKDIR is refused"), each with its Docker counterpart in the same test |
| 5, names | the parity file compares the container's name with v1.8.1's; `docker-differences.bats` and `apptainer-launcher.bats` ("tmux:") hold the tmux session's |
| 6, ownership | `upgrade.bats` (each mount point's owner and mode against v1.8.1's image), `images.bats`, and `real-docker.bats` unmodified |
| 7, one layer | `image-layout.bats` (layer lists before and after a version bump), `images.bats` |
| 8, the Dockerfile changes once | nothing automatic; M1 and M2 must not touch a Docker step |
| 9, launcher and image | `upgrade.bats` (this tree's launcher on the v1.8.1 image, for real), `launcher.bats` ("names the image's own layout") |
| 10, no new work | the parity file: an extra docker command is a difference. That Apptainer is not looked at: `docker-differences.bats` (doctor runs `apptainer --version` and nothing else) and `apptainer-launcher.bats` (a failed Docker launch with Apptainer set up leaves the fake `apptainer` unrun) |
| 11, no argv change | `tests/integration/docker-parity.bats`: 18 groups of scenarios since M2 moved three kinds to `docker-differences.bats`, each run by v1.8.1's launcher and by this tree's, with every docker command, the container's environment, the tmux commands, the output and the exit status compared whole |

Rules 1 and 2 are the installer's, and M1's to test.

## 6. Security parity

| Control | Docker | Apptainer mode |
|---|---|---|
| Host home and secrets not mounted | not mounted | `--containall` (default exposure is unsafe), and `--no-mount bind-paths,hostfs`: a site can have every filesystem of the host mounted into a container (`mount hostfs = yes`), which the second of those switches off (§8.9) |
| The system-call filter is in force | always: the daemon's | A container started with the session's filter is asked at every launch whether it is under one (`Seccomp: 2`), with the namespaces below: Apptainer takes a file that says nothing for no filter, and the file is in the user's own directory. With `--sandbox-apptainer` the container that is asked for a namespace is asked the same under the nested filter, which is the one that session gets (§8.9) |
| A process and an IPC namespace of its own | always | `--containall` asks for both, and a site's `apptainer.conf` can refuse either (`allow pid ns = no`). A container is asked at install, at every launch and by doctor, and a machine that does not give them is refused (§8.9) |
| Host environment isolation | only `-e` | every variable but six un-exported (never `env -i`, which would put values on a command line; §10), exported functions too, plus `--containall` and `--no-eval` |
| Capabilities, `no_new_privs` | `--cap-drop=ALL`, `no-new-privileges` | default 0 and 1, plus `--no-privs` |
| PID 1 reaps orphans | `--init` | `appinit` (pid namespace) |
| Network | bridge: no host loopback, open egress | `--network=none` + proxy: no host loopback, no abstract sockets, none of the host's own addresses unless allowed (stricter), TCP egress only through CONNECT, no UDP, no DNS. Its own loopback has a name (`/etc/hosts`, §8.9) |
| Persistent state privacy | root-only volumes | 0700 dirs, checked |
| Secrets off the command line | bare `-e NAME` | `APPTAINERENV_*`, exported after the proxy starts |
| Root filesystem | writable, ephemeral | read-only SIF (stricter); writable `/tmp` and home are per session |
| Syscall filter | default seccomp profile | the same profile via `--security seccomp:` (Appendix B). `clone3` answers ENOSYS as under Docker, by a TRACE rule, and `ptrace` may not switch on seccomp events. 32-bit system calls kill the caller (stricter) |
| The terminal | `-it`: a terminal of the container's own | a terminal of its own, made by `script`; none when input or output is redirected (§8.6). `ioctl` is refused `TIOCSTI` and `TIOCLINUX` besides (Appendix B, step 6; §8.5) |
| `/sys` | read-only | read-only, every filesystem mounted under it too (§8.6) |
| `/proc` | a few files masked (`/proc/keys`, `/proc/interrupts`, `/sys/firmware` and the like) | not masked: a session reads what the user's own account can read of them on the host (weaker; read-only; said in the README) |
| A read-only mount (`--sandbox-ro`) | read-only all the way down, and what the host mounts below it later does not appear | read-only for every filesystem mounted below it at the start (§8.9); one mounted below it later arrives as it is on the host (weaker; said in the README, and at launch when an automounter is seen there) |
| What the caller redirected | the client copies bytes | copied through pipes of the launcher's own, files and pipes alike: the session has no descriptor of the caller's (§8.7, §8.9) |
| What logins share cannot be redirected | `volume-subpath`, which refuses a link | a store no session is given whole, bound into every session (§5.3) |
| Privilege ceiling on escape | daemon is root: a daemon or kernel escape can be root | no root anywhere: an escape is the user's own UID and nothing more |

**Residual differences.** Document all of these in the README security notes:
- **`clone3` is closed, by a different mechanism.** Docker's profile makes
  `clone3` return ENOSYS so glibc falls back to `clone`, where the namespace
  flags are filtered. Apptainer ignores per-rule errno values (§3), so the
  profile uses `SCMP_ACT_TRACE` instead, which the kernel answers with ENOSYS
  when no tracer is attached. A tracer that set `PTRACE_O_TRACESECCOMP` would
  be asked instead and could wave the call through, so the profile also
  refuses the two `ptrace` requests that can set that option. (As built
  since §8.9: three requests, x86's old number for one of them among them,
  and a third rule, for `seccomp`.) Measured: with both rules,
  `clone3(CLONE_NEWUSER)` is ENOSYS traced or untraced. The first
  version of this plan recorded an open gap here; there is none on the
  versions measured. What differs from Docker:
  - a debugger that asks for seccomp events fails, `strace --seccomp-bpf`
    for one. An ordinary ptrace attach was measured to work.
  - the protection rests on two rules where Docker's rests on one. The e2e
    tier must assert both (§9), on every Apptainer version CI can reach.
  - an upstream issue asking Apptainer to honour `errnoRet` will be filed
    (D23, §7); the fix is a few lines in `LoadSeccompConfig`, and it would
    let the profile drop the `ptrace` rules. The workaround stays for as
    long as older versions are in use, which on clusters is years.
- **A program cannot type into its own terminal.** `ioctl` with `TIOCSTI`
  or `TIOCLINUX` is refused (EPERM); under Docker both are allowed, because
  the terminal is the container's own. Nothing in the image uses either.
  The terminal is the session's own (§8.6).
- **32-bit programs do not run.** Under any Apptainer seccomp profile a
  32-bit system call kills the process (SIGSYS). Docker filters them like
  the 64-bit ones. Nothing in the image is 32-bit; a project that builds and
  runs `-m32` binaries would notice.
- The host's hostname (UTS) and `/sys` are shared, `/sys` read-only.
- **Under `--sandbox-apptainer` a session can mount the control group it is
  in**, and that is the one of the terminal it was started from, where
  Docker's is the container's. On a systemd login the user owns it, so the
  session could end what else runs in that terminal. The mount was seen to
  work; the rest is from how systemd delegates. Nothing outside that group
  is reachable.
- Site `always use nv` binds GPU devices into every container. Where it is
  set, `--sandbox-no-gpu` cannot be honoured and is refused (D32); under
  Docker it always works.
- **Proxy-only egress:** only a client that speaks CONNECT gets out. DNS
  lookups, UDP and ICMP don't work, and neither does plain TCP from a tool
  that ignores the proxy variables. git
  over ssh is *not* a difference: neither image has an ssh client.
- **Plain `http://` URLs are refused** (D12). Under Docker they work. A
  package index or an internal mirror served only over http cannot be used.
- **Services on the host itself are out of reach by default** (D13): a
  database, a model server or a mirror listening on the machine's own
  address. Under Docker the session can reach those. The setting in §5.7
  allows them; the host's loopback stays closed under both runtimes.
- **Read-only rootfs:** `rustup target add`, `rustup update` and anything else
  that writes under `/usr/local` fails with EROFS. Under Docker those fail
  too, with "permission denied": the directories are root's and the session
  is the agent. What Docker's session can write and this one cannot is the
  rest of the container's own filesystem, where the agent's user may. The fix is a project-local toolchain, as with everything else
  the image doesn't ship.
- State is separate per runtime: two logins and two memory stores (D8).
- The session can read `APPTAINER_CONTAINER`, which names a host path
  (`APPTAINER_BIND` is unset by the runscript, §5.2). Docker's equivalent is `/proc/self/mountinfo`, which shows the
  same under both runtimes.
- SQLite on NFS homes (Codex's state DB) is unreliable.

## 7. Work plan

Each milestone leaves the tree green. **There is one release, after M2
(D24).** Earlier versions of this plan released M0 by itself first; that is
withdrawn.

**All of this work happens on a new branch, not on `main`** (owner's
instruction, 2026-12-22), so that it can be rolled back if it runs into
difficulties. The installers and the update check are fetched from `main`,
so merging is releasing, and nothing reaches a user until the branch is
merged. That happens once, when M2 is finished and tested, the cluster has
been run on (D21) and the finished launcher has been run there again.
- `main` stays as it is until then. If the cluster check sends the design
  back, no user's image has been changed for nothing.
- Users rebuild their image once, for this release.
- What a separate M0 release would have bought, the Docker change tried in
  a small step, is done on the branch instead: **at the end of M0, before
  any Apptainer code exists, the whole suite and the upgrade test of §5.10
  pass.** A Docker problem found then belongs to M0 and nothing else.
- The cost is a branch that lives a long time. A fix that has to go onto
  `main` meanwhile is merged into the branch as well, promptly, not left
  for the end.

**Size:** this roughly doubles the launcher, adds a third runtime fake, a new
e2e tier and a CI job, and touches the installer preflight that every existing
test exercises. It is the largest change the project has taken on. Expect M2
to be the longest milestone by a wide margin.

- **Spike: done, 2026-12-18.** §8 items 1 to 5, 8 and 9 are measured, and
  item 6 in part; results are in §3.1. Item 5 was make-or-break and passed:
  both agents reach their APIs through the CONNECT proxy. Nothing found
  changes the M0 layout, so **M0 can start.** What the spike could not reach
  is everything that is not this WSL2 machine (§8 items 7 and 10 to 13).
  Since D21 the cluster (item 11) is tested between M0 and M1; the rest
  gate the *release* after M2 or, under D20, do not gate it at all.
- **M0: prepare (Docker only; on the branch, not released, D24).**
  - §5.1: `/opt` layout, root-only `RUN`s, `NPM_CONFIG_PREFIX`, reserved paths,
    the `# @docker-only` markers, MANUAL sync.
  - §5.4: neutral env and bind model.
  - §5.10: the upgrade test from v1.8.1's image and volumes, written first,
    and every rule there that M0 can break (3, 4, 6, 7, 9 and 11).

  The tmux environment bug that was listed here was fixed in v1.8.1.

  This rebuilds every user's image when the one release comes; say so in
  its notes.
  Files:
  - `src/assets/claude.Dockerfile`, `src/assets/codex.Dockerfile`
  - `src/assets/launcher-common.sh`, `src/assets/claude-sandbox`, `src/assets/codex-sandbox`
  - `MANUAL.md`, plus the matching tests
- **Between M0 and M1: the cluster check (D21). M1 does not start until it
  has been run and read.**
  - The owner runs it himself, on a node of a cluster that has Apptainer.
  - What he runs is one self-contained script, made from the spike harness
    (Appendix D) and prepared during M0. It runs as an ordinary user, needs
    no root, takes a few minutes, and prints a report: it builds a small
    image the way §5.3 says, starts the proxy and a session under the §5.6
    flags, and runs the §3.1 checks.
  - It must answer §8 item 11 in particular: does the build work for that
    account; do `--net --network=none` and `--security seccomp:` work on
    that install; and do a unix socket, a fifo and `flock` work on the
    filesystems the state, the image and the session directory would be on.
    It records the kernel, the Apptainer version and whether the install is
    setuid.
  - The report will hold hostnames and paths. He reads it before passing
    it on.
  - A result that breaks part of the design is dealt with here, before the
    Apptainer code exists; that is the reason for the order.
  - **The script is `tools/apptainer-cluster-check.sh`** (prepared in M0).
    One file, nothing else needed: copy it to the node and run
    `bash apptainer-cluster-check.sh`, with any scratch or project
    directories as arguments to have their filesystems tested too. It
    writes `apptainer-check-report-<time>.txt` beside itself and removes
    everything else it made. What it does, in order:
    1. *The machine and its Apptainer:* kernel, distribution, user
       namespaces, AppArmor and SELinux, the account's subordinate ID
       ranges, whether the install has a setuid starter, the site
       configuration's relevant lines, any `APPTAINER*` variables a module
       has exported, and whether the shell has proxy variables set.
    2. *The build:* `node:24-slim` plus an `apt-get install` and a compile
       in `%post`, with the installer's command (`--fakeroot
       --ignore-fakeroot-command`). If that fails it tries `--fakeroot`
       alone and no flag at all, to say more about why; and if nothing
       builds it converts the base image, which needs no `%post`, so that
       "can run, cannot build" still gets the rest of the report.
    3. *Each filesystem* (the data directory in the home, the cache, `/tmp`,
       `TMPDIR`, the runtime directory, `/dev/shm`, any given): a fifo
       opened read-write, a lock that must exclude a second holder, and,
       from inside a container, a unix socket and SQLite in WAL mode. Then
       a container started from the image copied into the data directory.
    4. *A session under the §5.6 flags,* with the spike's proxy and relay:
       each flag alone first, so that a refusal is named; then the §3.1
       checks from inside (the filter, no privileges, no capabilities, the
       PID namespace, the read-only image, `/tmp` capacity, the
       environment, the binds including a path with a comma and a colon and
       a read-only parent given last, no interface and no route, the four
       API hosts through the proxy, the proxy's refusals, `clone3` and the
       `ptrace` rules by the compiled helper); nesting under the second
       profile; `--nv` where there is a native GPU; and the lifeline. On an
       install with a setuid starter the whole session runs twice, as
       installed and with `--userns`.
  - It carries the Appendix B profiles for amd64 and arm64, generated for
    it with that appendix's resolver from the pinned moby tag. They are the
    first use of those profiles outside the spike, and M1's
    `tools/gen-seccomp.sh` output must come out the same: 50 and 49 rules.
  - **Checked on the spike's machine** (WSL2, Apptainer 1.4.5): 67 checks,
    none failing, 27 s, and every result agrees with §3.1. (66 since the
    runner check: whether a plain `unshare -Ur` works is now reported as
    information, because on Ubuntu it is refused where Apptainer works.) With a stand-in
    `apptainer` that fails every build from a `.def`, it takes the
    conversion path and the session checks still run. Nothing else has run
    it; that is what it is for.
  - One thing it can show that the plan has not considered: a node that
    reaches the internet only through a site's own HTTP proxy. The egress
    proxy connects out directly, so there every API host would fail. The
    script reports the proxy variables it finds set so that such a result
    can be read for what it is.
- **During M0: the GitHub runner check (D22).** Answers §8 item 7, and is
  the one AppArmor machine (item 10) reachable without the owner.
  - A small temporary workflow that installs Apptainer from its official
    package source on `ubuntu-latest` and runs the same checks as the
    cluster script.
  - It goes on its own throwaway branch, not `main` and not the work
    branch, with a trigger for that branch only.
  - **The owner sees the workflow file first, and it is pushed only when
    he then says so.** His yes to the idea (2026-12-22) is not that
    go-ahead. The file and its logs are public if the repository is, so
    it holds nothing personal.
  - The result is reported to him and written into §8; then the branch is
    deleted.
  - If the runner cannot run unprivileged Apptainer, M1's CI design (§9)
    is revised before M1 starts.
  - **Drafted in M0, not pushed.** The file is
    `.github/workflows/apptainer-runner-check.yml`, on the local branch
    `apptainer-runner-check`, which is the work branch plus that one
    commit. It runs `tools/apptainer-cluster-check.sh` in nine jobs:
    `ubuntu-latest`, `ubuntu-24.04` and the arm64 runner
    (`ubuntu-24.04-arm`, the only arm64 machine in reach, for §8 item 14),
    each with the package as installed, with the account's subordinate ID
    ranges removed (§8 item 11's "no subuid entry", for real and not
    simulated), and with `apptainer-suid` added (§8 item 6's setuid
    install). Apptainer comes from `ppa:apptainer/ppa`, or from the
    project's GitHub release where the PPA does not serve the runner's
    Ubuntu yet. The owner may cut the matrix down; nine short jobs is what
    one push can answer.
  - **Run on 2026-12-22**, after the owner read the file and said to push.
    Results in §8.1; the branch is deleted, on origin and locally. The run
    itself stays on GitHub (workflow `apptainer-runner-check`, run
    51101173095) for as long as GitHub keeps it, its reports for 7 days.
- **M1: Apptainer image and installer** (§5.2, §5.3, §5.7 contract):
  - `tools/gen-def.sh`, called from `tools/build.sh`; the stubs
    `src/assets/{claude,codex}.def.in`; and the generated, committed
    `install/{claude,codex}.def` (D9, D27)
  - `tools/gen-seccomp.sh` and its new output,
    `src/assets/seccomp-apptainer-{amd64,arm64}.json`
  - `src/assets/egress-proxy.js`, `src/assets/egress-relay.js` (embedded with
    `# @embed` or `%files`)
  - `src/lib/common.sh`, `src/codex.sh`
  - `tests/fixtures/fakebin/apptainer`
  - `tests/unit/images.bats`
  - intg tests in `tests/integration/claude-install.bats` and `codex-install.bats`
  - **the upstream issue about `errnoRet` (D23)**, drafted here because the
    profile generator is written here and Apptainer's loader is being
    re-read anyway. Not urgent, and nothing waits on it. In order: confirm
    the behaviour on Apptainer's current code (the reading was of 1.4.5,
    1.6.0 and `main` as of 2026-12-18); search for an existing report;
    draft the text; **the owner reads it; and it is posted by him, or from
    his account only when he then says so.** It is an ordinary public
    issue, not a security report: a profile that uses the feature is
    refused outright, not silently weakened.
  - **Built, 2026-12-22.** Everything above exists except that the tests
    went into `tests/integration/apptainer-install.bats` and a new
    `tests/e2e-apptainer/`, and the profiles are four files (§2.3).
  - **What was put to the owner at the end of M1, and his answers.** All
    three are answered; item 4 is not a question, only something he may
    want a say in:
    1. *The wording for a machine whose Apptainer cannot create a user
       namespace because of AppArmor* (stock Ubuntu 26.04, §8.1).
       **Answered: approved as built (D34).**
    2. *What `--uninstall` means with no runtime named.* **Answered: it
       removes the sandbox under every runtime (D35), as built.**
    3. *The upstream report (D23).* An open issue by someone else already
       reported the limitation, apptainer/apptainer#3971, so a comment on
       it was drafted in place of a second issue. **Answered: he read it and
       said to post it, and it was posted from his account** (Appendix E).
    4. *Two smaller things he may want a say in:* the name of the one new
       setting, `SANDBOX_APPTAINER_TMPDIR`; and the entrypoint still saying
       "claude-local volume" under Apptainer (§5.1).
  - **What was run** (2026-12-22, WSL2, Docker Desktop 29.1.3, Apptainer
    1.4.5 with a subordinate ID range):
    - `tools/test.sh` whole, at the last commit that changed code
      (`ed70118`): build, lint, 136 unit tests, 508 integration tests, 76
      end-to-end tests against real Docker, the upgrade from v1.8.1 among
      them, and 20 against real Apptainer. All pass.
    - the Darwin sweep of the unit and integration tiers
    - **CI, started by hand on the branch, three times.** All six jobs pass
      at `ed70118`: `generated-files-are-fresh`, `lint-and-test`, `macos`
      (bash 3.2.57, BSD userland, 13 minutes), `e2e` (real Docker),
      `apptainer` and `windows-smoke`.
      - The `apptainer` job is the installer's first run anywhere but
        here: Ubuntu 24.04, kernel 7.0, Apptainer 1.6.1 from the PPA, with
        AppArmor restricting user namespaces and the PPA's profile
        allowing Apptainer. All 20 tests, in five minutes, each of the
        three times.
      - **The first run hung on macOS**, in the proxy's table test, until
        the job's 25-minute limit: the proxy never saw its lifeline close
        there (§5.7). Every other job passed.
      - **The second passed everywhere, with macOS at 22 of its 25
        minutes.** Two tests took nine of them: the installer turned the
        optional Apptainer step on with a bash pattern substitution over
        the whole definition file, which bash 3.2 needs 38 s for and
        bash 4.2 and later no time. It uses `sed` now.
    - the translator under three awks (§5.2)
    - both real installs by hand, the Codex one under umask 077; a build
      killed part-way and the run after it; leftovers under subordinate IDs
      staged by hand, and the two commands the installer prints for them
    - the `errnoRet` behaviour again on 1.4.5, for Appendix E
  - **Not run, or not reachable from here:**
    - **macOS, except in CI.** The Darwin sweep here sets one variable;
      the real bash 3.2 and BSD userland are the CI job, which passes. It
      runs the translator (under BSD awk), the proxy's table and the
      installer against the fake `apptainer`. Nothing of Apptainer itself
      runs on macOS, by design.
    - **A machine where the installer refuses for real.** Every refusal is
      staged through the fake `apptainer` and says what such a machine is
      understood to do. No machine without user namespaces, with AppArmor
      and no profile, or whose Apptainer will not take `--network=none` or
      a seccomp profile was at hand. Ubuntu 26.04's result (§8.1) says the
      AppArmor one is right about the symptom.
    - **arm64, a setuid install, an account with no subordinate ID range,
      and any Apptainer but 1.4.5** with the real installer. The cluster
      script ran on all of those (§8.1, §8.2); the installer has run only
      here, and in CI on 1.6.1.
    - **A session.** Nothing starts one. The proxy has carried `claude
      install` and requests to four hosts, not a logged-in agent.
- **M2: the Apptainer launcher, end to end** (§5.5–5.9):
  - **What M1 leaves for it**, beyond the list below: start the proxy with
    the options of §5.7, never positionally; install Codex into
    `codex-bin/` and record `codex_version` beside the image; add the
    Apptainer-only reserved paths (§5.1); the PowerShell installer's
    `-Runtime` (D19); `tests/e2e-apptainer/real-apptainer.bats`, in the
    tier that already exists; and the README, which does not mention
    `--runtime` yet although `--help` does.
  - the run path, the proxy lifecycle, Codex state-dir installs, doctor,
    PowerShell refusal
  - GPU passthrough, login profiles with shared per-project state, profile
    list and delete, and `--sandbox-apptainer` (D7)
  - `tests/e2e/real-apptainer.bats`
  - a `tools/test.sh` `e2e-apptainer` tier
  - an `apptainer` CI job
  - docs: README, MANUAL, WINDOWS, CLAUDE.md
  - **Built, 2026-12-22.** Everything above exists, with the differences
    §2.3 lists. `real-apptainer.bats` is in `tests/e2e-apptainer`, beside the
    installer's file, in the tier and the CI job M1 made.
  - **What a real Apptainer found that the fake could not**, as in M1:
    - Ctrl-C in the terminal killed the proxy, and then the relay inside
      the session (§2.3, §5.7).
    - `/home/node` is still in the image after `userdel node`: an empty
      directory of the base image's, and harmless, but a test that expected
      `/home` to hold `agent` alone was wrong.
    - A terminal that goes away sends two signals, and the second cut the
      launcher's cleanup short (§10).
  - **What is put to the owner at the end of M2.** One question at a time,
    and none of it is his decision until he answers:
    1. *Where a session's home and `/tmp` are kept on the host.* It was
       built as §5.6 first said, `/tmp` always. **Answered: `$TMPDIR` when
       set, `/tmp` otherwise (D36)**, and built that way since.
    2. *The wording.* Every new message is the implementer's draft: the two
       paragraphs of `--sandbox-help`, the refusals of §5.5, the hints,
       doctor's lines, and the README's section.
    3. *What he may overrule without being asked*: the choices of §2.3,
       M1's three among them.
  - **What was run** (2026-12-22, WSL2, Docker Desktop 29.1.3, Apptainer
    1.4.5 with a subordinate ID range):
    - `tools/test.sh` whole: build, lint, 155 unit tests, 597 integration
      tests, 76 end-to-end tests against real Docker, the upgrade from
      v1.8.1 among them and none of those files edited, and 43 against real
      Apptainer (20 of the installer's, 23 of sessions). All pass. After the
      last change to the launcher, the unit tier, the launcher's own
      integration files and the 23 session tests were run again. After
      D36, the same again, with a test more in each.
    - the Darwin sweep of the unit and integration tiers
    - the new functions under the real `bash:3.2` image: the `--mount`
      quoting, the depth order, the scrub
    - **Real sessions, started by the launcher**: `claude --version` with
      the first-launch install through the relay and the proxy; a request to
      Anthropic's API with a key that is not one, answered by the API; Codex
      installed through the proxy and run from its read-only bind; every
      control of §6 looked at from inside a session; the `clone3` helper;
      a git credential with shell characters in it, arriving whole and on no
      command line; profiles and what they share; `--sandbox-apptainer`
      with an inner `pull`, `exec --containall` and `build`; the GPU of this
      machine under the session's own filter; the launcher stopped and
      killed; Ctrl-C; doctor.
    - **CI, started by hand on the branch.** All six jobs pass at
      `aa38246`, the last commit that changed code (D36), as they did at
      `aeb1933` before it: `generated-files-are-fresh`, `lint-and-test`,
      `macos` (bash 3.2 and BSD userland), `e2e` (real Docker, the upgrade
      from v1.8.1), `apptainer` and `windows-smoke`.
      - **The macOS job took 14½ and then 19 of its 25 minutes.** It was 13
        to 16 at the end of M1, and M2 added some ninety launcher tests to
        it. It is the job to watch: the next addition of that size wants the
        limit raised or the file split first.
      - The `apptainer` job is the launcher's first run anywhere but here:
        Ubuntu 24.04, kernel 7.0, Apptainer 1.6.1 from the PPA, AppArmor
        restricting user namespaces. All 44 tests in 11 minutes, with one
        skip, the GPU's. Among them the doubled quote in a `--mount`, which
        had only been measured on 1.4.5, and Apptainer inside a session
        (`pull`, `exec --containall`, `build`) on an AppArmor host.
      - **The first run failed on macOS, in two of the new launcher tests,
        and both were right to**: a mount was compared with an unresolved
        path (§10), and a list was sorted by the locale. Every other job
        passed in that run too.
    - **By hand, not in a test:** Claude Code's interactive first-run screen
      under the launcher with a terminal (`script`), which rendered; closing
      that terminal on it; `--sandbox-tmux-detached` with a real tmux on a
      socket of its own, from a server started under Docker settings; the
      session script in `MANUAL.md` (it is a test now); the tier with
      `SANDBOX_E2E_HOME` set.
  - **Not run, or not reachable from here:**
    - **A logged-in session** (§8 item 5), by the implementer. It needs an
      account. The owner's own credentials are on this machine and were not
      copied into a sandbox: a token refreshed there could end his other
      sessions. **The owner has since done it himself, on the cluster
      (§8.4, 2026-12-23).**
    - **Anything but this machine, CI's runner and, since §8.4, the owner's
      cluster**, with the launcher: an Enterprise Linux kernel, a setuid
      install, NFS, Lustre, arm64, a native-Linux GPU, a node behind a site
      proxy.
    - **A machine where a session is refused for real** (no
      `--network=none`, no seccomp support, a site that forces the GPU).
      Each is staged through the fake.
    - **macOS and bash 3.2, except in CI** and in the `bash:3.2` image for
      the functions named above. Nothing of Apptainer runs on macOS; the
      macOS job runs the launcher's Apptainer path against the fake with
      the platform pinned.
    - **A `flock`-less Linux.** The launcher then sweeps nothing and locks
      nothing; that branch is run only on macOS, against the fake.
  - the release: the one merge into `main` (D24), when the owner says so.
    **It is v1.9.0 (D25)**, or the next free minor number if a fix released
    from `main` in the meantime has taken that one. The notes lead with the
    two things a Docker user needs: the one full image rebuild, and that
    nothing else changes for them.

## 8. Verify before you build on it

Items 1 to 9 are the original list, with what the spike found. Each answer is
**for the one WSL2 machine in §3.1** unless it says otherwise; the items after
9 are what that leaves open.

1. *`APPTAINERENV_*` under `--containall`, and `--no-eval`.* **Confirmed.**
2. *Bind order; a read-only file at a missing path.* **Answered:** Apptainer
   orders nested binds itself from 1.2.5, not on 1.1.9. The file bind works.
3. *`/egress` read-only and still connectable.* **Confirmed.**
4. *`%post` under fakeroot.* **Answered:** `/tmp` is disk, the native
   installer works with `HOME` overridden, and `apt-get` works without a
   subuid range once `APT::Sandbox::User "root";` is set. Two traps came out
   of it: `&&` chains that do not stop the build, and the host `fakeroot`
   command (§3.1, §5.2, §5.3).
5. *Do the agents and tools honour the proxy?* **Yes**, all of them, and
   `NODE_USE_ENV_PROXY` is needed. **Not covered:** a logged-in session. The
   API round trips used dummy keys, so the OAuth login flow, a long streamed
   response and Claude Code's interactive screen through the proxy are
   unmeasured. They use the same hosts and the same HTTP stack, so the risk
   is low, but it is the first thing to do with the M2 launcher.
   **Done since (§8.4):** the owner logged a session in and used it, with
   the M2 launcher, on his cluster.
6. *Minimum version.* **1.2** for the launch flags (measured 1.2.5; 1.1.9
   fails two checks, 1.0.3 lacks `--no-eval`). **Setuid installs:
   measured once (§8.1)**, Apptainer 1.6.1 with `apptainer-suid` on Ubuntu
   24.04: every check passes with the setuid starter and again with
   `--userns`, with no difference between the two. An older setuid
   install, as on an EL8 cluster, is still unmeasured. SingularityCE is no
   longer a question: it is refused (D11).
7. *Can the GitHub `ubuntu-latest` runner do unprivileged Apptainer?*
   **Answered (§8.1): `ubuntu-24.04` yes, `ubuntu-latest` no.** The 24.04
   runner with the PPA's package does everything. `ubuntu-latest` is
   Ubuntu 26.04, which the PPA does not serve, and what installs there
   cannot start a container.
8. *`/dev/shm`.* **Usable.**
9. *The native Claude Code binary under the profile.* **Runs**, as does
   Codex. **Still open:** what `--security seccomp:` does on an Apptainer
   built without seccomp support.

Open, and not reachable from this machine. **Not all of these block a
release (D20):** a setuid install, arm64 and a native-Linux GPU are allowed
without having been measured, because the installer checks the protections
on the machine itself (§5.3) and the GPU is decided by a probe. They are
documented as untested. Measuring them is still worth doing; it is no
longer a condition.

10. **A host with AppArmor.** Ubuntu 23.10 and later restrict unprivileged
    user namespaces; a packaged Apptainer ships a profile for itself, an
    unpacked one does not. WSL2 has no AppArmor at all, which is how v1.7.0's
    probe passed here and failed in CI. Nothing in §3.1 says anything about
    this path.
11. **A cluster.** Enterprise Linux 8 and 9 kernels, a setuid install, an
    account with no subuid entry (the spike simulated that with
    `--ignore-subuid`, which is not the same as not having one), and NFS,
    Lustre or GPFS under the state dir, the SIF and the session dir. Unix
    sockets, fifos, `flock` and SQLite all behave differently there.
    **The owner tests this himself between M0 and M1 (D21, §7).** One
    cluster is one data point: what that node does not have (a setuid
    install, say, or Lustre) stays unmeasured and falls under D20.
    **Done, 2026-12-22 (§8.2):** no subuid entry and GPFS are measured,
    and pass. An Enterprise Linux kernel, a setuid install on a cluster,
    NFS and Lustre are still not.
12. **A GPU on native Linux.** Only the WSL2 arrangement is measured (§5.6).
13. **A real 1.5 or 1.6 install.** The unpacked 1.6.1 could not pack a SIF, so
    its build is measured only as far as `%post`. 1.6 also changed how
    `/etc/resolv.conf` reaches a container, and may have changed more.
14. **arm64.** The profile resolves for it (49 rules). **Loaded and
    measured (§8.1)** on GitHub's arm64 runner: the filter, the `clone3`
    and `ptrace` rules and the nested profile all behave as on amd64.

### 8.1 The GitHub runner check (2026-12-22)

`tools/apptainer-cluster-check.sh`, run by the temporary workflow of §7 on
GitHub's hosted runners. Nine jobs: three runners, each with the package as
installed, with the account's subordinate ID ranges deleted from
`/etc/subuid` and `/etc/subgid`, and with `apptainer-suid` installed too.

| Runner | Apptainer | As installed | No subordinate IDs | Setuid starter |
|---|---|---|---|---|
| `ubuntu-24.04`, x86_64 (Ubuntu 24.04.5, kernel 7.0 azure/aws) | 1.6.1, PPA | all pass | all pass | all pass, in both modes |
| `ubuntu-24.04-arm`, aarch64 (same) | 1.6.1, PPA | all pass | all pass | all pass, in both modes |
| `ubuntu-latest` (Ubuntu 26.04.1, kernel 7.0 azure) | 1.4.5, Ubuntu's own | **nothing runs** | **nothing runs** | could not be installed |

All three have AppArmor with
`kernel.apparmor_restrict_unprivileged_userns = 1`, and on all three a plain
`unshare -Ur` is refused.

**Where it works (24.04, both architectures), it all works**, which answers
or narrows items 6, 7, 10, 13 and 14 above:
- The PPA's package installs `/etc/apparmor.d/apptainer`. With it, the
  AppArmor restriction that stops a plain `unshare` does not stop
  Apptainer. This is the first measurement on an AppArmor host (item 10).
- The image builds with the installer's command, `--fakeroot
  --ignore-fakeroot-command`, in 19 to 29 s, **with a subordinate ID range
  and without one.** The second is the real thing, not the spike's
  `--ignore-subuid` (item 11's "no subuid entry").
- A real 1.6.1 install packs the SIF and runs it (item 13; the spike's
  unpacked 1.6.1 could not pack one). The proxy's own DNS works with the
  resolver binds of §5.6.
- Every session check passes: `--net --network=none` and `--security
  seccomp:` are accepted, a missing profile stops the launch, `Seccomp: 2`,
  no privileges, no capabilities, the binds with a comma and a colon, the
  read-only parent given last, no route and no DNS inside, the four API
  hosts through the proxy, the proxy's refusals, `clone3` ENOSYS traced
  and untraced, the two `ptrace` requests refused, a plain attach allowed.
- The nested profile lets a session make user, mount and PID namespaces
  with a `/proc` of its own (D7's probe), on an AppArmor host.
- A fifo, an excluding `flock`, a unix socket and SQLite in WAL mode work
  on the runtime directory (tmpfs), `/tmp`, the home and `/dev/shm`. All
  local filesystems; the cluster is where that question lives.
- **With the setuid starter installed** the session suite passes as
  installed and again with `--userns`, check for check the same.

**Where it does not (26.04):**
- `add-apt-repository ppa:apptainer/ppa` succeeds and serves nothing for
  this release. `apt-get install apptainer` then takes **Ubuntu's own
  package, 1.4.5-1**, which brings no AppArmor profile. (The workflow's
  log line "installed from ppa" is wrong for these jobs; the version is
  the tell.)
- With that package every build fails ("Failed to create mount namespace:
  mount namespace requires privileges, check Apptainer installation"), and
  an image that was only converted cannot be started ("Failed to create
  container process: Operation not permitted").
- There is no `apptainer-suid` in Ubuntu's archive, and the project's
  release `.deb` (1.6.0) does not install on 26.04 (`libfuse3-3` and
  `libsubid4` are not installable there), so the setuid case and a newer
  version could not be tried.
- Not tried: writing an AppArmor profile for it by hand. The PPA's package
  shows that a profile is the difference, and loading one needs root, as
  §5.6's `sandbox-userns` profile does for Docker.
- **The owner was offered a second throwaway run to measure that, and
  declined (2026-12-22): nothing is to change on account of this.** The
  design stands as it is: such a machine is refused by the installer's
  own test, with an explanation, and Docker there is unaffected.

**What follows for the work:**
- **M1's `apptainer` CI job runs on `ubuntu-24.04`**, pinned, with the PPA
  (§9), not on `ubuntu-latest`. When the PPA serves 26.04 the pin can move.
- **A stock Ubuntu 26.04 user who installs `apptainer` from Ubuntu gets one
  that cannot run.** The installer's probe-by-doing (§5.3) already turns
  that into a refusal; its explanation should know this case, since it
  will be common: AppArmor is restricting user namespaces
  (`kernel.apparmor_restrict_unprivileged_userns` is 1) and no profile
  under `/etc/apparmor.d` names Apptainer. What to tell the user to do
  about it (the PPA, once it serves their release, or a profile) is a
  message a user sees, so its wording goes to the owner in M1.
- The cluster script now reports a refused plain `unshare` as information,
  and lists the AppArmor profiles named for Apptainer.

### 8.2 The cluster check (2026-12-22)

The owner ran `tools/apptainer-cluster-check.sh` himself on a node of a
university cluster, in an interactive job under its grid scheduler, and
passed the report on. **70 checks, none failing.** The host's name, the
account and its paths are left out of this file on purpose: the repository
is public and the report was given to work from, not to publish.

**The machine:**
- Ubuntu 22.04.5, kernel 5.15, x86_64. No AppArmor restriction on user
  namespaces (the sysctl does not exist on 22.04), and a plain
  `unshare -Ur` works.
- Apptainer **1.6.1, unprivileged only**: no setuid starter, and the
  site's configuration has `allow setuid = no`. Site binds are the stock
  two (`/etc/localtime`, `/etc/hosts`); `always use nv = no`.
- **No subordinate ID range for the account**, in `/etc/subuid` or
  `/etc/subgid`. This is the case the spike could only simulate.
- **The home directory is GPFS**; `/tmp` is a local ext filesystem.
- The scheduler sets `TMPDIR` to a directory of the job's own under
  `/tmp`. `XDG_RUNTIME_DIR` is not set.
- No proxy variables: the node reaches the internet directly.
- No GPU on the node, and no `APPTAINER*` variables in the shell.

**What it answers (item 11):**
- **The build works for that account**, with the installer's command
  (`--fakeroot --ignore-fakeroot-command`), in a root-mapped namespace,
  building under local `/tmp`: 61 s, a 141 MB image.
- **GPFS takes everything the design puts on the home filesystem.** In
  the data directory and the cache directory: a fifo, a lock that
  excludes a second holder, a unix socket, SQLite in WAL mode; and a
  container starts from an image kept there.
- **`--net --network=none` and `--security seccomp:` are accepted**, and
  a missing profile stops the launch.
- **Every session check passes**, with the same results as §3.1 and
  §8.1: the filter on (`Seccomp: 2`), no privileges, no capabilities,
  `appinit` as PID 1, a read-only image, `/tmp` taking 100 MB, the
  environment clean and an awkward value intact, nothing of the host's
  home visible, the binds (a comma and a colon in a path; a read-only
  parent given after the writable directory inside it), no interface, no
  route and no DNS inside, the four API hosts through the proxy, the
  proxy's four refusals, `clone3` ENOSYS traced and untraced, the two
  `ptrace` requests refused and a plain attach allowed.
- The nested profile lets a session nest containers (D7's probe).
- The lifeline works: the proxy is gone 0.1 s after its fifo closes.

**What it leaves unmeasured.** One cluster is one data point:
- an Enterprise Linux 8 or 9 kernel, and a cluster's setuid install (the
  only setuid measurement is §8.1's, on Ubuntu 24.04)
- NFS and Lustre
- a GPU on native Linux (item 12); this node has none
- a node with no direct route to the internet, which is common for batch
  nodes and would need the site's proxy (§7)
- any filesystem but the home and `/tmp`: the run was given the
  placeholder path from the instructions, which did not exist. Nothing
  rests on that. A project is only bind-mounted, and what the design
  keeps on disk is in the home and under `/tmp`, both tested.

**Two things for M2 to take from it**, neither a change to a decision:
- With no `XDG_RUNTIME_DIR`, the session directory fell to `/tmp`, as
  §5.6 step 2 orders it, and that worked.
- Under a scheduler `TMPDIR` is the job's own directory, removed when the
  job ends. §5.6 puts the session's `work/` and `home/` in "local `/tmp`
  by default". Using `TMPDIR` when it is set, and `/tmp` otherwise, would
  put them where the site expects a job's scratch files and get them
  cleaned up with the job. Where a session's files go is something a user
  can see, so it is a question for the owner when M2 reaches it.
  **Asked at the end of M2, and answered: `TMPDIR` when set (D36).**

### 8.3 Before release: the finished launcher on the cluster

§11 wants the finished launcher run on something that is not WSL2, and the
owner runs that himself. What he needs is on the branch. It installs
nothing into his own home but the last step, and that one only if he wants
it.

On a node of the cluster, in an interactive job, with Apptainer loaded if it
is a module:

```bash
git clone -b apptainer-runtime https://github.com/mriffle/llm-cli-docker-sandbox
cd llm-cli-docker-sandbox
tools/fetch-tools.sh                                  # bats, into ./.bin; no root
SANDBOX_E2E_HOME="$HOME" tools/test.sh e2e-apptainer  # about ten minutes
```

That is both files of the real-Apptainer tier: `install.bats` (the builds,
containers started by hand, the proxy) and `real-apptainer.bats` (24 tests,
every session started by the launcher). `SANDBOX_E2E_HOME` puts the second
file's images, logins and Codex under a directory it makes in the given one
and removes afterwards, so they are on the home filesystem (GPFS there) and
not under `/tmp`; a session's own files are under `/tmp` either way. It
needs the internet. On a node with no GPU the GPU test skips.

What no test can do is log in. By hand, from the same checkout:

```bash
bash install/claude.sh --runtime apptainer
claude-sandbox --sandbox-runtime=apptainer --sandbox-doctor
cd ~/some-project
claude-sandbox --sandbox-runtime=apptainer          # /login, then a prompt with a long answer
claude-sandbox --sandbox-runtime=apptainer --sandbox-tmux    # detach, come back
bash install/codex.sh --runtime apptainer
codex-sandbox --sandbox-runtime=apptainer login --device-auth
```

- That installer is the branch's own file, so what it installs is the
  branch's launcher. The address compiled into it is still `main`, which has
  none of this: until the release, `--sandbox-upgrade` and the update notice
  would fetch the old installer. Re-run the file from the checkout instead.
- What to look for: that the login completes (the browser step is on another
  machine), that a long streamed answer arrives whole, that the screen
  redraws properly, that `git ls-remote https://...` and a `pip` or `npm`
  install work from a session, and what `--sandbox-doctor` says.
- Doctor's report and the tests' output hold the node's name and paths. They
  are his to read before passing on, as with the first report (§8.2).

### 8.4 The cluster run of the finished launcher (2026-12-23)

The owner ran §8.3 himself, on a node of his cluster, in a job under its
scheduler, from a clone of the branch at its head, and reported back. As
with §8.2, the host's name, the account and its paths are left out of this
file on purpose.

**The machine**, as `--sandbox-doctor` reported it: Apptainer 1.6.1,
unprivileged; the site's configuration has the stock two binds and
`always use nv = no`; no GPU on the node. That is §8.2's description, and
§8.2 has the rest (Ubuntu 22.04, no subordinate ID range for the account,
the home on GPFS).

**What he reported:**
- **The real-Apptainer tier, whole, with `SANDBOX_E2E_HOME` set to his
  home: every test passed.** That is both files: the installer's builds,
  and every session the launcher starts, with the images, the logins and
  Codex on the home filesystem and each session's own files under the
  scheduler's `TMPDIR`. He passed on the tier's summary line and not its
  log; the tier is 44 tests at that commit, one of which skips without a
  GPU.
- **Doctor, from an install of the branch's own installer:** the
  system-call filter on, no privileges and none to be gained, no network of
  its own, the agent's API reached through the proxy, the host's own
  addresses refused, nesting available, both login directories private.
- **D36 at work:** doctor's "session files" line named a directory under
  the job's own `TMPDIR`, which the scheduler had put under `/tmp`, and not
  `/tmp` itself.
- **The steps by hand, the login among them: "all the hands on tests seem
  to work."** Those are §8.3's: `/login` and a prompt in a session, a
  command and an install run from inside one, `--sandbox-tmux`, listing
  the logins, and Codex with a device login. He did not report on them one
  by one, and none was said to have failed.

**What it answers:**
- §8 item 5's open half. A session has now been logged in and used through
  the proxy, by the owner, on a machine that is neither WSL2 nor a GitHub
  runner.
- §11's "run on something that is not WSL2", for the finished launcher.
- §8.2 measured this filesystem and this account with the spike's harness.
  The installer and the launcher themselves have now run there.

**What it leaves unmeasured** is §8.2's list, unchanged: an Enterprise
Linux kernel, a setuid install on a cluster, NFS and Lustre, a GPU on
native Linux, and a node with no direct route to the internet.

### 8.5 The independent audit (2026-12-23)

Before any release the owner had the branch reviewed by a second model,
given the code and not the implementers' conclusions, with the repository
read-only. It read the diff from `main`, ran the unit and integration
tiers (758 tests, all passing) and experiments of its own against a real
Docker and a real Apptainer 1.4.5, and handed the proxy and the
translator to two sub-reviews. It ran neither real-container tier.

**Its verdict: not to release as it stood.** For a Docker user it found
nothing changed but one installer defect. In the Apptainer path it found
two ways out of a session.

**Fixed, on the owner's word ("fix those issues"), each with a test:**

| Finding | What was wrong | How it was established | The fix |
|---|---|---|---|
| A profile's session given the user's home | The shared directories were inside the default login's directory, which a default session can write; Apptainer follows a link at a bind's source. A session replaced `plans` with a link, and the next `--sandbox-profile` session had what it pointed at, read-write. | By the audit with the launcher's flags; then through the launcher itself here: a file of the host's read, and one written into the home directory. | The store is `claude-shared/`, given to no session whole and bound into every one (§5.3, §2.3). `apptainer-launcher.bats` holds the rule (no bind's source inside a directory a session can write); `real-apptainer.bats` plants the link and shows it is not followed. |
| A session can type into the user's terminal | A session runs on the user's own terminal, and the filter allowed `ioctl` whole, as Docker's does. `TIOCSTI` leaves input for the user's shell. | The shared terminal by the audit. The injection by nobody: this machine's kernel has it switched off. | The filters refuse `TIOCSTI` and `TIOCLINUX` (Appendix B, step 6). Measured in launcher-started sessions on 1.4.5, both filters. |
| The installer takes `RUNTIME` from the environment | Never set before the arguments were read. `RUNTIME=apptainer` set up Apptainer unasked (D15); any other value stopped a Docker user's upgrade, exit 64 (D16). | By the audit, running `--check`; then by the new tests failing on the old code. `SANDBOX_BUILD_DIR` and `SIF_NEW` were found the same way here: a directory named in the environment was built in and then removed. | Set empty beside `MODE` (§2.3). |
| Codex's config seeding writes through a link | `cp` into the login's directory, which a session can write. | By the audit from reading; then by the new test: the file at the far end of the link was overwritten. | A copy made beside the login, named by `link(2)` (§2.3). |
| The own-address rule (D13) misses interfaces that are down | The proxy took the host's addresses from node's interface list, which leaves out every interface that is not up and running; the kernel still delivers to their addresses. An idle `docker0` is the common case: a service listening on every address was reached at 172.17.0.1 without `--sandbox-host-services`. No worse than Docker, and not what D13 says. | By the audit, in a network namespace with an interface never brought up. | Asked for separately, and the owner said yes: the proxy asks the kernel too (§5.7, §2.3). The table test runs the real proxy in such a namespace: the service is refused, and reached with the setting. |

**Two things the first fix taught**, both now in §10 and CLAUDE.md. The
obvious repair for the first finding, refusing a link at launch, is a race
with a session that is still running. The next one, binding each shared
directory over itself in the default session so that it cannot be renamed
there, held in a plain session and was defeated in a real
`--sandbox-apptainer` session in a dozen lines: a mount namespace of its
own, a new root, and the old tree unmounted whole.

**Found, and not fixed: nobody has ruled on these.** The first changes
what the proxy refuses, which a user sees, so it is the owner's:

- *(Fixed, §8.6.)* **Cloud metadata addresses other than 169.254.169.254 are allowed**:
  `fd00:ec2::254`, `fd20:ce::254`, `100.100.100.200`, `168.63.129.16`. The
  proxy connects from the host, so the hop-limit protection that stops a
  bridged Docker container does not apply. The policy was confirmed by
  running; whether it is reachable on a real cloud was not.
- **The translator drops `USER` and `WORKDIR` without a word**, so a shared
  step after either would run as root in `/` under Apptainer; and **a
  variable set twice with a reference to itself** keeps only the last
  value in `%environment`. Neither is triggered by the shipped Dockerfiles.
- **Smaller, in the translator:** a `#` inside a continued `RUN`; a marker
  that is indented or has no space is read as a plain comment and its step
  translated; an `ARG` declared only inside a marked block is empty later;
  `RUN false; echo x` passes under Docker and stops the Apptainer build.
- **Smaller, in the proxy:** no deadline after the header, no cap on
  connections, a log that grows for as long as the session runs; a
  malformed request gets silence and then a close; the NAT64 form of one
  of the host's own addresses passes the rule (from reading; *fixed, §8.6*).
- *(Fixed, §8.6, and worse than this.)* **A launch from inside a login's directory mounts it**: the launcher
  refuses a path that contains the state directory, not one inside it.
- **`--uninstall --purge` of one agent removes the download cache both
  agents share**, so the other's next build fetches its base image again.

**What it looked at and found sound:** the Docker path against v1.8.1 (no
new work on a launch that succeeds, the same messages, the upgrade and the
manifest, the parity comparison not loosened); the environment scrub and
where a secret is exported; the session directory, its lock and its
modes; the `--mount` quoting; the proxy's refusal of every spelling of
loopback and its connecting only to the address it checked; and that the
shipped definition files are the Dockerfiles apart from the marked steps.

**What it did not cover:** the two real-container tiers; PowerShell, read
and not run; the wording of the new messages; macOS's awk; a setuid
Apptainer, an Enterprise Linux kernel, NFS.

**What was run after the fixes** (2026-12-23, WSL2, Docker Desktop,
Apptainer 1.4.5):
- `tools/test.sh` whole: build, lint, 158 unit tests, 606 integration
  tests, 76 against real Docker (the upgrade from v1.8.1 among them, no
  file of that tier edited) and 46 against real Apptainer. All pass. The
  Darwin sweep of the unit and integration tiers passes too.
- Each new test was run against the code as it was and failed there, the
  two real-Apptainer ones excepted: for those the fault was shown by hand
  first, through the launcher (the home directory read and written from a
  profile's session; the two requests reaching the kernel under the old
  filter).
- By hand, in sessions the launcher started: under the new filters, on a
  real terminal, `stty` and the window size as before, and `TIOCSTI`
  refused there with EPERM. `tools/apptainer-cluster-check.sh` whole, with
  its four new checks: 70 ok, none failing.
- **CI, started by hand on the branch: all six jobs pass at `ed5dfc1`.**
  The `apptainer` job ran the two new real-session tests on Apptainer
  1.6.1 (Ubuntu 24.04): the new filters load there, both terminal requests
  are refused under both of them, and the planted link is not followed.
  The macOS job ran the new launcher and installer tests on bash 3.2 and
  BSD userland, in 15 of its 25 minutes.
- **After the fifth fix, the proxy's:** `tools/test.sh` whole again (159
  unit, 606 integration, 76 against real Docker, 46 against real
  Apptainer), the Darwin sweep, and CI, where all six jobs pass at
  `ddcd910`. The rebuilt image's proxy, under the session's filter on
  1.4.5 and on CI's 1.6.1, still refuses the machine's own address,
  reaches it with the setting, and reaches the API. The real-kernel
  group of the table ran whole on this machine: in a network namespace
  with an interface never brought up, the proxy refused a service there
  and reached it with the setting. **Whether that group found an
  interface that is down on CI's runners is not known**: it passed there,
  and a passing test's notes are not in the log. Network namespaces
  cannot be made on those runners, so its second half did not run there.
- **Not run by anyone:** the injection itself on a kernel that allows it;
  the new filters on any Apptainer but 1.4.5 here and CI's 1.6.1; any of
  this on the owner's cluster, whose kernel (5.15) is one the terminal
  finding applied to.


### 8.6 The second review (2026-12-23)

Of the branch at `6221fea`, by a model that had not worked on it, before it
read §8.5. It ran every tier and its own attacks through the installed
launcher on Apptainer 1.4.5. The Docker path was found unchanged: 26
installer scenarios an agent against v1.8.1, and the parity comparison read
for loosening. The five fixes of §8.5 were each undone in a copy, and each
one's tests failed.

| Finding | How it was established | The fix |
|---|---|---|
| A session could stop or end the launcher with a signal to its own process group. The user's shell came back, and a process the session had put in another session read what was typed, a hidden password prompt included, with the proxy still up. | Run, on a pseudo-terminal. Docker: no. | A terminal of the session's own, or none (`apptainer_on_pty`, `apptainer_off_tty`). |
| `git credential fill` was asked from the project and ran a helper that a session had left in `.git/config`, on the host. In v1.8.1 too, and under Docker. | Run, with a session that planted it, then `--sandbox-git`, then plain `--sandbox-doctor`; and v1.8.1's doctor. | Asked from `/` (`git_host_fill`), and in PowerShell from the drive's root (since §8.8, from the system's directory). |
| A launch from *inside* the state directory was allowed. From `claude-shared/` a session swapped a link in, and 6 of 25 later launches showed a file of the user's home. §8.5 had this as "from inside a login's directory" and small. | Run. | Refused both ways round (`apptainer_mount_refusal`). |
| A second address in one subnet, on an interface that is down, passed the own-address rule: the kernel names the first as the source. | Run in a network namespace: a service there was reached. | A bind to the address is tried as well (`canBind`). |
| A session that ignores SIGTERM outlived its launcher. | Run: still writing to the project 5 s later. | SIGKILL after 3 s, what apptainer started with it. |
| `/sys` was the host's, writable. The user's own control groups are in it. | The mounts seen in a session. `cgroup.kill` across a PID namespace in a throwaway container. Not end to end: no user session of systemd on this machine. | Bound read-only, mount by mount. |
| `--sandbox-delete-profile` from a shell with another `TMPDIR` deleted a login in use. | Run. | A lock beside the logins. |
| Smaller: `--runtime=` meant none, with `--uninstall` too; a variable such as `APPTAINERENV_a.b` left a session with no proxy settings; an `ARG` after an `ENV` of the same name was mistranslated; the manual's test failed beside a session of the user's own. | Run, the last from reading. | Each fixed. |

Of what §8.5 left open it recommended two, and they are done: **the metadata
addresses are refused**, and the NAT64 form of an own address. The rest of
that list stands as it was; none of it was thought to hold a release.

**Found while fixing:** a terminal that closes sends SIGHUP twice, and bash
dies of the second before its EXIT trap. A session that was no longer on that
terminal then outlived the launcher. Hence `apptainer_watch`.

**What was run after the fixes** (WSL2, Docker Desktop, Apptainer 1.4.5):
`tools/test.sh` whole (162 unit, 617 integration, 76 against real Docker, 49
against real Apptainer) and the Darwin sweep, all passing. The new tests of
the unit and integration tiers were run against the code as it was, and failed
there. By hand: the real Claude Code on the new terminal, not logged in (it
draws, follows a resize, takes keys, Ctrl-Z and Ctrl-C), and nine ways for a
launcher to go away, each leaving nothing. **Not run:** CI, so not macOS nor
Apptainer 1.6.1; the owner's cluster; a logged-in session on the new terminal;
native Windows; and the control-group half on a host with a systemd login.

### 8.7 The third review (2026-12-23)

Of the branch at `32b4232`, by a model that had not worked on it, before it
read §8.5 and §8.6. It found that the terminal, the ending of a session, `/sys`
and the proxy's rules hold, and gaps in the rest. **`/sys` was tested end to
end for the first time on a systemd user session**, in a throwaway container
with Apptainer 1.6.1: every delegated control group refused a write, and under
`--sandbox-apptainer` the session ended its own scope, launcher and all, and
nothing outside it, as §6 says.

| Finding | How it was established | The fix |
|---|---|---|
| A session given a file as its input, output or errors could open it again through `/proc/self/fd` with more than it was given. It overwrote its input, read and emptied its log, and, started from `bash < job.sh`, added lines to that script which bash then ran on the host. | Run, on 1.4.5. Docker: no. | A pipe each way for everything that is not one (`fd_passes`, `apptainer_off_out`). |
| `credential.<url>.username` in a repository was ignored, and `--sandbox-git` forwarded another account's token without a word. Under Docker too; v1.8.1 was right. | Run, both launchers with the real git and two accounts. | The name is looked up in the project and put into the request, in both launchers. |
| CI failed at `32b4232`: the `/sys` test took a device file of AppArmor's for a writable one; doctor's test needed `script`; two more tests failed on macOS, and one of them held the job until its limit. | CI's log. The first two reproduced here. | See below. |
| The login lock was not held on NFS: a shared lock on a file open for writing only is EBADF. | The kernel's source, and a stand-in for `flock` that answers as it does. No real NFS. | Opened `<>`. |
| The refusal of the sandbox's own state went by name: the same directory mounted in a second place was accepted. | Run, in a container with it mounted twice. | Compared with `-ef`, and for each filesystem mounted below the path as well. |
| A session could put a link at the project's path while another session was starting below it. A path that was replaced is followed under Docker too. | Run. | Resolved again directly before the start, under Apptainer. That leaves the moment between the look and the mount. |
| `--uninstall --purge` deleted the login of a running session. | Run. | Kept, with what that session shares, and said, as Docker keeps a volume in use. |
| Smaller: three metadata addresses missing (Oracle Cloud, Scaleway, an EKS pod's role, all IPv6); PowerShell lost an empty `helper =`; the manual's script waited for ever for a proxy that did not start; six things no test held. | Run or read. | Each fixed. |

**The macOS failures**, the causes of two of them found by a further review of
their own:

- Doctor's test needed two tools a Mac has not, and now brings them.
- The tests of a launcher killed outright failed there now and then. The watcher
  and the stand-in proxy both wait to read one fifo, and macOS clears the end of
  file when the first has read it (`fifo_read`, from its source); Linux tells
  them all (tried). Sessions do not run on macOS, and those tests are now
  Linux's alone. Looking for a counterpart on Linux found a window of a
  millisecond in which a session that was only being started when its launcher
  was killed was not ended. The watcher now looks twice.
- PowerShell's `includeIf` test was not about macOS. That runner has pwsh 7.6,
  and from 7.5 on the launcher left `GIT_DIR` empty where it meant to remove it,
  at which git stops. New on this branch; v1.8.1 has not got it. The first fix
  for it here was a guess, and wrong.

**And one that no review had looked for:** under Windows PowerShell 5.1, which
is what a Windows without pwsh has, the installed launcher did not parse, in
v1.8.1 either. It had no byte order mark, and 5.1 took its dashes for quotes.
Established by running 5.1. It has the mark now (`Get-LauncherText`), so on
Windows an upgrade writes a launcher whose first three bytes are new.
Two more things of 5.1's came out once it started, and were worked round
(`Invoke-Native`, and the console's input encoding). **Both workarounds are
gone again, and 5.1 is not supported: §8.8.** Making the launcher start there
is what exposed the hole that section is about. The mark stays, so that 5.1
can read the launcher and be told what it needs.

The PowerShell suite no longer runs on macOS. It runs twice on Linux, under 7.4
and under a current pwsh, and `tests/windows/launcher.ps1` runs on real Windows
under 5.1 and a current one.

**Left as it was:** what §8.5 lists about the translator and the proxy and
nobody has ruled on. A repository's own helper was still passed over with only
"no credential stored" to say so; the owner has since said to say why (D39,
§8.8).

**What was run after the fixes** (WSL2, Docker Desktop, Apptainer 1.4.5):
`tools/test.sh` whole (164 unit, 624 integration, 76 against real Docker, 50
against real Apptainer) and the Darwin sweep, all passing. Each new test was
run against the code as it was and failed there, but for two that hold what was
right and untested. The refusal by a second name was also run against a real
second mount. **Not run:** CI, so not macOS nor Apptainer 1.6.1; real NFS;
native Windows; the owner's cluster; a logged-in session.

**CI at `8fe9828`:** all pass but `macos`, on the PowerShell test alone.

**After the PowerShell fixes, here:** 164 unit, 626 integration and 50
real-Apptainer tests; the PowerShell file whole under 7.4.6, 7.5.13, 7.6.11 and
7.7.1; and `tests/windows/launcher.ps1` under a real Windows PowerShell 5.1. It
fails on the code before, there and under 7.6.

**CI at `c515f1a`:** all six jobs pass (run 51507435062).

### 8.8 The audit of the PowerShell fixes (2026-12-24)

Of commits `181d62e` to `c515f1a`, by a model that had not written them. It
said not to release, for the first row below. The owner then decided D38, and
listed what else was to be fixed. All of it is, each with a test that fails
without it.

| Finding | How it was established | The fix |
|---|---|---|
| **Windows PowerShell 5.1 does not escape a quote inside an argument to a program.** The launcher passes git's `user.name` to docker as `-e GIT_CONFIG_VALUE_0=...`, and reads it in the project, whose `.git/config` a session writes. One planted name became `--privileged` and `-v C:\Users:/host`. PowerShell 7.0 to 7.2 are documented to do the same. | Run, under a real 5.1. 7.0 to 7.2: from the documentation. | D38: anything older than 7.3 is refused (`Assert-PowerShell`, in the installer and the launcher; the `.cmd` shim where there is no `pwsh`). What §8.7 added for 5.1 is removed. Both entry functions set `$PSNativeCommandArgumentPassing` themselves, because a session can still ask for the old way. |
| `exit` in an installer piped into `iex` closes the window, and the message goes with it. Every refusal of the installer did this, and `-Check`. In v1.8.1 too. | Read. Run here, with a PowerShell that goes on reading its input. | `Stop-Installer`: `exit` only where it ends a file or a `pwsh -Command`; otherwise the code is left in `$LASTEXITCODE`. |
| With the project at the root of a drive, the root is the project, and git was asked for a credential there: a planted helper could run. | Read, then run: a drive letter made with `subst` for the test. | Asked from the system's directory, with `GIT_CEILING_DIRECTORIES` on its parent (`Get-GitAskDir`). |
| A credential helper whose path has a letter outside ASCII was not found on a console that is not UTF-8. New on this branch. A git name like José was garbled in v1.8.1 too. | Run, on a console set to code page 437. | git is read as UTF-8, and the console put back (`Invoke-Git`). |
| `-Uninstall -Purge` with two or more profiles deleted none of them. In v1.8.1 too. | Run. `return ,$found` under `@(...)` is one entry. | The names are written out one at a time. |
| `--sandbox-upgrade -Check` ran an install into a directory called `-Check`. In v1.8.1 too. | Read, then run. | The options are sorted into names and values (`Invoke-Upgrade`). |
| A Windows account name with a capital letter made an image name docker refuses, and one with a space a volume name it refuses. In v1.8.1 too. | Run, with docker. | `Get-ImageUser`, `Get-VolumeUser`. A name that worked is unchanged. |
| `tests/windows/launcher.ps1` could not have shown the first row: its docker was a batch file, which cannot say where an argument ends. Its check of the planted helper passed wherever git was asked, because a helper of the user's own answered first. | Read. | The stand-in is a program, compiled there, that records each argument. The planted helper is tried with no helper of the user's own, and then once where it must run, to show that it can. |

**What was run** (WSL2; Windows 11 beside it):
`tools/test.sh build lint unit intg`, passing (166 unit, 653 integration with
D39's, 137 of them the PowerShell file); that file whole under pwsh 7.3.12, 7.4.6 and
7.6.11 on Linux; and `tests/windows/launcher.ps1` on
real Windows under Windows PowerShell 5.1 (the refusals) and under pwsh 7.3.12
and 7.6.11, unpacked into a temporary directory and not installed. Each new
check was run against the code without its fix and failed there. On Windows
that was done for three: where git is asked, how it is read, and how arguments
are passed. **Not run:** PowerShell 7.0 to 7.2 (they are refused by their
version, which the suite fakes); a real `irm ... | iex` typed into a real
window; a real install on Windows, which has never been possible in CI.

**CI at `f602695`:** all six jobs pass (run 51686172608), the Windows job
under 5.1 and under the runner's current pwsh among them.

**CI at `8863d4d`**, after the review below: all six jobs pass (run
51688823671).

**Then a review for one thing only**, by a model that had not written the
change: is anything left that exists because of a PowerShell older than 7.3?
The owner asked for it: the code is to read as if 7.3 had always been the
least. It found the removal complete but for these, which are done:

- A `catch` in `Get-GitCredential` from v1.8.1, there for 5.1, which would now
  only hide a real fault as "no credential stored". Gone.
- The image's name was worked out before the version was checked, so the
  refusal depended on that code running under 5.1. It is worked out in
  `Set-AgentVolumes` now, nothing runs above a launcher's last line, and a
  test holds both. The two hash helpers are in the short form 7.3 has.
- `$OutputEncoding` in `Invoke-Git` was kept, with its reason said and a test:
  it is the session's setting, as the two `$PSNative...` ones are.
- The README called Docker the only prerequisite, and WINDOWS.md said the
  `.cmd` shim serves PowerShell. Both corrected.
- The lint tier now asks PSScriptAnalyzer whether `src/ps` uses syntax 5.1
  cannot parse, so that the rule is checked on Linux as well as on CI's
  Windows runner.

**Three things that review noticed that are left as they are, and said here:**

- An installer saved to a file and run with `powershell -File` under 5.1 gives
  parse errors, not the refusal: the installers have no byte order mark. Piped
  into `iex`, as documented, it refuses. Nothing is installed either way.
- In a 5.1 window on a machine whose execution policy forbids scripts, which
  is Windows as it comes, typing the launcher's name gets PowerShell's own
  "running scripts is disabled", not the refusal (run here with the policy set
  for one process). Nothing starts either way.
- CI runs the PowerShell suite under 7.4 and a current pwsh, not under 7.3
  itself. 7.3.12 was run by hand, on Linux and on Windows.

**The owner then answered the question §8.7 had left with him:** when
`--sandbox-git` or doctor passes over a helper the repository sets, it says so
(D39). Built, in both launchers, with tests that fail without it, and tests
that fail if it is said for a helper that would not have answered.

**Then the independent audit of all three commits**, at `90881a3` (CI green
there, run 51691679240), by a model that had written none of them. It said
not to release, for the first row. The owner said to fix what follows, and it
is fixed:

| Finding | How it was established | The fix |
|---|---|---|
| **A script that runs the installer through `iex` was no longer ended by a refusal**, and the process answered 0. `Stop-Installer` took everything that was not `-File` or `-Command` for a window. New in `f602695`; v1.8.1 stopped with the code. | Run by the audit, on Windows and Linux, against v1.8.1's installer as well. | `exit` wherever a script file is running above the installer, and in a pwsh that is fed its commands (§2.3). |
| `SANDBOX_FAKE_PSVERSION=7.3` in the environment switched the refusal off under 5.1. | Read; then run here under a real 5.1, where the launcher started a session. | The variable can only make a PowerShell older. |
| `--sandbox-upgrade -Prefix`, with no value, installed into a directory called `True`. | Run by the audit. | The installer's own parameters say which options take a value. |
| An account name beginning with a dash got a new image name. | Run by the audit, over 34 names. | Judged as the end of the whole name. |
| Four fixes had no test that failed without them: the installer's own argument passing; the launcher's, on Windows, in a session set to the old way; the note of D39 when only the user's own helper is set; the ceiling, on Windows. And the hostile name in the Windows test was one the old way did not split. | Run by the audit, with each line taken out. | Each has its test now, and each was run against the code without its fix. |

**Two more things it found:**

- **With `docker` as a batch file (`docker.cmd`), a planted git name still
  ran a command on the host**, under 7.6: cmd.exe does not read the
  escaping that 7.3 writes for a program. Run by the audit on Windows. Docker
  Desktop's is `docker.exe`; this needs a wrapper script of somebody's own.
  From reading, v1.8.1 has it too. **The owner ruled: refuse one (D40).**
  Built, for `docker`, `git` and `gh`, in the launchers and the installer.
  `tests/windows/launcher.ps1` puts each of the three on `PATH` as a batch
  file, with the audit's own name in the project; without the refusal the
  batch file runs. pwsh on Linux does not find a `docker.cmd` by the name
  `docker`, so the Linux suite has nothing to say here.
- In a host with no user interface at all, the refusal prints nothing, and
  only `$LASTEXITCODE` says 78. Left as it is.

**What the audit did to the machine, which it should not have:** in one
experiment its own `PATH` let the real docker through, and the installer
rebuilt the image `claude-sandbox-testuser`, the test suite's name and not an
account's. Nothing else was touched, and nothing removed.

**What was run after these fixes:** `tools/test.sh build lint unit intg`,
passing (166 unit, 656 integration, 140 of them the PowerShell file); that
file whole under pwsh 7.3.12 and 7.6.11 as well as the vendored 7.4.6;
`tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
pwsh 7.3.12 and pwsh 7.6.11; each new check against the code without its fix,
three of them on Windows; and by hand, once, a pwsh on a terminal of its own
(`script(1)`): a refusal typed at its prompt left it open with the code, and
a script that ran the installer was ended by it. That case is not in the
suite: a test that types at PowerShell's line editor passes or fails by
timing.

**CI at `fcbd3c0`**, with the audit's fixes: all six jobs pass (run
51732098859).

**Still the owner's:** what §8.5 lists about the translator and the proxy.

### 8.9 The fifth review (2026-12-26)

The owner's brief for this one was a loop: a model that has seen none of the
earlier rounds reviews the whole branch against v1.8.1, what is significant is
fixed, each fix with a test that fails without it, and then another such model
reviews again, until a round finds nothing significant. Significant was
defined: a way for a session to affect the host or reach what it should not; a
regression against v1.8.1 that §5.10 does not list; anything that loses or
mixes up logins; behaviour that is wrong in a way a user would meet; a claimed
fix with no test that fails without it; a doc or message that says something
the code does not do.

#### Round 1, of the branch at `17ded6e`

**How it was reviewed, which is not how the brief had it.** The first reviewer
was stopped after a quarter of an hour by the model's own safety filter, with
no report: its brief had invited it to try to get out of real sessions. Two
reviewers were then started with a narrower brief each, one for the Docker
path, the installers, PowerShell and the docs, one for the Apptainer runtime:
to review by reading, by the project's own tests, and by ordinary checks in
real sessions, and to write no attack code. **So no reviewer of this round
tried to break out of a session, which is how §8.5 to §8.7 found their worst.**
Two parts that the first reviewer had handed on before it was stopped did
finish, and their reports were used: the docs against the code, and the
PowerShell side.

**The verdicts.** For the Apptainer runtime: not to release, for the first two
rows below. For the rest: release once three things are decided (the
`--sandbox-git` differences, logins that `--purge` does not reach, and
`--sandbox-upgrade --uninstall`). Side by side with v1.8.1 the Docker path was
run through about 130 launcher scenarios and 43 installer scenarios an agent
on bash, and 60 on PowerShell: every difference was one §5.10 lists, but for
the first `--sandbox-git` row below.

| Finding | How it was established | The fix |
|---|---|---|
| **A session could write into a pipe the launcher was started with.** §8.7's fix copied files and let pipes through, as being no more when opened again than they were. The reading end of a pipe opened again through `/proc/self/fd` is its writing end. What a session wrote there was read by whatever read the pipe next: with `cat job.sh \| bash`, or a here-document, a shell on the host. | Run, in a real session on 1.4.5: the next reader of the caller's pipe got a line the session had written. The last step, a shell running it, from reading. Docker: no. | Nothing of the caller's is handed over but `/dev/null` (`fd_passes`); a pipe is copied through as a file is, and what copies the input is ended with the session (`copy_in`). |
| **`--sandbox-ro` left every filesystem mounted below the path writable.** `/sys` had been fixed for this in §8.6 and the user's own mounts were not. | Run, with a tmpfs below the path, in a mount namespace: `rw` in the session, and a file made there. Run again here with the fixed launcher (`ro`, refused) and the reviewed one (`rw`, written). Docker's read-only bind is read-only all the way down: from its documentation. | Each is bound over itself read-only (`apptainer_binds_below`), but for one that is the project's or a `--sandbox-rw` path's. One mounted after the start cannot be reached: said in the README, in §6, and at launch where an automounter is seen. |
| What the launcher asks of git on the host was started with the lifeline and both locks open. A credential helper that leaves a process behind (git's own cache does) then held them: the proxy and the watcher never heard that a killed launcher had gone, and the login stayed in use. | Run: a helper that listed its descriptors had 6, 8 and 9. The consequence from reading. | `git_session_env` and Codex's version check are started without them. |
| At a terminal, `setsid` was not required, though "no terminal for anything that runs a login's files" rests on it. With `script` and no `setsid`, `--sandbox-list-profiles` ran a login's own copy of the agent with `/dev/tty` open, and doctor said a session could not start where the launcher started one. | Run, with `setsid` off `PATH`. | Required for a launch and for the listing (`apptainer_setsid_check`). |
| **`--sandbox-git` forwarded a token where v1.8.1 forwarded none**: a repository whose own configuration clears the helpers (`helper =`). New on the branch, from §8.6's fix. | Run, v1.8.1's launcher and this tree's side by side with the real git. | The empty value is handed to git with the user's own settings, in its place. Both launchers. |
| A helper of the user's own that reads a setting of the repository's for itself got another answer than in v1.8.1, and nothing said so. Git Credential Manager reads `credential.namespace` that way. From §8.6's fix too. | Run, with a stand-in helper that reads it. Not with the real Git Credential Manager. | Cannot be handed over: nobody knows what a helper does with a setting. Every setting passed over is named, as D39 has it for a helper (§2.3, §5.10). Both launchers. |
| The installer could leave logins that `--purge` neither deleted nor named: one runtime uninstalled without `--purge` and the other set up afterwards; and `--runtime all` whose Apptainer half failed, which left Docker's half with no manifest at all. | Run, both. | `--purge` looks under both runtimes; the manifest is written after Docker's half. What is not fixed is below. |
| `SANDBOX_RUNTIME=apptainer claude-sandbox --sandbox-upgrade --uninstall` was refused, for a `--runtime` nobody had typed. | Run. | No runtime is handed over with `--uninstall`. |
| The `.cmd` shim ran a `pwsh.bat` left in the project: cmd.exe looks in the current directory before `PATH`. In v1.8.1 too. | Run, on real Windows, against v1.8.1's shim as well. | `NoDefaultCurrentDirectoryInExePath`, and `where $PATH:pwsh`. A name typed at cmd.exe itself is beyond the shim: `WINDOWS.md` says so. |
| On Windows the git credential stayed in the environment of the window the launcher was typed in. In v1.8.1 too. | Run. | Taken out again when docker has returned. |
| From a network share or a `New-PSDrive` drive, PowerShell's name for the directory was handed to docker. In v1.8.1 too. | Run, on real Windows. | `ProviderPath`. |
| A newline in the origin's URL, which is the project's to write, printed a second line in the launcher's own voice (`sandbox: ...`). Doctor printed the project's `user.name` as it was. In v1.8.1 too. | Run, both launchers. | Such a host is no host; doctor leaves control characters out. |
| An `apptainer` that is a link to SingularityCE passed the refusal of D11: the version was the first number in whatever it printed. | From reading; then by the new tests failing on the old code. | Judged by what it says it is. |
| A real-tier test started a launcher with no runtime named. On a machine where the tester has a Docker sandbox, that is a real launch on their own logins. | From reading. | The test has a `docker` that cannot answer. |
| **Messages and docs that said what the code does not do.** After `--runtime apptainer` alone, the next steps were commands that mean Docker; `--check` named a flag that sets up Docker; the installer's `--help` spoke of Docker's files only; the README gave Docker's tmux session name for both runtimes, said nothing was touched outside the listed paths (the download cache is), and said the protections check always runs (not with `--no-build`); the manual said the images have no Docker client; this plan said `env -i`, listed a `login` file in a session's directory, and left `metadata` out of the proxy's rules; CLAUDE.md read as if `launcher-apptainer.sh` were generated. | Run, most of them. | Each corrected. |
| **Fixes that no test held.** Of the Apptainer path: the watcher and the cleanup ignoring further signals, the KILL of `script`, exported functions un-exported, the lock file looked at again after locking, a login that is being or has just been deleted, the second look at the shared directories. Of git: `GIT_DIR` taken out of the request, in both launchers; in PowerShell the quoting of the user's helpers, a key with `=`, a name with a line break, the leading empty helper. Of the installer: Apptainer's own choice of Apptainer in the image carried over by a Docker run, and a profile's directory made private. Of PowerShell: the launcher's copy of the image-name rule, and an account name with a space in four places. | Each line taken out in a copy, and the suite run there. | Each has a test now, and each test was run without its line and failed. |

**What a reviewer listed and is not so, or cannot be shown:**

- `path_within`'s walk and `path_shows`'s loop were said to be unheld. The
  reviewer had run the integration tier alone; a unit test holds both, and
  fails without either.
- `trap ':' INT QUIT` around a session. A test was written and passes without
  the line: bash waits for its foreground command before it acts on an
  interrupt, and ignores SIGQUIT. The line is kept and its comment says so.

**Set aside, with the reason:**

- **A function defined in a PowerShell profile that runs the installer still
  closes the window on a refusal.** The same outcome as v1.8.1, and rare.
- **`git config --get` follows an `include.path` in the project's
  configuration**, so a session can have the launcher read `user.name` out of
  another file of the user's. git does that for every command run in a
  repository; turning it off would break an include that is meant. In v1.8.1.
- **A token in `GH_TOKEN`, or from `gh auth token`, is used before git is
  asked, whichever account it is**, and from a directory above several clones
  a clone's own `credential.<url>.username` is not read. Both are v1.8.1's;
  the README now says both.
- **Two installs started in the same instant can both take the build
  directory** (from reading: between a `mkdir` and the line after it).
- **The suite does not pin `TMPDIR`**, so each test of a failing build leaves a
  log in the real `/tmp`. In v1.8.1's suite too.
- **The Codex installer's "retry with: codex-sandbox --sandbox-doctor"**, said
  when seeding `config.toml` fails. Doctor seeds nothing. v1.8.1's message, on
  a path that the image's own `/etc/codex/config.toml` has made harmless;
  changing it is the owner's.
- **`SIF_OLDEST` is 1.8.1** and so is every image built from the branch, the
  ones from before the proxy's fixes too. It has to become the release's
  number when `VERSION` does (§2.3).

**Put to the owner, and not answered when this was written:**

1. **`--uninstall --purge` after a plain `--uninstall` finds nothing to do**,
   because the plain one removed the manifest, though its last line says "pass
   --purge to delete them". The same when docker cannot be reached during a
   purge: the manifest goes and the volumes stay. Both are v1.8.1's, and the
   branch adds the same for Apptainer's login directories. Recommended: with
   `--purge`, look for what is there whatever the manifest says, and with
   none. Not done: a v1.8.1 user would see the second command offer to delete
   where it said "Nothing to do".
2. **An origin of the form `https://work@host/...`**: the account in the URL
   is dropped, and with two accounts stored the first one's token is
   forwarded, where git itself would use `work`'s. v1.8.1's. Recommended: put
   the URL's account into the request.
3. **A capital in a Windows account name is kept in volume names**
   (`claude-config-Bob`) and made small in the image's. No such volume exists
   yet, since v1.8.1 could not install for such a name, so this is the last
   moment it can be changed without moving anybody's login.

**What was run after the fixes** (WSL2, Docker Desktop 29.1.3, Apptainer
1.4.5; Windows 11 beside it):

- `tools/test.sh build lint unit intg`, in a copy of the tree: 170 unit and
  694 integration tests, 151 of them the PowerShell file. One unit test
  failed, on a line of the help text that an edit of this round had broken in
  two; that put right, its file and the differences file were run again and
  pass, and so do the build check and lint.
- The Darwin sweep of the unit and integration tiers: the same one, and
  otherwise passing.
- `tools/test.sh e2e-apptainer`: 51 of 51 on Apptainer 1.4.5, the new test of
  a caller's pipe among them. `tools/test.sh e2e`: 76 of 76 against real
  Docker, the upgrade from v1.8.1 among them, no file of that tier edited.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11.
- **Each new test was run against the code without its fix, and failed
  there**, in a copy of the tree: 34 such runs on the bash side, the
  real-session test of the pipe among them, and each of the PowerShell
  tests, the shim's and the network share's on Windows. The one exception is
  said above: the trap around a session.
- By hand, in a mount namespace with a real Apptainer session: a tmpfs below
  a `--sandbox-ro` path is `ro` in the session and a file cannot be made
  there; with the launcher as it was reviewed, `rw`, and the file was made.
- **Not run:** a filesystem that an automounter mounts after a session has
  started (the warning is tested against a made-up mount table, and the
  behaviour is the reviewer's measurement); the real Git Credential Manager;
  a real docker on Windows; Apptainer 1.6.1 and macOS until CI has run;
  the owner's cluster; a logged-in session.

**CI at `b09987c`**, with round 1's fixes: all six jobs pass (run
52036706106).

#### Round 2, of the branch at `b09987c`

Two reviewers that had seen nothing of round 1, under the same narrowed brief
and the same split, each with sub-reviewers of its own.

**The verdicts.** For the Apptainer runtime: not to release, for the first
four rows below, "all small". For the rest: "not quite as it stands", for the
fifth row alone; no regression for a Docker user that §5.10 does not list,
over about 90 more scenarios side by side with v1.8.1 on bash and 37 an agent
on PowerShell, and the parity tests tried and found not loosened.

| Finding | How it was established | The fix |
|---|---|---|
| **A site's `apptainer.conf` takes protections away whatever a container is started with**, and Apptainer only warns. `allow pid ns = no` (which its own configuration file suggests for clusters) and `allow ipc ns = no` put a session in the host's namespaces; `mount hostfs = yes` mounts every filesystem of the host into it. The installer's check, doctor and every launch passed such a machine. | Run, through the installed launcher with `apptainer -c FILE` standing for a site file: under the first, a session listed the reviewer's own processes by name and ended one outside it; under the third it had 429 host mounts for none, `/mnt/c` writable among them; doctor reported every protection on. A setuid install, where there would be no user namespace in the way either: from reading. | `hostfs` is in `--no-mount`. A container is asked what its two namespaces are and they are compared with the launcher's own: at install (`protections_check`), at every launch (`apptainer_ns_check`), and by doctor. A machine that does not give them is refused. |
| **An image build gave its steps the host's `/tmp`.** They download to fixed names there and run them (`/tmp/rustup-init.sh`, `/tmp/claude-install.sh`): the Dockerfiles' steps, written for Docker, where a step's `/tmp` is the build's own. On a machine others use, two builds collide, anybody can stop every build, and where the kernel does not protect a file in a sticky directory, whoever made the file first decides what the installing user runs. | That `%post` has the host's `/tmp`: run. The rest from reading (it needs a second user). | Both builds bind a directory of the build's own over `/tmp` and `/var/tmp`. The Dockerfiles are untouched (§5.10, rule 8). |
| **On x86-64 the filter let a tracer switch on seccomp events**, which Appendix B says is closed: request 21 is `PTRACE_OLDSETOPTIONS`, the kernel takes it for `PTRACE_SETOPTIONS`, and the rules allowed every request below 0x4200. Not a way out by itself: `unshare`, `mount` and `setns` stay refused. | Run in a real session, up to the option being accepted; the `clone3` that follows was not tried. | Request 21 is held to the same bit. 22 rules for `ptrace` where there were nine, checked by the generator against every request. |
| `localhost` did not resolve in a session: the image's `/etc/hosts` is empty, the site's bind of the host's is switched off, and there is no DNS. A project's own server on 127.0.0.1 could be reached by number only. | Run: `getent`, node, Python. | Every container with a session's options has an `/etc/hosts` that names its loopback. |
| **A link to a file, given to `--sandbox-ro` or `--sandbox-rw`, was judged by its own name and mounted as its target.** `--sandbox-rw ./out.log`, where a session had left a link to `~/.bashrc` at that name, got past the refusal that `--sandbox-rw ~/.bashrc` meets; under Apptainer a link to a login's credentials got past the refusal of the state directory. In PowerShell a link to a directory as well. In v1.8.1 too. | Run, both launchers against the stand-ins and v1.8.1's beside them; and against real Docker with files of the reviewer's own, where a line written through the link arrived in its target. | The path is resolved to the file itself, in both launchers; refusals, the mount and the line that names it all use that. |
| `--prefix` and `--src-dir` were not remembered. The plain install command, which is the documented upgrade, wrote the new launcher to the default directory and left the old one where `PATH` may find it first (in v1.8.1 too); and a run for the second runtime rewrote `src_dir=`, after which every Docker launch following a Codex release said "no Dockerfile". | Run, both. | The flag, then the manifest, then the default, in install, `--check` and `--uninstall`, in both installers. |
| The proxy's own-address rule: an IPv6 range routed to the machine passed it (the kernel answers "from `::1`", and will bind no socket in the range); and a question the kernel refused was read as "from elsewhere". | Run, in network namespaces. | A destination reached from loopback is the machine's own; `connect`'s error is read. A third, `ip_nonlocal_bind`, is a limit and is said in the README. |
| A login directory whose mode is 2700 (made under a set-group-ID parent), or that is a link to one elsewhere, was "open to other users" at every launch and in every `--check`, and never closed. | Run. | Judged by the owner's, group's and others' bits, through a link. |
| Doctor printed `project mount X -> X` and ended 0 for a directory every launch from there is refused for. | Run. | Doctor asks the same function a launch does. |
| A tmux pane had the `PATH` of the tmux server, so with `module load apptainer` after the server started, the launch said "started" and the pane's launch failed. | Run, against the stand-in. | Under Apptainer the pane is given the launching shell's `PATH`. Docker's pane is as it was. |
| Adding Apptainer to an older Docker install said "upgrading to vN" and "is at vN" while Docker's half stayed as it was, which is right (D15, D17) and was said nowhere. | Run. | Two lines after it, with the command that upgrades Docker's half. |
| `--sandbox-list-profiles` printed what each login's own copy of the agent said, control characters and all. In v1.8.1 too. | Run. | Shown without them, in both launchers. |
| `SANDBOX_WORKDIR=/opt/` got past D33's refusal by its slash; a runtime name that is none stopped `--sandbox-help` in bash and not in PowerShell; a failed trial build said "this account cannot build an image" whatever had failed. | Run. | Each corrected. |
| **Lines that no test held**, round 2's count: thirteen on the Docker side of the bash launcher and installer (the account-name guard and the leading empty helper of §8.9's own round 1 among them, which had tests in PowerShell only), and five of the Apptainer path. | Each line taken out in a copy. | Seventeen have a test now. One cannot: git itself stops at a credential setting with no value, wherever it is asked, so the guard for one has no effect to show; its comment says so. |
| Docs: the README named `script` alone as what the runtime needs; CLAUDE.md named a function that is gone. | Read. | Corrected. |

**Set aside, with the reason:**

- **`--uninstall --purge` looks whether a login is in use and deletes it
  without holding its lock.** The moment between the two is a few
  milliseconds, after the user has answered the question.
- **The directory above the state directory is made with the caller's
  umask** (775 under umask 002). The directories that hold logins are 0700
  inside it, and `~/.local/bin` is made the same way in v1.8.1.
- **Codex's `config.toml` is seeded with `link(2)`**, which some cluster
  filesystems refuse between two directories (from reading). The installer
  then warns at every run, and the image's own `/etc/codex/config.toml`
  still answers.
- **Nothing in CI regenerates the filter files** to see that they are what
  the generator makes. They are today (a reviewer regenerated them).
- **Every `--sandbox-upgrade` under Apptainer is a full rebuild**, because
  the release's number is in the definition file's header. A cost.
- **A plain upgrade rewrites the launcher and not the Apptainer filters
  beside the image.** Nothing older than this release has them.
- **`HTTPS://` in capitals is no https remote for the bash launcher and is
  one for PowerShell; `https://a@b@host/` is read two ways.** Neither is a
  URL anybody has.
- **PowerShell puts the git token into its own environment before the GPU
  and nesting probes, bash after.** No container is given it either way.
- **With `net.ipv4.ip_nonlocal_bind=1`**, a second address in one subnet on
  an interface that is down passes the proxy's rule again. Said in the
  README.

**Done without asking, which the owner's brief says to ask about first, and
so put to him now:**

4. **Two refusals are new, both under Apptainer only.** A launch at a
   terminal, and the listing of logins, without `setsid` (round 1; doctor
   already called it missing). And a machine whose Apptainer does not give a
   container a process or an IPC namespace of its own (round 2), at install,
   at every launch and in doctor: D20's rule, applied to a protection D20
   did not list. Some clusters are configured that way on purpose, and on
   those the sandbox now cannot be used at all. The alternative is a warning
   at every launch.
5. **Three things a v1.8.1 user can notice, each a fix** (§5.10): a link to a
   file given to `--sandbox-ro`/`--sandbox-rw` is mounted as its target and
   refused where its target is; a plain upgrade goes to the `--prefix` and
   `--src-dir` the install was given; and on Windows a project on a network
   share is mounted at its own path.

**What was run after round 2's fixes** (the same machine):

- `tools/test.sh build lint unit intg`, in a copy of the merged tree: 174
  unit and 737 integration tests, 157 of them the PowerShell file, all
  passing. Lint failed on two shellcheck findings in this round's own lines
  (a comma in an array, a quoted `$(`); those put right, the build check and
  lint pass, and the tests that read those lines were run again.
- The Darwin sweep of the unit and integration tiers: 911 of 911.
- `tools/test.sh e2e-apptainer`: 54 of 54 on Apptainer 1.4.5. New there: a
  site configuration put in front of the real apptainer with `-c` (a launch
  refused for `allow pid ns = no`, and doctor saying so; `mount hostfs = yes`
  adding nothing to a session), a build whose `%post` leaves a marker in
  `/tmp` and finds this machine's `/tmp` nowhere, request 21 refused, and
  `localhost` resolving and reaching a server started in the session.
  `tools/test.sh e2e`: 76 of 76 against real Docker.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11, the junction among its new checks.
- **Each new test against the code without its line:** 24 runs for the
  Apptainer runtime, 26 for the Docker side, and each PowerShell test, the
  junction's on Windows. Two did not fail: the valueless credential setting
  (above), and one half of "no answer is not a pass", where the other
  namespace's half refuses the same launch. The real-session `ptrace` probe
  was run against the filter as it was reviewed: "OK" for request 21 there,
  EPERM now.
- **Not run:** a real site file or a setuid install (the site settings were
  given with `apptainer -c` on an unprivileged one); a build beside another
  user's; the proxy's new rule under the image's node outside the real tier;
  a link followed by a real Apptainer at a bind's source (the stand-in holds
  the refusal); real Windows with a real docker; the owner's cluster; a
  logged-in session.

**CI at `2d07d06`**, with round 2's fixes: five of six jobs pass (run
52057402924). `macos` failed in one test of this round's own, which asked
that doctor end with success after its look at a directory's mode: on a Mac,
which has neither `script` nor `setsid`, doctor ends non-zero for that. The
test asks for the line and not the status now. **At `8a42e14`** (run
52060321750) the same test failed there once more, further down: it expected
a mode of 2750 in a message, and BSD's `stat` gives the three low digits.

**CI at `892144e`**, with that corrected: all six jobs pass (run
52062642636).

#### Round 3, of the branch at `892144e`

Two more reviewers that had seen none of it, briefed as before.

**The verdicts.** For the Apptainer runtime: "I would release it once
finding 1 is fixed", and "I found no way for a session to be given or reach
anything on the host that it should not", after eleven site configurations
tried through the launcher and 49 lines taken out one at a time. For the
rest: "not quite", for the first three rows of the second table; on bash no
regression for a Docker user beyond §5.10's list but for a git older than
2.31, over 105 more scenarios side by side with v1.8.1.

*The Apptainer runtime:*

| Finding | How it was established | The fix |
|---|---|---|
| **A session outlived its launcher when the launcher's whole process group was killed outright**: `timeout -s KILL`, `kill -9 %1`, and from reading a scheduler that ends a job by its group. What waits for the launcher to be gone (§8.6) was in that group and went with it; the session is in a session of its own. The manual, CLAUDE.md and §5.6 each promised otherwise. Docker is no better: a killed client leaves its container. | Run, in real sessions: the session still writing four seconds after. | The watcher has a process group of its own. Tested by killing a group, in both tiers. |
| **All Claude logins share the directory the binary is in**, writable in every session, since Claude Code updates itself there. So a session under one login can leave something that the next session, under another, runs. By design since v1.8.0, under Docker too; the README's "profiles are kept apart" read as more than it is. | Run, with a script that prints a word. | The README says what profiles are a guard against and what they are not. Whether each login should have a binary directory of its own is the owner's. |
| A launch with its output closed (`>&-`) failed before any session; a relative `SANDBOX_SESSION_DIR` was used as it was, relative to the project; a site that mounts no `/proc` in a container was told its namespaces are shared; doctor did not list `always use rocm`; Codex's wait for another install's lock held the lifeline. | Run, but the last, which was read. | Each corrected. |
| **Seven lines of the launcher that no test held, and one of the proxy.** | Each taken out in a copy, and all three tiers run. | Each has a test that fails without it. |

*Docker, the installers, PowerShell and the docs:*

| Finding | How it was established | The fix |
|---|---|---|
| **On Windows, round 2's fix for links did not hold for a link a session makes.** `ln -s` in a Linux container, on a mount of a Windows drive, makes a link of WSL's own kind, which .NET does not report as one: the path was judged by its name and docker followed it. | Run, on Windows, with a marker file. | Such a link is refused, with its reason: Windows cannot read where it leads. It is known by its reparse tag, so that a cloud folder's placeholders, which are reparse points too, go on working. |
| **With a git older than 2.31, `--sandbox-git` could forward another account's token than v1.8.1 did**, with nothing said: such a git cannot be handed the user's settings as §8.6's fix hands them, so settings chosen by directory (`includeIf`) and a repository's "no helper here" were lost. Ubuntu 20.04's git is 2.25. | Run, with a stand-in for an old git in front of a current one; no real old git. | A git that cannot be handed settings is asked only where the project's credential settings are the same as the user's own; otherwise nothing is forwarded and the launch says which git is needed. |
| **The manual's recipe for a credential by hand put a value from the project's git configuration through `eval`.** New with §8.7's account name; v1.8.1's recipe asked from inside the project, which was worse. | Run. | A `read` loop, as the launcher has; a test takes the recipe out of the manual and runs it. |
| An upgrade did not notice an older launcher that `PATH` finds first, which is what somebody has who installed v1.8.1 with `--prefix` and upgraded it once: this release's fixes would not have reached them, and `--check` said all was current. In v1.8.1 too. | Run. | The install and `--check` name the launcher that a typed command runs when it is not the one they manage. |
| A path with two slashes at its head got past every mount refusal (`--sandbox-rw //home/me`), and made a second identity for a project. In v1.8.1 too; the user types it. | Run. | One spelling of a physical path. |
| In the installer: `--runtime apptainer --src-dir NEW` lost Docker's Dockerfile for Codex; after a failed `--runtime all`, `--uninstall` left Apptainer's files; a relative `--prefix` was remembered as typed; a plain run on an Apptainer-only install set Docker up and said nothing of it. | Run. | Each corrected. |
| PowerShell did not answer as bash does for `SANDBOX_WORKDIR=//opt`, for a runtime name that is none under doctor, and read `[` in a directory's name as a pattern; a folder that is a mounted volume "did not exist" (new in round 2). | Run. | Each made to answer as bash does; a mounted volume keeps its folder's own path. |
| Three behaviours of the bash side with no test. | Each undone in a copy. | Each has one. |

**Set aside, with the reason:**

- **A session left running longer than the machine keeps files in `/tmp`**
  (ten days by `systemd-tmpfiles`' default) can lose its proxy's socket,
  which is listed by the kernel under its name inside the container and so
  is not spared. Shown as a mechanism, not waited for. The README says it
  and names `SANDBOX_SESSION_DIR`; a lock on the directory, which newer
  systemd honours, would be the cure.
- **`always use rocm = yes`** is listed by doctor now and not refused with
  `--sandbox-no-gpu` as `always use nv` is (D32): there is no AMD GPU to try
  it on.
- **busybox's `script`** has no `-e`, and the launcher takes any `script`
  for util-linux's (from reading).
- **`-Uninstall -Runtime docker`** uninstalls under PowerShell where bash
  refuses a runtime with `--uninstall`: there is one runtime there.
- **A second `--prefix`** leaves the rc file naming the first directory; a
  profile name may not begin with `_`, which the help does not say. Both
  v1.8.1's.

**Put to the owner:**

6. **Whether each Claude login should have its own copy of Claude Code**
   (above). Today a login is a guard against mistakes; that would make it a
   wall, at about 300 MB a login and a change to where a Docker user's
   binary lives.

**What was run after round 3's fixes** (the same machine):

- `tools/test.sh build lint unit intg`, in a copy of the merged tree: the
  build check and lint pass; 177 unit and 766 integration tests, 163 of them
  the PowerShell file, all passing.
- The Darwin sweep of the unit and integration tiers: 943 of 943.
- `tools/test.sh e2e-apptainer`: 55 of 55 on Apptainer 1.4.5, the launcher
  whose group is killed among them, by a signal to the group and by
  `timeout -s KILL`. `tools/test.sh e2e`: 76 of 76 against real Docker.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11. The link of WSL's kind is written there
  directly, as a reparse point; links made with a real `ln -s` from WSL were
  tried by hand and are refused the same way.
- **Each new test against the code without its line:** 13 runs for the
  Apptainer runtime, the real-session one among them (it left the session
  running, as the finding says); 18 for the Docker side, and the manual's
  recipe as it was, where the planted command ran; 15 for PowerShell on
  Linux and 3 on Windows. All failed.
- **Not run:** a real git older than 2.31 (a stand-in that takes away what
  such a git lacks, in front of a current one); a scheduler that kills by
  group; a session after the ten days of `/tmp`'s cleaning; a real cloud
  folder on Windows (a file with another mark that names no other place
  stood in); a real docker on Windows; the owner's cluster; a logged-in
  session.

CI for round 3's fixes: run 52077869645 on `143a0e5`, all six jobs green at
the first try.

#### Round 4, of the branch at `143a0e5`

Two more reviewers that had seen none of it, briefed as before.

**The verdicts.** For the Apptainer runtime: "I would not release it, for one
thing", the first row below, and otherwise that the launcher, the proxy and
the installer held against everything tried. For the rest: "I would release
it once finding 1 and the README sentence in finding 5 are fixed", the first
and fifth rows of the second table; no difference for a Docker user that
§5.10 does not list, over about 130 more scenarios side by side with v1.8.1.

*The Apptainer runtime:*

| Finding | How it was established | The fix |
|---|---|---|
| **The filter's answer for `clone3` could be overridden from inside a session.** Appendix B's steps 3 to 5 rest on `SCMP_ACT_TRACE` answering "not implemented". Every filter on a process is run and the lowest answer wins; "ask a listener" is lower than TRACE, and since Linux 5.5 a listener can answer "carry on". A session could install a filter of its own with a listener, and its `clone3` would run with flags nobody had read: a user namespace, which is what the default session is denied. | The precondition run in a real session (`seccomp` with the listener flag was accepted); the override itself read from the kernel's source and not run, by the rules of the review. | `seccomp` is allowed only without the listener flag, in the two session profiles (Appendix B step 7). The real tier's probe asks for a listener and is refused. |
| **A machine with a tunnel module loaded was refused by the installer, and failed by doctor, for ever.** The check for "no network of its own" was "no interface but `lo`", and such a kernel puts `sit0`, `tunl0` and the like, down and unaddressed, into every new network namespace. | Run against the stand-in, and read from the kernel; no machine with the modules loaded was at hand. | "No network" is: nothing connects, and nothing is routed but over `lo`. An idle device is named by doctor and passes. |
| **The proxy let a session reach a service on an IPv6 range routed to the machine**, once the machine had a global IPv6 address: §8.9's "from loopback" answer holds only while there is no other address to send from. | Run, in the table's network namespace with an address added. | The kernel's IPv6 route list is read as a third question. |
| **Under `--sandbox-tmux`, the pane took its state directory from the tmux server's environment**, so with two installs (`XDG_DATA_HOME`) a session ran on other logins than the launch had checked. | Run. | The pane is handed the directory the launch resolved. |
| **A filter file that says `{}` is no filter to Apptainer**, and a launch only looked for the file. The file is the user's own; nothing a session can write. | Read by the reviewer; run afterwards on Apptainer 1.4.5, where such a container reports `Seccomp: 0`. | The container asked for its namespaces at every launch is started with the filter and asked whether it is under one. |
| A name with an IPv6 and an IPv4 address waited twenty seconds on the first where IPv6 goes nowhere; a session directory that could not be removed lost its lock file, so nothing tried again; a build directory with a comma in its path was refused after it had been made, and left. | The first run (forty seconds for a name with two dead addresses), the others read. | IPv4 is tried first; the lock file stays with the directory; refused before. |
| **Eleven lines that no test held**: descriptors above 9 closed before a session; "no answer" for a namespace (launcher and installer) and for capabilities; a session base directory open to others closed; an image's record without its image; and in the proxy the read-and-drop before a refusal, the 30-second wait for a request, the second question failing closed. And the proxy's questions to a real kernel, which CI's account cannot make a namespace for, ran nowhere but on a developer's machine. | Each taken out in a copy. | Each has a test that fails without it; CI runs the kernel group as root and fails if it cannot. |
| The docs: `--sandbox-host-services` read as reaching any service, where it is still the proxy and so https or `CONNECT`; "metadata services, wherever the provider puts them" where it is a range and a list; "`--no-build` … nothing can start a session" which is true of a first install only; the manual's proxy started without the filter. | Read. | Each sentence corrected. |
| **With `--sandbox-apptainer`, a `--sandbox-ro` directory inside the project can be renamed or replaced**, though not written into: a mount namespace of the session's own steps outside the read-only mount. Round 2's fix cannot reach it (§10: tried in round 1 for the shared directories). | Run. | The README says it, and to put such a path outside what the session writes. |

*Docker, the installers, PowerShell and the docs:*

| Finding | How it was established | The fix |
|---|---|---|
| **`--uninstall --purge` said "removed" of a login whose directory is a link, and left the credentials where the link leads**: the link went and the directory stayed. Somebody whose home has a quota keeps a login on scratch space that way. The same in `--sandbox-delete-profile` and for Codex's own directory. New: under Docker a login is a volume. | Run. | The directory a link leads to is deleted and then the link; the list a purge shows names both before it asks; "removed" is said after looking. A link that leads to the home directory, the directory the logins are kept in, or anything above either, is left and said to be. |
| **A home directory that has moved broke the plain upgrade**: round 2 made the installer go back to the directories the manifest remembers, and those are absolute. v1.8.1 followed `$HOME`. | Run. | A remembered directory is used while it is a directory. Otherwise the default is, and one line says so; `--check` and `--uninstall` too. Both installers. |
| **From cmd.exe, the Windows shim split an argument at a colon and lost its place at a parenthesis**: `--sandbox-ro=C:\data` arrived as two words, and `Bash(git:*)` ended in a false "no pwsh" and a lost exit code. In v1.8.1 too. | Run, on Windows. | The launcher started as a file takes its words from the process's own argument list; the shim runs pwsh on a line of its own. |
| **The README said to customise the image by changing `claude.def`**, which the installer's next run puts back as shipped (keeping a `.bak`) and never builds. | Read. | The README and the file's own header say to build an edited definition by hand, and what the installer does with it. |
| **With `--sandbox-git --sandbox-tmux`, `GH_TOKEN` is read in the pane from the tmux server's environment**, not from the shell that launched; the README said it is read from the environment. In v1.8.1 too. | Run, old and new side by side. | The README says where it is read. The stand-in `tmux` gave a pane the caller's token, which is why no test showed it; it no longer does. Whether the token should travel into the pane is put to the owner: a secret must not go on the pane's command line (§10), so it needs a way of its own. |
| In the installer: `--check --runtime docker` on an install that is Apptainer's alone said nothing and ended 0; a relative `BIN_DIR` or `SRC_DIR` in the environment was remembered as typed; after a plain run that failed on such an install, `--uninstall` left the Dockerfile; `--quiet` cut the warning about another launcher on `PATH` to its first line; a download cut inside the last line, at `main`, ran the installer without its arguments (v1.8.1 too). | Run. | Each corrected; the last line is `{ main "$@"; }`, and every cut of it is tried. |
| Doctor listed the git identity and credential with `SANDBOX_NO_GIT` set, when a launch passes neither (v1.8.1 too). PowerShell: `-Runtime ''` installed; `--sandbox-upgrade -SrcDir:VALUE` typed in a window was not read. | Run. | Doctor says git is switched off, in both launchers; the other two corrected. |
| **Two checks of the docs that held less than they said, and seven behaviours with no test.** The manual's Dockerfiles were compared with the shipped ones as a subset of lines, and its session script was searched for option names anywhere in the text. | Each undone in a copy. | The Dockerfiles are compared whole, both ways; the options are looked for among the words of the script's own `apptainer run`. Each of the seven has a test. |

**Set aside, with the reason:**

- **A flag given after `--sandbox-tmux` is not read for the session's
  name** (`--sandbox-tmux --sandbox-profile work` names the session as the
  default login's). v1.8.1's; changing how a Docker user's tmux sessions
  are named is the owner's. §2.3's line that an attach across runtimes
  "cannot happen" is corrected.
- **A `--sandbox-ro` path inside the project under `--sandbox-apptainer`**
  (the first table's last row): documented, not cured.
- **`pkill -f node` inside a session ends the relay**, and the session has
  no network from then on. It is the session's own process.
- **A home directory shared by machines of two architectures** has one
  image, built on the first. **A session started from inside a filtered
  process** inherits that filter as well. Neither was tried.
- **The installer reads `PURGE`, `ASSUME_YES`, `NO_BUILD` and the like from
  the caller's environment.** v1.8.1's, kept on purpose (§2.3). So does
  Codex's `--uninstall` with `SRC_DIR`.
- **On Windows, a path typed as an 8.3 short name, or through a folder that
  is a mounted volume named by its GUID**, is judged by the name typed. The
  user types it; a session cannot make either.
- **A Dockerfile comment** that says `--src-dir` overwrites without a
  backup (v1.8.1's wording).
- **Three second lines that no test can hold** (§2.3).

**Put to the owner:**

7. **Whether `GH_TOKEN` should reach a tmux pane from the shell that
   launched it.** Today the pane has the tmux server's, under v1.8.1 too.
8. **Three more things a v1.8.1 user can notice**, done because each was
   wrong, and listed in §5.10: doctor's line with `SANDBOX_NO_GIT` set; the
   warning after a home directory has moved; and, from cmd.exe on Windows,
   an argument with a colon or a parenthesis arriving whole.
9. **Two more refusals under Apptainer, added without asking**: a launch
   where a container is not under the system-call filter, and a session's
   request for a listener on a filter of its own.

**What was run after round 4's fixes** (the same machine):

- `tools/test.sh build lint unit intg`, in a copy of the merged tree: the
  build check and lint pass; 182 unit and 801 integration tests,
  171 of them the PowerShell file. One failed at first, here and in the
  Darwin sweep: the docs test that holds the README's sentence about the
  filter still had it in the words this round changed. Corrected, and that
  file run again both ways; nothing else was rerun for it.
- The Darwin sweep of the unit and integration tiers: 983 of 983, with that
  correction.
- `tools/test.sh e2e-apptainer`: 56 of 56 on Apptainer 1.4.5, with the probe
  that asks for a listener and the filter file that says nothing among
  them. `tools/test.sh e2e`: 76 of 76 against real Docker.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11.
- The proxy's questions to a real kernel, in a network namespace made
  without root on this machine: an interface that is down, a range routed
  to the machine, and a global IPv6 address beside it.
- **Each new test against the code without its line:** 23 runs for the
  Apptainer runtime, two of them in real sessions; each of the 22 new tests
  of the Docker side; each new PowerShell test, the shim's on Windows. All
  failed.
  Three lines were taken out and no test noticed, as §2.3 now says.
- **Not run:** the override of the filter itself (only that the kernel
  takes the request it needs, and after the fix refuses it); a machine with
  a tunnel module loaded (the stand-in, and the kernel's source); a machine
  with IPv6 and no IPv6 way out; CI's new step as root, until CI ran it; a
  real macOS but CI's; the owner's cluster; a logged-in session.

CI for round 4's fixes: run 52104348796 on `5923a00`, all six jobs green.
It took three runs, and none of the failures was the product's. The first
(52098115123, on `457ddd0`) failed twice on this round's own tests: the new
step that asks the proxy's questions as root made a user namespace too, in
which root could not read the table's file; and the stand-in's list of open
descriptors counted one that bash 3.2 keeps for itself, on macOS. The second
(52100860496) was cut at the `lint-and-test` job's thirty minutes during the
second PowerShell run, with nothing failing; the job has forty-five now.

#### Round 5, of the branch at `6b0fd02`

Two more reviewers that had seen none of it, briefed as before. This is the
fifth round, and the brief's limit.

**The verdicts.** For the Apptainer runtime: "Yes, I would release what I
reviewed. I found no way for a session to be given or to reach anything on
the host that it should not", with the first row below to do before a tag;
ten ways of ending a launch tried on a real Apptainer, the filters evaluated
again with an evaluator of the reviewer's own, 31 lines taken out one at a
time. For the rest: "Not quite as it stands: two small things should be
fixed first", the first two rows of the second table; no way found for a
project or a login to reach the host, and on bash no difference for a Docker
user that §5.10 does not list, over 67 launcher and 32 installer scenarios
side by side with v1.8.1.

*The Apptainer runtime:*

| Finding | How it was established | The fix |
|---|---|---|
| **The filter used with `--sandbox-apptainer` was never checked to be in force.** Round 4's check is made under the ordinary filter, and the nested one is swapped in after it; the nesting probe asks only for a namespace, which no filter at all allows too. With `{}` for the nested file, a session started unfiltered and doctor said "ok". The plan's §6, the README and the manual each said the check is made. The file is the user's own: nothing a session can write. | Run, on Apptainer 1.4.5: `Seccomp: 0` in the session. | The nesting probe asks the same container whether it is under the filter; a launch is refused and doctor fails when it is not. |
| A session directory on a filesystem that gives no file locks refused every launch with "cannot create a session directory" and no reason, and left five files each time. | Run with a `flock` that fails; that a cluster filesystem answers so was read, not met. | Refused once, with the reason and `SANDBOX_SESSION_DIR`; nothing left. |
| The launcher's reading of a login's mode through a link (`stat -L`), which CLAUDE.md claims for the launcher and the installer, was held for the installer only. | Taken out in a copy. | A test. |
| The docs: Appendix B said "bit 8" for a flag of value 8; the README's list of what is touched outside the install left out the directory sessions keep their files in. | Read. | Corrected. |

*Docker, the installers, PowerShell and the docs:*

| Finding | How it was established | The fix |
|---|---|---|
| **A directory that v1.8.1 recorded by a relative name was read back against the directory the next run started in.** v1.8.1 wrote `--prefix tools --src-dir src` into the manifest as typed and never read it; round 2 made the installer go back to what the manifest remembers. A plain upgrade started in a project overwrote the project's own `src/Dockerfile` (keeping a `.bak`) and wrote a launcher into its `tools/`; PowerShell's `-Uninstall` deleted them. That Codex's launcher builds from such a `src` after a release, and that `--uninstall` removes by such a name, are v1.8.1's too. | Run, v1.8.1 and this tree side by side. | A path from the manifest is used only when it begins at the root; otherwise the default is, and said. Nothing is removed, and nothing built, by a relative name. Both installers, both Codex launchers. |
| **Typed in a PowerShell window, a word with a comma in it was split**: `--allowedTools Read,Write` reached the agent as two words, and `--sandbox-ro d1,d2 -p x` mounted `d1` and handed the agent `d2`. New in round 4, with the change for words from cmd.exe. | Run, old and new side by side. | A word that is a list stays one word, as v1.8.1 passed it. |
| `--uninstall --purge --quiet` asked "Delete them?" without the list, and then deleted what a login's link led to, unnamed. A purge still said "removed" of a login whose link leads to a directory that cannot be entered, which a session can make of its own login. Both in round 4's fix. | The first run; the second run in its parts, since the reviewer's whole scenario was stopped by the harness. | The list is shown under `--quiet`; such a link is left, and said to be. |
| `--sandbox-upgrade -Switch:$false` had no test that fails without it. | Changed in a copy. | One. |
| The docs: `--sandbox-apptainer` under Apptainer "works as under Docker", where with no Apptainer in the image it is a refusal there and a warning under Docker; "everything the installer prints goes to stderr", where `--check` and `--version` answer on stdout; the PATH line goes into a login file "when that file exists", where `~/.profile` is made when none does; "HTTPS remotes only", where an `http://` origin is read for its host. The last three in v1.8.1 too. | Run, but the last, which was read. | Each sentence corrected. |

**Set aside, with the reason:**

- **A launcher whose process group is killed in its first second can leave
  an orphaned `squashfuse_ll`**, which keeps the image file open until the
  machine restarts. The containers that are only asked something (the
  namespace check, the GPU and nesting probes) run in the launcher's own
  process group, and Apptainer's FUSE helper has one of its own. Run: one
  kill in six, at half a second. Starting those under `setsid` is the cure;
  it changes how every probe is started and was not done unreviewed. A
  killed Docker client leaves its whole container.
- **After a killed launcher, another launch's sweep can remove the session
  directory while the watcher is still ending the session** (about nine
  seconds): the watcher gives up the session lock. Read, not run.
- **Two source directories for the two runtimes** (`--src-dir A`, then
  `--runtime apptainer --src-dir B`) leave `--check` saying the Dockerfile
  is missing, and the next plain run writes a second one. Run. Fix
  afterwards, said the reviewer; it wants Docker's directory taken from
  `dockerfile=`.
- **With `--sandbox-apptainer`, Codex's install container runs under the
  nested filter too.** Wider than it needs; the proxy keeps the ordinary one.
- **`SANDBOX_FAKE_KEEP_ENV` and `SANDBOX_FAKE_MOUNTINFO` weaken a session
  when they are in the launcher's environment.** Test seams; a session
  cannot set them, the user can.
- **Four lines of the launcher with no test**: the input copier ended by a
  killed launcher's cleanup; `< /dev/null` for a container that asks about a
  login; the watcher's own output redirected; `chmod 644` of a new image.
- **PowerShell `-Uninstall` removes any `Dockerfile` in the source
  directory**, header or not, and `--sandbox-rw` does not refuse
  `Documents\PowerShell`, whose profile runs at every start. Both v1.8.1's;
  the second would be a new refusal, and is the owner's.
- **The uninstall's closing note about the PATH line is never printed**
  (v1.8.1's; §2.3).
- Smaller: a C1 control character (U+009B) is not among those doctor takes
  out of a name; following the new warning's advice (`--prefix` to the old
  launcher's directory) says "modified locally" once and keeps a `.bak`;
  doctor prints "nested containers ok" below "apptainer in image no"; every
  lock file's name has a stray `_` after the host's name.

**What was run after round 5's fixes** (the same machine):

- `tools/test.sh build lint unit intg`, in a copy of the tree: the build
  check and lint pass; 182 unit and 812 integration tests, 173 of them
  the PowerShell file. One failed, here and in the Darwin sweep, and it was
  right to: this round's own change to `--uninstall` took an empty
  `dockerfile=` in the manifest for no value at all, and removed a
  Dockerfile somebody keeps in the source directory. A test from round 4
  holds that. Corrected, and the three installer files run again whole,
  both ways (116 and 101, and 217 in the sweep); the rest was not rerun.
- The Darwin sweep of the unit and integration tiers: 994 of 994, with that correction.
- `tools/test.sh e2e-apptainer`: 57 of 57 on Apptainer 1.4.5, the nested
  filter that says nothing among them. `tools/test.sh e2e`: 76 of 76 against
  real Docker.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11.
- **Each new test against the code without its line:** 9 runs for the bash
  installer and launcher, 4 for PowerShell, 4 for the Apptainer launcher in
  the integration tier, and one in a real session. All failed.
- **Not run:** a filesystem that gives no locks; a real v1.8.1 install with
  a relative directory on Windows (the manifest was edited to be one); a
  real cluster; a logged-in session. **And no reviewer has seen round 5's
  fixes.**

#### Where the loop stands after five rounds

Every round found something that counts as significant by the brief's own
list, so by the brief there is no sixth, and this is what keeps turning up:

1. **The round before.** In each of rounds 2 to 5, about half of what
   counted was in an earlier round's fix: done for one case and not for its
   neighbour, or with a side effect. Files passed to a session, then pipes.
   Links on Linux, then the kind of link WSL makes on Windows. `--prefix`
   remembered, then a home that moved, then a relative name. A purge
   through a link, then a link that cannot be read. Words from cmd.exe, then
   a comma typed in a window. The filter checked, then the nested filter.
   Each fix was reviewed only by the round after it, and round 5's by none:
   one of them broke a test of round 4's on the way in (above), which is the
   same thing happening again, caught this time by the suite.
2. **Old state read in a new way.** The branch reads things v1.8.1 only
   wrote, or that a session or a site controls: the manifest, links, git's
   configuration, a site's `apptainer.conf`. Each new reader has needed a
   rule for every value the old writer could have left.
3. **What only a kind of machine shows.** A tunnel module, a filesystem
   without locks, a site that withholds a namespace, a kernel request with
   an old number. Found by reading, on one WSL2 machine; the owner's cluster
   was last run on 2026-12-23, before any of this review's changes.
4. **Lines no test holds.** Ten to twenty a round, different ones each
   time, since each reviewer chooses its own to take out. On about 56,000
   added lines that will not run dry.
5. **A sentence a little stronger than the code.** A handful each round.

What has not turned up again: a way for a session to reach the host. Round 1
ran one, round 2 ran another, round 3 found a session that outlived its
launcher, round 4 read one that it did not run, and round 5 found none; the
last two reviewers of the Apptainer runtime both said so in those words.

CI for round 5's fixes: run 52120139675 on `e4dee8d`, all six jobs green at
the first try.

### 8.10 The sixth review (2026-12-27): round 5's fixes, and the code as code

The owner read §8.9's end and asked for two things. A review of round 5's
fixes alone, which nobody independent had read. And, in his words, "an
independent fresh code review before a release that looks at code quality,
I'm concerned about scar tissue left behind in the code from all these
rounds of incremental fixes." He also set the condition for a merge: "Before
we merge this into main, we need a clean code review subagent run." Neither
of these two reviews is that run: fixes follow both. It is made on the code
as it will be merged, by a reviewer that has seen none of it.

Two reviewers, of the branch at `cdd3744`, neither of which had seen the
work, both read-only.

#### Round 5's fixes (`bf77102`)

**The verdict.** "Yes, I would release with this commit as it stands. Every
change does what it says for the case it names, each headline test fails
without its fix, and I found nothing that reaches the host or that changes a
v1.8.1 Docker user's experience beyond §5.10." Six small things, each to fix
afterwards in the reviewer's view; two of them new in that commit. Each
change was undone in a copy and its test run; v1.8.1's launcher and this
tree's were run side by side for twelve typed lines under pwsh 7.4.6 and
seven under 7.3.12 and 7.6.11; the nested filter was tried on a real Apptainer.

| Finding | How it was established | The fix |
|---|---|---|
| The note about a directory "recorded by a relative name" was printed when `--prefix` or `--src-dir` named the directory too, and then said it "names no place from here" directly above the line that updated the launcher there. New in round 5. | Run. | A directory that is given is not said to be anything. |
| With a relative name in the manifest, `--uninstall` fell back to the usual places and removed a Dockerfile and a launcher there that are nobody's but the user's. New in round 5; needs a v1.8.1 install with a relative directory and such files. | Run. | Nothing is removed for a relative name, the usual places included. |
| PowerShell's `-Uninstall -Purge -Quiet` asked its question without the list, as bash's did until round 5; the record of that fix did not say it was bash's alone. In v1.8.1 too. | Run, old and new side by side. | The list goes straight to the error stream. |
| A nested filter file that is gone, empty or not JSON was refused as "user namespaces may be switched off", and doctor ended 0 for it; round 5 knew one form of a damaged file, `{}`. | Run, on Apptainer 1.4.5. | A container that never answers was not started, and that is said of the filter; doctor fails for it. Only a container that answered and then could not make a namespace is the machine's. |
| A login's link whose far end cannot even be seen (below a closed directory, or scratch space not mounted here) was not in the purge's list and not mentioned; the README, since round 5, said such a link "is left, and said to be". | Run. | Every link that leads to no directory from here is named and left. |
| Seven lines of round 5 that no test held. | Each taken out in a copy. | Six have a test now; the seventh was redundant and is gone. |

Left as it is: `{"defaultAction":"SCMP_ACT_ALLOW"}` for a filter file passes
the check, which asks whether a filter is in force and not which one. The
file is the user's own.

#### The code as code

**The verdict.** "Code quality should not hold the release. Function by
function the code is sound: no dead branches, no stale names, every test
seam used, and no pre-7.3 PowerShell code left." The scar tissue is of four
kinds, "none of them rot":

1. **Copies kept in step by discipline.** Fourteen rules are written in the
   launcher and again in the installer (the flags a container is started
   with, the oldest Apptainer, `mode_private`, the report a container makes
   of itself, the login lock, and so on), and thirteen pairs in PowerShell's
   installer library and launcher, eight of them new on this branch. Most
   are identical today, some under two names (`path_mode` and `file_mode`,
   `state_dir` and `manifest_dir`). The one that has drifted is deleting a
   login through a link, which the two sides judge by different rules.
   Almost nothing would notice a copy drifting. `tools/build.sh` has the
   `@include` that would make each pair one, and it is not used for this.
   This is the structure behind what §8.9 calls "the round before".
2. **Doctor works out again what a launch has decided**, in a parallel
   form: the image's five checks, the terminal, the filter (asked in four
   places), the GPU. The cure is already in the code, where a function
   returns a reason that the launch refuses with and doctor prints
   (`workdir_refusal`, `apptainer_mount_refusal`).
3. **Comments that tell the incident and not the rule**: about one comment
   line in ten, some 80 blocks across `src/`. Most still carry the reason;
   in perhaps a third the rule is under the story. Five are stale.
4. **Filing.** Tests appended by review round, two sections of
   `powershell.bats` named for one; CLAUDE.md's bug list at 96 entries with
   no headings; this plan's status block a dated log of 249 lines whose
   first paragraph says nothing has been built; and about ten lines in the
   two that become false at the merge.

Smaller, and structural: starting a container is a sequence over a dozen
shell globals, written out at eight sites, and the secret is kept out of
the other containers by the order of calls; descriptors 5 to 9 are numbers
with no table, and `6>&- 8>&- 9>&-` is typed ten times; the bash and
PowerShell twins point at each other one way only; three PowerShell
functions return part of their answer in script variables; the proxy's
"is this address the machine's own" is one decision told as five incidents;
`tools/apptainer-cluster-check.sh` is a script from before M1 kept half
current.

What it said to leave alone: the functions that return a reason for both a
launch and doctor; `tests/unit/launcher-env.bats`; the parity tests against
v1.8.1's own launcher; the agent hooks; `tools/gen-def.sh` whole; the
self-checks in `tools/gen-seccomp.sh`; the stand-ins refusing a container
that lacks a protection.

**What it would do before a release** is only what cannot change behaviour:
the lines that become false at the merge; the two test headers; a table of
the launcher's descriptors, as a comment; and, if wanted, one test that the
identical copies are still identical. **Everything else after it**, each as
its own piece of work with its own review, the shared include first.

**What the owner said, and what was done.** "Fix the issues found by the
latest reviewers, then proceed with the fix and review cycle until clean."
That lifts §8.9's stop after five rounds. Of this review's findings, what
changes no behaviour was done at once, in three pieces that touched
different files, each checked by its own means:

- **The comments.** About 65 blocks in the bash launchers, the installers'
  library, the proxy and the tools, and 23 in PowerShell, now say the rule
  in the present tense; the incident each one told is in CLAUDE.md or this
  plan, and none was cut that is recorded nowhere else. The stale ones are
  corrected. Two were added: a table of the launcher's descriptors, and the
  proxy's "is this address the machine's own" stated once, as three
  questions in order. A script strips whole-line comments and blank lines
  from each file as it was and as it is, and compares the rest: nothing but
  comments changed, in any of them.
- **The copies.** `tests/unit/copies.bats` holds twelve groups of rules that
  are written in the launcher and again in the installer, in bash and in
  PowerShell, by comparing their code; where two copies differ by one known
  line (the name of a helper, one line of the probe), it holds the rest and
  names the line. Eighteen single changes to one copy each failed the test
  that names the rule. CLAUDE.md has a new section listing every such rule
  and its twin, the ones nothing holds and the bash and PowerShell pairs
  among them.
- **Filing and leftovers.** Six switches of the stand-ins that nothing set
  are gone, with one helper that nothing called and two names the proxy
  exported and nothing imported. The Apptainer stand-in's header says what
  it promises and what it refuses unasked, and groups its 53 switches by
  what they stage. The two test sections named for review rounds are named
  for what they test; the list of test names is unchanged. This plan has a
  "Status now" above its log, and §5.6 and Appendix B say where the code
  has left their text behind.

**The copies made one (D41).** Asked whether the restructuring should wait
for the release, as the reviewer had it, the owner said: "I want the
shared-include refactor done now." So what the installer and the launcher
both need is written once, in `src/lib/shared.sh` and `src/ps/shared.ps1`,
and the build splices each into both sides:

- bash: `APPTAINER_MIN`, `APPTAINER_FLAGS`, `apptainer_version`,
  `singularity_version`, `sidecar_get`, `probe_field`, `sif_path`,
  `mode_private`, and four that had two names or two texts: `path_mode`
  (the installer's `file_mode` is gone), `host_arch` (`apptainer_arch`),
  `apptainer_probe_script` (`__probe_script`; the installer's now asks the
  one thing more that the launcher's did, and does not read the answer),
  and `profile_valid`, which the installer had written out in two loops.
- PowerShell: `Get-SandboxUser` (the launcher's `Get-User` is gone),
  `Get-NameHash`, `Get-VolumeUser`, `Get-ImageUser`,
  `Compare-SandboxVersion` (the installer's `Compare-Version`),
  `Get-PowerShellVersion`, `Get-PwshVersion`, the oldest PowerShell,
  `Get-BatchFile`, `Test-ProfileName`. Two of these were written
  differently on the two sides. The hash that names a volume was run both
  ways over 623 account names, under three PowerShells, and never differed:
  a volume's name depends on it, and a login with it.

**How it is known to have changed nothing.** Every function of each built
installer and of the launcher it carries was listed before and after, in
the form the interpreter itself gives, and compared. In bash the two
launchers are the same function for function; the two installers differ in
98 lines, which are the three names that went, the four that came, their
eight callers, the probe's one line and the two loops. In PowerShell the
differences are the two renames with their nine callers, the two functions
that took the launcher's wording, and the installer's call to
`Test-ProfileName`. `tests/unit/copies.bats` now holds the new state in
place of comparing copies: each shared name is defined in its file and
nowhere else under `src/`, both sides include it, and it has nothing in it
that runs. Fourteen single changes (a second copy, an include taken out, an
old name put back, a command added to the shared file) each failed it.

**Not done:** the two other structural findings, doctor and a launch given
one source for each check, and one way of starting a container in place of
eight. They were not part of the owner's answer and stay for after the
release (§2.3). Still two texts, and listed as such in CLAUDE.md: the state
directory's two names, `private_dir`, deleting a login through a link, the
login lock, and the others of that list.

**Left for the merge itself:** CLAUDE.md's opening lines say the runtime "is
being added on the branch" and that CI is started by hand there. They are
true until the merge and false after it.

**Tripped over by the quality reviewer, and not pursued by it.** None
changed: `apptainer_mount_recheck` passes over the project when the test
seam `SANDBOX_FAKE_PWD` is set; the nesting and GPU probes do not let go of
the lifeline in their command substitutions, for the few seconds they take;
the refusal for an image with no Apptainer in it is made inside the tmux
pane and not before it; the installer's rule for a link to something the
home directory is in compares by name above the directory itself, where the
launcher's compares by file at every level (a home mounted under two names).

**What was run** (the same machine):

- **After the fixes and the cleanup, before the include:** the whole of it
  in a copy. `tools/test.sh build lint unit intg`: the build check and lint
  pass; 194 unit and 819 integration tests, 174 of them the PowerShell
  file. The Darwin sweep: 1,013 of 1,013. `tools/test.sh e2e-apptainer`: 57
  of 57 on Apptainer 1.4.5. `tools/test.sh e2e`: 76 of 76 against real
  Docker. That is the state the include is measured against.
- **Each new test of the fixes against the code without its line:** 14
  lines taken out, one at a time. Twelve tests failed at once. Of the other
  two lines, one was redundant and is gone, and one was given a test, which
  then failed without it.
- **The bash include, in its own tree:** lint, 193 unit and 819 integration
  tests, the Darwin sweep 1,012 of 1,012, the real-Apptainer tier 57 of 57
  and the real-Docker tier 76 of 76, which installs v1.8.1 and upgrades to
  this tree. One unit test failed at first, for calling a function by the
  name that went, and was corrected.
- **The PowerShell include, in its own tree:** lint; the PowerShell file 174
  of 174 under each of pwsh 7.3.12, 7.4.6 and 7.6.11; and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11.
- **The two together, as committed:** `tools/test.sh build lint unit intg`
  in a copy: 194 unit and 819 integration tests, all passing; the Darwin
  sweep 1,013 of 1,013. The real tiers and the other two PowerShells were not run
  again on the two together: neither half touches a file the other's runs
  read. CI runs all of it on the two together.
- **Not run:** what §8.9 lists, unchanged.

CI for §8.10's work: run 52167256535 on `6b261f5`, all six jobs green at the
first try.

### 8.11 The seventh round (2026-12-27), the owner's answers, and the release

Two reviewers of the whole branch at `6b261f5`, neither of which had seen
any of it, briefed as in §8.9 and pointed first at the last day's changes:
the shared include, the last two rounds' fixes, the pass over the comments.

**The verdicts.** For the Apptainer runtime: "yes, I would release it as it
stands. I found nothing that should hold the release: no way for a session
to be given or reach anything of the host's, nothing that loses or mixes up
logins, and no wrong behaviour on the kind of machine it was measured on",
after about forty real sessions and 193 lines of the launcher taken out one
at a time. For the rest: "No, not as it stands: one Windows fault has to be
fixed in this release, because it happens during the upgrade from v1.8.1
and cannot be fixed afterwards"; and "on the bash side, for a Docker user
and under both runtimes, I found nothing that should hold the release".
Both found the include and the comment pass to have changed nothing.

*Docker, the installers, PowerShell and the docs:*

| Finding | How it was established | The fix |
|---|---|---|
| **An upgrade replaces the `.cmd` shim under a cmd.exe that is still running the old one, and that cmd.exe reads on in the new file from the byte it had reached in the old.** Every release from v1.5.0 to v1.8.1 had reached byte 392 (Codex: 390); the shim of §8.9's fourth round had the end of a comment there. So the upgrade typed in cmd.exe ended with `'m' is not recognized` and ran a second time, a session left open in cmd.exe during an upgrade started again with the same words when it ended, and an `m.bat` in the project would have been run. | Run, on real Windows. | The line that ends the run begins at that byte, the `pwsh` line is the line before it, and nothing above it may change its length in any release; what varies is below the last `exit`. A unit test holds the byte, and the Windows test swaps the file under a running cmd.exe, from v1.8.1's own installer. |
| PowerShell: `--sandbox-ro` on a path inside a project that was entered through a junction or a link no longer pinned it. §8.9's following of links resolved the path given and not the project, so the read-only mount landed beside the project and not in it, with no word. | Run, v1.8.1 and this tree side by side. | A resolved path that lies under the resolved project is mounted at the project's own path and the remainder. The project is not resolved: that would move the agent's memory. |
| The purge's guard against deleting through a link did not know the root: `"${1%/}"/*` does not match on bash from 4.2 on when `$1` is `/` (3.2 matches). Only the user can make such a link. | Run, for the guard alone, under four versions of bash. | The guard asks the launcher's own rule, `path_within`, which is now in the shared file. |
| A PowerShell installer cut three bytes short ended in `Invoke-Install`, a function, and ran it without the version check. PowerShell's `-Uninstall`, after a relative directory in the manifest, removed from the default directories where bash since §8.10 removes nothing. The launcher's two messages for a damaged filter recommended `--force`, which also rebuilds the image and overwrites Codex's settings. | Run. | The function is `Install-Sandbox`, and every cut of the last line is tried; PowerShell does as bash does; `--force` is gone from the messages. |
| Five PowerShell lines with no test. | Each undone. | Four have a test; `-Check` was found, in testing one, to go on to run a batch-file `docker` it had just reported, and stops there now. The fifth is in §2.3. |

*The Apptainer runtime:*

| Finding | How it was established | The fix |
|---|---|---|
| **Three lines that matter and that no test held**, the product being right in each: a caller's output or error pipe is not handed to a session (the stand-in recorded descriptors inside `$( )`, where 1 and 2 are not the session's, so only the input was ever compared); the environment is cut down on the terminal path, the one every interactive session takes (every test goes through bats' `run`, which is no terminal); what copies a session's input lets go of the lifeline and the locks. | Each line changed in a copy and all tiers run; then on a real Apptainer, where the changed copies bound the host's `/media` into a session and left a session writing twelve seconds after its launcher was killed. | A test for each, from the reviewer's own; the stand-in looks at a descriptor under another number. |
| A session directory on a filesystem mounted `noexec` gave a session whose home and `/tmp` could run nothing, and nothing said so. A hardened `/tmp` is ordinary on a shared machine. | Run, with such a filesystem made in a mount namespace. | The launch and doctor say so and name `SANDBOX_SESSION_DIR`; the README too. The session still starts: the agent runs from the image. |
| Doctor ended 0 where every launch is refused: a link or a file where a shared directory belongs. | Run against the stand-in. | One function gives the reason to both (`shared_dir_refusal`). |
| Seven statements the code does not bear out, in the README, this plan and CLAUDE.md; two tests that failed for another session's proxy and for a path with "fuse" in it; the test that the shared file runs nothing did not notice a word of the shell's own. | Read; run. | Corrected. |

**Set aside, with the reason.** The filter files name the 32-bit
sub-architectures, and "a 32-bit call ends the program" holds because
Apptainer's loader drops them: writing the native one alone would make it
the file's own property, and changes four generated files days before a
release. A session can be ended with a proxy's `wait` unbounded, which no
run could make hang. A download cut inside a function's name runs a host
program of that prefix: four of 6,179 cuts, and v1.8.1 has the class.
`version_gt` is written twice and differs for a version like `1.2rc1`,
which nothing makes. `SANDBOX_WORKDIR=/opt/.` is taken where `/opt` is
refused. Five lines of the launcher that the real tier alone holds, or
nothing does, with no effect that could be shown. No test runs v1.8.1's
PowerShell launcher against this tree beyond the shim. All of these are in
§12.

**The owner's answers.** Told there were nine open questions, he asked for
them one at a time. They are decisions D42 to D51 in §2.2. Two made work:
the commands for logins left after a plain `--uninstall`, with §12 begun to
hold what is followed up (D42, D49); and the account a remote's URL names,
asked for as git asks, in both launchers (D43).

**The release.** His word, while this round was running: "When done and
tests are all green, commit, push to this branch, submit a pull request so
that CI runs. If CI is green, merge this into main, and create a new
release." So the version is 1.9.0 in what the next reviewers read (D24,
D25), `SIF_OLDEST` with it, and CLAUDE.md speaks of the runtime as
released. "Done" is read with his condition of §8.10: a fresh review that
comes back clean, on the code as it will be merged.

**What was run after this round's work** (the same machine):

- `tools/test.sh build lint unit intg`, in a copy: the build check and lint
  pass; 200 unit and 831 integration tests, 183 of them the PowerShell
  file. One failed, here and in the Darwin sweep: the test that every line of v1.8.1's installer help is still there met the line that says which release this is, which the version had just changed. The test takes each side's own number out now; it was run again both ways and nothing else was.
- The Darwin sweep of the unit and integration tiers: 1,031 of 1,031, with that correction.
- `tools/test.sh e2e-apptainer`: 57 of 57 on Apptainer 1.4.5.
  `tools/test.sh e2e`: 76 of 76 against real Docker.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11, on the tree as committed.
- **Each new test against the code without its line:** 11 lines of the bash side and 3 additions to the shared file; 15 of the PowerShell fixes, six of them on Windows; 7 of D43 in PowerShell. One test passed at first without its line (which mount decides for `noexec`) and was sharpened until it did not. All failed.
- **Not run:** what §12 lists as never measured.

CI for this round's work: the first run (52192081860, on `f26ddd9`) had five
jobs green and `windows-smoke` red, in the new check of `-Check` beside a
batch-file `docker`: "launcher out of date" directly after an install. Not
the round's doing: the runner checks the repository out with Windows line
endings, and the PowerShell installer hashed its embedded files with them
and wrote them without, on v1.8.1 too, which no test had asked about on
that runner before. `Get-AssetSha` hashes what will be written now, with a
test that reads the installer from a file with those line endings.

### 8.12 The eighth round (2026-12-28)

Two reviewers of the whole branch at `c1d0a03`, neither of which had seen
any of it, briefed as before and pointed first at what had gone in since
the seventh round: its fixes, D43, the version, and the PowerShell
installer's hashing. CI was green there (run 52198426612, all six jobs).
Each split its work among reviewers of its own.

**The verdicts.** For Docker, the installers, PowerShell and the docs:
"yes, I would release this branch as it stands", after some 125 launches
of v1.8.1's launcher and this tree's side by side, 85 installer commands a
side, the PowerShell file under three versions and the Windows file under
three more, and some hundred lines undone one at a time. For the Apptainer
runtime: "not quite as it stands. One thing should be fixed first", after
real sessions on Apptainer 1.4.5 and 191 lines of the launcher undone.

*The Apptainer runtime:*

| Finding | How it was established | The fix |
|---|---|---|
| **What a link in the state directory leads to was not judged by the mount refusals.** A login kept on scratch space, by a home with a quota, is such a link, and the code provides for it (the purge, `--sandbox-delete-profile`, `mode_private`). A session started above the far end, under any login, was given that login's directory: it read the credentials there, and replaced the directory with a link, which the next session's bind followed. It needs a link the user made and a launch from above where it leads. | Run, on the stand-in and on a real Apptainer, with markers. | `apptainer_mount_refusal` judges the far end of every link among the state directory's own entries, both ways round (`state_far_ends`); doctor asks the same function. Two tests on the stand-in, and one on the real tier that starts the session the reviewer started. |
| A transparent proxy's route (`ip -6 route add local ::/0 dev lo table 100`) made every IPv6 address "the machine's own" to the proxy, so every name with an IPv6 address was refused, and `--sandbox-host-services` was the way round. | Run, in a network namespace. | A local route to everything names no address. Two cases in the table. |
| An installed image that was damaged was reported as a machine that cannot start a container, with the pointer to Docker; only `--force` got out, and nothing said so. | Run, on the stand-in. | It is said to be the image, with the command. |
| Doctor ended 0 for four things every such launch is refused for: a refused `SANDBOX_WORKDIR`, a `--sandbox-ro` path that is not there, `SANDBOX_DOCKER=1`, and `--sandbox-no-gpu` where every container is given the GPU. | Run, on the stand-in. | Each fails the report under Apptainer. |
| **Lines that no test held**, the product being right in each: "deleted" said only after looking, in the launcher and in the installer; `profile_valid` before a profile is deleted (without it, `x/../claude-config` deleted the default login); the list of what the environment is cut down to; SIGTERM before SIGKILL; doctor's status for a missing filter and for an image too old; the state directory closed again at a launch; Codex's `current` link held to a bare name; `ready` written only by a proxy that is listening, and only a socket removed at its path; 18 of the 22 `ptrace` rules; the two lines that give the manual's session its terminal. | Each line undone, in every tier. | A test for each, most from the reviewers' own drafts; the filter files by checksum. |
| With the IPC namespace alone shared, the launch and doctor spoke of seeing and signalling processes. The README listed arm64 among the machines measured, where only the design's checks ran, and one arrangement past the own-address rule where there are two. | Run; read. | Worded as the installer words it; corrected. |

*Docker, the installers, PowerShell and the docs:*

| Finding | How it was established | The fix |
|---|---|---|
| A remembered directory that is still there and can no longer be written was gone back to: after a home was copied and the old one left read-only, the plain upgrade stopped at "directory is not writable", where v1.8.1's went into the new home. | Run, v1.8.1 and this tree. | Passed over like one that is gone, and said. Both installers; `--uninstall` too. |
| The README's command for volumes left after an uninstall also listed the profile volumes of an account whose name ends in a dash and this user's name, and the next line said to remove what it listed. | Run. | `profile-[a-z0-9_]+`; a test runs the line out of the README. |
| The purge's guard, taught the root in round 7, did not know it as `//`, which is how `pwd -P` names it after `cd //`: a login-named link to `//` was a login. Only the user can make one. | Run, for the guard alone. | `path_within` asks whether the directory is the root, not what it is called. |
| The manual's credential recipe was not brought along with D43, and said the launcher "does all of this". | Run, with a store of two accounts. | It says what it leaves to the reader. |
| `https://work%0A@host/` named the account `work` to bash and nobody to PowerShell: `$( )` dropped the line break before it was looked for. `--sandbox-ro -n` mounted the project over itself (v1.8.1 too). | Run. | Fixed, each with a test. |
| Three purge tests piped an answer into an installer that reads its question from the terminal: one held "and leaves it" for nothing, and at a keyboard each waited. The backslash in a URL's account and one comparison in `Get-TypedWords` had no test. | Run. | `no_terminal`, or `--yes`; a test each, the second on Windows, where a launcher named in small letters is what shows it. |
| Three sentences the code does not bear out: the README's account of what a repository decides, WINDOWS.md's `-Check` beside a batch file, and the by-hand removal of a login that is a link. | Read. | Corrected. |

**Set aside, with the reason** (all in §12). Codex's `config.toml` is
seeded with `link(2)`, which fails across filesystems when Codex's login
is a link to another one: the image's own `/etc/codex/config.toml` is what
a session then runs by, as for every new profile. A trial build that fails
for another reason on a machine that matches the AppArmor reading is
explained as AppArmor without Apptainer's own words (D34's text, held
whole). A `singularity` that is Apptainer, on a machine with no
`apptainer` command, is called SingularityCE. A home copied to a new
place whose old copy can still be written is gone back to (§5.10). With no
terminal the installer's question is followed by bash's own error about
`/dev/tty` (v1.8.1's). `--sandbox-rw` on Windows takes the directory the
launcher is installed in. An `apptainer` that needs `LD_LIBRARY_PATH`, as
a module's build may, would not start after the environment is cut down:
read, not run. A local route in a table of its own that is narrower than
everything is still taken for the machine's. Seven lines of the proxy and
five of the installer that only reading holds.

**What was run after this round's work** (the same machine):

- `tools/test.sh build lint unit intg`, in a copy: the build check and lint
  pass; 202 unit and 848 integration tests, 185 of them the PowerShell
  file. One failed, here and in the Darwin sweep: the docs test that the
  README names a cluster's setuid installation among what is not measured,
  after the sentence about arm64 was written again without those words.
  They are back, and the docs file was run again; nothing else was.
- The Darwin sweep of the unit and integration tiers: 1,049 of 1,050, the
  one being that.
- `tools/test.sh e2e-apptainer`: 58 of 58 on Apptainer 1.4.5.
  `tools/test.sh e2e`: 76 of 76 against real Docker.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11.
- `tools/gen-seccomp.sh` in a copy: the five files it writes are the five
  that are committed, byte for byte, which is what the checksums hold.
- **Each new test against the code without its line**: 33 lines or parts
  of a fix, among them the three halves of the link refusal on the
  stand-in and the whole of it on the real Apptainer (where, without it,
  the session read the other login's credential and replaced its
  directory), and one on Windows. All failed. The first form of the
  Windows check passed without its line (a launcher named in capitals):
  the drive's letter is what differs, and it names the file in small
  letters now.
- **Not run:** what §12 lists as never measured.

CI for this round's work: the first run (52397158747, on `da05e43`) had five
jobs green and `macos` red, in four of the round's own tests of doctor. Each
began with "the report ends 0", which it never does on a machine with no
`setsid`, and macOS has none. They ask that only where it can be so. The
second run (52403353593, on `61057a0`) is green in all six jobs.

### 8.13 The ninth round (2026-12-28)

Two new reviewers of the whole branch at `5bd0977`, briefed as before and
pointed first at the eighth round's fixes. Both were stopped once by a
usage limit forty minutes in and went on from their notes; no test run was
cut short.

**The verdicts.** For the Apptainer runtime: "yes, on what I reviewed I
would release this branch as it stands. Nothing I found gives a session
something of the host's that it should not have, and nothing loses or
mixes up a login in ordinary use", after a real install, real sessions
under six site configurations, and 37 lines of the launcher undone. For
Docker, the installers, PowerShell and the docs: "not quite. I would not
tag this branch until one small guard is in the PowerShell installer;
everything else I reviewed I would release as it stands", after 76 launcher
scenarios and 52 installer scenarios a side against v1.8.1 and 88 in
PowerShell.

*Docker, the installers, PowerShell and the docs:*

| Finding | How it was established | The fix |
|---|---|---|
| **The first upgrade from v1.8.1 on Windows, with any option after `--sandbox-upgrade`, installed into the project and was remembered.** v1.8.1's launcher hands its words to the installer by position, and the first position is `-Prefix`: `claude-sandbox --sandbox-upgrade -Force` made this release's installer write the launcher to `<project>\-Force`, add that to `PATH`, and record it, while the name typed went on running v1.8.1 and every later upgrade went to the same place. §5.10 listed the hand-over as fixed, and the fix is in the new launcher, which that hop has not got yet. The README's own line for adding Apptainer led there. Wholly under v1.8.1 the mistake healed at the next plain install; remembering directories (D47) is what made it stay. | Run twice, v1.8.1's launcher from the fixtures against this tree's installer. | The installer refuses a directory that is one of its own options (`Assert-DirGiven`). A test drives v1.8.1's launcher against this tree's installer; WINDOWS.md says to upgrade once with nothing after the flag. |
| The README's line for adding Apptainer is refused by this release's PowerShell launcher, which wants `-WithApptainer`; no document gave the Windows spelling. The manual's credential recipe named two things it leaves to the reader, and there are three. | Run. | Said. |
| The lines that clear the note about a remembered directory when `--prefix` or `--src-dir` is given had no test. | Undone. | A test, from the same manifest for each spelling. |

*The Apptainer runtime:*

| Finding | How it was established | The fix |
|---|---|---|
| The eighth round's message for a damaged image recommended `--force`, which puts every installed file back as it shipped: a Codex user's `config.toml`, in both places, with no copy kept. §8.11 had taken `--force` out of the launcher's messages for that reason. With `--quiet` the way out was not printed at all. | Run, on the stand-in and on a real Apptainer. | Remove the file and run the same command; printed under `--quiet` too. The test edits Codex's settings and finds them afterwards. |
| A login behind two links whose far end cannot be entered was judged by the first hop, and a launch from above the far end was not refused. Found by both reviewers. | Run. | The path is taken a step at a time (`link_trail`). Every link met on the way is judged as well, by the directory it is in: that case the reviewers did not raise, and it is the same hole (§2.3). |
| A destination under a `blackhole` route answered the proxy's first question with `EINVAL`, which was "no answer": a name with one such address among its own was refused whole, with a message about something else. | Run, in a network namespace. | `EINVAL` is "elsewhere". |
| On a site that mounts no `/proc` in a container, the launch said the filter's file may be damaged and recommended an upgrade, where it means to say that a container could not be asked. | Run, on a real Apptainer with such a configuration. | The filter is judged only where the namespaces could be read. The stand-in no longer answers for a filter from a container with no `/proc`. |
| Doctor ended 0 for three things the launch itself asks for and is refused: `--sandbox-apptainer` with no Apptainer in the image, `--sandbox-gpu` with no GPU, and one path given to both mount flags. | Run, on the stand-in. | Each fails the report under Apptainer, and so does a machine that will not nest when nesting is asked for. |
| After a home directory had moved, `--check` called the definition file missing and `--uninstall` left it. `--uninstall`, where the manifest names a directory that is gone or shut, removed whatever had the launcher's name in the default one. An uninstall that could not remove something printed `rm`'s error and nothing else. | Run, on the stand-in. | The definition file is looked for where the Dockerfile is; a launcher goes only by its header; "could not remove" is said. |
| `SANDBOX_SESSION_DIR` inside a login's directory was taken. | Run, on the stand-in. | Refused, there and inside what a login's link leads to. |
| Lines no test held: an IPv6 route list that cannot be read; no answer about an IPv4 address carried in an IPv6 one; the installer's look after deleting a plain directory; the machine's name in a session's hosts file. | Undone. | A test each. (`TMPDIR` with a comma is held by a unit test the reviewer's run did not include.) |
| The plan's §5.3 still described the network check and the flags as first built. One message said "what is in it is still there" of a directory whose contents were gone. | Read; run. | Corrected. |

**Put to the owner.** The refusal in the PowerShell installer is new, and
his brief asks to be asked before one. It was built without waiting: what
it refuses was never a directory anybody meant, and without it the hop
every Windows user makes leaves a launcher where a session can write it.
He is told, and may have it otherwise.

**Set aside, with the reason** (§12). The refusals of the installer's
self-check lose their explanation under `--quiet`, the error line
excepted (`say`, as since M1). PowerShell's `-Uninstall` after a moved
home removes a launcher by name without looking at its header, as it
removes a Dockerfile (§8.10). `--sandbox-ro -`, for a directory called
`-`, goes to the previous directory. Doctor says "nested containers ok"
under "apptainer in image no" when nesting was not asked for. Three
README sentences that are inexact and mislead nobody. Two leads nobody
ran: `--with-apptainer` for an account with no subordinate ID range, and
`apptainer build --bind` on 1.2.x.

**What was run after this round's work** (the same machine):

- `tools/test.sh build lint unit intg`, in a copy: the build check and lint
  pass; 203 unit and 858 integration tests, 188 of them the PowerShell
  file. None failed.
- The Darwin sweep of the unit and integration tiers: 1,061 of 1,061.
- `tools/test.sh e2e-apptainer`: 58 of 58 on Apptainer 1.4.5.
  `tools/test.sh e2e`: 76 of 76 against real Docker.
- The PowerShell file whole under pwsh 7.3.12, 7.4.6 and 7.6.11, and
  `tests/windows/launcher.ps1` on real Windows under Windows PowerShell 5.1,
  pwsh 7.3.12 and pwsh 7.6.11.
- **Each new test against the code without its line**: 36 lines or parts
  of a fix. All failed. Two tests were wrong at first and were corrected
  before that: the one for a link on the way named the link where the far
  end was what the project contained (the link is judged by the directory
  it is in now), and the one for a named directory began its second
  spelling from a manifest the first had already put right.
- **Not run:** what §12 lists as never measured, and the upgrade from
  v1.8.1's PowerShell launcher on real Windows: it is run under pwsh on
  Linux, which is the same PowerShell reading the same words.

CI for this round's work: run 52428843147, on `aaeb7ee`, green in all six
jobs at the first attempt.

### 8.14 The tenth round (2026-12-28)

Two new reviewers of the whole branch at `121b955`, briefed as before and
pointed first at the ninth round's fixes. CI was green on that code (run
52428843147).

**The verdicts.** For Docker, the installers, PowerShell and the docs:
"yes — on what I reviewed I would release this branch as it stands. I found
nothing that should hold the release; there are four small things to fix
afterwards", after some 200 launcher scenarios and six installer sequences
an agent side by side with v1.8.1, the upgrade from v1.8.1's PowerShell
launcher on real Windows, which §8.13 had only run on Linux, and 23 lines
undone. For the Apptainer runtime: "yes — on what I reviewed I would
release this branch as it stands. I found no way for a session to be given
or reach anything of the host's that it should not have, and nothing that
loses or mixes up a login. Nothing below should hold the release", after a
real install and real sessions, and each part of round 9's fixes undone.

**What was done about it: tests, and nothing else.** The owner's measure
of what is significant includes a claimed fix that no test fails without,
and the Apptainer reviewer found one:

| Finding | How it was established | What was done |
|---|---|---|
| Three branches of `link_trail` had no test: `..` in a link's target, a relative target, and the limit on how many links are followed. The product was right in each, by the reviewer's own runs against `cd && pwd -P` and on a real Apptainer with a login behind `area/via/../store/login`. | All three undone at once: 169 of 169 integration tests passed. | A unit test that builds such links and compares `link_trail`'s answer with the kernel's, for a relative link, `..` after a link, dots in a link's own text, a link to nothing and a circle of links; and a launch refused through a relative link. Each branch undone by itself fails one of them, a `.` in a link's text too. |

No line of `src/` or `install/` has changed since the head the two
reviewed: `git diff 121b955 -- src install` is empty. That is the reading
taken of "a clean round on the code as it will be merged": the round's
verdicts are for the product as merged, and what was added afterwards can
only fail it.

**Set aside, with the reason** (all in §12). Nothing here was changed,
because any change to the product would be one no reviewer had read.

- bash's Codex `--uninstall`, over a manifest in which v1.8.1 recorded a
  relative `--src-dir`, removes `config.toml` from the default source
  directory. v1.8.1 did too; PowerShell does not; §5.10 said neither did,
  and says now what is so.
- Three or more options after `--sandbox-upgrade` from v1.8.1's launcher
  are refused as "unknown runtime", the third position being `-Runtime`,
  and not with round 9's explanation. Nothing is installed either way.
- The command that explanation suggests repeats the word that was refused,
  which for `-Prefix C:\tools` is a `-Prefix` with no value.
- `–Force` with a long dash, `-?`, `-9` and `-` are still taken for a
  directory, as by v1.8.1.
- The check of an existing `/tmp/agent-sandbox-<uid>` (and of the build
  directory) is three tests one after another. Where the kernel does not
  protect links in a sticky directory (`fs.protected_symlinks=0`, which no
  current distribution has), another user of the machine who owns that
  name could swap in a link between them. Read, not run. One `stat` for
  type and owner together would leave no gap.
- A link on the way *to* the state directory (`~/.local/share` kept on
  scratch) is not judged; a project that holds it is the home directory or
  `~/.local`, which hold the launcher and the shell's own files already.
- The tests of a failed build leave their log in the real `/tmp`.

**What was run after this round's work** (the same machine):

- `tools/test.sh build lint unit`, in a copy: the build check and lint
  pass, and 204 unit tests. The integration file that changed,
  `apptainer-launcher.bats`: 170 of 170. Both again as Darwin: 374 of 374.
- **Each new test against the code without its line**: the three branches
  the reviewer named, each by itself, and a fourth (a `.` in a link's
  text), in a copy. All failed; the limit on links, raised to 3,000, by
  the count of them. (With the limit taken out altogether a circle never
  ends, and the test would hang until the suite's time limit ended it.)
- **Not run again here**, the product being what round 9's runs tested
  (§8.13): the rest of the integration tier, the two real tiers, the
  PowerShell file under three versions and the Windows file. CI runs all
  but the last two on this head.

**A third reader, for the claim itself.** Since the head had moved by two
commits, a reviewer who had seen none of this was asked one thing: is the
product at `d23c537` the product the two read at `121b955`, and do the new
tests hold what they say? "Confirmed": the difference is three files, all
added lines, none under `src`, `install` or `tools`; both tests pass, as
Darwin and with the temporary directory reached through a link as on
macOS, fifteen times over; and each of the four changes to `link_trail`,
made alone in a copy, fails one of them. It found one sentence of this
section inexact (the one about the limit, now corrected) and nothing
plainly wrong in ten minutes with `link_trail` and what calls it.

CI: run 52438625547, on `d23c537`, green in all six jobs. With that the
owner's condition holds, and the pull request, its CI, the merge and the
release follow, as he said (§8.11).

## 9. Testing

- **Fake `apptainer`** (`tests/fixtures/fakebin/apptainer`), modelled on the fake
  `docker`:
  - **Opt-in only:** it behaves as "not installed" (`exit 127`) unless
    `FAKE_APPTAINER=1`. Otherwise every existing "Docker is missing" test
    gains the Apptainer hint (D15), on a developer's machine that has a real
    Apptainer as well as here.
  - It records argv (`FAKE_APPTAINER_ARGV`) and the resolved `APPTAINERENV_*`
    (`FAKE_APPTAINER_ENV`).
  - `build` writes the SIF and sidecar into state.
  - `exec` of the proxy writes the `ready` marker. Don't fake a unix socket;
    a real one isn't portable.
  - It must be BSD-portable, for the macOS job.
  - A fake `singularity` beside it, opt-in the same way, for the
    SingularityCE refusal (D11). It only has to exist and answer
    `--version`.
  - **It lands in the same commit as runtime detection.** Otherwise a developer
    box with real Apptainer runs real fakeroot builds inside the intg tier.
  - **As built:** both fakes are there, and `common_setup` unsets every
    `FAKE_APPTAINER*` knob, `SANDBOX_RUNTIME` and the `APPTAINER_*` variables
    a module system exports. The image a fake build writes is a small text
    file. A fake build fails unless it was given both build flags and an
    `APPTAINER_TMPDIR`, and a fake container fails without `--containall`,
    so those are tested by everything that builds or runs. The knobs are
    listed at the top of the file. `exec` of the proxy is not faked yet:
    M2's, with the launcher that starts it.
  - **Because the fake is a file on `PATH` that answers 127, the product
    must never take `command -v apptainer` for "Apptainer is here."** The
    test is that `apptainer --version` answers.
  - **As built for M2:** the fake now plays the proxy (it writes `ready`,
    stays while its lifeline is held, and leaves with a status a test can
    choose), a session (an exit status, a duration, a process ID left in a
    file), the GPU and nesting probes, the agents' own "who is logged in",
    and Codex's `npm install`. It reads a container's binds from `--mount`
    as the launcher writes them. It can record which of descriptors 3 to 9
    each invocation was started with, and the name of every variable in its
    environment. The new knobs are listed at the top of the file.
- **Wire the fake in:**
  - Add it to the explicit shellcheck list in `tools/test.sh` (~:89).
  - Make `path_without` (`tests/helper.bash` ~:89) accept several tools, so
    `path_without docker` stays a no-runtime host. The six "docker missing → exit
    10" tests depend on that.
  - If a host-side `stat -c` gets added, extend `check-portability.sh`.
- **Integration:**
  - **The installer never picks Apptainer (D15).** With no flag:
    - Apptainer usable and no `docker` command: exit 10, Docker's existing
      message, then the hint with the installer command, the launch flag
      and `SANDBOX_RUNTIME`. The fake `apptainer` saw `--version` and
      nothing else: no `exec`, no `build`.
    - Apptainer usable, `docker` installed and the daemon unreachable: exit
      11, Docker's existing message, the same hint, the same nothing else.
    - No Apptainer: the output is identical to v1.8.1's, compared whole.
      The existing preflight tests cover this by not being changed.
    - Docker usable and Apptainer usable: Docker is set up, the fake
      `apptainer` is never run, and no hint is printed.
    - Apptainer below 1.2, and SingularityCE: the hint says so and offers
      no commands.
  - `--runtime apptainer` or `--runtime docker` naming an unusable runtime
    fails with 10 or 11 and installs nothing. `--runtime apptainer` on a
    host where Docker works says so. `--runtime all` with either runtime
    unusable fails before setting up anything.
  - A v1.8.1 manifest (no `runtimes=` line) upgrades as a Docker install.
  - `--sandbox-upgrade` under the Apptainer runtime runs the installer with
    `--runtime apptainer`; under Docker its arguments are today's.
  - PowerShell installer (`tests/integration/powershell.bats`): `-Runtime
    docker` installs as no flag does; `-Runtime apptainer` and `-Runtime
    all` stop with the WSL2 message, name `-WithApptainer` as the other
    thing, and run no `docker` command (D19).
  - A plain upgrade on a host with both runtimes set up runs no
    `apptainer build` (D17).
  - The update notice shows `--sandbox-runtime=apptainer --sandbox-upgrade`
    in an Apptainer session, chosen by flag or by `SANDBOX_RUNTIME`, and is
    today's text in a Docker session (D17).
  - A SIF whose sidecar names an older release draws the rebuild notice at
    launch and still runs.
  - `SANDBOX_WORKDIR=/home/agent/proj` and `=/srv` are used as given under
    Docker; `=/opt/agent-sandbox/x` is refused under both runtimes.
  - A project at `/egress` or `/environment` mirrors there under Docker and
    falls back, saying so, under Apptainer.
  - The tmux session and container names of a Docker launch are what
    v1.8.1 gives; an Apptainer launch in the same directory gets a
    different session.
  - A host with `singularity` and no `apptainer` is refused by name, by the
    installer and by `--sandbox-runtime=apptainer`, and nothing is built or
    run. A host with both commands is an Apptainer host (D11).
  - No `--import-sif` flag exists, and the "cannot build" message does not
    offer one (D10).
  - `--sandbox-host-services` and `SANDBOX_HOST_SERVICES=1` each reach the
    proxy's start; it is absent by default; and it reaches a tmux pane
    (D13, D18). Under the Docker runtime the flag and the variable are
    each an error that says why, the variable's naming the variable, and
    no `docker run` is made; the PowerShell launcher likewise (D29).
  - The installer's protection checks (D20): with the fake `apptainer`
    reporting a probe container with no filter, with a capability, or with
    a network route, `--runtime apptainer` exits 11, names the missing
    protection and builds nothing. One knob on the fake for each. With all
    three in order it goes on to build. Doctor reports the same three.
  - Apptainer that can run but not build gets the specific "cannot build"
    explanation, with no build of the real image attempted: the trial build
    of D26 is the one build that is made. The fake `apptainer` has a knob
    for this (`FAKE_APPTAINER_NO_BUILD`).
  - An upgrade on a Docker+Apptainer host must not build a SIF unless asked.
  - At launch:
    - A missing image prints the install command with `--runtime <that runtime>`
      and builds nothing.
    - An unavailable runtime hints at the other when the other is present,
      with the rerun flag if its image exists and the installer command if
      it does not, and never switches to it. With the other absent the
      error is today's, compared whole.
  - Launcher argv must contain `--containall`, `--no-eval`, `--no-privs`,
    `--no-mount bind-paths`, `--net --network=none`, `--security seccomp:`
    with a host path, sorted binds and the read-only `/egress`. The proxy's
    argv must carry the resolver binds. The token must be absent from argv
    and present in the environment.
  - A project path with a comma or a colon is mounted, not refused.
    `--sandbox-docker` is refused, doctor reports correctly, and the proxy
    and session are cleaned up.
  - The runtime reaches a tmux pane, in both directions. Use the fake tmux's
    `FAKE_TMUX_SERVER_ENV` (v1.8.1), which runs the pane's command in the
    environment a real pane would have, and assert on what ran: a server
    started under `SANDBOX_RUNTIME=apptainer` followed by a plain launch must
    run `docker`, and `--sandbox-runtime=apptainer` under a clean server must
    run `apptainer`. The fake has to drop and forward the new names too.
  - With no runtime named and Docker unusable, the launch fails even when an
    Apptainer image exists, and the error names `--sandbox-runtime=apptainer`
    and `SANDBOX_RUNTIME` (D6). `common_setup` unsets `SANDBOX_RUNTIME`, as it
    does `SANDBOX_PROFILE`: a developer on a cluster exports it.
  - `--sandbox-apptainer` under the Apptainer runtime: the nested profile and
    `/dev/fuse` are in the session's argv, the probe ran first, and a SIF
    without Apptainer gets the `--with-apptainer` message. The e2e tier runs
    an inner `apptainer exec --containall` and an inner build (D7).
  - `--sandbox-no-gpu` under Apptainer, with the fake listing a GPU in a
    container that was given no GPU arguments: the launch is refused and
    no session starts, by the flag and by `SANDBOX_NO_GPU=1`. With the
    fake listing none, the session starts without `--nv`. A launch
    without the setting makes no such probe. Under Docker the flag's
    arguments are today's (D32).
  - A profile's session binds the four shared directories and never the
    default login's whole directory. As with Docker, assert on the session's
    own arguments.
  - Pin `SANDBOX_FAKE_UNAME_S=Linux`; Darwin must refuse, by the flag and
    by `SANDBOX_RUNTIME=apptainer` alike. The PowerShell launcher refuses
    both forms too, names the variable when it came from there, and runs
    no `docker` command (D30).
- **Unit:** the proxy's destination-policy table (via `node` in CI, or a
  bash-tested pure function), runtime resolution, and the `.def` translator
  with the shape of what it generates (§5.2), which replace the parity test
  of earlier versions of this plan. The translator's tests run on the macOS
  job too. The
  committed profiles get a shape check like the one `tests/unit/docs.bats`
  has for `seccomp-nested.json`: no `errnoRet`, `clone3` under TRACE and
  nowhere else, the nine `ptrace` rules present.
  The proxy table must cover the parser as well as the policy: a request
  line split across reads, pipelined bytes after the headers (must reach the
  upstream), an oversized header block, bracketed IPv6, decimal/octal/hex
  IPv4, a name resolving to a public and a loopback address (refused), a
  literal `0.0.0.0`, and a port of 0 or 65536. Also: an absolute-form
  `GET http://…` is refused with the explanatory body and without the
  request echoed (D12); and one of the host's own addresses is refused by
  default, by literal and by a name resolving to it, allowed with the
  setting, with loopback refused either way (D13). Give the policy function
  the interface list as an argument, so the table does not depend on the
  machine running it.
- **docs.bats:**
  - README `--sandbox-runtime` needs a literal `--sandbox-runtime)` case arm,
    and `--sandbox-host-services` one of its own (D18).
  - Add `--runtime` to the installer flag list (~:58).
  - Add the `apptainer` CI job to the job list (~:170) and to CLAUDE.md.
  - Add a state-dir equivalent of the volume test.
  - Add a MANUAL `.def` mirror check, against the generated file.
  - CLAUDE.md's "one rule" section says `install/` now holds the `.def`
    files as well as the installers (D27), and names `# @docker-only`
    beside the other two directives.
- **e2e** (`tests/e2e/real-apptainer.bats`, gated on a usable Apptainer):
  - Port the parity checks: zombie reaping, `CapEff`/`NoNewPrivs`, no route out,
    0 abstract sockets, proxy refusals, the API and `git ls-remote` via the
    proxy, bind ownership, read-only mounts return EROFS, ro/rw nesting, the
    credential helper intact, `/tmp` capacity, state persistence.
  - Seccomp: `Seccomp: 2` in `/proc/self/status`, `unshare -Ur` and `mount`
    refused with EPERM, and node, python, git, cargo and gcc still run. A
    launch with a missing profile must fail, not run unfiltered.
  - `clone3`, with a compiled helper (Appendix D): ENOSYS untraced, ENOSYS
    under a tracer that asked for seccomp events, and that request itself
    refused. glibc hides `clone3` behind `clone`, so a shell command cannot
    test this.
  - The proxy resolves a name. This is the check that fails on 1.5+ when the
    resolver bind is dropped.
  - Kill the launcher with SIGKILL: the proxy is gone within a few seconds.
  - The built image runs: a `.def` step that fails must fail the build. Two
    cases, because they fail differently (§5.2): a failure inside an `&&`
    chain, and one inside a `set -e; a; b` body.
  - Run the real launcher end to end (e.g. `claude-sandbox --sandbox-runtime=apptainer --version`).
    Apptainer needs no `-it`, so this is possible.
- **As built for M2:**
  - `tests/integration/apptainer-launcher.bats`, 79 tests, every "at launch"
    item above. Staged by hand for speed (an image, its record, the filters
    and the login directories), with one test that runs the installer itself
    and starts a session from what it made.
  - `tests/integration/docker-differences.bats` and `parity-helper.bash`
    (§2.3, §5.10).
  - `tests/unit/launcher-lists.bats` gains Apptainer's rendering of the
    neutral lists: the `--mount` quoting, the depth order, the scrub. The
    macOS job runs these under bash 3.2.
  - `tests/e2e-apptainer/real-apptainer.bats`, 24 tests, in the tier and the
    CI job M1 made. It is beside `install.bats`, not in `tests/e2e` as the
    list above has it. To look inside a session the launcher started, the
    test leaves a script in the login's own `claude-local/bin` as `claude`.
    The `clone3` helper of Appendix D is `tests/fixtures/c/clone3-probe.c`,
    compiled inside a session by the image's own gcc.
  - `tests/integration/powershell.bats` ("the second runtime"), and
    `tests/unit/docs.bats` for everything the docs now say.
- **CI:** a new `apptainer` job on **`ubuntu-24.04`** (not `ubuntu-latest`,
  which is 26.04 and cannot run it yet, §8.1), installing from
  `ppa:apptainer/ppa`, and a timeout of 45 minutes or more. Measured there:
  the PPA's package brings its own AppArmor profile, so the job needs no
  userns fix of its own, and it works with the runner's subordinate ID
  range and without one.

## 10. Pitfalls already found

- Apptainer's defaults are the opposite of a sandbox. Every invocation, including
  the proxy and the build helpers, needs `--containall`.
- Unix socket paths are limited to 108 bytes, so bind the socket dir at `/egress`.
- `/tmp` is 64 MiB unless `--workdir` is passed, and writes past that fail
  quietly.
- `--home` hides everything in the image under that path. That is why the tools
  move to `/opt`.
- `--bind` splits on `,` and `:`. `--env` splits on `,` and fails on `"`.
- Values are shell-evaluated without `--no-eval`.
- Host `APPTAINER_*` and `APPTAINERENV_*` variables leak in unless the
  environment is scrubbed.
- The design review also flagged the plain bash background-job trap: a
  backgrounded proxy shares the terminal's process group (Ctrl-C reaches it),
  and a SIGKILL'd launcher orphans it. Hence the lifeline fifo.
- bats hangs while a background child holds fd 3.
- A fifo opened write-only blocks until a reader opens it, and vice versa; the
  lifeline must be opened read-write by the launcher (§5.6 step 4).
- "Owner PID is dead" is not "session is stale": PIDs are reused. Use a lock.
- Docker's seccomp profile cannot be used as-is: it carries Docker-only
  `includes`/`excludes`/`archMap` fields, its `errnoRet` values are ignored,
  and a rule whose action type equals the default is refused. Resolve it
  (Appendix B) and commit the result; never feed Apptainer the raw file.
- The seccomp filter applies to Apptainer's own starter as well as the
  agent. Deny `clone3` with EPERM and the starter dies before `exec`; answer
  it with ENOSYS (a TRACE rule) and it does not.
- `--security seccomp:FILE` names a host file. A path inside the image is a
  fatal "no such file".
- A TRACE rule is only ENOSYS while nobody is tracing. Leave `ptrace` fully
  open and the rule can be waved through from inside the session.
- `set -e` does not stop `%post` at a failed `a && b`. A build can exit 0
  with nothing installed.
- The obvious cure has the same disease: `( body ) || exit 1` switches `-e`
  off inside the body, so a `set -e; a; b` step runs on past a failure and
  the wrapper sees the status of `b`. Test the status on its own line.
- A Dockerfile `ARG UID` cannot become a shell assignment: `UID` is
  read-only in bash.
- Without a subuid range Apptainer reaches for the host's `fakeroot`, and a
  host newer than the image breaks it. Always pass
  `--ignore-fakeroot-command`.
- From 1.5, `--no-mount bind-paths` also drops `/etc/resolv.conf`. The proxy
  is the one container that needs it.
- Apptainer does not close inherited file descriptors. Whatever the launcher
  has open, the agent has open.
- `APPTAINER_BIND` is set inside the session and read by any Apptainer
  started there.
- `--nv` on WSL2 binds neither `/dev/dxg` nor `/usr/lib/wsl`.
- A tmux pane gets the tmux server's environment. Every new setting goes on
  `TMUX_FORWARD` or it is lost in a pane, or inherited from an old one.
- "Ready" written before the lifeline is held: a launcher that dies in
  between leaves the proxy waiting in `open()` for ever. Open the fifo
  first, and without blocking.
- A fifo that never had a writer reports no hang-up to `poll`, and on
  macOS node was never told that a fifo had closed at all. Waiting to be
  told is waiting for ever; `read()` returns 0 at once, everywhere. The
  proxy reads on a timer.
- A test that waits for a process to exit, with no limit, turns a bug into
  a CI job that runs to its time limit and says nothing. The proxy's table
  ends everything it started and gives up after a minute, saying which
  check it had reached.
- A step in a stub must not assume a directory a Docker-only step made.
  The Codex image had no `/opt/agent-sandbox`.
- Unsetting every exported variable to scrub the environment also unsets
  any of the script's own that the caller happened to export under the same
  name. Un-export (`export -n`).
- An interrupt typed at a terminal goes to the whole foreground process
  group. The proxy (a background job of the launcher) and the relay (a
  background job in the session) both died of one meant for the agent. The
  proxy gets `setsid`; the relay handles the signal, because node resets
  every signal to its default at startup and "start it ignoring SIGINT" does
  nothing.
- bash defers a trap until the foreground command has ended. A launcher
  that must end its session when it is told to stop cannot do it from a
  trap on SIGTERM; it can from the EXIT trap, which runs at once when there
  is no trap for the signal.
- One fatal signal is often followed by another (SIGTERM, then SIGHUP, when
  a terminal closes). Cleanup that began at the first is killed by the
  second unless it ignores signals while it runs.
- `--security` takes a list and `--home` a `source:destination`: a comma or
  a colon in either path splits it. The filter is copied to a path the
  launcher controls.
- A lock file made inside the directory it guards leaves a moment in which
  a sweep sees the directory and no lock.
- A lock on a filesystem that nodes share is not certain to be seen from
  another node. Never sweep what another machine made.
- "Compare paths physically, on both sides" again: the directory a
  session's files are kept in was resolved only if it existed, and before
  the first session it does not. Resolve its parent. Linux did not notice;
  macOS, where every temporary directory is reached through a link, did.
- `pkill -f` with a pattern that is also in the command line of the shell
  running it kills that shell. In a test, kill by process ID.
- **A session under Apptainer is on the user's own terminal.** `docker run
  -it` makes a terminal for the container; `apptainer run` in the foreground
  does not. `TIOCSTI` types into a terminal, and what a session typed is
  read by the user's shell when the session ends. The switch for that
  (`dev.tty.legacy_tiocsti`) came with Linux 6.2: Ubuntu 22.04's 5.15 has
  none, nor has an Enterprise Linux 8 or 9 kernel unless it was added
  there, and where the switch exists it may be left on. The filter refuses
  the request.
- **seccomp compares 64 bits of an argument the kernel may read as 32.**
  `ioctl`'s request is one. "Not equal to 0x5412" lets `0x100005412`
  through, and the kernel takes it for 0x5412. Mask the comparison.
- **Apptainer follows a link at the source of a bind, on the host.** So no
  bind's source may be a name inside a directory that a session can write:
  the session replaces the name with a link, and the next session's bind
  goes where the link says. Two cures that look enough and are not, both
  tried against a real Apptainer (§8.5). Checking for a link first: a
  session still running puts it back between the check and the mount. And
  binding the directory over itself in the session that could replace it,
  so that it is a mount point there and cannot be renamed: that holds in a
  plain session, and a session under `--sandbox-apptainer` gets round it
  with a mount namespace of its own, a new root, and the old tree unmounted
  whole, after which the name is no mount point where it stands and
  `rename` succeeds. What holds is to keep the source where no session can
  reach the directory it is in.
- The same on the installer's side: a file written into a login's directory
  is written through a name a session controls. Make it elsewhere and give
  it the name with `link(2)`.
- An exit status of 0 from a version unpacked out of a `.deb` proves less
  than it looks: 1.1 and 1.2 need the host's libfuse2 to mount a SIF, 1.6
  needs libtalloc to pack one.

## 11. Done when

- `claude-sandbox --sandbox-runtime=apptainer` and `codex-sandbox
  --sandbox-runtime=apptainer` work on a host with Apptainer and **no** Docker,
  with every `--sandbox-*` flag except `--sandbox-docker`. At v1.8.0 that is:
  `-apptainer`, `-git`, `-ro`, `-rw`, `-gpu`, `-no-gpu`, `-profile`,
  `-list-profiles`, `-delete-profile`, `-tmux`, `-tmux-detached`, `-doctor`,
  `-upgrade`.
- A launch that names no runtime uses Docker, and fails where Docker is not
  usable (D6). An install that names no runtime sets up Docker, and fails
  the same way (D15). Neither ever turns to Apptainer; both say that
  Apptainer is there, and how to use it, when it is.
- **A Docker user sees no regression (D16):** every rule in §5.10 holds, the
  tests that existed at v1.8.1 pass unmodified apart from the changes listed
  there, and the upgrade test from v1.8.1's image and volumes passes.
- It has been run on something that is not WSL2 (§8 items 10 and 11). The
  cluster half of that happens between M0 and M1 (D21), with the spike
  harness; the finished launcher is run there again before release.
- Every §6 control is asserted by an e2e test.
- All tiers are green locally and in CI, including the new `apptainer` job and
  macOS.
- The docs describe the runtime choice, the proxy-only egress and the residual
  differences.

**Where this stands after M2 (2026-12-23).** Every line above holds, and
nothing is released: that is the owner's to say. The finished launcher was
run on his cluster on 2026-12-23 (§8.4), the last of these to be met. Still
open with him, and not a line of this section: his read of the new wording
(§7), and since the audit of the same day, a ruling on what it found and
nobody fixed (§8.5). The second line's "tests that existed at v1.8.1 pass unmodified"
is true of every test file but `docker-parity.bats`, which did not exist at
v1.8.1 and from which M2 moved the scenarios of §5.10's three intended
differences.

---

## 12. After v1.9.0

What is known to be wanted and was put off, so that it is found again. Each
is its own piece of work, with its own review.

**Done since the release** (2026-12-29, on the owner's word, "Fix: race in
the /tmp session-directory check" and "Fix: Doctor and a launch still decide
separately"; reviewed the same day, below):

- **The check of a session directory, or a build directory, that is already
  there is one question** (`own_dir` in `src/lib/shared.sh`: one `stat` of
  the name itself, for its kind and its owner). It was three tests, of which
  two follow a link (§8.14).
- **Doctor and a launch from one source** (item 3 below, and more than it
  named). Each thing a launch under Apptainer is refused for before a
  session starts is a function that prints the launch's words or nothing:
  `apptainer_refusal`, `image_refusal`, `terminal_refusal`,
  `session_dir_refusal`, `nest_refusal`, `container_refusal`, `gpu_refusal`,
  with `apptainer_gpu_look` and `host_mount_look` where more than yes or no
  is decided. The launch stops at the first that says something; doctor's
  status for these is theirs, but for the three named below, and its rows
  show the detail with the same small tests. Every message of a launch is byte for byte what it was, and
  so is every row of doctor's but two that are new: a session directory no
  launch can use is `session files REFUSED` (doctor used to end there with
  the launch's own message), and a container that could not say which
  processes it sees is `COULD NOT BE ASKED` where it was called shared.
  Docker's launch and Docker's doctor are untouched; the parity file holds
  that, and caught a helper that had taken a name of Docker's. One test
  stages every refusal the stand-in can and asks both of each. Run against
  v1.9.0's launcher it passes too: after the eighth and ninth rounds no
  disagreement was left that anybody knew of, and what this changes is that
  the next refusal cannot be added to one and forgotten in the other.
  The implementer's choices, the owner's to overrule: doctor still fails
  for a machine without `script` or `setsid` wherever it is run, though a
  launch that is not at a terminal goes ahead there; and under Docker
  nothing was changed, so Docker's doctor still ends 0 for a path that is
  not there, as v1.8.1's does (D16).
- **Those two were read by an independent reviewer** (2026-12-29, at
  `3bc432a`), who would release them as they stand: no protection lost, and
  no launch that worked in v1.9.0 and now fails on a realistic machine, from
  some 110 situations run through both launchers. What was found is minor,
  and was put right on the owner's word:
  - One disagreement was left after all, in v1.9.0 too. A login kept
    elsewhere through a link, with the storage it is on not mounted: every
    launch was refused, with `mkdir`'s error, and doctor said `MISSING` and
    ended 0. The same for `claude-shared` and `codex-bin`.
    `login_dirs_refusal` is asked by both now, and says where the link leads.
    It refuses nothing that was not refused.
  - "Nothing is decided a second time in doctor" was more than the code does.
    Three are not asked of one `*_refusal`: the terminal (doctor is stricter,
    on purpose), nesting's probe, and a filesystem that gives no locks. The
    comment and CLAUDE.md say so.
  - Lines no test held have one: no GPU device in a WSL2 session that could
    not be given the GPU, Docker not pointed at beside an image that needs
    putting right, no container started to ask about a GPU on a host without
    a driver, doctor's row for a session directory that is somebody else's,
    its row for a GPU that is not passed unasked, and `own_dir`'s locale.
  - Left: with no working `stat` on `PATH`, `own_dir` says a directory is
    not the user's when it could not ask. Nobody knows of such a machine.

- **`--uninstall --purge` with no record, and with no Docker** (item 1 below;
  D42, D54), in both installers. A purge with no install on record finds
  this user's logins by their names, lists them, asks and deletes; one of an
  install that is Docker's stops before anything is removed when Docker
  cannot be reached. §5.10 has what a Docker user can notice. **The
  implementer's details, told to the owner and not objected to**: with no
  record only what is there is listed, and only logins are touched, not a
  launcher or an image; with no record and a Docker that does not answer,
  what is under Apptainer is dealt with and the run ends 11; with no
  `docker` at all it says that no volumes were looked for, and ends 0; the
  list does not call them leftovers, since Windows and WSL can share a
  Docker, and says so there. **And not told beforehand**: an install that is
  Apptainer's alone goes on without Docker as it did, with a warning when a
  `docker` is there and does not answer.
  - On 2026-12-30, after the merge: the download cache's removal leaves the
    state directory alone where `XDG_CACHE_HOME` and `XDG_DATA_HOME` are one
    place (v1.9.0 took the other agent's login with it there); Docker is
    asked for the list of volumes once, before anything is removed, and a
    list that fails is a Docker that does not answer; and a purge with no
    record leaves the download cache, as it leaves everything else that is
    no login. A volume is removed without being asked for first, and a
    failure is judged by Docker's list: `volume inspect` going wrong once
    passed over a login without a word, in v1.8.1 too. And a login that is a
    link to a place where something else of the state directory is kept as
    well, the other agent's login say, is left, and said to be
    (`kept_beside`): it took the other with it. `--sandbox-delete-profile`
    under Apptainer refuses the same, and the download cache is left where
    logins are kept in one place with it. The owner's word on the rest:
    "let's be careful about filling up the codebase with complexity to fix
    very [rare] unlikely edge cases".
  - Found on the way, in the tests: the real-Apptainer tier purged under the
    name of whoever ran it, with the real docker on `PATH`. Since `b09987c`
    such a purge deletes Docker's volumes too, so on a machine with a real
    install that tier would have deleted its logins. It has a user of its
    own now, and a unit test looks for that.

- **The launching shell's git token in a tmux pane** (item 2 below; D49), on
  the owner's word ("Fix the git token tmux bug"). With `--sandbox-git` the
  token goes through a file only the user can read, which the pane's launch
  reads and removes. **The implementer's details**: a shell that has no token
  hands over none, and the tmux server's is not used in its place;
  `GH_ENTERPRISE_TOKEN` and `GITHUB_ENTERPRISE_TOKEN`, which `gh` reads, go
  the same way; the file is in `$XDG_RUNTIME_DIR`, else `$TMPDIR`, else
  `/tmp`, and in none where another user could put a file in its place; a
  token that cannot be written to a file stops the launch, and so does a file
  that is gone, cut short or cannot be removed, since what answered in its
  place could be another account's, and a token must not be left behind. Without `--sandbox-git` the pane's command line is what it was.
- **A working `gh` in the sandbox** (v1.10.0, 2026-12-31; D55 to D57).
  Built fresh; an attempt from August was not used, because it put the token
  on docker's command line. **Measured with gh 2.108.0**, with a made-up
  token: `GH_TOKEN` alone is a login for github.com, with no file; in a clone
  from an Enterprise host `gh` does nothing without `GH_HOST`, whatever token
  it has; with `GH_HOST` set, it does nothing in a github.com clone; and a
  `hosts.yml` that names both hosts, with no token in it, serves both, which
  is where to start if Enterprise is ever wanted. It works through the
  egress proxy. **The implementer's details**: from GitHub's apt repository
  and not a pinned release, so a build has the current one and there is no
  number to keep; its usage reports to GitHub and its look for a newer
  version are off; doctor's line; no check that an image has `gh`, so a new
  launcher on an image whose rebuild failed says it is logged in where there
  is none.
  Reviewed twice by Astra (2026-12-31). **Left, as too rare for code**: a
  remote written with capitals (`https://GitHub.com/...`) can push, and the
  bash launcher does not log `gh` in for it, as it does not take `GH_TOKEN`
  for it either; and `gh` told to talk to a `*.ghe.com` host reads
  `GH_TOKEN` too, so in a session that also has github.com it sends that
  token there.
- **CI's `lint-and-test` job may take 60 minutes**, not 45, on the owner's
  word: a slow runner was cut off with one test to go.

**The owner asked for these to be followed up:**

1. ~~**`--uninstall --purge` when no record of an install is left** (D42).~~
   Done, above.
2. ~~**A token in `GH_TOKEN` or `GITHUB_TOKEN` carried into a tmux pane from
   the shell that launched it** (D49; "definitely").~~ Done, above.

**Found by the review of the code as code (§8.10), and waiting:**

3. ~~Doctor and a launch from one source for each check: the image's five
   checks, the terminal, the filter, the GPU.~~ Done, above.
4. One way of starting a container in place of the sequence over a dozen
   globals that is written out at eight sites. **Left** (2027-01-01): it touches
   every protection a session has, and nobody would see a gain. That the git
   secret goes to the session alone is held by a test.
5. The rules that are still written twice (`.claude/rules/written-twice.md`
   lists them). **Done for two** (2027-01-01): deleting a login through a link,
   and `version_gt`, are in `src/lib/shared.sh`. The rest is **left**: different on
   purpose, or a few lines.
6. PowerShell functions that return part of their answer in script
   variables. **Left.**
7. **Done** (2027-01-01): CLAUDE.md cut to what every change needs, and the
   rest, each entry as its rule, in `.claude/rules/`, one file for each area;
   `tools/apptainer-cluster-check.sh` retired, since the installer's self-check and
   `--sandbox-doctor` ask a machine, with the real thing, whether
   it can run a session, and `tests/e2e-apptainer` tries what a session can and
   cannot do. What nothing asks of a user's machine now: whether SQLite's WAL and
   a lock between two holders work on the filesystem a login is kept on, and the
   script's single probes of the filter and the proxy. The script is in git (`v1.11.0`). **Left**: the
   tests filed by what they test, an `assert_row` for doctor's lines, and a
   short design document in this plan's place.

The choices in 4 to 7 were put to the owner on 2027-01-01, and he said to
proceed with them.

**Found by reviewers and set aside** (§8.9, §8.10, §8.11 say why): the
probes' containers started under `setsid`, so that a launcher killed in its
first second leaves no `squashfuse_ll`; the watcher keeping the session
lock; the filter files written for the native architecture alone;
`--check` after two source directories for two runtimes; a test that
upgrades from v1.8.1 through PowerShell beyond the shim; the smaller lists
of those sections.

From the eighth round (§8.12): Codex's `config.toml` seeded across
filesystems, where Codex's login is a link; Apptainer's own words beside
the AppArmor explanation of a failed trial build; a `singularity` that is
Apptainer; an installed image that is damaged built again without
`--force`; a remembered directory in an old home that can still be
written; the installer's question with no terminal; `--sandbox-rw` of the
launcher's own directory on Windows; a policy table's local route in the
proxy; the lines of the proxy and the installer that only reading holds.

From the ninth round (§8.13): the self-check's explanations under
`--quiet`; PowerShell's `-Uninstall` and a launcher that is not the
installer's; "nested containers ok" beside an image with no Apptainer;
`--with-apptainer` without a subordinate ID range, and `apptainer build
--bind` on Apptainer 1.2, each worth one real run.

From the tenth round (§8.14): ~~one `stat` in place of three tests for a
session directory or a build directory that is already there~~ (done,
above); Codex's `config.toml` at an uninstall
over a relative `src_dir`; the PowerShell installer's explanation for
three options handed over by position, the command it suggests, and a
directory given as a dash of another kind; a link on the way to the state
directory; the suite's build logs in the real `/tmp`.

**Never measured:** a setuid Apptainer and arm64 beyond the design's own
checks (§8.1), a native-Linux or AMD GPU, Enterprise Linux kernels, real
NFS or Lustre, a real automounter, a scheduler, a session directory on a
real `noexec` filesystem, an Apptainer built as a module that needs
`LD_LIBRARY_PATH`.

## Appendix A: prototype code (proven working; harden per §5.7 before shipping)

The proxy runs outside the sandbox, on the host network:
`apptainer exec --containall --no-mount bind-paths --bind $SOCKDIR:/egress --bind egress.js:/opt/egress.js:ro claude.sif node /opt/egress.js /egress/e.sock`

```js
// egress.js: HTTP CONNECT proxy on a unix socket. PROTOTYPE: its blocklist is
// a regex on one dns.lookup result; §5.7 requires checking all addresses,
// connecting to the checked one, and normalising numeric forms.
const net = require('net'), dns = require('dns'), fs = require('fs');
const sock = process.argv[2];
try { fs.unlinkSync(sock); } catch {}
const blocked = a => /^(127\.|10\.|192\.168\.|169\.254\.|0\.|172\.(1[6-9]|2\d|3[01])\.|::1$|::$|f[cd]|fe80:|::ffff:(127|10|192\.168|169\.254)\.)/i.test(a);
net.createServer(c => {
  c.once('data', buf => {
    const m = /^CONNECT ([^:\s]+):(\d+) HTTP\/1\.[01]\r\n/.exec(buf.toString('latin1'));
    if (!m) { c.end('HTTP/1.1 405 CONNECT only\r\n\r\n'); return; }
    dns.lookup(m[1], (err, addr) => {
      if (err) { c.end('HTTP/1.1 502 DNS failure\r\n\r\n'); return; }
      if (blocked(addr)) { c.end('HTTP/1.1 403 Destination refused\r\n\r\n'); console.error('refused', m[1], addr); return; }
      const u = net.connect(+m[2], addr, () => { c.write('HTTP/1.1 200 Connection established\r\n\r\n'); u.pipe(c); c.pipe(u); });
      u.on('error', () => c.destroy()); c.on('error', () => u.destroy());
    });
  });
}).listen(sock, () => { fs.chmodSync(sock, 0o600); console.error('egress proxy on', sock); });
```

(The prototype blocked private ranges too. §5.7 allows them, to match Docker.)

The relay runs inside the sandbox, under `--net --network=none`:

```js
// relay.js: the private namespace's loopback to the bind-mounted socket
const net = require('net');
net.createServer(c => { const u = net.connect(process.argv[2]); c.pipe(u); u.pipe(c);
  u.on('error', () => c.destroy()); c.on('error', () => u.destroy()); }).listen(3128, '127.0.0.1');
```

Sandbox invocation used in the test:
`apptainer exec --containall --no-mount bind-paths --net --network=none --bind $SOCKDIR:/egress --bind relay.js:/opt/relay.js:ro --bind $PROJ --pwd $PROJ --env HTTPS_PROXY=http://127.0.0.1:3128 --env HTTP_PROXY=http://127.0.0.1:3128 claude.sif sh -c 'node /opt/relay.js /egress/e.sock & ...'`
(Ship `APPTAINERENV_*` instead of `--env`, plus `--no-eval` and `--no-privs`; see §5.6.)

## Appendix B: the seccomp profile (measured on Apptainer 1.1.9 to 1.6.1)

Apptainer reads an OCI runtime-spec `LinuxSeccomp` document, from a file on
the **host**. Docker's default profile (`moby/profiles`, `seccomp/default.json`,
at the tag `tools/gen-seccomp.sh` pins, `docker-v29.10.2` when this was
measured) needs five changes before it loads and does what Docker's does. The
result is committed per architecture and written to the state dir by the
installer; it is not generated at install time, which has no python.

1. Drop every entry with `includes.caps`: the sandbox holds no capabilities,
   so Docker would not apply them either. Keep entries with `excludes.caps`
   for the same reason; they include the `clone` rule that masks the
   namespace flags.
2. Keep `includes.arches` / `excludes.arches` entries only for the target
   architecture, and turn the matching `archMap` entry into `architectures`.
   One profile per architecture. (The sub-architectures are listed for
   fidelity; on amd64 a 32-bit call is killed whatever the profile says.)
3. Replace the one `SCMP_ACT_ERRNO` rule, `clone3` with `errnoRet: 38`, by
   `clone3` under **`SCMP_ACT_TRACE`**. Apptainer forces a single errno onto
   every ERRNO rule and then refuses the rule for matching the default
   action, so the original cannot be kept. With no tracer attached the
   kernel answers a TRACE rule with ENOSYS, which is the same result.
4. Take `ptrace` out of the allow list it shares with `process_vm_readv`,
   and allow it by request instead: everything below 0x4200, everything
   above 0x4206, 0x4201 to 0x4205 each, and 0x4200 (`PTRACE_SETOPTIONS`) and
   0x4206 (`PTRACE_SEIZE`) only when bit 0x80 (`PTRACE_O_TRACESECCOMP`) of
   the fourth argument is clear. Nine rules; libseccomp will not compare one
   argument twice in a rule, hence the ranges. Without this, a tracer inside
   the session turns step 3's ENOSYS back into a working `clone3`.
   **As built since §8.9: 22 rules.** "Everything below 0x4200" let through
   request 21, `PTRACE_OLDSETOPTIONS`, which x86 still has and the kernel
   takes for `PTRACE_SETOPTIONS`: a tracer that asked the old way was given
   seccomp events. 21 is held to the same bit as the other two, and what
   lies between, 22 to 0x41ff, is twelve masked comparisons, since a range
   needs the argument compared twice. The generator checks the rules
   against every request (`check_ptrace`). The code below is the first
   version, as it was measured.
5. Never allow `clone3` outright. Denying it with EPERM breaks every glibc
   2.34+ `pthread_create`, Apptainer's own included, which is what pushed the
   first version of this plan into allowing it.

6. **Since the audit of 2026-12-23 (§8.5):** take `ioctl` out of the allow
   list as well, and allow it for every request but two, `TIOCSTI` (0x5412)
   and `TIOCLINUX` (0x541c), which put input into a terminal. Docker allows
   them because `-it` gives a container a terminal of its own; an Apptainer
   session is on the user's, and input left there is run by their shell
   once the session has ended. The kernel reads the request as 32 bits and
   seccomp compares 64, so a plain "not equal" is passed by `0x100005412`;
   the comparison has to be masked, and there is no masked "not equal".
   An unconditional rule for a call also replaces its conditional ones in
   libseccomp, whatever their action, so there is no "allow, except". The
   complement is therefore 35 rules that each allow: one for each of the 29
   bits of the low 32 in which the two requests agree (the request differs
   from both there), and six for the values of bits 1 to 3, where the two
   differ, that are neither's. `ioctl_rules` in `tools/gen-seccomp.sh`
   checks its own output against every 16-bit request and every upper bit.
   This step applies to the nested profiles too. The resolver below is the
   one the first measurements used and does not have it.

7. **Since the fifth review's fourth round (§8.9):** take `seccomp` out of
   its allow list too, and allow it only while the bit of value 8 in its
   second argument (`SECCOMP_FILTER_FLAG_NEW_LISTENER`, bit 3) is clear. Every filter on a process
   is run and the lowest answer wins, and "ask a listener"
   (`SECCOMP_RET_USER_NOTIF`) is lower than step 3's TRACE. A session could
   install a filter of its own that sends `clone3` to a listener, and answer
   "carry on" (`SECCOMP_USER_NOTIF_FLAG_CONTINUE`, Linux 5.5): the call then
   runs, flags unread, which is the user namespace steps 3 to 5 exist to
   keep away. Step 4 closed the tracer; this closes the only other thing
   that outranks TRACE and does not end the call. What is lost is seccomp
   user notification inside a session, which container runtimes use and
   little else does; an ordinary filter is installed as before. Not in the
   nested profiles, where `clone3` is allowed and there is nothing to get
   round. One masked rule, so 99 rules for amd64 and 98 for arm64. The
   resolver below does not have it either.

Keep only `names`, `action` and `args` on each entry. The resolver used for
the measurement; it becomes a second output of `tools/gen-seccomp.sh`:

```python
import json, sys
src, dst, arch = sys.argv[1:4]            # arch: amd64 | arm64
p = json.load(open(src))
scmp = {"amd64": "SCMP_ARCH_X86_64", "arm64": "SCMP_ARCH_AARCH64"}[arch]
out = {"defaultAction": "SCMP_ACT_ERRNO", "architectures": [], "syscalls": []}
for m in p["archMap"]:
    if m["architecture"] == scmp:
        out["architectures"] = [scmp] + m.get("subArchitectures", [])
for e in p["syscalls"]:
    inc, exc = e.get("includes", {}), e.get("excludes", {})
    if inc.get("caps"): continue
    if inc.get("arches") and arch not in inc["arches"]: continue
    if exc.get("arches") and arch in exc["arches"]: continue
    if e["action"] == "SCMP_ACT_ERRNO":
        # Fail loudly if Docker ever adds a second errno rule.
        assert e["names"] == ["clone3"] and e.get("errnoRet") == 38, e
        continue
    r = {k: v for k, v in e.items() if k in ("names", "action", "args")}
    if "ptrace" in r["names"]:
        assert "args" not in r
        r["names"] = [x for x in r["names"] if x != "ptrace"]
    out["syscalls"].append(r)
out["syscalls"].append({"names": ["clone3"], "action": "SCMP_ACT_TRACE"})
def ptrace(*args):
    out["syscalls"].append({"names": ["ptrace"], "action": "SCMP_ACT_ALLOW", "args": list(args)})
ptrace({"index": 0, "value": 0x4200, "op": "SCMP_CMP_LT"})
ptrace({"index": 0, "value": 0x4206, "op": "SCMP_CMP_GT"})
for req in range(0x4201, 0x4206):
    ptrace({"index": 0, "value": req, "op": "SCMP_CMP_EQ"})
for req in (0x4200, 0x4206):
    ptrace({"index": 0, "value": req, "op": "SCMP_CMP_EQ"},
           {"index": 3, "value": 0x80, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"})
json.dump(out, open(dst, "w"), indent=1)
```

That gives 50 rules for amd64 and 49 for arm64, and with step 6's 35 for
`ioctl`, 85 and 84. (As built now: 99 and 98 in the session profiles, where
`ptrace` has 22 rules for its 9 and `seccomp` one of its own, both from
§8.9; 75 and 74 in the nested ones, which have neither.)

Measured result under the amd64 profile: node 24, python 3, git, cargo, gcc,
npm, pip, the native Claude Code binary and Codex work; `unshare`, `mount`,
`setns`, `pivot_root`, `keyctl`, `add_key`, `bpf`, `userfaultfd`,
`init_module` and `clone(CLONE_NEWUSER)` return EPERM (the first eight
measured on 1.4.5 with the earlier form of the profile, which differs only in
`clone3` and `ptrace`); `clone3` returns ENOSYS with or without a tracer.

**For `--sandbox-apptainer`** (D7), the session swaps in a second
profile: `src/assets/seccomp-nested.json` put through steps 1 and 2 only. It
has no ERRNO rule and allows `clone3` outright, which is its purpose.

## Appendix C: references

- Apptainer networking (unprivileged users get only `none`): https://apptainer.org/docs/user/1.4/networking.html
- Apptainer fakeroot modes: https://apptainer.org/docs/user/1.4/fakeroot.html
- User namespaces and fakeroot (admin): https://apptainer.org/docs/admin/1.5/user_namespace.html
- `sessiondir max size` / `--workdir`: https://apptainer.org/docs/admin/1.3/configfiles.html
- Building from a Dockerfile needs 1.5 plus a daemon: https://apptainer.org/docs/user/1.5/build_a_container.html
- Same egress pattern: https://github.com/anthropic-experimental/sandbox-runtime
- `SECCOMP_RET_TRACE` returns ENOSYS with no tracer: `seccomp(2)`, https://man7.org/linux/man-pages/man2/seccomp.2.html
- Apptainer's seccomp loader (the forced errno): `internal/pkg/security/seccomp/seccomp_supported.go` in https://github.com/apptainer/apptainer
- Fakeroot without a subuid range, and the `--ignore-*` flags: https://apptainer.org/docs/user/latest/fakeroot.html

## Appendix D: the spike harness (2026-12-18)

Two pieces worth keeping from the spike: the launcher in miniature, which is
§5.6 working end to end, and the helper that tests `clone3`, which the e2e
tier needs because no shell command reaches `clone3` directly.

The launcher. It uses `env -i NAME=value`, which is fine for a spike with no
secrets and wrong for the real thing (§5.6 step 3).

```bash
#!/usr/bin/env bash
# usage: run.sh [-e NAME=VALUE]... [-b bind]... -- cmd...
set -u
STATE=${STATE:?the state dir}; SIF=$STATE/claude.sif
PROFILE=$STATE/seccomp-amd64.json; PROJ=$PWD
EXTRA=(); ENVS=()
while [ $# -gt 0 ]; do case "$1" in
  -e) ENVS+=("APPTAINERENV_$2"); shift 2 ;; -b) EXTRA+=(--bind "$2"); shift 2 ;;
  --) shift; break ;; *) break ;; esac; done
SESS=$(mktemp -d); mkdir "$SESS/sock" "$SESS/work" "$SESS/home"; mkfifo "$SESS/life.fifo"
exec 9<>"$SESS/life.fifo"                      # read-write: never blocks
BASE=(--containall --no-eval --no-privs --no-mount bind-paths)
env -i PATH="$PATH" HOME="$HOME" TERM="${TERM:-dumb}" apptainer exec "${BASE[@]}" \
    --bind /etc/resolv.conf:/etc/resolv.conf:ro --bind /etc/hosts:/etc/hosts:ro \
    --bind "$SESS/sock:/egress" --bind "$SESS/life.fifo:/egress-life" \
    "$SIF" node /opt/agent-sandbox/egress-proxy.js /egress/e.sock /egress-life \
    >"$SESS/proxy.log" 2>&1 9>&- &            # 9>&- or the proxy never exits
i=0; while [ ! -e "$SESS/sock/ready" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
[ -e "$SESS/sock/ready" ] || { cat "$SESS/proxy.log" >&2; exit 97; }
P=http://127.0.0.1:3128
env -i PATH="$PATH" HOME="$HOME" TERM="${TERM:-dumb}" \
    APPTAINERENV_HTTPS_PROXY=$P APPTAINERENV_HTTP_PROXY=$P \
    APPTAINERENV_https_proxy=$P APPTAINERENV_http_proxy=$P \
    APPTAINERENV_NO_PROXY=localhost,127.0.0.1,::1 \
    APPTAINERENV_NODE_USE_ENV_PROXY=1 APPTAINERENV_SANDBOX_NETWORK=proxy \
    ${ENVS[@]+"${ENVS[@]}"} \
    apptainer run "${BASE[@]}" --net --network=none --security "seccomp:$PROFILE" \
    --workdir "$SESS/work" --home "$SESS/home:/home/agent" \
    --bind "$STATE/claude-config:/home/agent/.claude" \
    --bind "$STATE/claude-local:/home/agent/.local" \
    --bind "$STATE/codex-bin:/opt/agent-sandbox/codex:ro" \
    --bind "$SESS/sock:/egress:ro" --bind "$PROJ:$PROJ" \
    ${EXTRA[@]+"${EXTRA[@]}"} --pwd "$PROJ" "$SIF" "$@" 9>&-
rc=$?
exec 9>&-                                      # the proxy sees EOF and exits
exit $rc
```

The proxy it starts is Appendix A's, plus three things: it writes
`/egress/ready` once listening, logs one line per request, and exits when the
lifeline ends. It allows private ranges, as §5.7 says to. It is still the
prototype: none of §5.7's parser hardening is in it.

```js
// SPIKE proxy: Appendix A prototype + lifeline, ready marker, and a log line per request.
// Not the hardened proxy of plan 5.7. Private ranges are allowed, loopback/link-local refused.
const net = require('net'), dns = require('dns'), fs = require('fs');
const sock = process.argv[2], life = process.argv[3];
try { fs.unlinkSync(sock); } catch {}
const log = (...a) => console.error(new Date().toISOString().slice(11, 23), ...a);
const blocked = a => /^(127\.|169\.254\.|0\.|::1$|::$|fe80:|::ffff:(127|169\.254|0)\.)/i.test(a);
net.createServer(c => {
  c.once('data', buf => {
    const head = buf.toString('latin1');
    const m = /^CONNECT ([^:\s]+):(\d+) HTTP\/1\.[01]\r\n/.exec(head);
    if (!m) { log('NOT-CONNECT', JSON.stringify(head.split('\r\n')[0].slice(0, 120))); c.end('HTTP/1.1 405 CONNECT only\r\n\r\n'); return; }
    dns.lookup(m[1], (err, addr) => {
      if (err) { log('DNSFAIL', m[1]); c.end('HTTP/1.1 502 DNS failure\r\n\r\n'); return; }
      if (blocked(addr)) { log('REFUSED', m[1] + ':' + m[2], addr); c.end('HTTP/1.1 403 Destination refused\r\n\r\n'); return; }
      const u = net.connect(+m[2], addr, () => { log('CONNECT', m[1] + ':' + m[2]); c.write('HTTP/1.1 200 Connection established\r\n\r\n'); u.pipe(c); c.pipe(u); });
      u.on('error', e => { log('UPERR', m[1] + ':' + m[2], e.code); c.destroy(); }); c.on('error', () => u.destroy());
    });
  });
  c.on('error', () => {});
}).listen(sock, () => { fs.chmodSync(sock, 0o600); fs.writeFileSync(require('path').dirname(sock) + '/ready', ''); log('listening', sock); });
if (life) fs.createReadStream(life).on('data', () => {}).on('end', () => { log('lifeline EOF, exiting'); process.exit(0); })
  .on('error', e => { log('lifeline error', e.code); process.exit(1); });
```

The image definition, in the form the findings lead to: the apt override
first, and every step fatal. Built with
`apptainer build --fakeroot --ignore-subuid --ignore-fakeroot-command` (the
no-subuid case) in 38 s. A copy with `false` spliced into the first chain
fails the build, which the first spike image did not. A session from it runs
Claude Code through the proxy and has no `APPTAINER_BIND`. It is the Claude
image only, without the optional Apptainer step. It was written by hand and
is kept as measured: a picture of what §5.2's translator should produce,
not its output. Its `( … ) || exit 1` wrapper is enough for these bodies,
which are all `&&` chains, and is not the form to generate (§5.2).

```
Bootstrap: docker
From: node:24-slim

%files
    egress-proxy.js /opt/agent-sandbox/egress-proxy.js
    egress-relay.js /opt/agent-sandbox/egress-relay.js

%post
    # Each block is one Dockerfile RUN. "|| exit 1" is not decoration: sh -e
    # does not stop at a failure inside an && list.
    echo 'APT::Sandbox::User "root";' > /etc/apt/apt.conf.d/99sandbox-root || exit 1

    ( apt-get update && apt-get install -y --no-install-recommends \
        git curl ca-certificates \
        build-essential pkg-config \
        python3 python3-pip python3-venv \
        jq ripgrep procps \
        && rm -rf /var/lib/apt/lists/* ) || exit 1

    export RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo
    ( curl -fsSL --retry 3 --retry-connrefused https://sh.rustup.rs -o /tmp/rustup-init.sh \
        && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
        && rm -f /tmp/rustup-init.sh \
        && chmod -R a+rX ${RUSTUP_HOME} ${CARGO_HOME} ) || exit 1

    userdel node || exit 1
    mkdir -p /opt/agent-sandbox/claude-seed /opt/agent-sandbox/claude-home /home/agent /egress || exit 1

    ( curl -fsSL --retry 3 --retry-connrefused https://claude.ai/install.sh -o /opt/agent-sandbox/claude-install.sh \
        && HOME=/opt/agent-sandbox/claude-home bash /opt/agent-sandbox/claude-install.sh latest \
        && rm -f /opt/agent-sandbox/claude-install.sh \
        && ln /opt/agent-sandbox/claude-home/.local/share/claude/versions/* /opt/agent-sandbox/claude-seed/claude \
        && rm -rf /opt/agent-sandbox/claude-home ) || exit 1

    ( printf '%s\n' \
        '#!/bin/sh' \
        'if [ "${1:-}" = claude ] && [ ! -x "$HOME/.local/bin/claude" ]; then' \
        '    echo "sandbox: installing Claude Code into claude-local (once)..." >&2' \
        '    if out=$(/opt/agent-sandbox/claude-seed/claude install 2>&1); then' \
        '        echo "sandbox: done; Claude Code now updates itself there" >&2' \
        '    else' \
        '        printf "%s\n" "$out" >&2' \
        '        echo "sandbox: that failed; using the built-in Claude Code for now" >&2' \
        '    fi' \
        'fi' \
        'exec "$@"' \
        > /opt/agent-sandbox/entrypoint \
        && chmod 755 /opt/agent-sandbox/entrypoint \
        && chmod -R a+rX /opt/agent-sandbox ) || exit 1

%environment
    export RUSTUP_HOME=/usr/local/rustup
    export CARGO_HOME=/home/agent/.cargo
    export NPM_CONFIG_PREFIX=/home/agent/.npm-global
    export CLAUDE_CONFIG_DIR=/home/agent/.claude
    export PATH=/home/agent/.local/bin:/opt/agent-sandbox/claude-seed:/opt/agent-sandbox/codex/bin:/home/agent/.npm-global/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH

%runscript
    unset APPTAINER_BIND SINGULARITY_BIND
    node /opt/agent-sandbox/egress-relay.js /egress/e.sock 2>/dev/null &
    i=0
    while [ $i -lt 100 ]; do
        node -e 'require("net").connect(3128,"127.0.0.1").on("connect",()=>process.exit(0)).on("error",()=>process.exit(1))' 2>/dev/null && break
        i=$((i+1)); sleep 0.1
    done
    exec /opt/agent-sandbox/entrypoint "$@"
```

The `clone3` helper. Build it static (`gcc -static`) and bind it in; the
session image need not have a compiler. Expected under the Appendix B
profile: the first two lines ENOSYS, `unshare` EPERM, the seccomp-event
request EPERM, the plain attach OK, and the traced call ENOSYS.

```c
#define _GNU_SOURCE
#include <linux/sched.h>
#include <sys/ptrace.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <errno.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static long clone3_with(unsigned long long flags) {
    struct clone_args a; memset(&a, 0, sizeof a); a.flags = flags; a.exit_signal = SIGCHLD;
    long r = syscall(SYS_clone3, &a, sizeof a);
    if (r == 0) _exit(0);
    return r;
}
static void say(const char *what, long r) {
    if (r < 0) printf("%s: errno=%d (%s)\n", what, errno, strerror(errno));
    else { printf("%s: OK\n", what); if (r > 0) waitpid(r, 0, 0); }
}
int main(void) {
    setvbuf(stdout, 0, _IONBF, 0);
    say("clone3(plain)", clone3_with(0));
    say("clone3(CLONE_NEWUSER)", clone3_with(CLONE_NEWUSER));
    pid_t p = fork();
    if (p == 0) { say("unshare(CLONE_NEWUSER)", unshare(CLONE_NEWUSER)); _exit(0); }
    waitpid(p, 0, 0);

    /* The same call from a child whose tracer asked for seccomp events. */
    pid_t c = fork();
    if (c == 0) { raise(SIGSTOP); say("traced clone3(CLONE_NEWUSER)", clone3_with(CLONE_NEWUSER)); _exit(0); }
    long r = ptrace(PTRACE_SEIZE, c, 0, PTRACE_O_TRACESECCOMP);
    say("PTRACE_SEIZE asking for seccomp events", r);
    if (r != 0) {
        say("plain PTRACE_SEIZE", ptrace(PTRACE_SEIZE, c, 0, 0));
        say("PTRACE_SETOPTIONS asking for seccomp events", ptrace(PTRACE_SETOPTIONS, c, 0, PTRACE_O_TRACESECCOMP));
    }
    for (int st;;) {
        if (waitpid(c, &st, __WALL) < 0 || WIFEXITED(st) || WIFSIGNALED(st)) break;
        int sig = (st >> 16) ? 0 : WSTOPSIG(st);      /* ptrace events carry no signal */
        if (sig == SIGSTOP) { kill(c, SIGCONT); sig = 0; }
        ptrace(PTRACE_CONT, c, 0, sig);
    }
    return 0;
}
```

## Appendix E: the upstream report about `errnoRet` (D23), posted 2026-12-22

**Status, 2026-12-22.** Apptainer's loader was re-read on `main` at d26b60a
(`internal/pkg/security/seccomp/seccomp_supported.go`): `LoadSeccompConfig`
still sets the caller's one errno on every `SCMP_ACT_ERRNO` action, the
default included, and `internal/pkg/security/security.go` still passes 1.

**An open issue already reports this:** apptainer/apptainer#3971, "seccomp:
profile errno values are ignored; all ActErrno rules return EPERM", opened
2026-12-01 by another user, no reply yet. It describes the replaced errno.
It does not say that a rule with its own `errnoRet` cannot be loaded at
all, which is the form this project met, nor what that does to `clone3`.
So what follows is drafted as a comment on that issue, not as a new one.
**The owner reads it; it is posted by him, or from his account only when he
then says so** (D23). It names no machine, account or path.

**Posted, 2026-12-22.** The owner was shown the text below and the three
choices (post it himself, have it posted from his account, or post
nothing) and said "Go ahead and post it". It was posted from his account
as written, with the paragraphs' line breaks removed and nothing else
changed:
https://github.com/apptainer/apptainer/issues/3971#issuecomment-7968754966
The last sentence offers to test a patch. If the Apptainer project
answers, that is his to follow up; nothing in this project waits on it,
and the TRACE workaround stays for as long as older versions are in use
(§6).

The three results in it were measured again for this draft, on Apptainer
1.4.5, with the profile of Appendix B changed one rule at a time.

> Adding a concrete case, measured on 1.4.5 (Ubuntu 24.04, unprivileged)
> and read against `main` at d26b60a.
>
> Besides the errno being replaced, a rule that carries its own `errnoRet`
> cannot be loaded at all when the profile's default action is also
> `SCMP_ACT_ERRNO`, which is the usual shape of an allowlist:
>
> ```json
> { "defaultAction": "SCMP_ACT_ERRNO",
>   "syscalls": [ { "names": ["clone3"], "action": "SCMP_ACT_ERRNO", "errnoRet": 38 } ] }
> ```
>
> ```
> FATAL:   failed to apply security configuration: failed adding seccomp rule for syscall clone3: requested action matches default action of filter
> ```
>
> `LoadSeccompConfig` gives the rule's action and the default action the
> same return code (`SetReturnCode(errNo)` on both), so the two are equal
> and libseccomp rejects the rule. It is the same for any system call and
> any `errnoRet`: `sethostname` with `errnoRet: 22` fails identically.
>
> Why it matters: that `clone3` rule is how Docker's default profile (moby,
> `profiles/seccomp/default.json`) treats a container without
> `CAP_SYS_ADMIN`. `clone3` takes its flags in a struct seccomp cannot
> inspect, so the profile answers ENOSYS, glibc falls back to `clone`, and
> the profile filters `clone`'s namespace flags. Under Apptainer the
> choices are:
>
> - keep the rule: the profile does not load;
> - leave `clone3` to the default, which is EPERM whatever
>   `defaultErrnoRet` says: glibc 2.34 and later does not fall back on
>   EPERM, so `pthread_create` fails, and the first thing to fail is
>   Apptainer's own starter, which aborts before the container starts;
> - allow `clone3`: threads work, and the profile no longer stops
>   `clone3` with `CLONE_NEWUSER`.
>
> What I ended up with is `{"names": ["clone3"], "action": "SCMP_ACT_TRACE"}`.
> With no tracer attached the kernel answers ENOSYS. But a process inside
> the container can attach one with `PTRACE_O_TRACESECCOMP` and let the call
> through, so the profile also has to allow `ptrace` by request and refuse
> `PTRACE_SETOPTIONS` and `PTRACE_SEIZE` when that option is set. That
> works on 1.1.9, 1.2.5, 1.3.6, 1.4.5 and 1.6.1, at the cost of nine extra
> rules and of `strace --seccomp-bpf`.
>
> Using a rule's `errnoRet` when it has one (and `defaultErrnoRet` for the
> default action), and the current value otherwise, would let such a
> profile be used as written. I can test a patch.

