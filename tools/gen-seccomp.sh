#!/usr/bin/env bash
#
# gen-seccomp.sh — regenerate the seccomp profiles in src/assets, all of them
# from Docker's own default profile at one pinned moby tag.
#
#   seccomp-nested.json
#       What --sandbox-apptainer applies in place of Docker's default. It is
#       the default with one change: the system calls that create namespaces
#       and mount filesystems, which the default allows only with
#       CAP_SYS_ADMIN, are allowed outright. Nothing else is opened — bpf,
#       perf_event_open, keyctl and the rest of what Docker blocks stay
#       blocked, which `--security-opt seccomp=unconfined` would not do.
#
#   seccomp-apptainer-<arch>.json
#       Docker's default for a session under the Apptainer runtime, where
#       there is no Docker to apply it. Apptainer reads a plain OCI document
#       and cannot take the default as it is (APPTAINER-PLAN.md, Appendix B),
#       so this is the default resolved the way Docker resolves it for a
#       container that holds no capabilities, one file an architecture, with
#       three rules rewritten: clone3 is answered with ENOSYS by a TRACE
#       rule, because Apptainer ignores a rule's own errno; ptrace may not ask
#       for seccomp events, because a tracer that did could wave that clone3
#       through; and seccomp may not be asked for a listener, because a
#       filter of the session's own that answers "ask the listener" outranks
#       the TRACE rule, and the listener could wave it through as well.
#
#   seccomp-apptainer-nested-<arch>.json
#       seccomp-nested.json resolved the same way, for --sandbox-apptainer
#       under the Apptainer runtime.
#
#   Both kinds refuse two requests of ioctl, which Docker's default allows
#   whole: TIOCSTI and TIOCLINUX, which put input into a terminal. On the
#   user's own terminal that input would be read by their shell once the
#   session had ended. The launcher gives a session a terminal of its own,
#   as Docker does; this is the second lock (see ioctl_rules below).
#
# The default profile moves with Docker (new system calls get added to its
# allowlist), so re-run this when bumping MOBY_REF and commit the result:
#
#   tools/gen-seccomp.sh            # fetch the pinned default and regenerate
#   tools/gen-seccomp.sh FILE       # regenerate from a default.json on disk
#
# Needs curl and python3. Nothing at install or launch time does: the
# installers embed the generated file.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT="$ROOT/src/assets/seccomp-nested.json"
ASSETS="$ROOT/src/assets"
MOBY_REF=${MOBY_REF:-docker-v29.10.2}
URL="https://raw.githubusercontent.com/moby/moby/$MOBY_REF/vendor/github.com/moby/profiles/seccomp/default.json"

die() { printf 'gen-seccomp: %s\n' "$*" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || die "python3 is required"

src=${1:-}
tmp=''
if [ -z "$src" ]; then
    command -v curl >/dev/null 2>&1 || die "curl is required"
    tmp=$(mktemp)
    trap 'rm -f "$tmp"' EXIT
    curl -fsSL "$URL" -o "$tmp" || die "could not fetch $URL"
    src=$tmp
fi

python3 - "$src" "$OUT" "$ASSETS" <<'PY'
import copy
import json
import sys
import textwrap

src, out, assets = sys.argv[1], sys.argv[2], sys.argv[3]
profile = json.load(open(src))
default = copy.deepcopy(profile)

# What a nested, unprivileged container runtime needs: a user namespace, the
# other namespaces inside it, and mounts inside those.
NEST = sorted([
    "chroot", "clone", "clone3", "fsconfig", "fsmount", "fsopen", "fspick",
    "mount", "mount_setattr", "move_mount", "open_tree", "pivot_root",
    "setdomainname", "sethostname", "setns", "umount", "umount2", "unshare",
])

kept, dropped = [], []
for rule in profile["syscalls"]:
    # The default's rules for a container *without* CAP_SYS_ADMIN: clone only
    # without namespace flags, and clone3 answered with ENOSYS. They would
    # contradict the allowance appended below.
    if rule.get("excludes", {}).get("caps") == ["CAP_SYS_ADMIN"]:
        dropped.append(rule)
    else:
        kept.append(rule)

names = sorted(n for r in dropped for n in r["names"])
if names != ["clone", "clone", "clone3"]:
    sys.exit("gen-seccomp: the default profile's CAP_SYS_ADMIN exclusions changed "
             "(%s); review before regenerating" % ", ".join(names))
gated = [r for r in kept if r.get("includes", {}).get("caps") == ["CAP_SYS_ADMIN"]]
if len(gated) != 1 or not set(NEST) - {"chroot", "pivot_root"} <= set(gated[0]["names"]):
    sys.exit("gen-seccomp: the default profile's CAP_SYS_ADMIN allowance changed; "
             "review before regenerating")

kept.append({"names": NEST, "action": "SCMP_ACT_ALLOW"})
profile["syscalls"] = kept


def compact(value):
    return json.dumps(value, separators=(", ", ": "))


def wrapped(value, indent):
    """A list of scalars, wrapped at 96 columns."""
    body = ", ".join(json.dumps(v) for v in value)
    lines = textwrap.wrap(body, 96 - indent, break_long_words=False)
    pad = " " * indent
    return "[\n" + "\n".join(pad + line for line in lines) + "\n" + " " * (indent - 1) + "]"


def render(profile):
    lines = ["{"]
    top = [k for k in profile if k != "syscalls"]
    for key in top:
        value = profile[key]
        if isinstance(value, list):
            lines.append(' "%s": [' % key)
            lines.extend("  %s%s" % (compact(v), "," if i < len(value) - 1 else "")
                         for i, v in enumerate(value))
            lines.append(" ],")
        else:
            lines.append(' "%s": %s,' % (key, compact(value)))
    lines.append(' "syscalls": [')
    for i, rule in enumerate(profile["syscalls"]):
        parts = []
        for key, value in rule.items():
            if key == "names":
                parts.append('"names": ' + wrapped(value, 4))
            else:
                parts.append('"%s": %s' % (key, compact(value)))
        lines.append("  {" + ",\n   ".join(parts) + "}" + ("," if i < len(profile["syscalls"]) - 1 else ""))
    lines.append(" ]")
    lines.append("}")
    text = "\n".join(lines) + "\n"

    # It must still be the same document, and it is spliced into a shell
    # here-document and a double-quoted PowerShell here-string, so it must
    # carry nothing either would interpret.
    if json.loads(text) != profile:
        sys.exit("gen-seccomp: the formatted profile does not round-trip")
    for bad in ("$", "`", "SECCOMP_JSON", "__SANDBOX_ASSET_EOF__"):
        if bad in text:
            sys.exit("gen-seccomp: the profile contains %r, which the installers cannot embed" % bad)
    if any(line.startswith(('"@', "'@")) for line in text.splitlines()):
        sys.exit("gen-seccomp: a line would close a PowerShell here-string")
    return text


text = render(profile)
open(out, "w").write(text)
print("gen-seccomp: wrote %s (%d rules, %d lines)" % (out, len(kept), text.count("\n")))

# --- for Apptainer ----------------------------------------------------------
# APPTAINER-PLAN.md, Appendix B. Apptainer takes an OCI runtime-spec
# LinuxSeccomp document: no includes, excludes or archMap, which are Docker's
# own, and no per-rule errno, which it reads and then overrides.

SCMP = {"amd64": "SCMP_ARCH_X86_64", "arm64": "SCMP_ARCH_AARCH64"}


# The two requests of ioctl that put input into a terminal: TIOCSTI one byte
# at a time, as if typed, and TIOCLINUX by pasting a selection on a virtual
# console.
TIOCSTI, TIOCLINUX = 0x5412, 0x541C


def ioctl_rules(res):
    """ioctl, for any request but those two.

    Input that a session put into the user's own terminal would be read by
    the user's shell once the session had ended, and run there: outside
    every protection. The launcher gives a session a terminal of its own, as
    Docker does a container; refusing the two requests is the second lock,
    for a session that should ever find itself on the user's.

    The kernel takes the request as 32 bits and seccomp compares all 64, so
    "not equal to 0x5412" would be passed by 0x100005412, which the kernel
    then reads as 0x5412 (that was CVE-2019-10063). Only a masked comparison
    is right, and there is no masked "not equal". libseccomp will not
    compare one argument twice in a rule, and an unconditional rule for a
    call replaces its conditional ones whatever their action, so the
    complement is spelled out as rules that each allow: one for every bit
    of the low 32 in which a request differs from both, and, for the three
    bits in which the two differ from each other, one for each value of
    those bits that is neither's.
    """
    found = 0
    for r in res["syscalls"]:
        if "ioctl" in r["names"]:
            if "args" in r:
                sys.exit("gen-seccomp: ioctl has gained a conditional rule; review")
            r["names"] = [x for x in r["names"] if x != "ioctl"]
            found += 1
    if found != 1:
        sys.exit("gen-seccomp: ioctl is allowed by %d rules, not one; review" % found)

    differ = TIOCSTI ^ TIOCLINUX
    rules = []
    for bit in range(32):
        if not (1 << bit) & differ:
            rules.append((1 << bit, ~TIOCSTI & (1 << bit)))
    for field in range(differ + 1):
        if not field & ~differ and field not in (TIOCSTI & differ, TIOCLINUX & differ):
            rules.append((differ, field))

    # Is that the complement? Every request of 16 bits, and each of the two
    # with every further bit of the 64 set in turn.
    def allowed(request):
        return any(request & mask == value for mask, value in rules)

    for request in range(1 << 16):
        if allowed(request) == (request in (TIOCSTI, TIOCLINUX)):
            sys.exit("gen-seccomp: the ioctl rules are wrong about request %#x" % request)
    for request in (TIOCSTI, TIOCLINUX):
        for bit in range(16, 64):
            if allowed(request | 1 << bit) != (bit < 32):
                sys.exit("gen-seccomp: the ioctl rules are wrong about bit %d" % bit)

    for mask, value in rules:
        res["syscalls"].append({"names": ["ioctl"], "action": "SCMP_ACT_ALLOW", "args": [
            {"index": 1, "value": mask, "valueTwo": value, "op": "SCMP_CMP_MASKED_EQ"}]})


def blocks(lo, hi):
    """[lo, hi) as the fewest runs of numbers that agree in all but their low
    bits: (first number, how many), each a power of two long and aligned."""
    out = []
    while lo < hi:
        size = lo & -lo if lo else 1 << 62
        while lo + size > hi:
            size >>= 1
        out.append((lo, size))
        lo += size
    return out


def check_ptrace(rules, guarded):
    """The rules, read as the kernel's filter reads them, against what they
    are meant to say: a request is allowed, unless it is one of the guarded
    ones with the seccomp-event bit set. Run on every request that could be
    confused with one, upper bits included, because the kernel compares all
    64 and an earlier set of rules (ioctl's) was wrong in exactly that."""
    def one(rule, args):
        for c in rule["args"]:
            a, v, op = args[c["index"]], c["value"], c["op"]
            if op == "SCMP_CMP_EQ": ok = a == v
            elif op == "SCMP_CMP_LT": ok = a < v
            elif op == "SCMP_CMP_GT": ok = a > v
            elif op == "SCMP_CMP_MASKED_EQ": ok = (a & v) == c["valueTwo"]
            else: sys.exit("gen-seccomp: check_ptrace does not know %s" % op)
            if not ok:
                return False
        return True
    requests = list(range(0, 0x4300)) + [r | hi for r in guarded + (0, 20, 22, 0x41ff, 0x4207) for hi in (1 << 32, 1 << 63)]
    for req in requests:
        for opts in (0, 0x80, 0x7f, 0xff, 0x80 | 1 << 32):
            want = not (req in guarded and opts & 0x80)
            got = any(one(r, (req, 0, 0, opts)) for r in rules)
            if want != got:
                sys.exit("gen-seccomp: the ptrace rules are wrong for request %#x with options %#x" % (req, opts))


def resolve(source, arch, session):
    """The profile as Docker would apply it on `arch` to a container with no
    capabilities, with ioctl held to what does not put input into a terminal.
    For a session, clone3 and ptrace are then rewritten."""
    res = {"defaultAction": "SCMP_ACT_ERRNO", "architectures": [], "syscalls": []}
    for m in source["archMap"]:
        if m["architecture"] == SCMP[arch]:
            res["architectures"] = [SCMP[arch]] + m.get("subArchitectures", [])
    if not res["architectures"]:
        sys.exit("gen-seccomp: the default profile has no archMap entry for %s" % arch)
    for e in source["syscalls"]:
        inc, exc = e.get("includes", {}), e.get("excludes", {})
        # minKernel is taken as met: its one use is ptrace, from Linux 4.8,
        # and nothing older is still supported by anyone.
        if set(inc) - {"caps", "arches", "minKernel"} or set(exc) - {"caps", "arches"}:
            sys.exit("gen-seccomp: a condition this script does not know: %r" % e)
        if inc.get("minKernel", "4.8") != "4.8":
            sys.exit("gen-seccomp: a kernel version condition to review: %r" % e)
        # Granted only with a capability: a session holds none.
        if inc.get("caps"):
            continue
        if inc.get("arches") and arch not in inc["arches"]:
            continue
        if exc.get("arches") and arch in exc["arches"]:
            continue
        if e["action"] == "SCMP_ACT_ERRNO":
            # The one rule Apptainer cannot be given. Fail loudly if Docker
            # ever adds a second.
            if not session or e["names"] != ["clone3"] or e.get("errnoRet") != 38:
                sys.exit("gen-seccomp: an errno rule other than clone3's ENOSYS: %r" % e)
            continue
        if e["action"] != "SCMP_ACT_ALLOW":
            sys.exit("gen-seccomp: an action this script does not know: %r" % e)
        r = {k: v for k, v in e.items() if k in ("names", "action", "args")}
        if session and "ptrace" in r["names"]:
            if "args" in r:
                sys.exit("gen-seccomp: ptrace has gained a conditional rule; review")
            r["names"] = [x for x in r["names"] if x != "ptrace"]
        if session and "seccomp" in r["names"]:
            if "args" in r:
                sys.exit("gen-seccomp: seccomp has gained a conditional rule; review")
            r["names"] = [x for x in r["names"] if x != "seccomp"]
        res["syscalls"].append(r)
    ioctl_rules(res)
    if not session:
        return res

    names = [n for r in res["syscalls"] for n in r["names"]]
    if "clone3" in names or "ptrace" in names or "seccomp" in names:
        sys.exit("gen-seccomp: clone3, ptrace or seccomp is still allowed outright")
    # With no tracer attached the kernel answers a TRACE rule with ENOSYS,
    # which is what Docker's errnoRet: 38 gives.
    res["syscalls"].append({"names": ["clone3"], "action": "SCMP_ACT_TRACE"})

    def ptrace(*args):
        res["syscalls"].append({"names": ["ptrace"], "action": "SCMP_ACT_ALLOW", "args": list(args)})

    # Every request, but that the three which can set PTRACE_O_TRACESECCOMP
    # (0x80 in the fourth argument) may not: PTRACE_SETOPTIONS, 0x4200,
    # PTRACE_SEIZE, 0x4206, and PTRACE_OLDSETOPTIONS, 21, which x86 still has
    # and which the kernel takes for PTRACE_SETOPTIONS. A rule for
    # "everything below 0x4200" would let 21 through, and with it a tracer
    # that asks the old way. arm64 has no request 21 and loses nothing by
    # the rule.
    #
    # libseccomp will not compare one argument twice in a rule, so "between
    # 21 and 0x4200" cannot be said as a range: it is said as the blocks of
    # numbers that share their leading bits, each one masked comparison over
    # all 64 bits. Hence ranges, blocks and single values, and no "not equal".
    guarded = (21, 0x4200, 0x4206)
    ptrace({"index": 0, "value": 21, "op": "SCMP_CMP_LT"})
    for base, size in blocks(22, 0x4200):
        ptrace({"index": 0, "value": 0xFFFFFFFFFFFFFFFF ^ (size - 1), "valueTwo": base, "op": "SCMP_CMP_MASKED_EQ"})
    for req in range(0x4201, 0x4206):
        ptrace({"index": 0, "value": req, "op": "SCMP_CMP_EQ"})
    ptrace({"index": 0, "value": 0x4206, "op": "SCMP_CMP_GT"})
    for req in guarded:
        ptrace({"index": 0, "value": req, "op": "SCMP_CMP_EQ"},
               {"index": 3, "value": 0x80, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"})
    check_ptrace([r for r in res["syscalls"] if r["names"] == ["ptrace"]], guarded)

    # And the other way round the TRACE rule, which needs no tracer. Every
    # filter on a process is run and the lowest answer wins, and "ask a
    # listener" (SECCOMP_RET_USER_NOTIF) is lower than TRACE. A process in
    # the session could add a filter of its own that answers clone3 that
    # way, hand itself the listener (SECCOMP_FILTER_FLAG_NEW_LISTENER, bit 3
    # of seccomp's second argument), and have a second process tell the
    # kernel to carry on (SECCOMP_USER_NOTIF_FLAG_CONTINUE): the call then
    # runs, CLONE_NEWUSER and all. The kernel's own header says so of TRACE.
    # Docker's rule is an errno, which is lower still, and is not affected.
    # So seccomp is allowed without that flag only. prctl(PR_SET_SECCOMP)
    # takes no flags and makes no listener; a filter that answers "ask a
    # listener" with none to ask gets ENOSYS, which is what was wanted. The
    # flags are an unsigned int and the bit is in the low half, so one
    # masked comparison says it whatever the upper bits are.
    res["syscalls"].append({"names": ["seccomp"], "action": "SCMP_ACT_ALLOW",
                            "args": [{"index": 1, "value": 8, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]})
    return res


for arch in ("amd64", "arm64"):
    for name, source, session in (("seccomp-apptainer-%s.json", default, True),
                                  ("seccomp-apptainer-nested-%s.json", profile, False)):
        res = resolve(source, arch, session)
        path = "%s/%s" % (assets, name % arch)
        text = render(res)
        if "errnoRet" in text or "includes" in text or "excludes" in text:
            sys.exit("gen-seccomp: %s still carries a field Apptainer does not take" % path)
        open(path, "w").write(text)
        print("gen-seccomp: wrote %s (%d rules, %d lines)" % (path, len(res["syscalls"]), text.count("\n")))
PY
