// Throwaway verification probe (M0-S3). Not part of the app.
// Proves proc_pid_rusage on another same-user pid, and whether the CPU times are
// nanoseconds (wrong) or Mach absolute ticks (right). 41.67 ns/tick on Apple Silicon.
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <string.h>
#include <libproc.h>
#include <unistd.h>
#include <mach/mach_time.h>

int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: rusage_probe <pid> [sleep_seconds]\n"); return 2; }
    int pid = atoi(argv[1]);
    int pause_s = argc > 2 ? atoi(argv[2]) : 0;

    struct rusage_info_v4 a, b;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&a) != 0) {
        printf("RUSAGE_FAILED pid=%d errno=%d (%s)\n", pid, errno, strerror(errno));
        return 1;
    }
    if (pause_s > 0) sleep((unsigned)pause_s);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&b) != 0) {
        printf("RUSAGE_FAILED(2) pid=%d errno=%d (%s)\n", pid, errno, strerror(errno));
        return 1;
    }

    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    double ns_per_tick = (double)tb.numer / (double)tb.denom;
    double to_s = ns_per_tick / 1e9;

    unsigned long long du = b.ri_user_time - a.ri_user_time;
    unsigned long long ds = b.ri_system_time - a.ri_system_time;
    double busy_s = (double)(du + ds) * to_s;

    printf("pid=%d timebase=%u/%u (%.4f ns/tick)\n", pid, tb.numer, tb.denom, ns_per_tick);
    printf("cumulative: user=%.3fs sys=%.3fs\n",
           (double)b.ri_user_time * to_s, (double)b.ri_system_time * to_s);
    printf("footprint=%llu bytes (%.2f MB)  resident=%llu bytes\n",
           b.ri_phys_footprint, (double)b.ri_phys_footprint / 1048576.0, b.ri_resident_size);
    if (pause_s > 0) {
        printf("delta over %ds: busy=%.3fs => %.2f%% of one core\n", pause_s, busy_s, busy_s / pause_s * 100.0);
        printf("IF_MISREAD_AS_NS: busy=%.4fs => %.4f%% (the ~42x under-report bug)\n",
               (double)(du + ds) / 1e9, (double)(du + ds) / 1e9 / pause_s * 100.0);
    }
    return 0;
}
