---
paths:
  - "src/assets/egress-*.js"
  - "src/assets/seccomp-*.json"
  - "tools/gen-seccomp.sh"
  - "tests/unit/proxy.bats"
  - "tests/unit/egress-proxy-table.js"
  - "tests/unit/seccomp.bats"
  - "tests/fixtures/c/**"
---

# The egress proxy and the system-call filters

A mistake here is a session that reaches what it was promised not to.

## The proxy: is this address the machine's own?

- **node's interface list is not the machine's addresses.**
  `os.networkInterfaces()` leaves out every interface that is not up, and the
  kernel goes on delivering to it: `docker0` with no container is one. The proxy
  asks the kernel too (`routesToSelf`): a datagram socket pointed at the address,
  nothing sent, and the source address read back. That alone is not enough
  either (a second address in one subnet is sent from the first), so "sent from
  elsewhere" is checked by binding a socket to the address. No answer is a
  refusal, and so is everything until loopback is known to be local.
  `--sandbox-host-services` (`allowHost`) is the one way past these questions, and
  not past the refusal of loopback and the other special ranges. `table
  route` in `proxy.bats` runs the real proxy against an interface that is down,
  where a network namespace can be made, and notes when it could not.
- **The kernel answers "which address would you send from" with whatever it
  has.** An IPv6 range routed to the machine answers `::1` only while there is no
  other IPv6 address, so the kernel's route list is read as well (`localRoute6`:
  the local flag in `/proc/net/ipv6_route`). That list does not say which table
  a route is in: a transparent proxy's `local ::/0` made every address the
  machine's own, so a local route to everything names no address. And `EINVAL`
  is an answer ("no route") for a destination under a `blackhole` route.
- **In node, `socket.connect`'s error comes to its callback.** A question that
  had failed was read as "from elsewhere", which lets through: look at the
  argument. A destination the kernel reaches *from loopback* is the machine's
  own whatever its address.
- **Ready means everything is in place, the way out included.** The `ready`
  file is written after the lifeline is open, or a launcher that dies in between
  leaves a proxy on the host's network for ever. The lifeline is a fifo read
  four times a second, and end of file is the answer. Opening it without
  blocking and waiting for the kernel to say it closed does not work: Linux says
  nothing for a fifo that never had a writer, and macOS says nothing at all.

The proxy's tests need `node`, which the product never asks of a host. Without
it they skip; CI sets `SANDBOX_REQUIRE_NODE=1`, which makes that a failure.

## The filters

The JSON is generated: change `tools/gen-seccomp.sh`, run it, and change the
file's checksum in `tests/unit/seccomp.bats` in the same commit. The stand-in
applies no filter: `tests/e2e-apptainer/real-apptainer.bats` compiles a probe and
asks.

- **The filters refuse two requests of `ioctl`, and must go on refusing
  them.** `TIOCSTI` and `TIOCLINUX` type a command into the user's terminal, which
  runs outside every protection. Do not "simplify" the 35 rules to one: the
  kernel reads the request as 32 bits and seccomp compares 64, so "not equal" is
  passed by `0x100005412`; libseccomp has no masked "not equal"; and an
  unconditional rule for a call replaces its conditional ones (`ioctl_rules`).
  The probe asks on a pipe, so nothing is ever injected: the filter says EPERM,
  the kernel ENOTTY.
- **A request has every number the kernel takes for it.** A session may not ask
  ptrace for seccomp events (`PTRACE_O_TRACESECCOMP`): a tracer that gets them can
  say "run it" to a `clone3`. Of the requests that can set that bit,
  `PTRACE_SETOPTIONS` and `PTRACE_SEIZE` were held to being without it, and
  `PTRACE_OLDSETOPTIONS`, 21 on x86, was not. "Everything from 22 to 0x41ff" is
  twelve masked rules, because libseccomp will not compare one argument twice.
  `check_ptrace` evaluates every request, upper bits included. Do not shorten
  them.
- **A filter's answer is only as good as nothing outranking it.** `clone3` is
  under `SCMP_ACT_TRACE`, "not implemented" while no tracer is attached. Of all
  filters on a process the lowest answer wins, and "ask a listener" is lower
  than TRACE, so a session's own filter with a listener would run the call.
  `seccomp` is allowed only without `SECCOMP_FILTER_FLAG_NEW_LISTENER` in the two
  session profiles. When a rule relies on an action's rank, list what ranks
  below it and does not end the call.
- **A file that is there is not a filter that is in force.** Apptainer takes `{}`
  for "no filter" and starts without a word. The container asked at every
  launch runs under the session's filter and is asked for `Seccomp:`.
