# Apptainer in depth

What is different when the sandbox runs under Apptainer, and why. To choose an
engine and get going, [](../get-started/engines.md) is all you need.

Everything on this site works the same under both engines, except
`--sandbox-docker`, which is refused under Apptainer: there is no Docker to hand
over.

## Requirements

- Linux, or WSL2, with **Apptainer 1.2 or later**. SingularityCE is a different
  program and is refused by name.
- The commands `script` and `setsid`. Nearly every Linux system has them; on
  Fedora 42 and later `script` is in the package `util-linux-script`.
- A few GB free under `/tmp` while the image is built. `SANDBOX_APPTAINER_TMPDIR`
  names another local directory.

No root and no daemon. The image is built on your machine, as you, in about a
minute. Images are built where they run: copying one in from another machine is
not supported in this release.

**The installer tests your machine first.** Before it installs anything, it starts
a container with a session's own options and checks from inside that the
protections hold. A machine that fails is refused, with the reason and what an
administrator could change. Every launch checks the most important of them again,
and `--sandbox-doctor` checks them all at any time.

Two setups that cannot be used as they are:

- **A site whose `apptainer.conf` says `allow pid ns = no`.** A session would see
  your other processes and could signal them.
- **Ubuntu 23.10 or later with Ubuntu's own `apptainer` package**, which cannot
  start a container until an AppArmor profile for it is installed. The packages
  from the Apptainer project bring one.

## The network is a proxy

```{figure-svg} apptainer-network
A session has no network of its own. Everything goes through a small proxy that the launcher runs beside it.
```

Without root, Apptainer can give a container the machine's whole network or none.
The whole network would include every service on the machine, so a session gets
none, and a small proxy that lives as long as the session does. The usual
variables point at it (`HTTPS_PROXY` and friends, at `http://127.0.0.1:3128`), and
`SANDBOX_NETWORK=proxy` tells a program which kind of network this is.

| From inside a session | What happens |
| --- | --- |
| `https://` with anything that honours the proxy variables: both agents, git, npm, pip, cargo, curl | works |
| Other machines on your network | works, over https |
| A server your project starts inside the session, at `localhost` | works |
| Plain `http://` URLs | refused, with a message |
| `ssh`, `ping`, DNS lookups, UDP, and programs that ignore the proxy variables | do not work |
| Services on this machine's `localhost` | refused, always |
| Services on this machine's other addresses | refused, unless you add `--sandbox-host-services` |
| Cloud metadata services, which hand out the machine's credentials | refused, always |

It is **not a filter on what the agent may talk to**. Like Docker's network, it is
open to the internet, and it does not look into what it carries. It keeps the machine's own services out of the session.

:::{tip}
Put this into your project's `CLAUDE.md` or `AGENTS.md`, so the agent need not
find it out by trial and error:

```markdown
## Network (when SANDBOX_NETWORK=proxy)
- Outbound access is https only, through the proxy in HTTPS_PROXY. Plain http:// URLs,
  ping, nslookup and ssh do not work; use https:// URLs for everything, git remotes included.
- Services on this machine (localhost, or its own address) are not reachable.
- The system directories are read-only: install tools into the project, never with apt or
  into /usr/local (so `rustup target add` and `rustup update` do not work).
```
:::

:::{dropdown} More about `--sandbox-host-services`
The option allows the machine's own addresses for one session, still through the
proxy. It reaches a service that speaks https, or a client that can use an http
proxy's `CONNECT`. A plain `http://` URL and most database drivers can do neither.
Loopback stays closed either way, as it is under Docker. With Docker the option is
an error, because a Docker session is not restricted this way.

Which addresses are the machine's own is asked of the kernel at each connection.
Two arrangements are not recognised, both only on a machine that lets programs
bind addresses that are not its own (`net.ipv4.ip_nonlocal_bind=1`, used for
failover pairs): a second address in one subnet on an interface that is down, and
an IPv4 address in a range that an administrator's own route makes local.
:::

:::{dropdown} More about metadata services
What is refused is the link-local range that every provider uses, and a list of
the addresses that providers are known to use outside it. An address that a
provider adds tomorrow is not on the list until a release puts it there.
:::

## The session

**The image is read-only.** Under Docker a session can write to parts of the
container's own filesystem while it lasts; here it cannot. Its home directory and
`/tmp` are writable and are discarded at the end, as under Docker.

**The home directory and `/tmp` are kept on the machine meanwhile**, under
`$TMPDIR`, or `/tmp` where that is not set. `SANDBOX_SESSION_DIR` names another
place, by an absolute path. You need it when:

- that filesystem is mounted `noexec`: nothing that `npm install -g` or
  `cargo install` puts there can run (the launch says so);
- a session runs for longer than the machine keeps files in `/tmp`, which is ten
  to thirty days on most systems.

**The session has a terminal of its own**, so Ctrl-Z does not put it in the
background: use `--sandbox-tmux`. With its input or output redirected it has no
terminal at all, and what it reads and writes is copied to and from your files.
The copying reads ahead: input that the session did not read is not left for a
command that comes after it.

**32-bit programs do not run.** Nothing in the image is 32-bit.

**`strace --seccomp-bpf` fails**, and so does a program that sets up seccomp user
notification. An ordinary `strace` or `gdb` works.

**Files mounted later are not covered by `--sandbox-ro`.** All that is mounted
below the path when the session starts is read-only. A filesystem that an
automounter adds there later arrives writable, if it is writable for you. The
launcher says so when it sees one.

## Codex, upgrades and GPUs

- **Codex is installed beside the image**, one directory a release. The launcher
  fetches a new release at the first launch after it ships, in a few seconds.
- **`--sandbox-upgrade` updates the Apptainer image** when Apptainer is the engine you
  start with. The plain install command means Docker; add
  `--runtime apptainer` to it.
- **A GPU is passed through** as under Docker, with Apptainer's `--nv`. On a site
  whose Apptainer gives *every* container the GPU, `--sandbox-no-gpu` is refused,
  since it could not be honoured.
- **`--sandbox-apptainer`** works here too, with no AppArmor profile to load. The
  image must have Apptainer in it (`--runtime apptainer --with-apptainer`), or
  the launch is refused. Inside, `apptainer build` needs `--ignore-fakeroot-command`.

## Change the image

Edit a copy of `~/claude-sandbox/claude.def` and build it yourself into
`~/.local/share/agent-sandbox/apptainer/claude.sif`, with the `apptainer build`
command in [the manual](https://github.com/mriffle/llm-cli-docker-sandbox/blob/main/MANUAL.md#under-apptainer-by-hand).

The installer never builds a file you have changed. Its next run puts the
definition back as it shipped, keeps yours as `claude.def.bak.<timestamp>`, and an
upgrade builds the shipped one over your image. So keep your own copy, and build
it again after an upgrade.

## Where it has been run

Sessions have been run on Ubuntu 22.04 and 24.04, x86-64, natively and under WSL2,
with Apptainer 1.4.5 and 1.6.1, with a home directory on GPFS, and with a GPU under
WSL2.

**Not yet measured**: arm64, a cluster's setuid installation of Apptainer, an
Enterprise Linux kernel, home directories on NFS or Lustre, and
a GPU on native Linux. They are allowed all the same, because the installer and `--sandbox-doctor`
check the protections on the machine itself. (On arm64 and on a setuid
installation the filter, the namespaces and an image build were checked by
themselves, and no session has been run.)

A machine that reaches the internet only through its site's own HTTP proxy will
not work: the sandbox's proxy connects out directly.
