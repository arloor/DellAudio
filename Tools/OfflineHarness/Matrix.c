#include "../../Engine/Engine.h"
#include "NullSink.h"
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static Production pages;
static Feedback feedback;
static double jitter(uint32_t *seed, double bound) {
    *seed = *seed * 1664525u + 1013904223u;
    return bound * ((double)*seed / 2147483648. - 1.);
}
typedef struct {
    uint64_t bins[DA_CAPACITY + 1], count;
} Histogram;
static unsigned percentile(Histogram *h, double q) {
    uint64_t n = (uint64_t)ceil(h->count * q);
    for (unsigned i = 0; i <= DA_CAPACITY; i++) {
        if (h->bins[i] >= n)
            return i;
        n -= h->bins[i];
    }
    return DA_CAPACITY;
}
static void add(Histogram *h, unsigned value) {
    h->bins[value]++;
    h->count++;
}

static int scenario(unsigned p, unsigned c, int ppm, unsigned seconds, uint32_t seed, bool quick) {
    const double inputHz = DA_RATE * (1 + ppm * 1e-6), dt = (double)c / DA_RATE;
    const double bound = (p >= 128 && c >= 128) ? 0.001 : 0.0005;
    // One producer block of steady headroom at the 512/512 calibration point.
    const double target = c + fmax(p * 0.5, 160) + (p >= 512 ? 0 : 2 * DA_RATE * bound);
    const double delay = target / DA_RATE;
    uint32_t random = seed;
    Ring writer;
    Renderer v = {.prefill = c, .adapter = da_adapter_create()};
    da_init(&pages, &feedback, 1, 1);
    if (!v.adapter || !da_bind(&writer, &pages, sizeof pages, &feedback, sizeof feedback, 1, 1))
        return 1;
    v.reader = writer;
    da_mute(&pages, false);
    Drift drift = {0};
    Frame block[DA_MAX_BLOCK], out[DA_MAX_BLOCK];
    da_pattern(block, p, 0, seed);
    Histogram all = {0}, first = {0}, last = {0};
    unsigned minimum = DA_CAPACITY, maximum = 0;
    double minRate = 500, maxRate = -500, rateSum = 0, rateSq = 0, energy = 0;
    double baseline = 0, peakDrift = 0;
    uint64_t produced = 0, delivered = 0, expected = (uint64_t)seconds * DA_RATE;
    double nextWrite = 0;
    clock_t begin = clock();
    uint64_t warm = (quick ? 5 : 60) * DA_RATE, window = (quick ? 10 : 300) * DA_RATE;
    int failure = 0;
    while (delivered < expected) {
        double inputTime = 0, outputTime = delay + (double)delivered / DA_RATE;
        double wake = outputTime + jitter(&random, bound);
        while (nextWrite <= wake) {
            inputTime = produced / inputHz;
            if (da_push(&writer, block, p, produced, (uint64_t)llround(inputTime * 1e9)) != DA_OK) {
                failure = 1;
                break;
            }
            produced += p;
            nextWrite = produced / inputHz + jitter(&random, bound);
        }
        uint32_t q;
        if (failure || da_depth(&v.reader, &q) != DA_OK || produced < p) {
            failure = 2;
            break;
        }
        inputTime = (produced - p) / inputHz;
        double effective = q + (outputTime - inputTime) * DA_RATE - p;
        double ratio =
            da_drift(&drift, produced - p, inputTime, delivered, outputTime, effective, target, dt);
        if (drift.discontinuity || !da_render(&v, out, c, ratio, 1, false)) {
            failure = 3;
            break;
        }
        for (unsigned i = 0; i < c; i++) {
            energy += (double)out[i].l * out[i].l + (double)out[i].r * out[i].r;
        }
        if (delivered >= warm) {
            if (!all.count)
                baseline = effective;
            peakDrift = fmax(peakDrift, fabs(effective - baseline));
            add(&all, q);
            if (delivered < warm + window)
                add(&first, q);
            if (delivered >= expected - window)
                add(&last, q);
            minimum = q < minimum ? q : minimum;
            maximum = q > maximum ? q : maximum;
            double actual = (da_actual_rate(v.adapter) - 1) * 1e6;
            minRate = fmin(actual, minRate);
            maxRate = fmax(actual, maxRate);
            rateSum += actual;
            rateSq += actual * actual;
        }
        delivered += c;
    }
    double cpu = (double)(clock() - begin) / CLOCKS_PER_SEC;
    unsigned start = percentile(&first, .5), end = percentile(&last, .5);
    double mean = all.count ? rateSum / all.count : 0,
           sd = all.count ? sqrt(fmax(0, rateSq / all.count - mean * mean)) : 0;
    if (!all.count || abs((int)end - (int)start) > (int)(quick ? (p > c ? p : c) : c) ||
        !isfinite(energy) || energy <= 0 || v.skipped || v.underflows || v.invalid || v.waits ||
        atomic_load(&pages.overflow) || v.reader.position != da_input_count(v.adapter) ||
        (!quick && (fabs(mean - ppm) > 1 || peakDrift > c)))
        failure = failure ? failure : 4;
    printf("{\"seed\":%u,\"in\":%u,\"out\":%u,\"ppm\":%d,\"jitter_ms\":%.1f,"
           "\"seconds\":%u,\"rendered\":%llu,\"consumed\":%llu,\"q_min\":%u,\"q_p05\":%u,"
           "\"q_p50\":%u,\"q_p95\":%u,\"q_max\":%u,\"first\":%u,\"last\":%u,"
           "\"ppm_min\":%.4f,\"ppm_mean\":%.4f,\"ppm_max\":%.4f,\"ppm_sd\":%.4f,"
           "\"underflow\":%llu,\"overflow\":%u,\"skipped\":%llu,\"invalid\":%llu,"
           "\"effective_peak_delta\":%.4f,\"cpu_s\":%.5f,\"cpu_percent\":%.6f,\"failure\":%d}\n",
           seed, p, c, ppm, bound * 1000, seconds, delivered, v.reader.position, minimum,
           percentile(&all, .05), percentile(&all, .5), percentile(&all, .95), maximum, start, end,
           minRate, mean, maxRate, sd, v.underflows, atomic_load(&pages.overflow), v.skipped, v.invalid,
           peakDrift, cpu, 100 * cpu / seconds, failure);
    fflush(stdout);
    da_adapter_destroy(v.adapter);
    return failure;
}
int main(int argc, char **argv) {
    if (argc != 3)
        return 2;
    uint32_t seed = (uint32_t)strtoul(argv[1], NULL, 10);
    bool quick = atoi(argv[2]) == 0;
    unsigned sizes[] = {64, 128, 256, 512, 1024};
    int rates[] = {0, 50, -50, 100, -100, 200, -200};
    for (unsigned i = 0; i < sizeof sizes / sizeof sizes[0]; i++)
        for (unsigned k = 0; k < sizeof sizes / sizeof sizes[0]; k++)
            for (unsigned j = 0; j < sizeof rates / sizeof rates[0]; j++)
                if (scenario(sizes[i], sizes[k], rates[j], quick ? 30 : 3600, seed, quick))
                    return 1;
    if (!quick) {
        // Widest asymmetric pairs at each jitter bound, deepest queue, shortest
        // deadline, and the 512 baseline. Exercise both directions for a day.
        unsigned stress[][2] = {{1024, 64}, {64, 1024}, {1024, 128}, {128, 1024},
                                {512, 512}, {128, 128}, {64, 64},    {1024, 1024}};
        for (unsigned i = 0; i < sizeof stress / sizeof stress[0]; i++)
            for (int sign = -1; sign <= 1; sign += 2)
                if (scenario(stress[i][0], stress[i][1], 200 * sign, 86400, seed, false))
                    return 1;
    }
    return 0;
}
