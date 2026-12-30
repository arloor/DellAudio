#include "Protocol.h"
#include <math.h>
#include <string.h>

void da_init(Production *p, Feedback *f, uint64_t gen, uint64_t epoch) {
    memset(p, 0, sizeof *p);
    memset(f, 0, sizeof *f);
    p->header = (Header){DA_MAGIC, DA_VERSION, sizeof *p,   sizeof *f,   gen,
                         epoch,    DA_RATE,    DA_CHANNELS, DA_CAPACITY, 0};
    atomic_init(&p->written, 0);
    atomic_init(&p->discardThrough, 0);
    atomic_init(&p->finished, 0);
    atomic_init(&p->muted, 1);
    atomic_init(&p->overflow, 0);
    atomic_init(&p->muteSerial, 0);
    atomic_init(&f->read, 0);
    atomic_init(&f->invalid, 0);
    atomic_init(&p->active, 1);
}
static bool valid(const Ring *r) {
    const Header *h = &r->p->header;
    return h->magic == DA_MAGIC && h->version == DA_VERSION && h->layoutBytes == sizeof(Production) &&
           h->feedbackBytes == sizeof(Feedback) && h->sessionGeneration == r->generation &&
           h->streamEpoch == r->epoch && h->rate == DA_RATE && h->channels == 2 &&
           h->capacity == DA_CAPACITY;
}
bool da_open(const Ring *r) {
    return r && r->p && r->f && valid(r) && atomic_load(&r->p->active) == 1 &&
           !atomic_load(&r->f->invalid) && !atomic_load(&r->p->overflow) &&
           atomic_load(&r->p->muted) <= 1 && atomic_load(&r->p->finished) <= 1;
}
bool da_bind(Ring *r, Production *p, size_t np, Feedback *f, size_t nf, uint64_t gen, uint64_t epoch) {
    if (!r)
        return false;
    *r = (Ring){0};
    if (!p || !f || !gen || !epoch || np != sizeof *p || nf != sizeof *f ||
        (uintptr_t)p % _Alignof(Production) || (uintptr_t)f % _Alignof(Feedback))
        return false;
    Ring view = {.p = p, .f = f, .generation = gen, .epoch = epoch};
    if (!da_open(&view) || atomic_load(&p->written) || atomic_load(&f->read) ||
        atomic_load(&p->finished) || atomic_load(&p->discardThrough))
        return false;
    *r = view;
    return true;
}
void da_revoke(Production *p) {
    atomic_store(&p->active, 0);
}
void da_mute(Production *p, bool quiet) {
    // The cutoff survives even a mute/unmute pair between render callbacks.
    if ((bool)atomic_load(&p->muted) == quiet)
        return;
    if (quiet) {
        atomic_store(&p->muted, 1);
        atomic_fetch_add(&p->muteSerial, 1);
    }
    atomic_store(&p->discardThrough, atomic_load(&p->written));
    if (!quiet)
        atomic_store(&p->muted, 0);
}
RingResult da_push(Ring *r, const Frame *src, uint32_t n, double sample, uint64_t host) {
    if (!src || !n || n > DA_MAX_BLOCK || !isfinite(sample))
        return DA_INVALID;
    if (!da_open(r) || atomic_load(&r->p->finished))
        return DA_CLOSED;
    Production *p = r->p;
    uint32_t serial = atomic_load(&p->muteSerial);
    if (atomic_load(&p->muted))
        return DA_QUIET;
    uint64_t w = r->position, rd = atomic_load_explicit(&r->f->read, memory_order_acquire);
    if (w != atomic_load(&p->written) || rd < r->seen || rd > w || w - rd > DA_CAPACITY ||
        w > UINT64_MAX - n) {
        da_revoke(p);
        return DA_INVALID;
    }
    r->seen = rd;
    if (n > DA_CAPACITY - (w - rd)) {
        atomic_store(&p->overflow, 1); // request a fresh session, never advance the reader
        return DA_FULL;
    }
    uint32_t i = w % DA_CAPACITY, first = n < DA_CAPACITY - i ? n : DA_CAPACITY - i;
    p->blocks[i] = (Block){w, sample, host, n, serial};
    memcpy(p->pcm + i, src, first * sizeof(Frame));
    if (n > first)
        memcpy(p->pcm, src + first, (n - first) * sizeof(Frame));
    if (!da_open(r) || atomic_load(&p->finished))
        return DA_CLOSED;
    if (atomic_load(&p->muted) || atomic_load(&p->muteSerial) != serial)
        return DA_QUIET;
    r->position = w + n;
    atomic_store_explicit(&p->written, w + n, memory_order_release);
    return DA_OK;
}
static RingResult invalid(Ring *r) {
    atomic_store(&r->f->invalid, 1);
    return DA_INVALID;
}
RingResult da_depth(Ring *r, uint32_t *out) {
    if (!out)
        return DA_INVALID;
    *out = 0;
    if (!da_open(r))
        return DA_CLOSED;
    uint64_t w = atomic_load_explicit(&r->p->written, memory_order_acquire), rd = r->position;
    if (atomic_load(&r->p->discardThrough) > atomic_load(&r->p->written) ||
        rd != atomic_load(&r->f->read) || w < r->seen || w < rd || w - rd > DA_CAPACITY)
        return invalid(r);
    r->seen = w;
    *out = (uint32_t)(w - rd);
    return DA_OK;
}
static RingResult consume(Ring *r, Frame *dst, uint32_t n) {
    uint32_t ready;
    RingResult status = da_depth(r, &ready);
    if (status != DA_OK)
        return status;
    if (n > ready)
        return DA_EMPTY;
    uint64_t rd = r->position;
    uint32_t left = n;
    bool stale = false;
    while (left) { // bounded by n, including one-frame blocks
        if (!r->remaining) {
            Block b = r->p->blocks[rd % DA_CAPACITY];
            if (b.sequence != rd || !isfinite(b.sampleTime) || !b.frameCount ||
                b.frameCount > DA_MAX_BLOCK || b.frameCount > r->seen - rd)
                return invalid(r);
            r->stamp = b;
            r->remaining = b.frameCount;
        }
        if (dst && r->stamp.muteSerial != atomic_load(&r->p->muteSerial))
            stale = true;
        uint32_t use = left < r->remaining ? left : r->remaining;
        r->remaining -= use;
        left -= use;
        rd += use;
    }
    if (dst) {
        uint32_t i = r->position % DA_CAPACITY, first = n < DA_CAPACITY - i ? n : DA_CAPACITY - i;
        memcpy(dst, r->p->pcm + i, first * sizeof(Frame));
        if (n > first)
            memcpy(dst + first, r->p->pcm, (n - first) * sizeof(Frame));
    }
    r->position = rd;
    atomic_store_explicit(&r->f->read, rd, memory_order_release);
    if (stale || !da_open(r) ||
        (dst && (atomic_load(&r->p->muted) || atomic_load(&r->p->discardThrough) > rd - n))) {
        if (dst)
            memset(dst, 0, n * sizeof(Frame));
        return DA_CLOSED;
    }
    return DA_OK;
}
RingResult da_pull(Ring *r, Frame *dst, uint32_t n) {
    if (!dst || !n || n > DA_CAPACITY)
        return DA_INVALID;
    return consume(r, dst, n);
}
RingResult da_skip(Ring *r, uint32_t n) {
    return n <= DA_CAPACITY ? consume(r, NULL, n) : DA_INVALID;
}
