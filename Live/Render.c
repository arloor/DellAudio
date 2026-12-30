#include "Output.h"
#include <math.h>

static void clear(AudioBufferList *b, AudioUnitRenderActionFlags *flags) {
    if (flags)
        *flags |= kAudioUnitRenderAction_OutputIsSilence;
    if (!b || b->mNumberBuffers > 2)
        return;
    for (unsigned i = 0; i < b->mNumberBuffers; i++) {
        AudioBuffer *s = b->mBuffers + i;
        // The origin is AUHAL. Never turn an invalid byte count into a
        // multi-megabyte write from the realtime thread.
        if (s->mData && s->mDataByteSize <= DA_MAX_BLOCK * sizeof(Frame))
            memset(s->mData, 0, s->mDataByteSize);
    }
}
static float limit(Output *o, float x) {
    if (!isfinite(x))
        return 0;
    if (fabsf(x) > 1) {
        atomic_fetch_add(&o->clipped, 1);
        return copysignf(1, x);
    }
    return x;
}
OSStatus live_render(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                     UInt32 n, AudioBufferList *io) {
    Output *o = ctx;
    if (!o) {
        clear(io, flags);
        return kAudio_ParamError;
    }
    unsigned already = atomic_fetch_add(&o->inside, 1);
    atomic_fetch_add(&o->calls, 1);
    if (already)
        goto error; // the DSP owns one read cursor
    if (!atomic_load(&o->allowed) || atomic_load(&o->bindingChanged) || !o->page)
        goto silent;
    if (!io || !ts || bus || !n || n > DA_MAX_BLOCK ||
        (io->mNumberBuffers != 1 && io->mNumberBuffers != 2))
        goto error;
    unsigned channels = io->mNumberBuffers == 1 ? 2 : 1;
    for (unsigned i = 0; i < io->mNumberBuffers; i++) {
        AudioBuffer *b = io->mBuffers + i;
        if (!b->mData || b->mNumberChannels != channels ||
            b->mDataByteSize != n * channels * sizeof(float))
            goto error;
    }
    Renderer *v = &o->render;
    Production *p = &o->page->production;
    uint32_t depth;
    if (da_depth(&v->reader, &depth) != DA_OK || v->ended)
        goto silent;
    atomic_store(&o->depth, depth);
    const uint32_t serial = atomic_load(&p->muteSerial);
    float level = atomic_load(&o->page->scalar);
    if (!isfinite(level) || level < 0 || level > 1)
        goto error;
    bool quiet = atomic_load(&p->muted) || level == 0;
    if (!quiet && level > o->restoreLimit && o->restoreUntil &&
        mach_absolute_time() < o->restoreUntil)
        goto error;
    if (!quiet &&
        (!(ts->mFlags & kAudioTimeStampHostTimeValid) ||
         !(ts->mFlags & kAudioTimeStampSampleTimeValid) || !ts->mHostTime || !isfinite(ts->mSampleTime)))
        goto error;
    if (!quiet && !o->firstLevel) {
        if (level > .15f && !atomic_load(&o->authorizedRestore))
            goto silent;
        o->firstLevel = true;
    }
    if (v->needsReset && !quiet) {
        // The A sinc reset is a fixed-size memset. This callback is its only owner.
        if (!da_rearm(v))
            goto silent;
        o->timed = false;
    }
    uint32_t pad = 0;
    if (!quiet && !v->ready && depth && !atomic_load(&p->finished) && v->muteSerial == serial &&
        atomic_load(&p->discardThrough) <= v->reader.position) {
        // Schedule the first sample against the clock, not against a fixed
        // number of whole blocks. The 4 ms reserve covers startup drift and
        // opposite-signed input/output wake jitter. Pad only the first slice.
        Ring *r = &v->reader;
        Block first = r->remaining ? r->stamp : p->blocks[r->position % DA_CAPACITY];
        if (!first.hostTime || !first.frameCount || first.frameCount > DA_MAX_BLOCK ||
            first.sequence > r->position || r->position - first.sequence >= first.frameCount)
            goto error;
        double age = ((double)ts->mHostTime - (double)first.hostTime) * o->secondsPerTick * DA_RATE -
                     (double)(r->position - first.sequence);
        // HAL and AUHAL may schedule different distances ahead of their
        // respective device clocks. Estimate that fixed offset only during
        // acquisition. Never feed arrival-time jitter to the running PLL.
        int64_t lead = atomic_load(&o->page->writeLead);
        o->presentationOffset = 0;
        if (lead != INT64_MIN) {
            double leadOut = (double)ts->mHostTime - (double)mach_absolute_time();
            o->presentationOffset = (leadOut - (double)lead) * o->secondsPerTick * DA_RATE;
            age -= o->presentationOffset;
        }
        // Host timestamps can carry a constant presentation offset. Bound
        // that offset by what has actually arrived in the ring.
        age = fmax((double)depth - first.frameCount, fmin((double)depth, age));
        double missing = ceil((double)n + 192 - age);
        if (missing >= n)
            goto silent;
        if (missing > 0)
            pad = (uint32_t)missing;
        v->prefill = n - pad + 4;
    }
    double ratio = 1;
    if (!quiet && !atomic_load(&p->finished) && v->ready && v->reader.stamp.frameCount) {
        Block last = v->reader.stamp;
        if (!last.hostTime)
            goto error;
        double from = last.hostTime * o->secondsPerTick, to = ts->mHostTime * o->secondsPerTick;
        double elapsed = (to - from) * DA_RATE;
        double effective =
            elapsed - (double)(v->reader.position - last.sequence) - o->presentationOffset;
        if (!o->timed) {
            o->initialTarget = o->target = effective;
            o->settleUntil = to + 5;
            o->drift = (Drift){0};
            o->timed = true;
        }
        // During acquisition, the clock estimator is still slewing to
        // measured rate. Do not integrate the few frames of startup motion
        // as a permanent queue error. Freeze the target after five seconds.
        if (to < o->settleUntil && fabs(effective - o->initialTarget) < 96)
            o->target = effective;
        ratio = da_drift(&o->drift, last.sampleTime, from, ts->mSampleTime, to, effective, o->target,
                         (double)n / DA_RATE);
        if (o->drift.discontinuity) {
            o->timed = false;
            atomic_fetch_add(&o->clockResets, 1);
            if (da_skip(&v->reader, depth) != DA_OK)
                goto error;
            v->skipped += depth;
            v->gain = (Gain){0};
            v->ready = false;
            v->needsReset = true;
            goto silent;
        }
    }
    atomic_store(&o->ppm, (float)((ratio - 1) * 1e6));
    uint64_t prior = v->underflows;
    if (pad)
        memset(o->scratch, 0, pad * sizeof(Frame));
    if (!da_render(v, o->scratch + pad, n - pad, ratio, level, quiet)) {
        if (prior != v->underflows) {
            atomic_fetch_add(&o->underruns, 1);
            atomic_store(&o->lastGapCallback, atomic_load(&o->calls));
            // The source can pause while the HAL keeps the same I/O epoch.
            // Never prefill a new segment from the incomplete pre-gap slice.
            // Use exactly the write cursor observed by da_render, so a write
            // that races recovery remains available for the next start.
            uint64_t stale = v->reader.seen - v->reader.position;
            if (stale > DA_CAPACITY)
                goto error;
            if (stale && da_skip(&v->reader, (uint32_t)stale) == DA_OK) {
                v->skipped += stale;
                atomic_fetch_add(&o->gapDiscarded, stale);
            }
            o->timed = false;
        }
        if (v->ended)
            atomic_store(&o->drained, true);
        goto silent;
    }
    if (v->ended)
        atomic_store(&o->drained, true);
    if (!atomic_load(&o->allowed) || atomic_load(&o->bindingChanged) || atomic_load(&p->muted) ||
        serial != atomic_load(&p->muteSerial) || !da_open(&v->reader))
        goto silent;
    float *l = io->mBuffers[0].mData;
    float *r = channels == 1 ? io->mBuffers[1].mData : l + 1;
    for (unsigned i = 0; i < n; i++) {
        l[i * channels] = limit(o, o->scratch[i].l);
        r[i * channels] = limit(o, o->scratch[i].r);
    }
    if (!atomic_load(&o->allowed) || atomic_load(&o->bindingChanged) || atomic_load(&p->muted) ||
        serial != atomic_load(&p->muteSerial) || !da_open(&v->reader))
        goto silent;
    if (flags)
        *flags &= ~kAudioUnitRenderAction_OutputIsSilence;
    atomic_store(&o->applied, v->gain.level);
    atomic_fetch_add(&o->validFrames, n - pad);
    atomic_fetch_sub(&o->inside, 1);
    return noErr;
error:
    atomic_store(&o->allowed, false);
    atomic_fetch_add(&o->bad, 1);
silent:
    clear(io, flags);
    atomic_store(&o->applied, 0);
    atomic_fetch_sub(&o->inside, 1);
    return noErr;
}
