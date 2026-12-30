// Independent producer and consumer schedules through the production callback.
// Host time denotes nominal presentation, never the jittered wake time.
#include "../../Live/Output.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
static uint32_t randomState;
static uint64_t callbackTime;
static bool offsets;
// Supply deterministic arrival time only in this isolated binary.
uint64_t mach_absolute_time(void) {
    return callbackTime;
}
static double jitter(double bound) {
    randomState = randomState * 1664525u + 1013904223u;
    return bound * ((double)randomState / 2147483648. - 1.);
}
static LivePage page;
static LiveReply reply;
static uint64_t total;
static double worst;
static unsigned minQ = DA_CAPACITY, maxQ;
static int check(unsigned p, unsigned c, int ppm, unsigned phase, int duration) {
    randomState = 2725;
    const double hz = DA_RATE * (1 + ppm * .000001), bound = p >= 128 && c >= 128 ? .001 : .0005;
    Ring w;
    da_init(&page.production, &reply.feedback, 1, 1);
    assert(da_bind(&w, &page.production, sizeof(Production), &reply.feedback, sizeof(Feedback), 1, 1));
    da_mute(w.p, false);
    atomic_store(&page.scalar, .1f);
    Output o = {.render = {.reader = w, .adapter = da_adapter_create(), .prefill = 1024},
                .page = &page,
                .secondsPerTick = 1e-9,
                .allowed = true};
    assert(o.render.adapter);
    Frame data[DA_MAX_BLOCK], out[DA_MAX_BLOCK];
    for (unsigned i = 0; i < p; i++)
        data[i] = (Frame){.25f, -.5f};
    AudioBufferList list = {1, {{2, c * sizeof(Frame), out}}};
    uint64_t got = 0, n = 0;
    double next = 0, estimate = 0;
    int error = 0;
    for (uint64_t r = 0; r < (uint64_t)duration * DA_RATE; r += c) {
        double t = (r + phase * p / 4.) / DA_RATE;
        double wake = t + jitter(bound);
        callbackTime = 3000000000ull + llround(wake * 1e9);
        // Alternate the relative presentation lead. Arrival still jitters.
        double inLead = offsets && (phase & 1) ? .014 : 0;
        double outLead = offsets && !(phase & 1) ? .021 : 0;
        while (next <= wake) {
            atomic_store(&page.writeLead, llround((w.position / hz + inLead - next) * 1e9));
            if (da_push(&w, data, p, w.position,
                        3000000000ull + llround((w.position / hz + inLead) * 1e9)) != DA_OK) {
                error = 1;
                break;
            }
            next = w.position / hz + jitter(bound);
        }
        if (error)
            break;
        AudioTimeStamp ts = {.mSampleTime = r,
                             .mHostTime = 3000000000ull + llround((t + outLead) * 1e9),
                             .mFlags = kAudioTimeStampHostTimeValid | kAudioTimeStampSampleTimeValid};
        AudioUnitRenderActionFlags flags = 0;
        if (live_render(&o, &flags, &ts, 0, c, &list) || atomic_load(&o.bad) ||
            atomic_load(&o.clockResets) || atomic_load(&o.underruns)) {
            error = 2;
            break;
        }
        if (flags & kAudioUnitRenderAction_OutputIsSilence) {
            if (got || r > DA_CAPACITY) {
                error = 3;
                break;
            }
            continue;
        }
        got += c;
        if (got > DA_RATE * 20) {
            if (fabs(out[c - 1].l - .025) > 1e-6 || fabs(out[c - 1].r + .05) > 1e-6) {
                error = 4;
                break;
            }
            estimate += atomic_load(&o.ppm);
            unsigned depth = atomic_load(&o.depth);
            if (depth < minQ)
                minQ = depth;
            if (depth > maxQ)
                maxQ = depth;
            n++;
        }
    }
    double delta = n ? fabs(estimate / n - ppm) : 0;
    if (delta > worst)
        worst = delta;
    if (!error && (delta > 2 || !n || o.render.invalid || o.render.skipped))
        error = 5;
    if (error)
        fprintf(stderr,
                "FAIL src=%u dst=%u phase=%u drift=%d frames=%llu q=%u under=%llu resets=%llu err=%.5f "
                "fault=%d\n",
                p, c, phase, ppm, got, atomic_load(&o.depth), atomic_load(&o.underruns),
                atomic_load(&o.clockResets), delta, error);
    da_adapter_destroy(o.render.adapter);
    total += got;
    return !!error;
}
int main(int argc, char **argv) {
    offsets = argc == 2 && !strcmp(argv[1], "offsets");
    int cases = 0, failed = 0;
    // The observed system mix uses 192 frames even though the monitor has 512.
    // Exercise both relative presentation leads and all three 64-frame residues.
    if (argc == 2 && !strcmp(argv[1], "display")) {
        for (int kinds = 0; kinds < 2; ++kinds) {
            offsets = kinds;
            for (int ppm = -200; ppm <= 200; ppm += 50)
                for (unsigned phase = 0; phase < 4; ++phase) {
                    failed += check(192, 512, ppm, phase, 180);
                    cases++;
                }
        }
        printf("Display matrix seed=2725 p=192 c=512 duration=180 cases=%d failed=%d frames=%llu "
               "q=%u..%u max_ppm_error=%.6f\n", cases, failed, total, minQ, maxQ, worst);
        return failed ? 1 : 0;
    }
    unsigned sizes[] = {512, 64, 128, 256, 1024, 2048};
    for (unsigned i = 0; i < 6; ++i)
        for (unsigned j = 0; j < 6; ++j)
            for (int ppm = -200; ppm <= 200; ppm += 200)
                for (unsigned phase = 0; phase < 4; phase++) {
                    failed += check(sizes[i], sizes[j], ppm, phase, 60);
                    cases++;
                }
    printf(
        "Live matrix seed=2725 offsets=%d cases=%d failed=%d frames=%llu q=%u..%u max_ppm_error=%.6f\n",
        offsets, cases, failed, total, minQ, maxQ, worst);
    return failed ? 1 : 0;
}
