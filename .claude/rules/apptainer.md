---
paths:
  - "src/assets/launcher-apptainer.sh"
  - "src/lib/shared.sh"
  - "tests/integration/apptainer-*.bats"
  - "tests/e2e-apptainer/**"
---

# The Apptainer runtime: sessions, processes, mounts, locks

Each of these has gone wrong here. The title is the rule or the fact behind
it; what follows is why, and which tempting other way fails. Filters and the
proxy are in `proxy-and-filters.md`, the image in `images.md`, the installer
in `installing.md`. Most of it only a real Apptainer shows: the stand-in
follows no link, mounts nothing and applies no filter
(`tools/test.sh e2e-apptainer`).

## The terminal and the descriptors

- **An Apptainer session must never have the user's terminal open.** Docker's
  `-it` makes a terminal; `apptainer run` leaves the container on the user's, in
  the launcher's process group, and no filter makes that safe: `kill(0, SIGSTOP)`
  stops the launcher too, and a process the session put in a session of its
  own then reads what is typed at the user's shell, a `sudo` password included.
  So a session gets a terminal `script(1)` makes (`apptainer_on_pty`), or with
  input or output redirected none (`apptainer_off_tty`). Whatever else runs a
  login's files (`apptainer_aux`) gets none either. Hiding `/dev/tty` with a
  bind does not work: Apptainer skips one under `/dev` whose ends differ.
- **A descriptor is not a pipe unless it is one.** Apptainer hands the caller's
  descriptors over, and a process can open its own again through
  `/proc/self/fd`, held to the file's mode and not to how it was opened: a
  session emptied `>> run.log`, and added lines to the script bash was reading.
  Pipes too: the reading end opened for writing is the writing end, so
  `cat job.sh | bash` is the same hole. `fd_passes` lets through `/dev/null` and a
  closed descriptor; all else is copied. What copies the input (`copy_in`) ends
  with the session, or it eats input meant for the next command.
- **Ctrl-C goes to every process in the terminal's foreground, not to the
  agent alone.** The proxy is started under `setsid`, or it dies of an
  interrupt meant for the session. The relay inside the session handles SIGINT
  and SIGQUIT itself (`egress-relay.js`): starting it with them ignored does
  nothing, since node resets every signal at startup.

## Ending a session, whichever way the launcher goes

- **bash runs a trap only after the foreground command ends.** So TERM and HUP
  have no trap: the launcher dies at once and its EXIT trap ends the session,
  by the process ID the session's subshell left in its directory. INT and QUIT
  are trapped to nothing, because those are the session's.
- **One fatal signal is often followed by another.** A closing terminal sends
  SIGTERM and then SIGHUP, and the second killed the cleanup.
  `apptainer_cleanup` ignores HUP, TERM, INT and QUIT while it runs.
- **An EXIT trap is not a promise.** SIGKILL has none, and bash ends at once on a
  second SIGHUP. `apptainer_watch` waits on the lifeline and cleans up however
  the launcher went. It works only while nobody else holds the lifeline's
  writing end, and every part of a pipeline, every `$( )` and every host
  program started after it is open inherits it: hence `6>&- 8>&- 9>&-`, and
  `let_go` in a substitution. `git_session_env` is called without them, since a
  user's credential helper may leave a daemon behind. Ending a session means
  SIGKILL when SIGTERM is ignored.
- **What waits for the launcher to be gone must not be in the launcher's
  process group.** `timeout -s KILL`, `kill -9 %1` and schedulers kill the group,
  the watcher with it. It is started under job control (`set -m`), which gives
  it a group of its own. The tests kill a group, not one process.

## The environment and Apptainer's options

- **Scrub an environment by un-exporting, never by unsetting.** The launcher
  cuts its environment down in the shell that then uses its own variables:
  `unset` takes away one of the launcher's (`IMAGE`, `AGENT`) that the caller
  had exported under the same name. `export -n` leaves it. Never
  `env -i NAME=value`: that puts every value, the git token too, on a command
  line.
- **Apptainer's options split their values.** `--bind` at commas and colons,
  `--env` and `--security` at commas, `--home` at a colon. Binds go as
  `--mount type=bind,"source=...","destination=..."` (CSV: a quote in a path is
  doubled), variables as `APPTAINERENV_<name>`, and the filter is copied into the
  session directory, whose path is refused if it has a comma or a colon.
- **An `apptainer` is Apptainer when it says so.** The first number in
  `apptainer --version` is not enough: a link of that name to SingularityCE
  passed. The line begins with `apptainer`, or is a bare number. And never take
  `command -v apptainer` for an answer: what counts is that it answers
  (`apptainer_version`).
- **A tmux server has the `PATH` it was started with too.** `module load
  apptainer` after that, and the launch finds `apptainer` and the pane does not.
  Under Apptainer the pane is given the launching shell's `PATH`; Docker's pane
  is as it always was.
- **A tmux pane works a path out again unless it is handed the path.** The state
  directory comes from `XDG_DATA_HOME` and `HOME`, which in a pane are the tmux
  server's. Under Apptainer the pane gets the directory the launch resolved.

## What a session can reach

- **Under Apptainer, a bind's source must not be inside a directory a
  session can write.** Apptainer follows a link at the source, on the host. A
  default session replaced `plans` with a link to the user's home, and the next
  profile's session had that home read-write. So the four directories Claude
  logins share are in `claude-shared/`, which no session is given whole. Two
  smaller cures fail on a real Apptainer: checking for a link before the
  launch (a running session puts it back in between), and binding each
  directory over itself (a `--sandbox-apptainer` session renames it in a mount
  namespace without that mount). The installer has the same duty when it seeds
  Codex's `config.toml` (`agent_apptainer_post_build`).
- **"Contains" is half of a refusal.** The state directory is refused when a path
  takes it in *and* when a path is inside it. Names are not enough: a home
  mounted twice has two physical paths, so `path_within` compares with `-ef` too.
  A check is good for its moment: paths are resolved again directly before the
  start (`apptainer_mount_recheck`). And a login kept on scratch space is a link
  in the state directory: `state_far_ends` and `link_trail` give the far end and
  every link on the way to it, and `apptainer_mount_refusal` judges them all: a
  link on the way by the directory it is *in*, since whoever can write that can
  put another in its place, and one that cannot be followed by what the link says.
- **A session's own files must not be inside what a session is given.**
  `SANDBOX_SESSION_DIR` in a login's directory would put the script its terminal
  runs and its copy of the filter where the session writes:
  `apptainer_session_dir_check` refuses it, far ends of links included.
- **Read-only does not reach a mount under a mount.** `/sys` bound read-only
  leaves `/sys/fs/cgroup` writable, where `cgroup.kill` ends processes outside
  the container. Every filesystem below is bound in turn, for `/sys`
  (`apptainer_sys_args`) and for `--sandbox-ro` (`apptainer_binds_below`), where
  Docker's bind is read-only all the way down; but not one that is below the
  project, or below a `--sandbox-rw` path given inside the read-only one: those
  stay writable. What is mounted there later
  cannot be helped; an automounter's directory is said.
- **`--containall` is a request, and a site's `apptainer.conf` can refuse
  it.** Apptainer only warns. `allow pid ns = no` and `allow ipc ns = no` leave a
  session among the user's own processes: no option overrides them, so at every
  launch a container is asked for its namespaces and they are compared with the
  launcher's (`apptainer_ns_check`; also `protections_check` and doctor). No
  answer is not a pass. `mount hostfs = yes` is switched off in `APPTAINER_FLAGS`.
  The real tier stages a site with `apptainer -c` (`site_apptainer`).
- **Without the site's binds a container has no `/etc/hosts` worth the
  name.** `localhost` did not resolve, and nothing could reach a project's own
  server by that name. Each session's container is given one
  (`apptainer_hosts_file`).

## What a container's answer is worth

- **A check made under one filter says nothing of another.** The launch's
  check used the ordinary filter and `--sandbox-apptainer` swaps in the nested
  one, so a nested file saying `{}` started an unfiltered session. Each form is
  checked where it is used (`apptainer_nest_probe` asks for `Seccomp:`). A file
  that is missing or not JSON starts no container: one that never answers is
  the filter's failure, one that answers and cannot nest is the machine's.
- **A container that cannot read `/proc` can answer nothing, the filter's
  state included.** An empty `Seccomp:` is a damaged filter only where the
  namespaces could be read. Otherwise it is "could not be asked".
- **An interface is not a network.** A machine with a tunnel module loaded has
  its idle device in every new network namespace. The question is what
  connects and what is routed: no route in `/proc/net/route`, nor, off `lo`, in
  `/proc/net/ipv6_route`. A count missing from the answer is not a pass.
  A list the container could not read counts as empty, and the connection that was
  tried is what stands behind it.

## Doctor and a launch

- **Doctor must refuse what a launch refuses.** Three rounds of review each
  found doctor passing what a launch refused, each time because doctor worked
  it out again in its own words. Each thing a launch is refused for before a
  session starts is one function named `*_refusal` that prints what the launch
  says, or nothing. The launch stops at the first that speaks; doctor's status
  is theirs. **A new refusal is a new such function, called by both, with a
  line in the test that sweeps them** ("wherever a launch is refused…" in
  `apptainer-launcher.bats`). Not asked that way: a missing `script` or `setsid`
  (doctor is stricter on purpose, `terminal_lacks`), what one nesting probe left
  (`NEST_FILTER`, `NEST_ERR`), and a filesystem without locks, found by taking
  one in `apptainer_session_begin`. Three traps: a function that asks about the
  terminal cannot ask inside `$( )`, so the caller asks; a helper must not take a
  name Docker's path has; and a reason read from a function's output must not
  be read with `2>&1`, or a loader's complaint becomes a refusal. They write
  with `rline`. Docker's doctor ends as v1.8.1's did.

## Directories and locks

- **A lock inside the directory it guards cannot be made with the
  directory.** A sweep would take the lock of a session that is starting. The
  lock is a file beside the directory (`s.<host>.XXXXXXXX`, and the same with
  `.d`), the sweep goes by lock files alone, and a launcher checks that its lock
  file is still there after locking it.
- **NFS takes a shared lock only on a file open for reading**, and an
  exclusive one only on a file open for writing. Open a lock file with `<>`, never
  `>>`, or on an NFS home a login in use can be deleted.
- **`flock` fails for more than one reason.** 1 is "somebody else has it";
  anything else is a filesystem that gives no locks. Tell them apart.
- **Whether a directory is yours is one question, not three.** `-L`, then `-d`,
  then `-O` lets another user swap `/tmp/agent-sandbox-<uid>` for a link in
  between, since the last two follow one. `own_dir` is one `stat` of the name
  itself, in the C locale (GNU stat names the kind of file in the user's
  language). No test can stage the moment; one holds that nothing asks the old
  way.
- **A mode is not the string `700`.** Under a set-group-ID parent it is 2700, and
  through a link it is the link's unless followed (`stat -L`): `mode_private`.
- **A session's home is only as usable as the filesystem it is kept on.** On a
  `noexec` `/tmp`, what `npm install -g` and `cargo install` put there cannot run.
  `path_noexec` looks; the launch and doctor name `SANDBOX_SESSION_DIR`.
