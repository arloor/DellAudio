#include "DriverLink.h"
#ifdef DA_LIVE
#include "Live.h"
#endif
static _Atomic(Ring *) current;
static _Atomic uint32_t callbacks;
static _Atomic uint64_t dropped;
static uint64_t lastGeneration;
static Ring *draining; // accessed only by serialized control callers
bool da_attach(Ring *writer, uint64_t epoch, bool confirmed, bool quiet) {
    if (!confirmed || !da_open(writer) || atomic_load(&current) || !da_link_idle() ||
        writer->epoch != epoch || writer->generation <= lastGeneration || writer->position ||
        atomic_load(&writer->p->written) || atomic_load(&writer->p->finished))
        return false;
    da_mute(writer->p, quiet);
    lastGeneration = writer->generation;
    atomic_store(&current, writer);
    return true;
}
Ring *da_detach(bool drain) {
    Ring *old = atomic_exchange(&current, NULL);
    if (drain && old) {
        draining = old;
        // If a write is still in flight the control queue must check again
        // before retiring the mapping or connecting a new stream.
        da_link_idle();
    } else if (!drain) {
        if (!old)
            old = draining;
        draining = NULL;
        if (old)
            da_revoke(old->p);
    }
    return old;
}
bool da_link_idle(void) {
    if (atomic_load(&callbacks))
        return false;
    if (draining) {
        atomic_store(&draining->p->finished, 1);
        draining = NULL;
    }
    return true;
}
void da_link_quiet(bool quiet) {
    Ring *r = atomic_load(&current);
    if (r && (bool)atomic_load(&r->p->muted) != quiet)
        da_mute(r->p, quiet);
}
void da_mix(const Frame *in, uint32_t n, double sample, uint64_t host, uint64_t epoch) {
    // No blocking, allocation or retry if a host calls WriteMix concurrently.
    uint32_t other = atomic_fetch_add(&callbacks, 1);
    Ring *r = atomic_load(&current);
#ifdef DA_LIVE
    // A staged live mapping is pinned until this callback releases its slot.
    if (!other && r && epoch && r->epoch == epoch && host && host < INT64_MAX)
        atomic_store(&((LivePage *)r->p)->writeLead, (int64_t)host - (int64_t)mach_absolute_time());
#endif
    if (other || !r || !epoch || r->epoch != epoch || da_push(r, in, n, sample, host) != DA_OK)
        atomic_fetch_add(&dropped, n);
    atomic_fetch_sub(&callbacks, 1);
}
uint64_t da_dropped(void) {
    return atomic_load(&dropped);
}
