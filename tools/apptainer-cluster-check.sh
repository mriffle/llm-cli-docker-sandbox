#!/usr/bin/env bash
#
# apptainer-cluster-check.sh — find out what Apptainer can do on this machine.
#
# The sandbox is to get a second runtime, Apptainer, for machines where Docker
# is not allowed. Its design (APPTAINER-PLAN.md) was measured on one WSL2
# laptop. This script repeats those measurements wherever it is run, and
# prints a report: a cluster node, a lab server, a CI runner.
#
#   bash apptainer-cluster-check.sh [--keep] [DIR...]
#
#   DIR...   further directories whose filesystems to test (a scratch or
#            project filesystem, say), besides the usual ones
#   --keep   leave the image, the build logs and the working files behind,
#            and say where
#
#   APPTAINER_CHECK_DIR=/some/local/disk   build there and not in /tmp. It
#            must be a local disk: a build under fakeroot fails on NFS,
#            Lustre and GPFS.
#
# What it does, as an ordinary user, with no root and nothing installed:
#   1. describes the machine and its Apptainer
#   2. tests the filesystems the sandbox would keep things on: a fifo, a
#      file lock, a unix socket and an SQLite database on each
#   3. builds a small image (node:24-slim from Docker Hub and a compiler from
#      Debian, about 130 MB of downloads) the way the installer will
#   4. starts the egress proxy and a session under the planned flags, and
#      checks from inside that the protections are on and the network is
#      reached only through the proxy
#
# It takes a few minutes and needs the network. Everything it creates is
# under one temporary directory, plus one small directory beside each
# filesystem it tests, and all of it is removed at the end.
#
# The report is printed, and saved as apptainer-check-report-<time>.txt in
# the current directory. IT NAMES THIS MACHINE, YOUR USER AND PATHS ON IT.
# Read it before you pass it on.
#
# Self-contained on purpose: copy this one file to the machine and run it.
# The seccomp profiles further down are generated, not written: Docker's
# default profile at the moby tag tools/gen-seccomp.sh pins, put through the
# steps of the plan's Appendix B. They are long lines; leave them alone.
set -u

CHECK_VERSION=1
BASE_IMAGE=node:24-slim
KEEP=''
EXTRA_DIRS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --keep) KEEP=1 ;;
        -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
        -*) printf 'unknown option: %s\n' "$1" >&2; exit 64 ;;
        *) EXTRA_DIRS+=("$1") ;;
    esac
    shift
done

REPORT="$PWD/apptainer-check-report-$(date +%Y%m%d-%H%M%S).txt"
: > "$REPORT" 2>/dev/null || REPORT=/dev/null
N_OK=0; N_BAD=0

out()     { printf '%s\n' "$*"; [ "$REPORT" = /dev/null ] || printf '%s\n' "$*" >> "$REPORT"; }
section() { out ''; out "== $* =="; }
ok()      { N_OK=$((N_OK + 1)); out "  ok    $*"; }
bad()     { N_BAD=$((N_BAD + 1)); out "  FAIL  $*"; }
info()    { out "  info  $*"; }
have()    { command -v "$1" >/dev/null 2>&1; }

# Nothing here may hang the whole run: a fifo or a lock on a network
# filesystem can block for ever.
limit() { local t=$1; shift; if have timeout; then timeout -k 5 "$t" "$@"; else "$@"; fi; }

# The last lines of a log, indented, for a failure's reason.
tail_of() { tail -n "${2:-12}" "$1" 2>/dev/null | sed 's/^/        /' | while IFS= read -r l; do out "$l"; done; }

# Result lines printed by a check that ran inside a container.
relay_results() {
    local line
    while IFS= read -r line; do
        case "$line" in
            'ok   '*)  ok "${line#ok   }" ;;
            'FAIL '*)  bad "${line#FAIL }" ;;
            'info '*)  info "${line#info }" ;;
            '') ;;
            *)         out "        $line" ;;
        esac
    done
}

have apptainer || {
    out "apptainer is not on PATH here. Load its module, or run this where it is installed."
    have singularity && out "(a 'singularity' command exists: $(singularity --version 2>&1 | head -1))"
    exit 10
}

WORK=$(mktemp -d "${APPTAINER_CHECK_DIR:-/tmp}/apptainer-check.XXXXXX") || exit 1
chmod 700 "$WORK"
SRC="$WORK/src"; mkdir -p "$SRC" "$WORK/tmp" "$WORK/cache" "$WORK/img"
PROBE_DIRS=()

# shellcheck disable=SC2317  # reached through the trap below
cleanup() {
    local d
    exec 9>&- 2>/dev/null
    [ -z "${PROXY_PID:-}" ] || kill "$PROXY_PID" 2>/dev/null
    # The directories made beside each filesystem go either way; --keep is
    # for the image and the logs.
    if [ -n "$KEEP" ]; then
        out ''; out "Kept: $WORK"
    else
        PROBE_DIRS+=("$WORK")
    fi
    for d in ${PROBE_DIRS[@]+"${PROBE_DIRS[@]}"}; do
        [ -d "$d" ] || continue
        chmod -R u+rwX "$d" 2>/dev/null
        rm -rf "$d" 2>/dev/null
        [ ! -e "$d" ] || out "Could not remove $d (files from the image build that belong to other IDs?). Remove it by hand."
    done
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# ---------------------------------------------------------------------------
# The files that go into the image, and the profiles that stay outside it.
# ---------------------------------------------------------------------------

# The spike's proxy (APPTAINER-PLAN.md, Appendix D): CONNECT only, on a unix
# socket; loopback and link-local refused; exits when the lifeline ends.
cat > "$SRC/egress-proxy.js" <<'PROXY_END'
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
      if (err) { log('DNSFAIL', m[1], err.code); c.end('HTTP/1.1 502 DNS failure\r\n\r\n'); return; }
      if (blocked(addr)) { log('REFUSED', m[1] + ':' + m[2], addr); c.end('HTTP/1.1 403 Destination refused\r\n\r\n'); return; }
      const u = net.connect(+m[2], addr, () => { log('CONNECT', m[1] + ':' + m[2]); c.write('HTTP/1.1 200 Connection established\r\n\r\n'); u.pipe(c); c.pipe(u); });
      u.on('error', e => { log('UPERR', m[1] + ':' + m[2], e.code); c.end('HTTP/1.1 502 ' + e.code + '\r\n\r\n'); }); c.on('error', () => u.destroy());
    });
  });
  c.on('error', () => {});
}).listen(sock, () => { fs.chmodSync(sock, 0o600); fs.writeFileSync(require('path').dirname(sock) + '/ready', ''); log('listening', sock); });
if (life) fs.createReadStream(life).on('data', () => {}).on('end', () => { log('lifeline EOF, exiting'); process.exit(0); })
  .on('error', e => { log('lifeline error', e.code); process.exit(1); });
PROXY_END

cat > "$SRC/egress-relay.js" <<'RELAY_END'
const net = require('net');
net.createServer(c => { const u = net.connect(process.argv[2]); c.pipe(u); u.pipe(c);
  u.on('error', () => c.destroy()); c.on('error', () => u.destroy()); }).listen(3128, '127.0.0.1');
RELAY_END

# What each filesystem is asked, from inside a container, because that is
# where the proxy and the agents will be: a unix socket, and SQLite in WAL
# mode (Codex keeps its sessions in one).
cat > "$SRC/fs-probe.js" <<'PROBE_END'
const net = require('net'), fs = require('fs'), path = require('path');
const dir = process.argv[2], s = path.join(dir, 'p.sock');
const say = (k, v) => console.log(k + ' ' + v);
function sqlite() {
  try {
    const { DatabaseSync } = require('node:sqlite');
    const db = new DatabaseSync(path.join(dir, 'p.db'));
    const mode = Object.values(db.prepare('PRAGMA journal_mode=WAL').get())[0];
    db.exec('CREATE TABLE t(x); INSERT INTO t VALUES (1); INSERT INTO t VALUES (2)');
    const n = db.prepare('SELECT count(*) AS c FROM t').get().c;
    db.close();
    say('sqlite', (mode === 'wal' && n === 2) ? 'ok' : 'FAIL journal_mode=' + mode + ' rows=' + n);
  } catch (e) { say('sqlite', 'FAIL ' + (e.code || e.message)); }
}
try { fs.unlinkSync(s); } catch {}
const srv = net.createServer(c => c.end('hi'));
srv.on('error', e => { say('socket', 'FAIL listen ' + e.code); sqlite(); });
srv.listen(s, () => {
  const c = net.connect(s); let d = '';
  c.on('data', x => d += x);
  c.on('error', e => { say('socket', 'FAIL connect ' + e.code); srv.close(); sqlite(); });
  c.on('end', () => { say('socket', d === 'hi' ? 'ok' : 'FAIL data'); srv.close(); try { fs.unlinkSync(s); } catch {} sqlite(); });
});
PROBE_END

# glibc hides clone3 behind clone, so no shell command reaches it. This does,
# and also asks the one question the design's seccomp profile turns on: can a
# tracer inside the session wave a filtered call through?
cat > "$SRC/clone3-check.c" <<'HELPER_END'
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
    /* Input put into the terminal. On a pipe, so that nothing is: a request
       the filter refuses is EPERM, one that reaches the kernel ENOTTY. */
    int pp[2]; char b[64]; memset(b, 0, sizeof b);
    if (pipe(pp) == 0) {
        say("ioctl(TIOCSTI)", syscall(SYS_ioctl, pp[0], 0x5412UL, b));
        say("ioctl(TIOCSTI, upper bits set)", syscall(SYS_ioctl, pp[0], 0x100005412UL, b));
        say("ioctl(TIOCLINUX)", syscall(SYS_ioctl, pp[0], 0x541cUL, b));
        say("ioctl(FIONREAD)", syscall(SYS_ioctl, pp[0], 0x541bUL, b));
    }
    pid_t p = fork();
    if (p == 0) { say("unshare(CLONE_NEWUSER)", unshare(CLONE_NEWUSER)); _exit(0); }
    waitpid(p, 0, 0);
    say("seccomp asking for a listener", syscall(SYS_seccomp, 1L, 8L, (void *)0));
    pid_t c = fork();
    if (c == 0) { raise(SIGSTOP); say("traced clone3(CLONE_NEWUSER)", clone3_with(CLONE_NEWUSER)); _exit(0); }
    long r = ptrace(PTRACE_SEIZE, c, 0, PTRACE_O_TRACESECCOMP);
    say("PTRACE_SEIZE asking for seccomp events", r);
    if (r != 0) {
        say("plain PTRACE_SEIZE", ptrace(PTRACE_SEIZE, c, 0, 0));
        say("PTRACE_SETOPTIONS asking for seccomp events", ptrace(PTRACE_SETOPTIONS, c, 0, PTRACE_O_TRACESECCOMP));
        /* Request 21 is PTRACE_OLDSETOPTIONS on x86, which the kernel takes for PTRACE_SETOPTIONS. */
        say("PTRACE_OLDSETOPTIONS asking for seccomp events", syscall(SYS_ptrace, 21L, (long)c, 0L, (long)PTRACE_O_TRACESECCOMP));
    }
    for (int st;;) {
        if (waitpid(c, &st, __WALL) < 0 || WIFEXITED(st) || WIFSIGNALED(st)) break;
        int sig = (st >> 16) ? 0 : WSTOPSIG(st);
        if (sig == SIGSTOP) { kill(c, SIGCONT); sig = 0; }
        ptrace(PTRACE_CONT, c, 0, sig);
    }
    return 0;
}
HELPER_END

# Runs inside the session and reports on it, one result a line.
cat > "$SRC/session-checks.sh" <<'SESSION_END'
#!/bin/sh
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*"; }
info() { echo "info $*"; }
st()   { sed -n "s/^$1:[[:space:]]*//p" /proc/self/status; }
T=/opt/agent-sandbox

info "inside: uid=$(id -u) gid=$(id -g) name=$(id -un 2>/dev/null || echo '?') HOME=$HOME cwd=$(pwd)"

# --- the protections --------------------------------------------------------
if [ "${EXPECT_SECCOMP:-1}" = 1 ]; then
    [ "$(st Seccomp)" = 2 ] && ok "the system-call filter is on (Seccomp: 2)" || bad "Seccomp is $(st Seccomp), expected 2: the filter is not applied"
fi
[ "$(st NoNewPrivs)" = 1 ] && ok "no new privileges (NoNewPrivs: 1)" || bad "NoNewPrivs is $(st NoNewPrivs), expected 1"
case "$(st CapEff)" in *[!0]*) bad "the session holds capabilities (CapEff: $(st CapEff))" ;; *) ok "no capabilities (CapEff: $(st CapEff))" ;; esac
info "PID 1 is $(cat /proc/1/comm 2>/dev/null)"
n=$(ls -d /proc/[0-9]* 2>/dev/null | wc -l)
[ "$n" -lt 20 ] && ok "its own PID namespace ($n processes visible)" || bad "$n processes visible: the host's PIDs are showing"
if touch /usr/sandbox-check 2>/dev/null; then bad "the image is writable"; rm -f /usr/sandbox-check; else ok "the image is read-only"; fi
dd if=/dev/zero of=/tmp/big bs=1M count=100 2>/dev/null
sz=$(wc -c < /tmp/big 2>/dev/null); rm -f /tmp/big
[ "${sz:-0}" -eq 104857600 ] && ok "/tmp took a 100 MB file" || bad "/tmp kept ${sz:-0} bytes of a 100 MB file"
echo x > "$HOME/written" 2>/dev/null && ok "the session's home is writable" || bad "the session's home is not writable"
echo x > /dev/shm/x 2>/dev/null && ok "/dev/shm is usable" || bad "/dev/shm is not usable"

# --- what came in from the host -------------------------------------------
want='a$HOME`id`"q"'"'"'s'"'"',c:d \e'
[ "${CHECK_VALUE:-}" = "$want" ] && ok "an awkward environment value arrived byte for byte" || bad "an environment value was changed on the way in: ${CHECK_VALUE:-<unset>}"
[ -z "${CANARY_FROM_HOST:-}" ] && ok "the host's environment did not come in" || bad "a variable from the host's environment is set inside"
seen=''
for f in .ssh .bashrc .bash_history .profile .gitconfig; do [ -e "${HOST_HOME:-/nonexistent}/$f" ] && seen="$seen $f"; done
[ -z "$seen" ] && ok "nothing of the host's home directory is visible" || bad "visible from the host's home:$seen"
info "mounted inside: $(awk '{print $5}' /proc/self/mountinfo | sort -u | tr '\n' ' ')"
[ -z "${APPTAINER_BIND:-}" ] || info "APPTAINER_BIND is set inside: $APPTAINER_BIND"

# --- the binds -------------------------------------------------------------
echo from-inside > written-in-project 2>/dev/null && ok "the project is writable" || bad "the project is not writable"
if [ -n "${RO_DIR:-}" ]; then
    [ "$(cat "$RO_DIR/in.txt" 2>/dev/null)" = read-me ] && ok "a read-only bind whose path has a comma and a colon is readable" || bad "the read-only bind at $RO_DIR is not readable"
    if touch "$RO_DIR/x" 2>/dev/null; then bad "the read-only bind took a write"; else ok "and cannot be written"; fi
fi
if [ -n "${TREE:-}" ]; then
    if touch "$TREE/sibling/x" 2>/dev/null; then bad "a read-only parent took a write"; else ok "a read-only parent of a writable bind is read-only"; fi
    touch "$TREE/inner/x" 2>/dev/null && ok "and the writable bind inside it stays writable, though given first" || bad "the writable bind under a read-only parent became read-only (bind order)"
fi
if touch /egress/x 2>/dev/null; then bad "/egress is writable"; rm -f /egress/x; else ok "/egress is read-only"; fi

# --- the network -----------------------------------------------------------
ifs=$(awk -F: 'NR > 2 { gsub(/ /, "", $1); printf "%s ", $1 }' /proc/net/dev)
[ "$ifs" = "lo " ] && ok "no network interface but loopback" || bad "network interfaces inside: $ifs"
abstract=$(grep -c '@' /proc/net/unix 2>/dev/null); abstract=${abstract:-0}
[ "$abstract" -eq 0 ] && ok "no abstract sockets of the host's" || bad "$abstract abstract sockets visible"
getent hosts github.com >/dev/null 2>&1 && bad "a name resolves inside without the proxy" || ok "no DNS inside"
node -e 'const s=require("net").connect({host:"1.1.1.1",port:443,timeout:4000});s.on("connect",()=>{console.log("FAIL a direct connection out succeeded");process.exit()});s.on("error",e=>{console.log("ok   no route out without the proxy ("+e.code+")");process.exit()});s.on("timeout",()=>{console.log("ok   no route out without the proxy (timeout)");process.exit()})'

node $T/egress-relay.js /egress/e.sock 2>/dev/null &
i=0
while [ $i -lt 50 ]; do
    node -e 'require("net").connect(3128,"127.0.0.1").on("connect",()=>process.exit(0)).on("error",()=>process.exit(1))' 2>/dev/null && break
    i=$((i + 1)); sleep 0.1
done
[ $i -lt 50 ] && ok "the relay is listening on 127.0.0.1:3128" || bad "the relay did not start"

# Node's own fetch, through the proxy variables the session is given.
for url in https://api.anthropic.com/ https://github.com/ https://registry.npmjs.org/ https://api.openai.com/; do
    node -e 'fetch(process.argv[1],{signal:AbortSignal.timeout(20000)}).then(r=>console.log("ok   "+process.argv[1]+" answers through the proxy (HTTP "+r.status+")"),e=>console.log("FAIL "+process.argv[1]+" through the proxy: "+((e.cause&&(e.cause.code||e.cause.message))||e.message)))' "$url"
done

# What the proxy must refuse, asked for directly.
ask() { node -e 'const s=require("net").connect(3128,"127.0.0.1");let d="";s.on("connect",()=>s.write(process.argv[1]+"\r\n\r\n"));s.on("data",x=>{d+=x;if(d.includes("\r\n")){console.log(d.split("\r\n")[0]);process.exit()}});s.on("error",e=>{console.log("ERR "+e.code);process.exit()});setTimeout(()=>{console.log("TIMEOUT");process.exit()},15000)' "$1"; }
for target in 127.0.0.1:22 localhost:22 169.254.169.254:80; do
    a=$(ask "CONNECT $target HTTP/1.1")
    case "$a" in *' 403 '*) ok "the proxy refuses $target" ;; *) bad "the proxy answered '$a' for $target, expected a refusal" ;; esac
done
a=$(ask "GET http://example.com/ HTTP/1.1")
case "$a" in *' 405 '*) ok "the proxy refuses plain http" ;; *) bad "the proxy answered '$a' to a plain http request" ;; esac

# --- the system-call filter, by what it does -----------------------------------
node -e 'new (require("worker_threads").Worker)("1",{eval:true}).on("exit",()=>console.log("ok   threads start (node worker)")).on("error",e=>console.log("FAIL a thread could not start: "+e.message))'
if [ "${EXPECT_SECCOMP:-1}" = 1 ]; then
    e=$(unshare -Ur true 2>&1) && bad "a user namespace can be created inside the session" || { case "$e" in *"not permitted"*) ok "creating a user namespace is refused (EPERM)" ;; *) bad "unshare -Ur failed another way: $e" ;; esac; }
    e=$(unshare -m true 2>&1) && bad "a mount namespace can be created inside the session" || ok "creating a mount namespace is refused"
    if [ -x $T/clone3-check ]; then
        r=$($T/clone3-check 2>&1)
        expect() { case "$r" in *"$1: $2"*) ok "$3" ;; *) bad "$3: NOT SO. The helper said: $(printf '%s' "$r" | grep -F "$1:" | head -1)" ;; esac; }
        expect 'clone3(plain)' 'errno=38' "clone3 answers ENOSYS, so glibc falls back to clone"
        expect 'clone3(CLONE_NEWUSER)' 'errno=38' "clone3 with CLONE_NEWUSER answers ENOSYS"
        expect 'unshare(CLONE_NEWUSER)' 'errno=1 ' "unshare(CLONE_NEWUSER) answers EPERM"
        expect 'PTRACE_SEIZE asking for seccomp events' 'errno=1 ' "a tracer may not ask for seccomp events (PTRACE_SEIZE)"
        expect 'PTRACE_SETOPTIONS asking for seccomp events' 'errno=1 ' "a tracer may not ask for seccomp events (PTRACE_SETOPTIONS)"
        expect 'PTRACE_OLDSETOPTIONS asking for seccomp events' 'errno=1 ' "a tracer may not ask for seccomp events (request 21, x86's old PTRACE_SETOPTIONS)"
        expect 'seccomp asking for a listener' 'errno=1 ' "a filter of the session's own may not have a listener, which could wave clone3 through"
        expect 'plain PTRACE_SEIZE' 'OK' "an ordinary ptrace attach still works"
        expect 'traced clone3(CLONE_NEWUSER)' 'errno=38' "clone3 under a tracer still answers ENOSYS"
        expect 'ioctl(TIOCSTI)' 'errno=1 ' "input cannot be put into the terminal (TIOCSTI is refused)"
        expect 'ioctl(TIOCSTI, upper bits set)' 'errno=1 ' "nor by setting the upper bits of the request, which the kernel ignores"
        expect 'ioctl(TIOCLINUX)' 'errno=1 ' "nor by pasting on a console (TIOCLINUX is refused)"
        expect 'ioctl(FIONREAD)' 'OK' "an ordinary ioctl still works"
    else
        info "no clone3 helper in this image (the build did not run); clone3 and ptrace are not checked"
    fi
fi
SESSION_END

PROFILE_DIR="$WORK/profiles"; mkdir -p "$PROFILE_DIR"
# Docker's default seccomp profile (moby docker-v29.10.2), resolved for
# Apptainer as APPTAINER-PLAN.md's Appendix B says: clone3 under TRACE,
# ptrace allowed except where it would switch on seccomp events, and ioctl
# allowed except for the two requests that put input into a terminal.
cat > "$PROFILE_DIR/session-amd64.json" <<'SECCOMP_END'
{"defaultAction":"SCMP_ACT_ERRNO","architectures":["SCMP_ARCH_X86_64","SCMP_ARCH_X86","SCMP_ARCH_X32"],"syscalls":[{"names":["accept","accept4","access","adjtimex","alarm","bind","brk","cachestat","capget","capset","chdir","chmod","chown","chown32","clock_adjtime","clock_adjtime64","clock_getres","clock_getres_time64","clock_gettime","clock_gettime64","clock_nanosleep","clock_nanosleep_time64","close","close_range","connect","copy_file_range","creat","dup","dup2","dup3","epoll_create","epoll_create1","epoll_ctl","epoll_ctl_old","epoll_pwait","epoll_pwait2","epoll_wait","epoll_wait_old","eventfd","eventfd2","execve","execveat","exit","exit_group","faccessat","faccessat2","fadvise64","fadvise64_64","fallocate","fanotify_mark","fchdir","fchmod","fchmodat","fchmodat2","fchown","fchown32","fchownat","fcntl","fcntl64","fdatasync","fgetxattr","flistxattr","flock","fork","fremovexattr","fsetxattr","fstat","fstat64","fstatat64","fstatfs","fstatfs64","fsync","ftruncate","ftruncate64","futex","futex_requeue","futex_time64","futex_wait","futex_waitv","futex_wake","futimesat","getcpu","getcwd","getdents","getdents64","getegid","getegid32","geteuid","geteuid32","getgid","getgid32","getgroups","getgroups32","getitimer","getpeername","getpgid","getpgrp","getpid","getppid","getpriority","getrandom","getresgid","getresgid32","getresuid","getresuid32","getrlimit","get_robust_list","getrusage","getsid","getsockname","getsockopt","get_thread_area","gettid","gettimeofday","getuid","getuid32","getxattr","getxattrat","inotify_add_watch","inotify_init","inotify_init1","inotify_rm_watch","io_cancel","io_destroy","io_getevents","io_pgetevents","io_pgetevents_time64","ioprio_get","ioprio_set","io_setup","io_submit","ipc","kill","landlock_add_rule","landlock_create_ruleset","landlock_restrict_self","lchown","lchown32","lgetxattr","link","linkat","listen","listmount","listxattr","listxattrat","llistxattr","_llseek","lremovexattr","lseek","lsetxattr","lstat","lstat64","madvise","map_shadow_stack","membarrier","memfd_create","memfd_secret","mincore","mkdir","mkdirat","mknod","mknodat","mlock","mlock2","mlockall","mmap","mmap2","mprotect","mq_getsetattr","mq_notify","mq_open","mq_timedreceive","mq_timedreceive_time64","mq_timedsend","mq_timedsend_time64","mq_unlink","mremap","mseal","msgctl","msgget","msgrcv","msgsnd","msync","munlock","munlockall","munmap","name_to_handle_at","nanosleep","newfstatat","_newselect","open","openat","openat2","pause","pidfd_open","pidfd_send_signal","pipe","pipe2","pkey_alloc","pkey_free","pkey_mprotect","poll","ppoll","ppoll_time64","prctl","pread64","preadv","preadv2","prlimit64","process_mrelease","pselect6","pselect6_time64","pwrite64","pwritev","pwritev2","read","readahead","readlink","readlinkat","readv","recv","recvfrom","recvmmsg","recvmmsg_time64","recvmsg","remap_file_pages","removexattr","removexattrat","rename","renameat","renameat2","restart_syscall","riscv_hwprobe","rmdir","rseq","rt_sigaction","rt_sigpending","rt_sigprocmask","rt_sigqueueinfo","rt_sigreturn","rt_sigsuspend","rt_sigtimedwait","rt_sigtimedwait_time64","rt_tgsigqueueinfo","sched_getaffinity","sched_getattr","sched_getparam","sched_get_priority_max","sched_get_priority_min","sched_getscheduler","sched_rr_get_interval","sched_rr_get_interval_time64","sched_setaffinity","sched_setattr","sched_setparam","sched_setscheduler","sched_yield","select","semctl","semget","semop","semtimedop","semtimedop_time64","send","sendfile","sendfile64","sendmmsg","sendmsg","sendto","setfsgid","setfsgid32","setfsuid","setfsuid32","setgid","setgid32","setgroups","setgroups32","setitimer","setpgid","setpriority","setregid","setregid32","setresgid","setresgid32","setresuid","setresuid32","setreuid","setreuid32","setrlimit","set_robust_list","setsid","setsockopt","set_thread_area","set_tid_address","setuid","setuid32","setxattr","setxattrat","shmat","shmctl","shmdt","shmget","shutdown","sigaltstack","signalfd","signalfd4","sigprocmask","sigreturn","socketcall","socketpair","splice","stat","stat64","statfs","statfs64","statmount","statx","symlink","symlinkat","sync","sync_file_range","syncfs","sysinfo","tee","tgkill","time","timer_create","timer_delete","timer_getoverrun","timer_gettime","timer_gettime64","timer_settime","timer_settime64","timerfd_create","timerfd_gettime","timerfd_gettime64","timerfd_settime","timerfd_settime64","times","tkill","truncate","truncate64","ugetrlimit","umask","uname","unlink","unlinkat","uretprobe","utime","utimensat","utimensat_time64","utimes","vfork","vmsplice","wait4","waitid","waitpid","write","writev"],"action":"SCMP_ACT_ALLOW"},{"names":["process_vm_readv","process_vm_writev"],"action":"SCMP_ACT_ALLOW"},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":3,"op":"SCMP_CMP_LT"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":7,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":9,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":10,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":13,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":14,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":15,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":17,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":22,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":24,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":26,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":27,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":28,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":29,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":30,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":31,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":32,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":33,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":35,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":36,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":39,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":41,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":42,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":43,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":44,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":45,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":0,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131072,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131080,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":4294967295,"op":"SCMP_CMP_EQ"}]},{"names":["arch_prctl"],"action":"SCMP_ACT_ALLOW"},{"names":["modify_ldt"],"action":"SCMP_ACT_ALLOW"},{"names":["clone"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":2114060288,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1,"valueTwo":1,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32,"valueTwo":32,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":64,"valueTwo":64,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":128,"valueTwo":128,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":256,"valueTwo":256,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":512,"valueTwo":512,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1024,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2048,"valueTwo":2048,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4096,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8192,"valueTwo":8192,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16384,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32768,"valueTwo":32768,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":65536,"valueTwo":65536,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":131072,"valueTwo":131072,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":262144,"valueTwo":262144,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":524288,"valueTwo":524288,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1048576,"valueTwo":1048576,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2097152,"valueTwo":2097152,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4194304,"valueTwo":4194304,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8388608,"valueTwo":8388608,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16777216,"valueTwo":16777216,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":33554432,"valueTwo":33554432,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":67108864,"valueTwo":67108864,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":134217728,"valueTwo":134217728,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":268435456,"valueTwo":268435456,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":536870912,"valueTwo":536870912,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1073741824,"valueTwo":1073741824,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2147483648,"valueTwo":2147483648,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":4,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":6,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":8,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":10,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":14,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["clone3"],"action":"SCMP_ACT_TRACE"},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_LT"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551614,"valueTwo":22,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551608,"valueTwo":24,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551584,"valueTwo":32,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551552,"valueTwo":64,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551488,"valueTwo":128,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551360,"valueTwo":256,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551104,"valueTwo":512,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709550592,"valueTwo":1024,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709549568,"valueTwo":2048,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709547520,"valueTwo":4096,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709543424,"valueTwo":8192,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551104,"valueTwo":16384,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16897,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16898,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16899,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16900,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16901,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16902,"op":"SCMP_CMP_GT"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_EQ"},{"index":3,"value":128,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16896,"op":"SCMP_CMP_EQ"},{"index":3,"value":128,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16902,"op":"SCMP_CMP_EQ"},{"index":3,"value":128,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["seccomp"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]}]}
SECCOMP_END
cat > "$PROFILE_DIR/session-arm64.json" <<'SECCOMP_END'
{"defaultAction":"SCMP_ACT_ERRNO","architectures":["SCMP_ARCH_AARCH64","SCMP_ARCH_ARM"],"syscalls":[{"names":["accept","accept4","access","adjtimex","alarm","bind","brk","cachestat","capget","capset","chdir","chmod","chown","chown32","clock_adjtime","clock_adjtime64","clock_getres","clock_getres_time64","clock_gettime","clock_gettime64","clock_nanosleep","clock_nanosleep_time64","close","close_range","connect","copy_file_range","creat","dup","dup2","dup3","epoll_create","epoll_create1","epoll_ctl","epoll_ctl_old","epoll_pwait","epoll_pwait2","epoll_wait","epoll_wait_old","eventfd","eventfd2","execve","execveat","exit","exit_group","faccessat","faccessat2","fadvise64","fadvise64_64","fallocate","fanotify_mark","fchdir","fchmod","fchmodat","fchmodat2","fchown","fchown32","fchownat","fcntl","fcntl64","fdatasync","fgetxattr","flistxattr","flock","fork","fremovexattr","fsetxattr","fstat","fstat64","fstatat64","fstatfs","fstatfs64","fsync","ftruncate","ftruncate64","futex","futex_requeue","futex_time64","futex_wait","futex_waitv","futex_wake","futimesat","getcpu","getcwd","getdents","getdents64","getegid","getegid32","geteuid","geteuid32","getgid","getgid32","getgroups","getgroups32","getitimer","getpeername","getpgid","getpgrp","getpid","getppid","getpriority","getrandom","getresgid","getresgid32","getresuid","getresuid32","getrlimit","get_robust_list","getrusage","getsid","getsockname","getsockopt","get_thread_area","gettid","gettimeofday","getuid","getuid32","getxattr","getxattrat","inotify_add_watch","inotify_init","inotify_init1","inotify_rm_watch","io_cancel","io_destroy","io_getevents","io_pgetevents","io_pgetevents_time64","ioprio_get","ioprio_set","io_setup","io_submit","ipc","kill","landlock_add_rule","landlock_create_ruleset","landlock_restrict_self","lchown","lchown32","lgetxattr","link","linkat","listen","listmount","listxattr","listxattrat","llistxattr","_llseek","lremovexattr","lseek","lsetxattr","lstat","lstat64","madvise","map_shadow_stack","membarrier","memfd_create","memfd_secret","mincore","mkdir","mkdirat","mknod","mknodat","mlock","mlock2","mlockall","mmap","mmap2","mprotect","mq_getsetattr","mq_notify","mq_open","mq_timedreceive","mq_timedreceive_time64","mq_timedsend","mq_timedsend_time64","mq_unlink","mremap","mseal","msgctl","msgget","msgrcv","msgsnd","msync","munlock","munlockall","munmap","name_to_handle_at","nanosleep","newfstatat","_newselect","open","openat","openat2","pause","pidfd_open","pidfd_send_signal","pipe","pipe2","pkey_alloc","pkey_free","pkey_mprotect","poll","ppoll","ppoll_time64","prctl","pread64","preadv","preadv2","prlimit64","process_mrelease","pselect6","pselect6_time64","pwrite64","pwritev","pwritev2","read","readahead","readlink","readlinkat","readv","recv","recvfrom","recvmmsg","recvmmsg_time64","recvmsg","remap_file_pages","removexattr","removexattrat","rename","renameat","renameat2","restart_syscall","riscv_hwprobe","rmdir","rseq","rt_sigaction","rt_sigpending","rt_sigprocmask","rt_sigqueueinfo","rt_sigreturn","rt_sigsuspend","rt_sigtimedwait","rt_sigtimedwait_time64","rt_tgsigqueueinfo","sched_getaffinity","sched_getattr","sched_getparam","sched_get_priority_max","sched_get_priority_min","sched_getscheduler","sched_rr_get_interval","sched_rr_get_interval_time64","sched_setaffinity","sched_setattr","sched_setparam","sched_setscheduler","sched_yield","select","semctl","semget","semop","semtimedop","semtimedop_time64","send","sendfile","sendfile64","sendmmsg","sendmsg","sendto","setfsgid","setfsgid32","setfsuid","setfsuid32","setgid","setgid32","setgroups","setgroups32","setitimer","setpgid","setpriority","setregid","setregid32","setresgid","setresgid32","setresuid","setresuid32","setreuid","setreuid32","setrlimit","set_robust_list","setsid","setsockopt","set_thread_area","set_tid_address","setuid","setuid32","setxattr","setxattrat","shmat","shmctl","shmdt","shmget","shutdown","sigaltstack","signalfd","signalfd4","sigprocmask","sigreturn","socketcall","socketpair","splice","stat","stat64","statfs","statfs64","statmount","statx","symlink","symlinkat","sync","sync_file_range","syncfs","sysinfo","tee","tgkill","time","timer_create","timer_delete","timer_getoverrun","timer_gettime","timer_gettime64","timer_settime","timer_settime64","timerfd_create","timerfd_gettime","timerfd_gettime64","timerfd_settime","timerfd_settime64","times","tkill","truncate","truncate64","ugetrlimit","umask","uname","unlink","unlinkat","uretprobe","utime","utimensat","utimensat_time64","utimes","vfork","vmsplice","wait4","waitid","waitpid","write","writev"],"action":"SCMP_ACT_ALLOW"},{"names":["process_vm_readv","process_vm_writev"],"action":"SCMP_ACT_ALLOW"},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":3,"op":"SCMP_CMP_LT"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":7,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":9,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":10,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":13,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":14,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":15,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":17,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":22,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":24,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":26,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":27,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":28,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":29,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":30,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":31,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":32,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":33,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":35,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":36,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":39,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":41,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":42,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":43,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":44,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":45,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":0,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131072,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131080,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":4294967295,"op":"SCMP_CMP_EQ"}]},{"names":["arm_fadvise64_64","arm_sync_file_range","sync_file_range2","breakpoint","cacheflush","set_tls"],"action":"SCMP_ACT_ALLOW"},{"names":["clone"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":2114060288,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1,"valueTwo":1,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32,"valueTwo":32,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":64,"valueTwo":64,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":128,"valueTwo":128,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":256,"valueTwo":256,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":512,"valueTwo":512,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1024,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2048,"valueTwo":2048,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4096,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8192,"valueTwo":8192,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16384,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32768,"valueTwo":32768,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":65536,"valueTwo":65536,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":131072,"valueTwo":131072,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":262144,"valueTwo":262144,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":524288,"valueTwo":524288,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1048576,"valueTwo":1048576,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2097152,"valueTwo":2097152,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4194304,"valueTwo":4194304,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8388608,"valueTwo":8388608,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16777216,"valueTwo":16777216,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":33554432,"valueTwo":33554432,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":67108864,"valueTwo":67108864,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":134217728,"valueTwo":134217728,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":268435456,"valueTwo":268435456,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":536870912,"valueTwo":536870912,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1073741824,"valueTwo":1073741824,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2147483648,"valueTwo":2147483648,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":4,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":6,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":8,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":10,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":14,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["clone3"],"action":"SCMP_ACT_TRACE"},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_LT"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551614,"valueTwo":22,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551608,"valueTwo":24,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551584,"valueTwo":32,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551552,"valueTwo":64,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551488,"valueTwo":128,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551360,"valueTwo":256,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551104,"valueTwo":512,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709550592,"valueTwo":1024,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709549568,"valueTwo":2048,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709547520,"valueTwo":4096,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709543424,"valueTwo":8192,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18446744073709551104,"valueTwo":16384,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16897,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16898,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16899,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16900,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16901,"op":"SCMP_CMP_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16902,"op":"SCMP_CMP_GT"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_EQ"},{"index":3,"value":128,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16896,"op":"SCMP_CMP_EQ"},{"index":3,"value":128,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ptrace"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16902,"op":"SCMP_CMP_EQ"},{"index":3,"value":128,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["seccomp"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]}]}
SECCOMP_END
# The same with user namespaces and mounts allowed, for --sandbox-apptainer.
cat > "$PROFILE_DIR/nested-amd64.json" <<'SECCOMP_END'
{"defaultAction":"SCMP_ACT_ERRNO","architectures":["SCMP_ARCH_X86_64","SCMP_ARCH_X86","SCMP_ARCH_X32"],"syscalls":[{"names":["accept","accept4","access","adjtimex","alarm","bind","brk","cachestat","capget","capset","chdir","chmod","chown","chown32","clock_adjtime","clock_adjtime64","clock_getres","clock_getres_time64","clock_gettime","clock_gettime64","clock_nanosleep","clock_nanosleep_time64","close","close_range","connect","copy_file_range","creat","dup","dup2","dup3","epoll_create","epoll_create1","epoll_ctl","epoll_ctl_old","epoll_pwait","epoll_pwait2","epoll_wait","epoll_wait_old","eventfd","eventfd2","execve","execveat","exit","exit_group","faccessat","faccessat2","fadvise64","fadvise64_64","fallocate","fanotify_mark","fchdir","fchmod","fchmodat","fchmodat2","fchown","fchown32","fchownat","fcntl","fcntl64","fdatasync","fgetxattr","flistxattr","flock","fork","fremovexattr","fsetxattr","fstat","fstat64","fstatat64","fstatfs","fstatfs64","fsync","ftruncate","ftruncate64","futex","futex_requeue","futex_time64","futex_wait","futex_waitv","futex_wake","futimesat","getcpu","getcwd","getdents","getdents64","getegid","getegid32","geteuid","geteuid32","getgid","getgid32","getgroups","getgroups32","getitimer","getpeername","getpgid","getpgrp","getpid","getppid","getpriority","getrandom","getresgid","getresgid32","getresuid","getresuid32","getrlimit","get_robust_list","getrusage","getsid","getsockname","getsockopt","get_thread_area","gettid","gettimeofday","getuid","getuid32","getxattr","getxattrat","inotify_add_watch","inotify_init","inotify_init1","inotify_rm_watch","io_cancel","io_destroy","io_getevents","io_pgetevents","io_pgetevents_time64","ioprio_get","ioprio_set","io_setup","io_submit","ipc","kill","landlock_add_rule","landlock_create_ruleset","landlock_restrict_self","lchown","lchown32","lgetxattr","link","linkat","listen","listmount","listxattr","listxattrat","llistxattr","_llseek","lremovexattr","lseek","lsetxattr","lstat","lstat64","madvise","map_shadow_stack","membarrier","memfd_create","memfd_secret","mincore","mkdir","mkdirat","mknod","mknodat","mlock","mlock2","mlockall","mmap","mmap2","mprotect","mq_getsetattr","mq_notify","mq_open","mq_timedreceive","mq_timedreceive_time64","mq_timedsend","mq_timedsend_time64","mq_unlink","mremap","mseal","msgctl","msgget","msgrcv","msgsnd","msync","munlock","munlockall","munmap","name_to_handle_at","nanosleep","newfstatat","_newselect","open","openat","openat2","pause","pidfd_open","pidfd_send_signal","pipe","pipe2","pkey_alloc","pkey_free","pkey_mprotect","poll","ppoll","ppoll_time64","prctl","pread64","preadv","preadv2","prlimit64","process_mrelease","pselect6","pselect6_time64","pwrite64","pwritev","pwritev2","read","readahead","readlink","readlinkat","readv","recv","recvfrom","recvmmsg","recvmmsg_time64","recvmsg","remap_file_pages","removexattr","removexattrat","rename","renameat","renameat2","restart_syscall","riscv_hwprobe","rmdir","rseq","rt_sigaction","rt_sigpending","rt_sigprocmask","rt_sigqueueinfo","rt_sigreturn","rt_sigsuspend","rt_sigtimedwait","rt_sigtimedwait_time64","rt_tgsigqueueinfo","sched_getaffinity","sched_getattr","sched_getparam","sched_get_priority_max","sched_get_priority_min","sched_getscheduler","sched_rr_get_interval","sched_rr_get_interval_time64","sched_setaffinity","sched_setattr","sched_setparam","sched_setscheduler","sched_yield","seccomp","select","semctl","semget","semop","semtimedop","semtimedop_time64","send","sendfile","sendfile64","sendmmsg","sendmsg","sendto","setfsgid","setfsgid32","setfsuid","setfsuid32","setgid","setgid32","setgroups","setgroups32","setitimer","setpgid","setpriority","setregid","setregid32","setresgid","setresgid32","setresuid","setresuid32","setreuid","setreuid32","setrlimit","set_robust_list","setsid","setsockopt","set_thread_area","set_tid_address","setuid","setuid32","setxattr","setxattrat","shmat","shmctl","shmdt","shmget","shutdown","sigaltstack","signalfd","signalfd4","sigprocmask","sigreturn","socketcall","socketpair","splice","stat","stat64","statfs","statfs64","statmount","statx","symlink","symlinkat","sync","sync_file_range","syncfs","sysinfo","tee","tgkill","time","timer_create","timer_delete","timer_getoverrun","timer_gettime","timer_gettime64","timer_settime","timer_settime64","timerfd_create","timerfd_gettime","timerfd_gettime64","timerfd_settime","timerfd_settime64","times","tkill","truncate","truncate64","ugetrlimit","umask","uname","unlink","unlinkat","uretprobe","utime","utimensat","utimensat_time64","utimes","vfork","vmsplice","wait4","waitid","waitpid","write","writev"],"action":"SCMP_ACT_ALLOW"},{"names":["process_vm_readv","process_vm_writev","ptrace"],"action":"SCMP_ACT_ALLOW"},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":3,"op":"SCMP_CMP_LT"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":7,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":9,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":10,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":13,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":14,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":15,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":17,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":22,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":24,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":26,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":27,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":28,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":29,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":30,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":31,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":32,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":33,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":35,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":36,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":39,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":41,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":42,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":43,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":44,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":45,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":0,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131072,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131080,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":4294967295,"op":"SCMP_CMP_EQ"}]},{"names":["arch_prctl"],"action":"SCMP_ACT_ALLOW"},{"names":["modify_ldt"],"action":"SCMP_ACT_ALLOW"},{"names":["chroot","clone","clone3","fsconfig","fsmount","fsopen","fspick","mount","mount_setattr","move_mount","open_tree","pivot_root","setdomainname","sethostname","setns","umount","umount2","unshare"],"action":"SCMP_ACT_ALLOW"},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1,"valueTwo":1,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32,"valueTwo":32,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":64,"valueTwo":64,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":128,"valueTwo":128,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":256,"valueTwo":256,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":512,"valueTwo":512,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1024,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2048,"valueTwo":2048,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4096,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8192,"valueTwo":8192,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16384,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32768,"valueTwo":32768,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":65536,"valueTwo":65536,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":131072,"valueTwo":131072,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":262144,"valueTwo":262144,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":524288,"valueTwo":524288,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1048576,"valueTwo":1048576,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2097152,"valueTwo":2097152,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4194304,"valueTwo":4194304,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8388608,"valueTwo":8388608,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16777216,"valueTwo":16777216,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":33554432,"valueTwo":33554432,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":67108864,"valueTwo":67108864,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":134217728,"valueTwo":134217728,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":268435456,"valueTwo":268435456,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":536870912,"valueTwo":536870912,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1073741824,"valueTwo":1073741824,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2147483648,"valueTwo":2147483648,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":4,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":6,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":8,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":10,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":14,"op":"SCMP_CMP_MASKED_EQ"}]}]}
SECCOMP_END
cat > "$PROFILE_DIR/nested-arm64.json" <<'SECCOMP_END'
{"defaultAction":"SCMP_ACT_ERRNO","architectures":["SCMP_ARCH_AARCH64","SCMP_ARCH_ARM"],"syscalls":[{"names":["accept","accept4","access","adjtimex","alarm","bind","brk","cachestat","capget","capset","chdir","chmod","chown","chown32","clock_adjtime","clock_adjtime64","clock_getres","clock_getres_time64","clock_gettime","clock_gettime64","clock_nanosleep","clock_nanosleep_time64","close","close_range","connect","copy_file_range","creat","dup","dup2","dup3","epoll_create","epoll_create1","epoll_ctl","epoll_ctl_old","epoll_pwait","epoll_pwait2","epoll_wait","epoll_wait_old","eventfd","eventfd2","execve","execveat","exit","exit_group","faccessat","faccessat2","fadvise64","fadvise64_64","fallocate","fanotify_mark","fchdir","fchmod","fchmodat","fchmodat2","fchown","fchown32","fchownat","fcntl","fcntl64","fdatasync","fgetxattr","flistxattr","flock","fork","fremovexattr","fsetxattr","fstat","fstat64","fstatat64","fstatfs","fstatfs64","fsync","ftruncate","ftruncate64","futex","futex_requeue","futex_time64","futex_wait","futex_waitv","futex_wake","futimesat","getcpu","getcwd","getdents","getdents64","getegid","getegid32","geteuid","geteuid32","getgid","getgid32","getgroups","getgroups32","getitimer","getpeername","getpgid","getpgrp","getpid","getppid","getpriority","getrandom","getresgid","getresgid32","getresuid","getresuid32","getrlimit","get_robust_list","getrusage","getsid","getsockname","getsockopt","get_thread_area","gettid","gettimeofday","getuid","getuid32","getxattr","getxattrat","inotify_add_watch","inotify_init","inotify_init1","inotify_rm_watch","io_cancel","io_destroy","io_getevents","io_pgetevents","io_pgetevents_time64","ioprio_get","ioprio_set","io_setup","io_submit","ipc","kill","landlock_add_rule","landlock_create_ruleset","landlock_restrict_self","lchown","lchown32","lgetxattr","link","linkat","listen","listmount","listxattr","listxattrat","llistxattr","_llseek","lremovexattr","lseek","lsetxattr","lstat","lstat64","madvise","map_shadow_stack","membarrier","memfd_create","memfd_secret","mincore","mkdir","mkdirat","mknod","mknodat","mlock","mlock2","mlockall","mmap","mmap2","mprotect","mq_getsetattr","mq_notify","mq_open","mq_timedreceive","mq_timedreceive_time64","mq_timedsend","mq_timedsend_time64","mq_unlink","mremap","mseal","msgctl","msgget","msgrcv","msgsnd","msync","munlock","munlockall","munmap","name_to_handle_at","nanosleep","newfstatat","_newselect","open","openat","openat2","pause","pidfd_open","pidfd_send_signal","pipe","pipe2","pkey_alloc","pkey_free","pkey_mprotect","poll","ppoll","ppoll_time64","prctl","pread64","preadv","preadv2","prlimit64","process_mrelease","pselect6","pselect6_time64","pwrite64","pwritev","pwritev2","read","readahead","readlink","readlinkat","readv","recv","recvfrom","recvmmsg","recvmmsg_time64","recvmsg","remap_file_pages","removexattr","removexattrat","rename","renameat","renameat2","restart_syscall","riscv_hwprobe","rmdir","rseq","rt_sigaction","rt_sigpending","rt_sigprocmask","rt_sigqueueinfo","rt_sigreturn","rt_sigsuspend","rt_sigtimedwait","rt_sigtimedwait_time64","rt_tgsigqueueinfo","sched_getaffinity","sched_getattr","sched_getparam","sched_get_priority_max","sched_get_priority_min","sched_getscheduler","sched_rr_get_interval","sched_rr_get_interval_time64","sched_setaffinity","sched_setattr","sched_setparam","sched_setscheduler","sched_yield","seccomp","select","semctl","semget","semop","semtimedop","semtimedop_time64","send","sendfile","sendfile64","sendmmsg","sendmsg","sendto","setfsgid","setfsgid32","setfsuid","setfsuid32","setgid","setgid32","setgroups","setgroups32","setitimer","setpgid","setpriority","setregid","setregid32","setresgid","setresgid32","setresuid","setresuid32","setreuid","setreuid32","setrlimit","set_robust_list","setsid","setsockopt","set_thread_area","set_tid_address","setuid","setuid32","setxattr","setxattrat","shmat","shmctl","shmdt","shmget","shutdown","sigaltstack","signalfd","signalfd4","sigprocmask","sigreturn","socketcall","socketpair","splice","stat","stat64","statfs","statfs64","statmount","statx","symlink","symlinkat","sync","sync_file_range","syncfs","sysinfo","tee","tgkill","time","timer_create","timer_delete","timer_getoverrun","timer_gettime","timer_gettime64","timer_settime","timer_settime64","timerfd_create","timerfd_gettime","timerfd_gettime64","timerfd_settime","timerfd_settime64","times","tkill","truncate","truncate64","ugetrlimit","umask","uname","unlink","unlinkat","uretprobe","utime","utimensat","utimensat_time64","utimes","vfork","vmsplice","wait4","waitid","waitpid","write","writev"],"action":"SCMP_ACT_ALLOW"},{"names":["process_vm_readv","process_vm_writev","ptrace"],"action":"SCMP_ACT_ALLOW"},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":3,"op":"SCMP_CMP_LT"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":7,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":9,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":10,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":13,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":14,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":15,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":16,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":17,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":18,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":21,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":22,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":24,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":26,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":27,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":28,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":29,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":30,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":31,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":32,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":33,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":35,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":36,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":39,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":41,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":42,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":43,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":44,"op":"SCMP_CMP_EQ"}]},{"names":["socket"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":45,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":0,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":8,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131072,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":131080,"op":"SCMP_CMP_EQ"}]},{"names":["personality"],"action":"SCMP_ACT_ALLOW","args":[{"index":0,"value":4294967295,"op":"SCMP_CMP_EQ"}]},{"names":["arm_fadvise64_64","arm_sync_file_range","sync_file_range2","breakpoint","cacheflush","set_tls"],"action":"SCMP_ACT_ALLOW"},{"names":["chroot","clone","clone3","fsconfig","fsmount","fsopen","fspick","mount","mount_setattr","move_mount","open_tree","pivot_root","setdomainname","sethostname","setns","umount","umount2","unshare"],"action":"SCMP_ACT_ALLOW"},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1,"valueTwo":1,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32,"valueTwo":32,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":64,"valueTwo":64,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":128,"valueTwo":128,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":256,"valueTwo":256,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":512,"valueTwo":512,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1024,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2048,"valueTwo":2048,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4096,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8192,"valueTwo":8192,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16384,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":32768,"valueTwo":32768,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":65536,"valueTwo":65536,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":131072,"valueTwo":131072,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":262144,"valueTwo":262144,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":524288,"valueTwo":524288,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1048576,"valueTwo":1048576,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2097152,"valueTwo":2097152,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":4194304,"valueTwo":4194304,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":8388608,"valueTwo":8388608,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":16777216,"valueTwo":16777216,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":33554432,"valueTwo":33554432,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":67108864,"valueTwo":67108864,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":134217728,"valueTwo":134217728,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":268435456,"valueTwo":268435456,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":536870912,"valueTwo":536870912,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":1073741824,"valueTwo":1073741824,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":2147483648,"valueTwo":2147483648,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":0,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":4,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":6,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":8,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":10,"op":"SCMP_CMP_MASKED_EQ"}]},{"names":["ioctl"],"action":"SCMP_ACT_ALLOW","args":[{"index":1,"value":14,"valueTwo":14,"op":"SCMP_CMP_MASKED_EQ"}]}]}
SECCOMP_END

case "$(uname -m)" in
    x86_64)        ARCH=amd64 ;;
    aarch64|arm64) ARCH=arm64 ;;
    *)             ARCH='' ;;
esac

# ---------------------------------------------------------------------------
section "This report"
# ---------------------------------------------------------------------------
out "  apptainer-cluster-check, version $CHECK_VERSION, $(date -u '+%Y-%m-%d %H:%M UTC')"
out "  It names this machine, your user and paths on it. Read it before passing it on."

# ---------------------------------------------------------------------------
section "The machine"
# ---------------------------------------------------------------------------
info "host: $(hostname 2>/dev/null)"
info "kernel: $(uname -srm)"
[ ! -r /etc/os-release ] || info "system: $(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | tr -d '"')"
info "user: $(id -un) uid=$(id -u) gid=$(id -g)"
info "bash: $BASH_VERSION"
for f in /proc/sys/user/max_user_namespaces /proc/sys/kernel/unprivileged_userns_clone \
         /proc/sys/kernel/apparmor_restrict_unprivileged_userns /proc/sys/kernel/yama/ptrace_scope; do
    if [ -r "$f" ]; then info "$f = $(cat "$f")"; else info "$f: not present"; fi
done
if [ -d /sys/kernel/security/apparmor ]; then
    aa=''
    for f in /etc/apparmor.d/*[Aa]pptainer* /etc/apparmor.d/*[Ss]ingularity*; do
        [ ! -e "$f" ] || aa="$aa ${f##*/}"
    done
    info "AppArmor: present; profiles named for Apptainer in /etc/apparmor.d:${aa:- none}"
else
    info "AppArmor: not present"
fi
if have getenforce; then info "SELinux: $(getenforce 2>&1)"; fi
if have unshare; then
    # Told, not judged. Where AppArmor restricts user namespaces (Ubuntu
    # 23.10 and later) a plain unshare is refused and Apptainer still works,
    # when its package brings a profile that allows it; the build and the
    # session below are what answer for Apptainer.
    if e=$(limit 20 unshare -Ur true 2>&1); then info "a plain 'unshare -Ur' works: this account can create a user namespace"
    else info "a plain 'unshare -Ur' is refused ($e); Apptainer may still be allowed to, by a profile of its own"; fi
fi
for f in /etc/subuid /etc/subgid; do
    if [ -r "$f" ]; then
        n=$(grep -c -e "^$(id -un):" -e "^$(id -u):" "$f" 2>/dev/null); n=${n:-0}
        if [ "$n" -gt 0 ]; then info "$f: $n range(s) for this account: $(grep -e "^$(id -un):" -e "^$(id -u):" "$f" | cut -d: -f2- | tr '\n' ' ')"
        else info "$f: no range for this account"; fi
    else
        info "$f: not readable or absent"
    fi
done
if have getsubids; then info "getsubids: $(getsubids "$(id -un)" 2>&1 | tr '\n' ' ')"; fi
for t in newuidmap fakeroot flock timeout squashfuse fuse-overlayfs nvidia-smi; do
    if have "$t"; then info "$t: $(command -v "$t") $(stat -L -c %A "$(command -v "$t")" 2>/dev/null)"; else info "$t: not found"; fi
done
if [ -e /dev/fuse ]; then info "/dev/fuse: present"; else info "/dev/fuse: absent"; fi
[ ! -e /dev/nvidiactl ] || info "/dev/nvidiactl: present (an NVIDIA GPU, native Linux)"
[ ! -e /dev/dxg ] || info "/dev/dxg: present (WSL2)"
set_vars=$(env | grep -E '^(APPTAINER|SINGULARITY)[A-Z_]*=' | cut -d= -f1 | tr '\n' ' ')
info "APPTAINER*/SINGULARITY* variables in this shell: ${set_vars:-none}"
px=''
for v in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY ALL_PROXY; do
    if [ -n "$(printenv "$v" 2>/dev/null)" ]; then px="$px $v"; fi
done
info "proxy variables set in this shell:${px:- none}"
[ -z "$px" ] || info "(so this machine may reach the internet only through a site proxy; the design's own proxy connects directly)"

# ---------------------------------------------------------------------------
section "Apptainer"
# ---------------------------------------------------------------------------
info "command: $(command -v apptainer)"
info "version: $(apptainer --version 2>&1 | head -1)"
if have singularity; then info "singularity: $(command -v singularity) -> $(singularity --version 2>&1 | head -1)"; fi
CFG=$(apptainer buildcfg 2>/dev/null)
cfg() { printf '%s\n' "$CFG" | sed -n "s/^$1=//p" | head -1; }
SUID_BUILT=$(cfg APPTAINER_SUID_INSTALL)
STARTER_SUID="$(cfg LIBEXECDIR)/apptainer/bin/starter-suid"
SUID=''
if [ -u "$STARTER_SUID" ]; then SUID=1; info "setuid starter: installed ($STARTER_SUID)"
else info "setuid starter: not installed (APPTAINER_SUID_INSTALL=${SUID_BUILT:-?}); unprivileged mode only"; fi
CONF=$(cfg APPTAINER_CONF_FILE)
if [ -r "$CONF" ]; then
    info "site configuration ($CONF), the settings that matter here:"
    grep -E '^[[:space:]]*(allow setuid|allow user ns|allow pid ns|allow ipc ns|allow uts ns|allow net (users|groups|networks)|always use nv|always use rocm|bind path|mount (home|tmp|hostfs|proc|sys|dev)|user bind control|enable (overlay|underlay|fusemount)|sessiondir max size|memory fs type|root default capabilities|limit container (owners|groups|paths)|allow container [a-z]+)[[:space:]]*=' "$CONF" \
        | sed 's/^[[:space:]]*/        /' | while IFS= read -r l; do out "$l"; done
else
    info "site configuration: ${CONF:-unknown} is not readable"
fi

# ---------------------------------------------------------------------------
section "The image build"
# ---------------------------------------------------------------------------
export APPTAINER_TMPDIR="$WORK/tmp" APPTAINER_CACHEDIR="$WORK/cache"
info "building in $WORK ($(df -P "$WORK" | awk 'NR == 2 { printf "%d MB free", $4 / 1024 }'), $(stat -f -c %T "$WORK" 2>/dev/null))"
cat > "$SRC/check.def" <<DEF_END
Bootstrap: docker
From: $BASE_IMAGE

%files
    $SRC/egress-proxy.js /opt/agent-sandbox/egress-proxy.js
    $SRC/egress-relay.js /opt/agent-sandbox/egress-relay.js
    $SRC/fs-probe.js /opt/agent-sandbox/fs-probe.js
    $SRC/session-checks.sh /opt/agent-sandbox/session-checks.sh
    $SRC/clone3-check.c /opt/agent-sandbox/clone3-check.c

%post
    echo 'APT::Sandbox::User "root";' > /etc/apt/apt.conf.d/99sandbox-root
    ( apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev && rm -rf /var/lib/apt/lists/* )
    [ \$? -eq 0 ] || exit 1
    ( gcc -O1 -o /opt/agent-sandbox/clone3-check /opt/agent-sandbox/clone3-check.c )
    [ \$? -eq 0 ] || exit 1
    userdel node || exit 1
    mkdir -p /home/agent /egress || exit 1
    chmod -R a+rX /opt/agent-sandbox || exit 1
    echo "post: uid=\$(id -u) HOME=\$HOME"
DEF_END

SIF=''
BUILT_HOW=''
try_build() {
    local label=$1 log="$WORK/build-$2.log" t0 t1; shift 2
    t0=$(date +%s)
    if limit 1500 apptainer build "$@" "$WORK/img/check.sif" "$SRC/check.def" > "$log" 2>&1; then
        t1=$(date +%s)
        ok "the image builds with: apptainer build $label ($((t1 - t0)) s, $(du -m "$WORK/img/check.sif" | cut -f1) MB)"
        grep -h '^post: ' "$log" | sed 's/^/        in %post, /' | while IFS= read -r l; do out "$l"; done
        grep -h -i 'warning' "$log" | sort -u | head -5 | sed 's/^/        /' | while IFS= read -r l; do out "$l"; done
        SIF="$WORK/img/check.sif"; BUILT_HOW=$label
        return 0
    fi
    bad "the image does NOT build with: apptainer build $label. The end of its log:"
    tail_of "$log" 15
    rm -f "$WORK/img/check.sif"
    return 1
}
# The first is the command the installer will use. The others only say more
# about a machine where that one fails.
try_build '--fakeroot --ignore-fakeroot-command' planned --fakeroot --ignore-fakeroot-command \
    || try_build '--fakeroot' fakeroot --fakeroot \
    || try_build '(no flags)' plain

HAVE_TOOLS=1
if [ -z "$SIF" ]; then
    # No build at all. The base image alone needs no %post, so it converts
    # anywhere Apptainer runs, and the rest of the report can still be made
    # with the scripts bound in. That is "can run, cannot build".
    if limit 900 apptainer build "$WORK/img/base.sif" "docker://$BASE_IMAGE" > "$WORK/build-base.log" 2>&1; then
        ok "the base image converts without a build step, so containers can still be run"
        SIF="$WORK/img/base.sif"; BUILT_HOW='conversion only'; HAVE_TOOLS=''
    else
        bad "not even the base image could be fetched and converted. The end of its log:"
        tail_of "$WORK/build-base.log" 15
    fi
fi

if [ -z "$SIF" ]; then
    section "Summary"
    out "  No image, so nothing further could be tested. $N_OK ok, $N_BAD FAIL."
    out "  Report: $REPORT"
    exit 0
fi

# Flags every container here gets, and how the tools get in when the image
# could not be built with them.
BASE_FLAGS=(--containall --no-eval --no-privs --no-mount 'bind-paths,hostfs')
TOOL_BINDS=()
if [ -z "$HAVE_TOOLS" ]; then
    for f in egress-proxy.js egress-relay.js fs-probe.js session-checks.sh; do
        TOOL_BINDS+=(--bind "$SRC/$f:/opt/agent-sandbox/$f:ro")
    done
fi
# scrubbed SECONDS [NAME=VALUE...] COMMAND... — run a command under a time
# limit, in an environment emptied down to what it needs to start, plus the
# variables given. The launcher will scrub the same way: module systems on
# clusters export APPTAINER_BIND and the like, which --containall lets in.
scrubbed() {
    local t=$1 vars=(); shift
    while [ $# -gt 0 ]; do
        case "$1" in [A-Za-z_]*=*) vars+=("$1"); shift ;; *) break ;; esac
    done
    if have timeout; then
        env -i PATH="$PATH" HOME="$HOME" TERM="${TERM:-dumb}" ${vars[@]+"${vars[@]}"} timeout -k 5 "$t" "$@"
    else
        env -i PATH="$PATH" HOME="$HOME" TERM="${TERM:-dumb}" ${vars[@]+"${vars[@]}"} "$@"
    fi
}

if e=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" "$SIF" node --version 2>&1); then
    ok "a container starts from the image (node $(printf '%s' "$e" | tail -1))"
else
    bad "a container does not start under: ${BASE_FLAGS[*]}"
    out "        $(printf '%s' "$e" | tail -3 | tr '\n' ' ')"
fi

# ---------------------------------------------------------------------------
section "Filesystems"
# ---------------------------------------------------------------------------
# Where the sandbox would keep its image and logins (the data directory, in
# your home), its cache, and a session's socket and scratch space.
STATE_BASE=${XDG_DATA_HOME:-$HOME/.local/share}
CACHE_BASE=${XDG_CACHE_HOME:-$HOME/.cache}
SOCKET_OK=()     # directories a unix socket worked in, in the order tried
probe_dir() {
    local label=$1 dir=$2 p fstype free r line sock sql
    if [ ! -d "$dir" ] || [ ! -w "$dir" ]; then info "$label ($dir): not a writable directory; skipped"; return; fi
    p=$(mktemp -d "$dir/apptainer-check-probe.XXXXXX" 2>/dev/null) || { bad "$label ($dir): cannot create a directory"; return; }
    PROBE_DIRS+=("$p")
    fstype=$(stat -f -c %T "$dir" 2>/dev/null)
    free=$(df -P "$dir" 2>/dev/null | awk 'NR == 2 { printf "%d MB free", $4 / 1024 }')
    out "  $label: $dir  [${fstype:-?}, ${free:-?}]"

    # A fifo, opened read-write as the launcher will hold its lifeline.
    if mkfifo "$p/f" 2>/dev/null; then
        # shellcheck disable=SC2016  # $1 and $l are the inner shell's
        if r=$(limit 10 bash -c 'exec 8<>"$1" || exit 1; echo ping >&8; read -r -t 3 l <&8; [ "$l" = ping ]' _ "$p/f" 2>&1); then
            ok "$label: a fifo works"
        else
            bad "$label: a fifo was made but does not carry data ($r)"
        fi
    else
        bad "$label: mkfifo fails"
    fi

    # A lock that really excludes: while one holder has it, a second must be
    # refused. Some network filesystems grant both.
    if have flock; then
        : > "$p/lock"
        ( limit 20 flock -n "$p/lock" sleep 3 ) >/dev/null 2>&1 &
        sleep 1
        if limit 10 flock -n "$p/lock" true 2>/dev/null; then
            bad "$label: flock does not exclude (a second holder got the lock)"
        else
            wait
            if limit 10 flock -n "$p/lock" true 2>/dev/null; then ok "$label: flock works, and excludes"
            else bad "$label: flock cannot be taken at all"; fi
        fi
        wait
    else
        info "$label: no flock command here; not tested"
    fi

    # A unix socket and SQLite, from inside a container with the directory
    # bound in at a short path (a socket's path is limited to 108 bytes).
    r=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" ${TOOL_BINDS[@]+"${TOOL_BINDS[@]}"} \
        --bind "$p:/probe" "$SIF" node /opt/agent-sandbox/fs-probe.js /probe 2>&1)
    sock=$(printf '%s\n' "$r" | sed -n 's/^socket //p'); sql=$(printf '%s\n' "$r" | sed -n 's/^sqlite //p')
    case "$sock" in
        ok) ok "$label: a unix socket works"; SOCKET_OK+=("$dir") ;;
        '') bad "$label: the socket test did not run: $(printf '%s' "$r" | tail -2 | tr '\n' ' ')" ;;
        *)  bad "$label: a unix socket does not work ($sock)" ;;
    esac
    case "$sql" in
        ok) ok "$label: SQLite in WAL mode works" ;;
        '') ;;
        *)  bad "$label: SQLite in WAL mode does not work ($sql)" ;;
    esac
}
mkdir -p "$STATE_BASE" "$CACHE_BASE" 2>/dev/null
[ -z "${XDG_RUNTIME_DIR:-}" ] || probe_dir "runtime directory" "$XDG_RUNTIME_DIR"
probe_dir "/tmp" /tmp
[ -z "${TMPDIR:-}" ] || [ "$TMPDIR" = /tmp ] || probe_dir "TMPDIR" "$TMPDIR"
probe_dir "data directory (image, logins)" "$STATE_BASE"
probe_dir "cache directory" "$CACHE_BASE"
probe_dir "/dev/shm" /dev/shm
for d in ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"}; do probe_dir "given" "$d"; done

# The image itself on the data directory's filesystem, which is where the
# installer will put it.
STATE_PROBE=$(mktemp -d "$STATE_BASE/apptainer-check-probe.XXXXXX" 2>/dev/null) && PROBE_DIRS+=("$STATE_PROBE")
if [ -n "${STATE_PROBE:-}" ] && cp "$SIF" "$STATE_PROBE/check.sif" 2>/dev/null; then
    if e=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" "$STATE_PROBE/check.sif" node --version 2>&1); then
        ok "a container starts from an image kept in the data directory"
        SIF="$STATE_PROBE/check.sif"
    else
        bad "a container does NOT start from an image kept in the data directory: $(printf '%s' "$e" | tail -2 | tr '\n' ' ')"
    fi
else
    info "could not copy the image into the data directory; sessions below run it from $WORK"
fi

# ---------------------------------------------------------------------------
# A session, as the launcher will run one. $1 names the mode; the rest are
# extra apptainer flags for it (--userns, on an install that has a setuid
# starter).
# ---------------------------------------------------------------------------
PROXY_PID=''
session_suite() {
    local label=$1; shift
    local mode=("$@") S base proj tree ro P i rc e profile nested AWKWARD
    section "A session ($label)"

    # Each flag the design depends on, alone, so that a refusal is named.
    try() {
        local what=$1 e; shift
        if e=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} "$@" "$SIF" true 2>&1); then
            ok "$what"
        else
            bad "$what: REFUSED. $(printf '%s' "$e" | grep -v '^$' | tail -2 | tr '\n' ' ')"
            return 1
        fi
    }
    try "--net --network=none is accepted" --net --network=none
    if [ -n "$ARCH" ]; then
        profile="$PROFILE_DIR/session-$ARCH.json"; nested="$PROFILE_DIR/nested-$ARCH.json"
        try "--security seccomp:<profile> is accepted" --security "seccomp:$profile" || profile=''
    else
        info "no seccomp profile for $(uname -m); the filter is not tested"
        profile=''; nested=''
    fi
    if scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} \
            --security "seccomp:$WORK/no-such-profile.json" "$SIF" true >/dev/null 2>&1; then
        bad "a missing seccomp profile was accepted: the session would run unfiltered"
    else
        ok "a missing seccomp profile stops the launch"
    fi

    # The session directory: the first place a unix socket worked, in the
    # order the launcher will try them.
    base=''
    for e in "${XDG_RUNTIME_DIR:-}" /tmp "$STATE_BASE"; do
        [ -n "$e" ] || continue
        for i in ${SOCKET_OK[@]+"${SOCKET_OK[@]}"}; do [ "$i" != "$e" ] || { base=$e; break 2; }; done
    done
    if [ -z "$base" ]; then
        bad "no directory here takes a unix socket, so a session cannot reach its proxy"
        return
    fi
    S=$(mktemp -d "$base/apptainer-check-session.XXXXXX") || return
    PROBE_DIRS+=("$S")
    chmod 700 "$S"
    mkdir "$S/sock" "$S/work" "$S/home"
    mkfifo "$S/life.fifo"
    info "session directory: $S"
    proj="$WORK/project"; tree="$WORK/tree"; ro="$WORK/ro,with:odd name"
    rm -rf "$proj" "$tree" "$ro"
    mkdir -p "$proj" "$tree/inner" "$tree/sibling" "$ro"
    echo read-me > "$ro/in.txt"

    # The proxy, on the host's network, holding the read end of the lifeline.
    exec 9<>"$S/life.fifo"
    scrubbed 1800 apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} ${TOOL_BINDS[@]+"${TOOL_BINDS[@]}"} \
        --bind /etc/resolv.conf:/etc/resolv.conf:ro --bind /etc/hosts:/etc/hosts:ro \
        --bind "$S/sock:/egress" --bind "$S/life.fifo:/egress-life" \
        "$SIF" node /opt/agent-sandbox/egress-proxy.js /egress/e.sock /egress-life \
        > "$S/proxy.log" 2>&1 9>&- &
    PROXY_PID=$!
    i=0
    while [ ! -e "$S/sock/ready" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
    if [ -e "$S/sock/ready" ]; then
        ok "the proxy starts and listens on its socket"
    else
        bad "the proxy did not come up. Its log:"
        tail_of "$S/proxy.log" 10
    fi

    # The session itself. Every flag of the design, and the binds in the
    # order that goes wrong on a version that does not sort them: the
    # read-only parent after the writable directory inside it.
    P=http://127.0.0.1:3128
    # shellcheck disable=SC2016  # literally these characters: nothing may expand them
    AWKWARD='a$HOME`id`"q"'"'"'s'"'"',c:d \e'
    scrubbed 300 CANARY_FROM_HOST=leaked \
        APPTAINERENV_HTTPS_PROXY=$P APPTAINERENV_HTTP_PROXY=$P \
        APPTAINERENV_https_proxy=$P APPTAINERENV_http_proxy=$P \
        APPTAINERENV_NO_PROXY=localhost,127.0.0.1,::1 APPTAINERENV_NODE_USE_ENV_PROXY=1 \
        APPTAINERENV_HOST_HOME="$HOME" APPTAINERENV_RO_DIR="$ro" APPTAINERENV_TREE="$tree" \
        APPTAINERENV_EXPECT_SECCOMP="${profile:+1}" \
        APPTAINERENV_CHECK_VALUE="$AWKWARD" \
        apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} ${TOOL_BINDS[@]+"${TOOL_BINDS[@]}"} \
        --net --network=none ${profile:+--security "seccomp:$profile"} \
        --workdir "$S/work" --home "$S/home:/home/agent" \
        --bind "$S/sock:/egress:ro" \
        --mount "type=bind,\"source=$proj\",\"destination=$proj\"" \
        --mount "type=bind,\"source=$ro\",\"destination=$ro\",ro" \
        --mount "type=bind,\"source=$tree/inner\",\"destination=$tree/inner\"" \
        --mount "type=bind,\"source=$tree\",\"destination=$tree\",ro" \
        --pwd "$proj" "$SIF" sh /opt/agent-sandbox/session-checks.sh > "$S/session.out" 2>&1 9>&-
    rc=$?
    if grep -q -e '^ok   ' -e '^FAIL ' "$S/session.out"; then
        relay_results < "$S/session.out"
    else
        bad "the session did not start (exit $rc) under the full set of flags. What it said:"
        tail_of "$S/session.out" 15
    fi

    # Seen from outside: whose file is the one the session wrote?
    if [ -e "$proj/written-in-project" ]; then
        if [ "$(stat -c %u "$proj/written-in-project")" = "$(id -u)" ]; then
            ok "a file the session wrote is yours on the host"
        else
            bad "a file the session wrote belongs to UID $(stat -c %u "$proj/written-in-project") on the host"
        fi
    fi
    if [ -e "$ro/x" ] || [ -e "$tree/sibling/x" ]; then bad "a read-only bind was written through"; fi

    # What the filter is for: without it, can a session make a user namespace?
    if e=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} --net --network=none "$SIF" unshare -Ur true 2>&1); then
        info "without the filter a session CAN create a user namespace here (the filter is what stops it)"
    else
        info "without the filter a session still cannot create a user namespace here: $(printf '%s' "$e" | tail -1)"
    fi
    # --sandbox-apptainer's arrangement: the nested profile and /dev/fuse.
    if [ -n "$nested" ] && [ -e /dev/fuse ]; then
        if e=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} --net --network=none \
                --security "seccomp:$nested" --bind /dev/fuse "$SIF" unshare -Urpfm --mount-proc true 2>&1); then
            ok "under the nested profile a session can nest containers (user, mount and PID namespaces, own /proc)"
        else
            bad "under the nested profile a session can NOT nest containers: $(printf '%s' "$e" | tail -1)"
        fi
    else
        info "nesting not tested (no /dev/fuse, or no profile for this architecture)"
    fi
    # A GPU, where there is one. Only the native-Linux arrangement: the WSL2
    # one is measured already.
    if [ -e /dev/nvidiactl ]; then
        if e=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} --net --network=none \
                ${profile:+--security "seccomp:$profile"} --nv "$SIF" nvidia-smi -L 2>&1); then
            ok "--nv gives the session the GPU under the full flags: $(printf '%s' "$e" | grep '^GPU ' | head -3 | tr '\n' ' ')"
        else
            bad "--nv does not give the session a GPU: $(printf '%s' "$e" | grep -v '^$' | tail -2 | tr '\n' ' ')"
        fi
        if e=$(scrubbed 120 apptainer exec "${BASE_FLAGS[@]}" ${mode[@]+"${mode[@]}"} --net --network=none "$SIF" nvidia-smi -L 2>&1); then
            info "WITHOUT --nv the session has the GPU too (the site forces it): $(printf '%s' "$e" | grep '^GPU ' | head -1)"
        else
            ok "without --nv the session has no GPU"
        fi
    fi

    # The lifeline: when the launcher's end closes, the proxy must go.
    exec 9>&-
    i=0
    while kill -0 "$PROXY_PID" 2>/dev/null && [ "$i" -lt 80 ]; do sleep 0.1; i=$((i + 1)); done
    if kill -0 "$PROXY_PID" 2>/dev/null; then
        bad "the proxy is still running 8 s after its lifeline closed"
        kill "$PROXY_PID" 2>/dev/null
    else
        ok "the proxy exits when its lifeline closes ($((i / 10)).$((i % 10)) s)"
    fi
    wait "$PROXY_PID" 2>/dev/null
    PROXY_PID=''
    info "the proxy's log:"
    tail_of "$S/proxy.log" 25
    chmod -R u+rwX "$S" 2>/dev/null; rm -rf "$S"
}

if [ -n "$SUID" ]; then
    session_suite "as installed: the setuid starter"
    session_suite "forced unprivileged: --userns" --userns
else
    session_suite "unprivileged, as installed"
fi

# ---------------------------------------------------------------------------
section "Summary"
# ---------------------------------------------------------------------------
out "  $N_OK ok, $N_BAD FAIL.   Image: ${BUILT_HOW:-none}.   Apptainer $(apptainer --version 2>&1 | head -1 | sed 's/.*version //'), $([ -n "$SUID" ] && echo setuid || echo unprivileged)."
out "  Report saved as: $REPORT"
out "  It names this machine, your user and paths on it. Read it before passing it on."
exit 0
