#include "Engine.h"
#include <math.h>
#include <string.h>

static void silence(Renderer *v) {
    v->gain = (Gain){0};
    v->ready = false;
    if (v->adapter)
        v->needsReset = true;
}
bool da_rearm(Renderer *v) {
    if (v->needsReset && v->adapter && !da_adapter_reset(v->adapter))
        return false;
    v->needsReset = false;
    return da_open(&v->reader);
}
bool da_render(Renderer *v, Frame *out, uint32_t n, double ratio, float level, bool mute) {
    if (!v || !out || !n || n > DA_MAX_BLOCK)
        return false;
    memset(out, 0, n * sizeof *out);
    Ring *r = &v->reader;
    uint32_t depth;
    if (!da_open(r) || v->ended) {
        silence(v);
        return false;
    }
    Production *p = r->p;
    uint32_t serial = atomic_load(&p->muteSerial);
    bool quiet = mute || !isfinite(level) || level <= 0 || level > 1 || atomic_load(&p->muted);
    uint64_t cutoff = atomic_load(&p->discardThrough);
    // Read the end marker before the cursor so the final payload is visible.
    bool tail = atomic_load(&p->finished);
    if (da_depth(r, &depth) != DA_OK) {
        silence(v);
        return false;
    }
    if (quiet || cutoff > r->position || serial != v->muteSerial) {
        uint64_t drop = quiet ? depth : (cutoff > r->position ? cutoff - r->position : 0);
        if (drop > depth || da_skip(r, (uint32_t)drop) != DA_OK) {
            v->invalid++;
            silence(v);
            return false;
        }
        v->skipped += drop;
        v->muted += n;
        v->muteSerial = serial;
        silence(v);
        return false;
    }
    if (v->needsReset)
        return false;
    uint32_t required = n + (v->adapter ? 4 : 0);
    if (!tail && !v->ready && depth < v->prefill) {
        v->waits++;
        return false;
    }
    if (!tail && depth < required) {
        if (v->ready) {
            v->underflows++;
            silence(v);
        } else
            v->waits++;
        return false;
    }
    if (tail && !depth && !v->adapter) {
        v->ended = true;
        return false;
    }
    v->ready = true;
    bool ok;
    if (v->adapter) {
        ok = da_convert(v->adapter, r, out, n, ratio, tail);
        if (tail && !depth) {
            v->padded += n;
            if (v->padded >= (uint64_t)ceil(2 * DA_RATE * da_latency(v->adapter)) + 1)
                v->ended = true;
        }
    } else {
        uint32_t count = depth < n ? depth : n;
        ok = ratio == 1 && da_pull(r, out, count) == DA_OK;
        v->padded += n - count;
        if (tail && depth <= n)
            v->ended = true;
    }
    if (!ok || !da_open(r) || atomic_load(&p->muted) || serial != atomic_load(&p->muteSerial)) {
        memset(out, 0, n * sizeof *out);
        v->invalid++;
        silence(v);
        return false;
    }
    da_gain_set(&v->gain, level, false);
    da_gain_apply(&v->gain, out, n);
    v->rendered += n;
    return true;
}
