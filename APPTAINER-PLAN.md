# Apptainer mode: implementation plan and onboarding guide

> **For the agent picking this up.** This document is self-contained. It records
> what was decided, what was measured on a real Apptainer install, and what is
> still unverified. Read `CLAUDE.md` first: it holds the non-negotiable
> constraints (generated `install/`, bash 3.2, BSD userland, no jq, truncation
> safety, shellcheck at `--severity=style`). Everything below assumes them.
> Line numbers refer to v1.5.2 and are approximate (`~`). The launcher has
> roughly doubled since; find the function by name before editing.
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
| D1 | **Runtime is chosen per launch**: `--sandbox-runtime=docker\|apptainer` (also `--sandbox-runtime X`), or `SANDBOX_RUNTIME`. The installer sets up every runtime the user asks for (`--runtime all` sets up both). | Owner's choice. Images and state differ per runtime, so the user must say which runtime a session uses. **Refinement:** with no `--runtime` flag, a host where Docker works gets Apptainer only when asked, or when the manifest already records it (§5.3). Otherwise every Docker user who also has Apptainer installed would get an unrequested fakeroot build on `--sandbox-upgrade`. Which runtime a launch uses when none is named is D6. |
| D2 | **Apptainer images are built locally** with `apptainer build --fakeroot` from a hand-maintained `.def` next to each Dockerfile. A test keeps the `.def` and the Dockerfile in step. | Owner's choice. It keeps the current model: readable source, built where it runs. Building from a Dockerfile needs Apptainer ≥1.5 plus a BuildKit or Docker daemon, so it is out. |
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
  profile, or types the flag. The installer says so when it sets up Apptainer
  on a host where Docker is not usable, and the launcher's "Docker is not
  available" error says so whenever an Apptainer image exists (§5.5).
- `--sandbox-runtime` and `--sandbox-apptainer` sit side by side and mean
  unrelated things. The help text and the README have to say which is which
  in one line each.

Two things still need building for features that postdate the plan, with no
decision owed: GPU passthrough (§5.6) and login profiles (§5.3).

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
| **A failing `a && b && c` chain does not stop `%post`.** | The spike's `%post` began with `set -eu`, and `-e` ignores a failure anywhere in an `&&` list but its last command. A build whose `apt-get` failed went on, hit `curl: not found` twice, and **exited 0 with a 76 MiB image that had no toolchain and no Claude Code**. Docker fails the same `RUN`, because there the chain's status is the step's status. Every `RUN` body copied into `%post` needs `\|\| exit 1` (or a `( … ) \|\| exit 1` wrapper). |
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
| Plain `http://` URLs | The prototype answers 405: curl sends `GET http://…`, not CONNECT. §5.7 has to decide this. |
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
```

Docker stays exactly as it is today, apart from the image-layout prep in M0.

## 5. Design

### 5.1 Image layout (both runtimes, M0)

- Move tooling out of `/home/agent` into **`/opt/agent-sandbox/`**:
  - the Claude seed and entrypoint, now `/opt/agent-sandbox/claude-seed/` and `/opt/agent-sandbox/entrypoint`
  - Codex, via `npm install -g --prefix /opt/agent-sandbox/codex`
  - the proxy and relay scripts
- `/home/agent` keeps only empty mount points.
- **Keep the Docker image's populated `/home/agent/.local`.** Docker fills a *new*
  volume from the image, and `tests/e2e/real-docker.bats` (~:147, "no download")
  depends on that. Allowlist that step in the parity test.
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
  with `HOME=/root` and without the `ENV` lines, so this is what makes the RUN
  bodies identical. The Claude native installer must run with
  `HOME=/opt/agent-sandbox/claude-home` (or similar) and its binary is then
  hard-linked into the seed. Measured: this works, and the installer's own
  leftovers under that `HOME` (`.claude.json`, `.claude/`, `.cache/`, `.npm/`)
  go in the same step. `/tmp` in `%post` is the host's disk, so the
  Dockerfile's downloads to `/tmp` need no change.
- The Dockerfile has gained two Docker-only pieces since this was written, the
  `docker:29-cli` copy and the optional Apptainer step (`WITH_APPTAINER`). The
  first goes on the parity allowlist. The second belongs in the `.def` as
  well (D7), see §5.2.
- `reserved_container_path` (`launcher-common.sh` ~:127) must reserve:
  - `/opt/agent-sandbox` and everything under it
  - `/egress`
  - `/.singularity.d`, `/singularity` and `/environment`

  `SANDBOX_WORKDIR` (~:139) must also be checked against this list. That is an
  existing gap.
- Sync `MANUAL.md`, whose Claude Dockerfile is checked line by line by
  `tests/unit/docs.bats` (~:108).

### 5.2 `.def` files (M1)

- Add `src/assets/claude.def` and `src/assets/codex.def`. Each is
  `Bootstrap: docker` / `From: node:24-slim`.
- Omit the Docker-only steps: the UID rename and `COPY --from=docker:29-cli`.
- Add the Apptainer-only steps:
  - `userdel node`, so `id -un` and `getpwuid` don't resolve to `node`/`/home/node`
  - `APT::Sandbox::User "root";`, **before the first `apt-get`**. Measured: an
    account with no subuid range cannot build without it, and it does no harm
    with one.
  - `%runscript` (relay + exec). It also unsets `APPTAINER_BIND` and
    `SINGULARITY_BIND`, which Apptainer sets in every session and which an
    Apptainer started by the agent would read as its own bind list (D7).
  - `%environment` mirroring the Dockerfile `ENV`s (still applied under
    `--no-eval`)
- **The optional Apptainer step** (`--with-apptainer`, for
  `--sandbox-apptainer`) is in the `.def` too, with the same body as the
  Dockerfile's, including emptying `/etc/subuid` and `/etc/subgid`. A `.def`
  has no `ARG`, and `--build-arg` templating is version-gated, so the
  installer writes the `.def` with or without the step and the sidecar
  records which (`apptainer=1`).
- **Make every step fatal.** A Dockerfile `RUN a && b && c` copied into
  `%post` no longer stops the build when `a` fails: `set -e` ignores it, and
  the spike produced a broken image with exit status 0 that way. Each `RUN`
  body goes in as `( body ) || exit 1`. The parity test checks the wrapper as
  well as the body, and an intg test builds a `.def` whose first step fails.
- **Codex is not baked into `codex.sif`** (see §5.8).
- **Parity test** (`tests/unit/images.bats`): every `RUN` body in a Dockerfile must
  appear verbatim in the matching `.def`'s `%post`, and every `ENV` must appear in
  `%environment`, except an explicit allowlist with a comment per entry.
- *Open question for the owner:* instead of hand-maintaining the `.def` and
  testing parity, `tools/build.sh` could **generate** it from the Dockerfile
  with a small translator (`FROM`, `RUN`, `ENV`, skip an allowlist, append the
  Apptainer-only sections from a stub). Drift becomes impossible rather than
  detected. D2 stays intact: the SIF is still built locally from a `.def`
  next to the Dockerfile; only who writes the `.def` changes.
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

- **Runtime detection** replaces the hard Docker preflight (`src/lib/common.sh`
  `preflight` ~:609, `docker_check` ~:318).
- **"Usable" means usable.** A docker CLI without daemon permission counts as
  absent, quietly. Apptainer is usable when all of these hold:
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
- Decide whether to accept SingularityCE (`singularity` only) or refuse it
  explicitly.
- **`--runtime docker|apptainer|all`.** With no flag:
  - Docker if it is usable.
  - Otherwise Apptainer.
  - Plus whatever runtimes the manifest already records, so upgrades keep them.

  This is about what gets *set up*, not what a launch uses: a launch that
  names no runtime uses Docker (D6). So when the installer sets up Apptainer
  because Docker is not usable, it ends by saying how to use it:
  `--sandbox-runtime=apptainer` on each launch, or
  `export SANDBOX_RUNTIME=apptainer` in the shell profile. It does not write
  that line into an rc file itself.

  **A Docker user who happens to have Apptainer installed never gets a surprise
  fakeroot build** on `--sandbox-upgrade`. In auto mode, an Apptainer failure is
  a warning. Keep exit codes 10 and 11 for "no runtime usable", so the existing
  preflight tests keep their meaning.
- **When a runtime is missing or only partly usable:**
  1. **Neither runtime is usable.**
     - Exit **10** when neither is installed at all. Exit **11** when at least
       one is installed but none can be used.
     - The message covers *both* runtimes:
       - one line each saying why it's unusable (not installed, no daemon
         permission, version too old, cannot build, …)
       - then both remedies: the existing Docker install help
         (`docker_missing_help` / `docker_unreachable_help`), and an Apptainer
         route ("ask your administrators for Apptainer ≥ X in unprivileged mode,
         with a subordinate UID range for your account")
     - On macOS the Apptainer line says it is Linux and WSL2 only.
  2. **A runtime asked for by name can't be set up.** If `--runtime docker` or
     `--runtime apptainer` names a runtime that can't be set up, **fail loudly**:
     - print that runtime's reason
     - use the same exit-code rule as above
     - install nothing for the other runtime

     A build failure for a runtime asked for by name is fatal, as a failed
     `docker build` is today (exit 1).
     **`--runtime all`** sets up whatever is usable. It prints one line per
     skipped runtime saying why, and fails only if none is usable. In auto mode
     (no flag), an Apptainer failure stays a warning.
  3. **Apptainer can run containers but cannot build images.** The spike
     narrowed this: an account with no subordinate UID range *can* build, in a
     root-mapped namespace, provided unprivileged user namespaces are enabled.
     What is left is a setuid-only install on a host with user namespaces
     turned off. Images are built locally (D2), so these users get nothing. **The
     installer must say so precisely** rather than fail inside `apptainer build`:
     - what is missing, e.g. "no subordinate UID range for `<user>` in
       `/etc/subuid`, and the fakeroot fallback is unavailable"
     - what an administrator would change (e.g. `usermod --add-subuids`, or
       allowing unprivileged user namespaces)

     Detect this *before* building. How to probe it is open (§8, item 6);
     candidates are a subuid/libsubid lookup plus `apptainer buildcfg`. When
     Apptainer was the only candidate, this counts as unusable (exit 11).
     *Open question for the owner:* a SIF built from the same `.def` is not
     UID-specific, so an `--import-sif PATH` escape hatch could let these users
     build on another machine and copy the image in. It would check the
     sidecar's `def_sha` and refuse if the SIF and its directory are group- or
     world-writable. It is not part of the plan until the owner decides.
- **Manifest** (`manifest_write` ~:389) gains:
  - `runtimes=docker apptainer`
  - `apptainer_nested=` (whether the SIF carries Apptainer, D7)
  - `sif_dir=`
  - `def_sha=`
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
  - **Never bind the default login's whole directory into a profile's
    session.** Same rule as Docker, same reason.
  - `--sandbox-list-profiles` runs `claude auth status` / `codex login status`
    against each directory, with `claude-local` bound as well.
  - The tmux session name already carries the profile; it must carry the
    runtime too.
- `--check`, `--uninstall` and `--purge` cover Apptainer. `--check` re-verifies
  the directory modes and that the SIF and its directory are not group- or
  world-writable.
- Neutralise the agent hooks:
  - Codex's `agent_post_build` and `volume_has_config` call `docker run`.
  - `BUILD_EXTRA_ARGS` holds Docker `--label` flags, which `apptainer build`
    lacks.
  - `do_check` returns early with no Docker (~:893).
- The installer, the launcher and the tests all refuse Apptainer on Darwin.

### 5.4 Neutral data model (M0, prerequisite)

`GIT_ENV_ARGS` (Docker `-e` pairs, `launcher-common.sh` ~:169, ~:253, ~:260) and
`HOST_MOUNT_ARGS` (`-v` pairs, ~:507-509) are Docker-shaped. Replace them with
neutral lists, and let each runtime render its own syntax:
- env name/value pairs
- secret names
- bind src/dst/mode triples

Docker renders exactly today's argv; M0 proves that by changing nothing in the
existing tests.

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
- **Point at the other runtime, but never switch to it.** When the chosen
  runtime is unavailable at launch and the *other* runtime's image exists, the
  error ends with a hint. For example: "Apptainer is also set up here: rerun with
  `--sandbox-runtime=apptainer` (it keeps separate logins and memory)." The user
  still chooses. The same hint goes in `--sandbox-doctor`.
- **The chosen runtime's image doesn't exist.** This happens, for example, when
  `--sandbox-runtime=apptainer` is used before Apptainer was ever set up. The
  launcher stops and prints the install command for *that* runtime, as
  `ensure_docker_and_image` does today for a missing Docker image
  (`launcher-common.sh` ~:66):
  `curl -fsSL <RAW_BASE>/install/claude.sh | bash -s -- --runtime apptainer`.
  The `--runtime` part matters: without it, the installer on a machine where
  Docker works would not build the Apptainer image (§5.3). **Never build an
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
    (`SANDBOX_SESSION_DIR`, any SIF override). `--sandbox-runtime` sets
    `SANDBOX_RUNTIME` in the prefix loop, as the boolean flags set theirs, so
    the flag and the variable travel the same way. `tests/unit/launcher-env.bats`
    fails on a `SANDBOX_*` name the launcher reads that is not on the list,
    so a forgotten one does not get as far as a release.
  - The empty value matters for D6: a server started under
    `SANDBOX_RUNTIME=apptainer` must not turn a later launch that named no
    runtime into an Apptainer one. It has to fall to Docker, and fail if
    Docker is not there.
  - Warn when attaching to a session that was started under the other runtime.
- **PowerShell** (`src/ps/assets/launcher-common.ps1`, mirroring the
  `--sandbox-docker` refusal at ~:572):
  - accept `=docker`
  - refuse `=apptainer` with a pointer to WSL2
  - ignore `SANDBOX_RUNTIME=apptainer` from the environment, with a note

### 5.6 Launcher: the Apptainer run path (M2)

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
     default, `SANDBOX_SESSION_DIR` to override. Home filesystems on clusters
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
     out that only HTTP(S) through the proxy works. The README's "for the
     agent" notes should say the same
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
   `apptainer run --containall --no-eval --no-privs --no-mount bind-paths --net --network=none --security seccomp:STATE/seccomp-ARCH.json --workdir work --home home:/home/agent <binds> --pwd dst SIF <agent> "$@"`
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
10. **A launcher that dies without cleaning up** (SIGKILL) leaves the session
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
- A site with `always use nv = yes` gives every session the GPU regardless.
  Doctor reports it; `--sandbox-no-gpu` cannot undo it.

### 5.7 Egress proxy and relay (contract fixed in M1, because it lives in the image)

**The contract.** Changing any of these later forces every user to rebuild:
- socket: `/egress/e.sock`
- relay: `127.0.0.1:3128`
- readiness: the proxy writes `/egress/ready` after it starts listening, and the
  relay logs to stderr
- the environment variables set in §5.6 step 5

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
- It handles `CONNECT host:port`. Decide whether to also support absolute-form
  `GET http://`. The prototype handles only CONNECT, so `http://` URLs fail
  (measured: `curl http://example.com` gets the proxy's 405). Under Docker they
  work. Nothing the spike ran needed one: npm, pip, cargo, git, both agents
  and their updaters are all https. Supporting it means parsing and rewriting
  a request, which is more trust-boundary code; refusing it is one more line
  in the residual differences.
- **CONNECT is not an HTTP filter.** Once the tunnel is up it carries any
  bytes: the spike read GitHub's SSH banner through `CONNECT github.com:22`.
  That is parity with Docker's open egress, and it is the right default, but
  describe it as what it is. A port allowlist (443 and 80 only) would be a
  real restriction Docker does not have; if it is ever wanted, it is an env
  knob here.
- **Destination policy, matching Docker:**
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
  5. *Optional, tighter than Docker at no cost:* also refuse every address
     that belongs to one of the host's own interfaces (`os.networkInterfaces()`
     at startup). Docker's bridge lets the container reach host services
     bound on the LAN address; the proxy can close that in a few lines.
     Default to Docker parity, and expose it as a knob, unless the owner
     prefers the tighter default.
- Log refusals to `proxy.log`.
- Exit on EOF of the lifeline fifo.

**Relay** (`/opt/agent-sandbox/egress-relay.js`): accepts TCP on
`127.0.0.1:3128` and pipes each connection to `/egress/e.sock`. The runscript
starts it, **polls until it is listening**, then runs `exec "$@"`. The relay
must be up before the Claude entrypoint's `claude install`, because a new
`claude-local` dir always downloads through the proxy.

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
- a proxy self-test that resolves a name, since that is what breaks on 1.5+
  when the resolver bind is missing
- the seccomp profile: present, and `Seccomp: 2` in a probe container

Doctor must not return early when Docker is absent.

## 6. Security parity

| Control | Docker | Apptainer mode |
|---|---|---|
| Host home and secrets not mounted | not mounted | `--containall` (default exposure is unsafe) |
| Host environment isolation | only `-e` | `env -i` allowlist + `--containall`, and `--no-eval` |
| Capabilities, `no_new_privs` | `--cap-drop=ALL`, `no-new-privileges` | default 0 and 1, plus `--no-privs` |
| PID 1 reaps orphans | `--init` | `appinit` (pid namespace) |
| Network | bridge: no host loopback, open egress | `--network=none` + proxy: no host loopback, no abstract sockets, TCP egress only through CONNECT, no UDP, no DNS |
| Persistent state privacy | root-only volumes | 0700 dirs, checked |
| Secrets off the command line | bare `-e NAME` | `APPTAINERENV_*`, exported after the proxy starts |
| Root filesystem | writable, ephemeral | read-only SIF (stricter); writable `/tmp` and home are per session |
| Syscall filter | default seccomp profile | the same profile via `--security seccomp:` (Appendix B). `clone3` answers ENOSYS as under Docker, by a TRACE rule, and `ptrace` may not switch on seccomp events. 32-bit system calls kill the caller (stricter) |
| Privilege ceiling on escape | daemon is root: a daemon or kernel escape can be root | no root anywhere: an escape is the user's own UID and nothing more |

**Residual differences.** Document all of these in the README security notes:
- **`clone3` is closed, by a different mechanism.** Docker's profile makes
  `clone3` return ENOSYS so glibc falls back to `clone`, where the namespace
  flags are filtered. Apptainer ignores per-rule errno values (§3), so the
  profile uses `SCMP_ACT_TRACE` instead, which the kernel answers with ENOSYS
  when no tracer is attached. A tracer that set `PTRACE_O_TRACESECCOMP` would
  be asked instead and could wave the call through, so the profile also
  refuses the two `ptrace` requests that can set that option. Measured: with
  both rules, `clone3(CLONE_NEWUSER)` is ENOSYS traced or untraced. The first
  version of this plan recorded an open gap here; there is none on the
  versions measured. What differs from Docker:
  - a debugger that asks for seccomp events fails, `strace --seccomp-bpf`
    for one. An ordinary ptrace attach was measured to work.
  - the protection rests on two rules where Docker's rests on one. The e2e
    tier must assert both (§9), on every Apptainer version CI can reach.
  - still worth an upstream issue asking Apptainer to honour `errnoRet`; the
    fix is a few lines in `LoadSeccompConfig`, and it would let the profile
    drop the `ptrace` rules.
- **32-bit programs do not run.** Under any Apptainer seccomp profile a
  32-bit system call kills the process (SIGSYS). Docker filters them like
  the 64-bit ones. Nothing in the image is 32-bit; a project that builds and
  runs `-m32` binaries would notice.
- The host's hostname (UTS) and `/sys` are shared.
- Site `always use nv` binds GPU devices, whatever `--sandbox-no-gpu` says.
- **Proxy-only egress:** only a client that speaks CONNECT gets out. DNS
  lookups, UDP and ICMP don't work, and neither does plain TCP from a tool
  that ignores the proxy variables. Plain `http://` depends on §5.7. git
  over ssh is *not* a difference: neither image has an ssh client.
- **Read-only rootfs:** `rustup target add`, `rustup update` and anything else
  that writes under `/usr/local` fails with EROFS. Under Docker those work for
  the session. The fix is a project-local toolchain, as with everything else
  the image doesn't ship.
- State is separate per runtime: two logins and two memory stores (D8).
- The session can read `APPTAINER_BIND` and `APPTAINER_CONTAINER`, which name
  host paths. Docker's equivalent is `/proc/self/mountinfo`, which shows the
  same under both runtimes.
- SQLite on NFS homes (Codex's state DB) is unreliable.

## 7. Work plan

Each milestone leaves the tree green. **Release only after M0, and after M2.**
M1 by itself would ship a SIF that nothing can run.

**Size:** this roughly doubles the launcher, adds a third runtime fake, a new
e2e tier and a CI job, and touches the installer preflight that every existing
test exercises. It is the largest change the project has taken on. Expect M2
to be the longest milestone by a wide margin.

- **Spike: done, 2026-12-18.** §8 items 1 to 5, 8 and 9 are measured, and
  item 6 in part; results are in §3.1. Item 5 was make-or-break and passed:
  both agents reach their APIs through the CONNECT proxy. Nothing found
  changes the M0 layout, so **M0 can start.** What the spike could not reach
  is everything that is not this WSL2 machine (§8 items 7 and 10 to 13);
  those gate the *release* after M2, not the work before it.
- **M0: prepare (Docker only, released as a minor version).**
  - §5.1: `/opt` layout, root-only `RUN`s, `NPM_CONFIG_PREFIX`, reserved paths,
    MANUAL sync.
  - §5.4: neutral env and bind model.

  The tmux environment bug that was listed here was fixed in v1.8.1.

  This rebuilds every user's image; say so in the release notes.
  Files:
  - `src/assets/claude.Dockerfile`, `src/assets/codex.Dockerfile`
  - `src/assets/launcher-common.sh`, `src/assets/claude-sandbox`, `src/assets/codex-sandbox`
  - `MANUAL.md`, plus the matching tests
- **M1: Apptainer image and installer** (§5.2, §5.3, §5.7 contract):
  - `src/assets/{claude,codex}.def`
  - `tools/gen-seccomp.sh` and its new output,
    `src/assets/seccomp-apptainer-{amd64,arm64}.json`
  - `src/assets/egress-proxy.js`, `src/assets/egress-relay.js` (embedded with
    `# @embed` or `%files`)
  - `src/lib/common.sh`, `src/codex.sh`
  - `tests/fixtures/fakebin/apptainer`
  - `tests/unit/images.bats`
  - intg tests in `tests/integration/claude-install.bats` and `codex-install.bats`
- **M2: the Apptainer launcher, end to end** (§5.5–5.9):
  - the run path, the proxy lifecycle, Codex state-dir installs, doctor,
    PowerShell refusal
  - GPU passthrough, login profiles with shared per-project state, profile
    list and delete, and `--sandbox-apptainer` (D7)
  - `tests/e2e/real-apptainer.bats`
  - a `tools/test.sh` `e2e-apptainer` tier
  - an `apptainer` CI job
  - docs: README, MANUAL, WINDOWS, CLAUDE.md
  - release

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
6. *Minimum version.* **1.2** for the launch flags (measured 1.2.5; 1.1.9
   fails two checks, 1.0.3 lacks `--no-eval`). **Still open:** setuid
   installs and SingularityCE.
7. *Can the GitHub `ubuntu-latest` runner do unprivileged Apptainer?* **Open.**
   The existing `e2e` job loads an AppArmor profile for Apptainer *inside*
   Docker; a host install from the PPA brings its own profile. Find out with
   a throwaway workflow before M1's CI work.
8. *`/dev/shm`.* **Usable.**
9. *The native Claude Code binary under the profile.* **Runs**, as does
   Codex. **Still open:** what `--security seccomp:` does on an Apptainer
   built without seccomp support.

Open, and not reachable from this machine:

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
12. **A GPU on native Linux.** Only the WSL2 arrangement is measured (§5.6).
13. **A real 1.5 or 1.6 install.** The unpacked 1.6.1 could not pack a SIF, so
    its build is measured only as far as `%post`. 1.6 also changed how
    `/etc/resolv.conf` reaches a container, and may have changed more.
14. **arm64.** The profile resolves for it (49 rules) and has never been
    loaded on it.

## 9. Testing

- **Fake `apptainer`** (`tests/fixtures/fakebin/apptainer`), modelled on the fake
  `docker`:
  - **Opt-in only:** it behaves as "not installed" (`exit 127`) unless
    `FAKE_APPTAINER=1`. Otherwise every existing installer test changes in auto
    mode.
  - It records argv (`FAKE_APPTAINER_ARGV`) and the resolved `APPTAINERENV_*`
    (`FAKE_APPTAINER_ENV`).
  - `build` writes the SIF and sidecar into state.
  - `exec` of the proxy writes the `ready` marker. Don't fake a unix socket;
    a real one isn't portable.
  - It must be BSD-portable, for the macOS job.
  - **It lands in the same commit as runtime detection.** Otherwise a developer
    box with real Apptainer runs real fakeroot builds inside the intg tier.
- **Wire the fake in:**
  - Add it to the explicit shellcheck list in `tools/test.sh` (~:89).
  - Make `path_without` (`tests/helper.bash` ~:89) accept several tools, so
    `path_without docker` stays a no-runtime host. The six "docker missing → exit
    10" tests depend on that.
  - If a host-side `stat -c` gets added, extend `check-portability.sh`.
- **Integration:**
  - The installer with only Apptainer, with both, and with neither.
  - Neither runtime: exit 10 when neither is installed, 11 when one is installed
    but unusable. The message names both runtimes and both remedies.
  - `--runtime apptainer` or `--runtime docker` naming an unusable runtime fails
    and installs nothing else. `--runtime all` with one unusable runtime sets up
    the other and names the skipped one.
  - Apptainer that can run but not build gets the specific "cannot build"
    explanation, with no `apptainer build` attempted. The fake `apptainer` needs
    a knob for this.
  - An upgrade on a Docker+Apptainer host must not build a SIF unless asked.
  - At launch:
    - A missing image prints the install command with `--runtime <that runtime>`
      and builds nothing.
    - An unavailable chosen runtime hints at the other only when the other's
      image exists, and never switches to it.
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
  - A profile's session binds the four shared directories and never the
    default login's whole directory. As with Docker, assert on the session's
    own arguments.
  - Pin `SANDBOX_FAKE_UNAME_S=Linux`; Darwin must refuse.
- **Unit:** the proxy's destination-policy table (via `node` in CI, or a
  bash-tested pure function), runtime resolution, and the parity test. The
  parity test checks that each `RUN` body is wrapped to be fatal (§5.2). The
  committed profiles get a shape check like the one `tests/unit/docs.bats`
  has for `seccomp-nested.json`: no `errnoRet`, `clone3` under TRACE and
  nowhere else, the nine `ptrace` rules present.
  The proxy table must cover the parser as well as the policy: a request
  line split across reads, pipelined bytes after the headers (must reach the
  upstream), an oversized header block, bracketed IPv6, decimal/octal/hex
  IPv4, a name resolving to a public and a loopback address (refused), a
  literal `0.0.0.0`, and a port of 0 or 65536.
- **docs.bats:**
  - README `--sandbox-runtime` needs a literal `--sandbox-runtime)` case arm.
  - Add `--runtime` to the installer flag list (~:58).
  - Add the `apptainer` CI job to the job list (~:170) and to CLAUDE.md.
  - Add a state-dir equivalent of the volume test.
  - Add a MANUAL `.def` mirror check.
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
  - The built image runs: a `.def` step that fails must fail the build.
  - Run the real launcher end to end (e.g. `claude-sandbox --sandbox-runtime=apptainer --version`).
    Apptainer needs no `-it`, so this is possible.
- **CI:** a new `apptainer` job on `ubuntu-latest`, installing from
  `ppa:apptainer/ppa`, with the userns/AppArmor fix and a subuid entry, and a
  timeout of 45 minutes or more.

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
  usable (D6).
- It has been run on something that is not WSL2 (§8 items 10 and 11).
- Every §6 control is asserted by an e2e test.
- All tiers are green locally and in CI, including the new `apptainer` job and
  macOS.
- The docs describe the runtime choice, the proxy-only egress and the residual
  differences.

---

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
5. Never allow `clone3` outright. Denying it with EPERM breaks every glibc
   2.34+ `pthread_create`, Apptainer's own included, which is what pushed the
   first version of this plan into allowing it.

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

That gives 50 rules for amd64 and 49 for arm64.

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
image only, without the optional Apptainer step, and it is a draft of
§5.2's `claude.def`, not the generated or parity-tested one.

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
