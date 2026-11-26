// Throwaway verification probe (M0-S1b). Not part of the app.
// Runtime matrix: which EVFILT_PROC masks actually register on this macOS?
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/event.h>
#include <sys/types.h>
#include <sys/wait.h>

static const char *ff(uint32_t f) {
    static char b[200]; b[0] = 0;
    if (f & NOTE_FORK)     strlcat(b, "NOTE_FORK ", sizeof b);
    if (f & NOTE_CHILD)    strlcat(b, "NOTE_CHILD ", sizeof b);
    if (f & NOTE_TRACK)    strlcat(b, "NOTE_TRACK ", sizeof b);
    if (f & NOTE_TRACKERR) strlcat(b, "NOTE_TRACKERR ", sizeof b);
    if (f & NOTE_EXEC)     strlcat(b, "NOTE_EXEC ", sizeof b);
    if (f & NOTE_EXIT)     strlcat(b, "NOTE_EXIT ", sizeof b);
    return b;
}

// Register `mask` on our own pid; return 0 and print the outcome.
static int try_mask(const char *label, uint32_t mask, int do_fork) {
    int kq = kqueue();
    if (kq < 0) { printf("[%s] kqueue failed errno=%d %s\n", label, errno, strerror(errno)); return 2; }

    struct kevent kev;
    EV_SET(&kev, getpid(), EVFILT_PROC, EV_ADD | EV_ENABLE, mask, 0, NULL);
    if (kevent(kq, &kev, 1, NULL, 0, NULL) == -1) {
        printf("[%s] REGISTER_FAILED errno=%d (%s)%s\n", label, errno, strerror(errno),
               errno == ENOTSUP ? " <-- ENOTSUP" : "");
        close(kq);
        return 1;
    }
    printf("[%s] REGISTER_OK\n", label);
    fflush(stdout);

    if (!do_fork) { close(kq); return 0; }

    pid_t child = fork();
    if (child == 0) { usleep(500 * 1000); _exit(0); }
    printf("[%s] forked child=%d\n", label, (int)child);
    fflush(stdout);

    int saw_fork = 0, saw_child = 0, saw_exit = 0;
    for (int i = 0; i < 4; i++) {
        struct kevent out; struct timespec ts = { 1, 500000000 };
        int n = kevent(kq, NULL, 0, &out, 1, &ts);
        if (n == 0) { printf("[%s] timeout\n", label); break; }
        if (n < 0)  { printf("[%s] kevent errno=%d (%s)\n", label, errno, strerror(errno)); break; }
        printf("[%s] EVENT ident=%d fflags=0x%x [%s] data=%ld\n",
               label, (int)out.ident, out.fflags, ff(out.fflags), (long)out.data);
        if (out.fflags & NOTE_FORK)  saw_fork = 1;
        if (out.fflags & NOTE_CHILD) saw_child = 1;
        if (out.fflags & NOTE_EXIT) { saw_exit = 1; break; }
    }
    waitpid(child, NULL, 0);
    printf("[%s] SUMMARY fork_seen=%d child_tracked=%d exit_seen=%d\n\n",
           label, saw_fork, saw_child, saw_exit);
    close(kq);
    return 0;
}

int main(void) {
    printf("NOTE_TRACK=%d NOTE_FORK=%d NOTE_CHILD=%d NOTE_EXIT=%d ENOTSUP=%d\n\n",
           NOTE_TRACK, NOTE_FORK, NOTE_CHILD, NOTE_EXIT, ENOTSUP);
    int hostile = 0;
    hostile |= try_mask("exitonly", NOTE_EXIT, 1);
    hostile |= try_mask("fork+exit", NOTE_FORK | NOTE_EXIT, 1);
    hostile |= try_mask("fork+track+exit", NOTE_FORK | NOTE_TRACK | NOTE_EXIT, 1);
    printf("VERDICT any_register_failed=%d\n", hostile != 0);
    return 0;
}
