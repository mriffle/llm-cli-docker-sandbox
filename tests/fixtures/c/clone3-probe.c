/* What a session may and may not do with clone3, user namespaces and ptrace.
 * No shell command reaches clone3 directly: glibc hides it behind clone. Built
 * static, inside a session, by tests/e2e-apptainer/real-apptainer.bats.
 *
 * Under the session's filter: both clone3 lines ENOSYS (38), unshare EPERM (1),
 * the request for seccomp events EPERM, the plain attach OK, and the traced
 * call ENOSYS. See APPTAINER-PLAN.md, Appendix B and D. */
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

    /* A filter of its own with a listener (SECCOMP_FILTER_FLAG_NEW_LISTENER, 8) is the
       other way round the rule: asked for with no filter at all, so that nothing is
       installed whatever the answer. EPERM is the session's filter; EFAULT the kernel. */
    say("seccomp asking for a listener", syscall(SYS_seccomp, 1L, 8L, (void *)0));

    /* The same call from a child whose tracer asked for seccomp events. */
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
        int sig = (st >> 16) ? 0 : WSTOPSIG(st);      /* ptrace events carry no signal */
        if (sig == SIGSTOP) { kill(c, SIGCONT); sig = 0; }
        ptrace(PTRACE_CONT, c, 0, sig);
    }
    return 0;
}
