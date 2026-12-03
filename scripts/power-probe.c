// Read counters for one explicitly selected test process. No names, arguments or files.
#include <libproc.h>
#include <sys/resource.h>
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <mach/mach_time.h>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    char *end = NULL;
    long pid = strtol(argv[1], &end, 10);
    if (*end || pid <= 0 || pid > 2147483647) return 2;
    struct rusage_info_v6 info = {0};
    if (proc_pid_rusage((int)pid, RUSAGE_INFO_V6, (rusage_info_t *)&info)) {
        printf("{\"available\":false,\"errno\":%d}\n", errno);
        return 0;
    }
    mach_timebase_info_data_t base;
    if (mach_timebase_info(&base) != KERN_SUCCESS || !base.denom) return 3;
    unsigned long long cpu_ticks = info.ri_user_time + info.ri_system_time;
    unsigned long long cpu_ns = (unsigned __int128)cpu_ticks * base.numer / base.denom;
    printf("{\"available\":true,\"pid\":%ld,\"start_ticks\":%llu,"
           "\"cpu_ticks\":%llu,\"timebase_numer\":%u,\"timebase_denom\":%u,"
           "\"cpu_ns\":%llu,\"cpu_energy_nj\":%llu,\"resident_bytes\":%llu,"
           "\"footprint_bytes\":%llu,\"max_footprint_bytes\":%llu,"
           "\"neural_footprint_bytes\":%llu,\"disk_read_bytes\":%llu,"
           "\"disk_write_bytes\":%llu,\"interrupt_wakeups\":%llu,\"idle_wakeups\":%llu}\n",
           pid, info.ri_proc_start_abstime, cpu_ticks, base.numer, base.denom, cpu_ns,
           info.ri_energy_nj, info.ri_resident_size, info.ri_phys_footprint,
           info.ri_lifetime_max_phys_footprint, info.ri_neural_footprint,
           info.ri_diskio_bytesread, info.ri_diskio_byteswritten,
           info.ri_interrupt_wkups, info.ri_pkg_idle_wkups);
    return 0;
}
