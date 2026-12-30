// Two release processes, absolute deadlines, synthetic data only. No power assertions.
#include "../../Engine/Engine.h"
#include "../../Tools/OfflineHarness/NullSink.h"
#include "../../Shared/RealtimeStats.h"
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

enum { N = 512, LEAD = 5 };
static mach_timebase_info_data_t tb;
static volatile sig_atomic_t stopped;
static void stop(int sig) {
    stopped = 1;
}
static uint64_t ticks(uint64_t frames) {
    return (__uint128_t)frames * 1000000000 * tb.denom / (DA_RATE * tb.numer);
}
static uint64_t nanos(uint64_t delta) {
    return (__uint128_t)delta * tb.numer / tb.denom;
}
// A symmetric 1024-block sweep, almost +/-200 ppm and <74 ppm/s.
// Q32.32 increments sum to zero exactly, so the consumer must finish
// at the producer's final absolute cursor. Check both channels against
// independent continuous-time references, including the FIR delay.
static int64_t biasQ32;
static int32_t adjustment(uint64_t block) {
    int phase = (int)(block % 1024);
    return (phase < 512 ? phase - 256 : 768 - phase) * 3355;
}
static Frame synthetic(double index, uint32_t seed) {
    double t = fmod(index + seed % 192000, 192000) * (2 * M_PI / DA_RATE);
    return (Frame){.25 * sin(440.25 * t), .25 * cos(7313.25 * t)};
}
// Direct double-precision convolution at the two finite-signal boundaries.
// Unlike the renderer this uses neither a phase table nor a history buffer.
static Frame edge(double position, uint64_t length, uint32_t seed) {
    double l = 0, r = 0, sum = 0;
    for (int j = -79; j <= 0; j++) {
        double t = floor(position) + j;
        double x = t - position + 40;
        double a = M_PI * x / 40;
        double w = (.35875 + .48829 * cos(a) + .14128 * cos(2 * a) + .01168 * cos(3 * a)) *
                   (x == 0 ? .91 : sin(.91 * M_PI * x) / (M_PI * x));
        sum += w;
        if (t >= 0 && t < length) {
            Frame s = synthetic(t, seed);
            l += w * s.l;
            r += w * s.r;
        }
    }
    return (Frame){l / sum, r / sum};
}
static void compare(NullSink *s, const Frame *data, double ratio, uint64_t frames, uint32_t seed) {
    for (unsigned j = 0; j < N; j++) {
        double position = s->count + ldexp((double)biasQ32, -32) + j * (ratio - 1);
        s->nonfinite += !isfinite(data[j].l) || !isfinite(data[j].r);
        {
            Frame ref = position < 80 ? edge(position, frames, seed) : synthetic(position - 40, seed);
            double e = fmax(fabs(ref.l - data[j].l), fabs(ref.r - data[j].r));
            s->error = fmax(s->error, e);
            s->mismatch += e > 0.0001;
        }
        s->count++;
    }
    biasQ32 += (int64_t)N * llround(ldexp(ratio - 1, 32));
}
static Timing late, work;
static uint64_t sleepGap, initialGap, longStops, waits, stalls, peakBytes, peakRSS;
static bool record(const char *kind, bool reader, uint64_t start, uint64_t i, uint64_t goal,
                   const Renderer *v, const NullSink *s, uint32_t seed) {
    task_power_info_data_t power;
    mach_msg_type_number_t count = TASK_POWER_INFO_COUNT;
    struct rusage_info_v4 info;
    if (task_info(mach_task_self(), TASK_POWER_INFO, (task_info_t)&power, &count) != KERN_SUCCESS ||
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&info))
        return false;
    if (peakBytes < info.ri_phys_footprint)
        peakBytes = info.ri_phys_footprint;
    if (peakRSS < info.ri_resident_size)
        peakRSS = info.ri_resident_size;
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage))
        return false;
    uint64_t cpu = (usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000000000ull +
                   (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) * 1000ull;
    char line[2048];
    int len = snprintf(
        line, sizeof line,
        "{\"event\":\"%s\",\"role\":\"%s\",\"pid\":%d,\"seed\":%u,\"start_ticks\":%llu,"
        "\"awake_s\":%.6f,\"sleep_gap_s\":%.6f,\"frames\":%llu,\"goal\":%llu,"
        "\"late_ns_p50\":%llu,\"late_ns_p99\":%llu,\"late_ns_p999\":%llu,\"late_ns_max\":%llu,"
        "\"late_over_period\":%llu,\"work_ns_p999\":%llu,\"work_ns_max\":%llu,"
        "\"underflows\":%llu,\"overflows\":%u,\"backpressure\":%llu,\"silence_blocks\":%llu,"
        "\"skipped\":%llu,\"mismatches\":%llu,\"nonfinite\":%llu,\"cpu_ns\":%llu,"
        "\"footprint\":%llu,\"rss\":%llu,\"peak_footprint\":%llu,\"peak_rss\":%llu,"
        "\"interrupt_wakes\":%llu,\"idle_wakes\":%llu,\"max_error\":%.10g,\"input_cursor\":%llu,\"ratio_"
        "sweep\":true}\n",
        kind, reader ? "consumer" : "producer", getpid(), seed, start,
        nanos(mach_absolute_time() - start) * 1e-9, nanos(sleepGap) * 1e-9, i * N, goal * N,
        da_percentile(&late, .5), da_percentile(&late, .99), da_percentile(&late, .999), late.max,
        longStops, da_percentile(&work, .999), work.max, v->underflows,
        atomic_load(&v->reader.p->overflow), stalls, waits, v->skipped, s->mismatch, s->nonfinite, cpu,
        info.ri_phys_footprint, info.ri_resident_size, peakBytes, peakRSS, power.task_interrupt_wakeups,
        power.task_platform_idle_wakeups, s->error, atomic_load(&v->reader.f->read));
    return len > 0 && len < (int)sizeof line && write(1, line, len) == len;
}
static int run(bool reader, int sock, Ring r, uint64_t goal, uint32_t seed) {
    Renderer v = {.reader = r, .gain = {1, 1, 0, 0}, .prefill = N};
    if (reader && !(v.adapter = da_adapter_create()))
        return 1;
    uint64_t start = 0;
    if (reader) {
        if (write(sock, "r", 1) != 1 || read(sock, &start, sizeof start) != sizeof start)
            return 2;
    } else {
        char ready;
        if (read(sock, &ready, 1) != 1 || ready != 'r')
            return 2;
        start = mach_absolute_time() + ticks(4800);
        if (write(sock, &start, sizeof start) != sizeof start)
            return 2;
    }
    NullSink s = {0};
    Frame data[N];
    uint64_t a = mach_continuous_time();
    initialGap = a - mach_absolute_time();
    uint64_t nextReport = 0, i = 0, attempts = 0;
    while (i < goal && !stopped) {
        uint64_t deadline = start + ticks(i * N + (reader ? N * LEAD + N / 2 : 0));
        mach_wait_until(deadline);
        if (stopped)
            break;
        uint64_t now = mach_absolute_time();
        if (now < deadline)
            continue;
        uint64_t continuous = mach_continuous_time(), awake = mach_absolute_time();
        uint64_t gap = continuous > awake ? continuous - awake : 0;
        if (gap > initialGap + sleepGap + ticks(48))
            sleepGap = gap - initialGap;
        uint64_t ns = nanos(now - deadline);
        da_record(&late, ns);
        if (ns > 10666667)
            longStops++;
        if (!da_open(&r) || ns > 30000000000ull || (reader && getppid() == 1))
            return 3;
        if (reader) {
            double ratio = 1. + ldexp((double)adjustment(i), -32);
            if (!da_render(&v, data, N, ratio, 1, false)) {
                if (v.invalid || v.underflows || ++attempts > 2000) {
                    record("fault", reader, start, i, goal, &v, &s, seed);
                    return 4;
                }
                waits++;
                mach_wait_until(now + ticks(48));
                continue;
            }
            compare(&s, data, ratio, goal * N, seed);
            if (s.mismatch || s.nonfinite)
                return 5;
        } else {
            if (r.position - atomic_load(&r.f->read) > DA_CAPACITY - N) {
                stalls++;
                if (++attempts > 2000)
                    return 6;
                mach_wait_until(now + ticks(48));
                continue;
            }
            for (unsigned j = 0; j < N; j++)
                data[j] = synthetic(i * N + j, seed);
            if (da_push(&r, data, N, i * N, now) != DA_OK)
                return 7;
        }
        attempts = 0;
        i++;
        da_record(&work, nanos(mach_absolute_time() - now));
        if (i >= nextReport) {
            if (!record("sample", reader, start, i, goal, &v, &s, seed))
                return 8;
            nextReport = i + DA_RATE * 60 / N;
        }
    }
    if (!reader)
        atomic_store(&r.p->finished, 1);
    if (reader && i == goal) {
        if (v.reader.position != goal * N || da_input_count(v.adapter) != goal * N || biasQ32 != 0 ||
            !da_render(&v, data, N, 1, 1, false))
            return 19;
        for (int j = 0; j < N; j++) {
            Frame ref = edge(goal * N + j, goal * N, seed);
            double e = fmax(fabs(data[j].l - ref.l), fabs(data[j].r - ref.r));
            if (!isfinite(e) || e > 0.0001)
                return 20;
            s.error = fmax(s.error, e);
        }
        da_adapter_destroy(v.adapter);
    }
    if (i != goal || v.skipped || v.invalid || (reader && s.count != goal * N))
        return 9;
    mach_wait_until(start + ticks(i * N + (reader ? N * LEAD + N / 2 : 0)));
    return record("complete", reader, start, i, goal, &v, &s, seed) ? 0 : 10;
}
int main(int argc, char **argv) {
    if (argc != 3)
        return 11;
    double seconds = strtod(argv[1], NULL) * 3600;
    if (!isfinite(seconds) || seconds < 0.1 || seconds > 86400)
        return 12;
    uint64_t goal = (uint64_t)ceil(seconds * DA_RATE / (N * 1024)) * 1024;
    uint32_t seed = (uint32_t)strtoul(argv[2], NULL, 10);
    if (mach_timebase_info(&tb))
        return 13;
    signal(SIGINT, stop);
    signal(SIGTERM, stop);
    signal(SIGPIPE, SIG_IGN);
    alarm((unsigned)ceil(seconds) + 180);
    Production *p = mmap(NULL, sizeof *p, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
    Feedback *f = mmap(NULL, sizeof *f, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
    int pair[2];
    if (p == MAP_FAILED || f == MAP_FAILED || socketpair(AF_UNIX, SOCK_STREAM, 0, pair))
        return 14;
    da_init(p, f, 1, 1);
    Ring r;
    if (!da_bind(&r, p, sizeof *p, f, sizeof *f, 1, 1))
        return 15;
    da_mute(p, false);
    pid_t pid = fork();
    if (pid < 0)
        return 16;
    if (!pid) {
        close(pair[0]);
        alarm((unsigned)ceil(seconds) + 180);
        int rc = run(true, pair[1], r, goal, seed);
        if (rc)
            atomic_store(&f->invalid, 1);
        _exit(rc);
    }
    close(pair[1]);
    int rc = run(false, pair[0], r, goal, seed);
    if (rc)
        da_revoke(p);
    int status = 0;
    if (waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status)) {
        fprintf(stderr, "consumer status=%d\n", status);
        if (!rc)
            rc = 17;
    }
    if (atomic_load(&p->written) != goal * N || atomic_load(&f->read) != goal * N)
        rc = rc ? rc : 18;
    da_revoke(p);
    munmap(p, sizeof *p);
    munmap(f, sizeof *f);
    close(pair[0]);
    if (rc)
        fprintf(stderr, "soak stopped rc=%d seed=%u\n", rc, seed);
    return rc;
}
