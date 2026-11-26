// Throwaway verification probe (M0-S4). Not part of the app.
// Prints argc/argv of another same-user pid via KERN_PROCARGS2.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/sysctl.h>
#include <sys/types.h>

int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: argv_probe <pid>\n"); return 2; }
    int pid = atoi(argv[1]);
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid };

    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0) {
        printf("SIZE_FAILED errno=%d (%s)\n", errno, strerror(errno)); return 3;
    }
    char *buf = malloc(size);
    if (!buf) return 4;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0) {
        printf("READ_FAILED errno=%d (%s)\n", errno, strerror(errno)); free(buf); return 5;
    }

    int nargc = 0; memcpy(&nargc, buf, sizeof nargc);
    char *p = buf + sizeof nargc, *end = buf + size;
    while (p < end && *p) p++;              // exec path
    while (p < end && *p == 0) p++;         // padding
    printf("argc=%d uid=%d\n", nargc, getuid());
    for (int i = 0; i < nargc && p < end; i++) {
        printf("[%d] %s\n", i, p);
        p += strlen(p) + 1;
    }
    free(buf);
    return 0;
}
