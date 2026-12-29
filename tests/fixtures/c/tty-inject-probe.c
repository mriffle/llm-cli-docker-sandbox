/* Whether a session can put input into a terminal: ioctl's TIOCSTI, which
 * types a byte into it, and TIOCLINUX, which pastes on a virtual console.
 * A session under Apptainer is on the user's own terminal, and what it left
 * there their shell would run once the session had ended. Built static,
 * inside a session, by tests/e2e-apptainer/real-apptainer.bats.
 *
 * Every call is made on a pipe, so nothing is injected anywhere, whatever
 * the filter does. The answer still tells the two apart: a request the
 * filter refuses is EPERM (1), and one that reaches the kernel is ENOTTY
 * (25), because a pipe is not a terminal, or succeeds.
 *
 * The kernel reads the request as 32 bits and seccomp compares 64. A filter
 * that compared the whole number would refuse 0x5412 and pass 0x100005412,
 * which the kernel then takes for 0x5412: the lines "with high bits".
 * See tools/gen-seccomp.sh, ioctl_rules. */
#define _GNU_SOURCE
#include <sys/syscall.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int fd;
static void ask(const char *what, unsigned long request) {
    char buf[64];
    memset(buf, 0, sizeof buf);
    if (syscall(SYS_ioctl, fd, request, buf) < 0) printf("%s: errno=%d (%s)\n", what, errno, strerror(errno));
    else printf("%s: OK\n", what);
}
int main(void) {
    int p[2];
    setvbuf(stdout, 0, _IONBF, 0);
    if (pipe(p) != 0) return 1;
    fd = p[0];
    ask("TIOCSTI", 0x5412UL);
    ask("TIOCSTI with a high bit", 0x100005412UL);
    ask("TIOCSTI with every high bit", 0xffffffff00005412UL);
    ask("TIOCLINUX", 0x541cUL);
    ask("TIOCLINUX with a high bit", 0x40000541cUL);
    /* The requests on either side of each, and two that a pipe answers. */
    ask("TCGETS", 0x5401UL);
    ask("TIOCSPGRP", 0x5410UL);
    ask("TIOCOUTQ", 0x5411UL);
    ask("TIOCGWINSZ", 0x5413UL);
    ask("FIONREAD", 0x541bUL);
    ask("TIOCGSERIAL", 0x541eUL);
    ask("FIONBIO", 0x5421UL);
    return 0;
}
