// Per-process diagnostic sample. No audio APIs, media capture, signals or writes.
#include <libproc.h>
#include <sys/resource.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        char *end = NULL;
        long value = strtol(argv[i], &end, 10);
        if (!end || *end || value <= 0 || value > INT32_MAX)
            return 64;
        struct rusage_info_v4 usage = {0};
        if (!proc_pid_rusage((int)value, RUSAGE_INFO_V4, (rusage_info_t *)&usage))
            printf("%ld %llu %llu %llu\n", value, usage.ri_phys_footprint, usage.ri_pageins,
                   usage.ri_interrupt_wkups);
    }
}
