// Offline only. Two DC levels distinguish old samples from a new source after
// in-session starvation. No HAL, AudioUnit, XPC connection or system output.
#include "../../Live/Output.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

enum { P = 192, C = 512 };
static uint64_t now;
uint64_t mach_absolute_time(void) { return now; }
static uint64_t stamp(unsigned frame) {
    return 3000000000ull + llround(frame * 1e9 / DA_RATE);
}
static LivePage page;
static LiveReply reply;
static unsigned residual, faults, resets, maxRecovery;
static void exercise(unsigned gapMs, unsigned phase) {
    Ring w;
    da_init(&page.production, &reply.feedback, 1, 1);
    assert(da_bind(&w, &page.production, sizeof(Production), &reply.feedback, sizeof(Feedback), 1, 1));
    da_mute(w.p, false);
    atomic_store(&page.scalar, .1f);
    atomic_store(&page.writeLead, 0);
    Output o = {.render = {.reader = w, .adapter = da_adapter_create(), .prefill = 1024},
                .page = &page, .secondsPerTick = 1e-9, .allowed = true};
    assert(o.render.adapter);
    Frame data[P], out[C];
    AudioBufferList list = {1, {{2, C * sizeof(Frame), out}}};
    unsigned pause = DA_RATE + phase, resume = pause + gapMs * 48;
    unsigned next = 0, start = 0;
    bool positive = false, negative = false;
    for (unsigned r = 0; r < resume + DA_RATE; r += C) {
        now = stamp(r);
        while (next <= r) {
            if (next < pause || next >= resume) {
                float x = next < pause ? .5f : -.5f;
                for (unsigned j = 0; j < P; ++j)
                    data[j] = (Frame){x, x};
                assert(da_push(&w, data, P, next, stamp(next)) == DA_OK);
            }
            next += P;
        }
        AudioTimeStamp ts = {.mSampleTime = r, .mHostTime = now,
                             .mFlags = kAudioTimeStampHostTimeValid | kAudioTimeStampSampleTimeValid};
        AudioUnitRenderActionFlags flags = 0;
        assert(!live_render(&o, &flags, &ts, 0, C, &list));
        assert(!atomic_load(&o.bad));
        for (unsigned i = 0; i < C; ++i) {
            assert(isfinite(out[i].l) && out[i].l == out[i].r);
            if (r < pause && out[i].l > .04f)
                positive = true;
            if (r >= resume && out[i].l > .01f)
                ++residual;
            if (r >= resume && out[i].l < -.04f) {
                if (!negative)
                    start = r + i - resume;
                negative = true;
            }
        }
    }
    assert(positive && negative && start < DA_RATE / 10);
    assert(!o.render.invalid && !atomic_load(&o.clipped) && !atomic_load(&page.production.overflow));
    assert(atomic_load(&o.underruns) == 1 && atomic_load(&o.lastGapCallback));
    assert(atomic_load(&o.gapDiscarded) == o.render.skipped && o.render.skipped < C + 4);
    faults += (unsigned)atomic_load(&o.underruns);
    resets += (unsigned)atomic_load(&o.clockResets);
    if (start > maxRecovery)
        maxRecovery = start;
    da_adapter_destroy(o.render.adapter);
}
int main(void) {
    unsigned gaps[] = {40, 187, 290, 366};
    for (unsigned i = 0; i < 4; ++i) {
        residual = faults = resets = maxRecovery = 0;
        for (unsigned p = 0; p < 8; ++p)
            exercise(gaps[i], p * P);
        printf("injected starvations=8 gap_ms=%u underflows=%u clockResets=%u oldFrames=%u "
               "maxRecoveryFrames=%u\n", gaps[i], faults, resets, residual, maxRecovery);
        if (residual || faults != 8 || resets || maxRecovery > 2 * C)
            return 1;
    }
    return 0;
}
