#!/usr/bin/env bash
#
# gen-seccomp.sh — regenerate src/assets/seccomp-nested.json, the seccomp
# profile --sandbox-apptainer applies in place of Docker's default.
#
# It is Docker's own default profile with one change: the system calls that
# create namespaces and mount filesystems, which the default allows only with
# CAP_SYS_ADMIN, are allowed outright. Nothing else is opened — bpf,
# perf_event_open, keyctl and the rest of what Docker blocks stay blocked,
# which `--security-opt seccomp=unconfined` would not do.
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

python3 - "$src" "$OUT" <<'PY'
import json
import sys
import textwrap

src, out = sys.argv[1], sys.argv[2]
profile = json.load(open(src))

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
# here-document and a double-quoted PowerShell here-string, so it must carry
# nothing either would interpret.
if json.loads(text) != profile:
    sys.exit("gen-seccomp: the formatted profile does not round-trip")
for bad in ("$", "`", "SECCOMP_JSON"):
    if bad in text:
        sys.exit("gen-seccomp: the profile contains %r, which the launchers cannot embed" % bad)
if any(line.startswith(('"@', "'@")) for line in text.splitlines()):
    sys.exit("gen-seccomp: a line would close a PowerShell here-string")

open(out, "w").write(text)
print("gen-seccomp: wrote %s (%d rules, %d lines)" % (out, len(kept), text.count("\n")))
PY
