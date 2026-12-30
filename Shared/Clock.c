#include "Clock.h"
// One serialized writer. Readers never wait for an in-progress re-anchor.
void da_anchor(DeviceClock *c, uint64_t tick, uint32_t numer, uint32_t denom) {
    atomic_fetch_add(&c->stamp, 1);
    atomic_store(&c->origin, tick);
    atomic_store(&c->numer, numer);
    atomic_store(&c->denom, denom);
    atomic_fetch_add(&c->stamp, 1);
}
bool da_timestamp(DeviceClock *c, uint64_t now, double *sample, uint64_t *host, uint64_t *seed) {
    if (!c || !sample || !host || !seed)
        return false;
    for (unsigned attempt = 0; attempt < 3; attempt++) {
        uint64_t stamp = atomic_load(&c->stamp);
        if (stamp & 1)
            continue;
        uint64_t origin = atomic_load(&c->origin);
        uint64_t numer = atomic_load(&c->numer), denom = atomic_load(&c->denom);
        if (atomic_load(&c->stamp) != stamp)
            continue;
        if (!numer || !denom || now < origin)
            return false;
        __uint128_t periods = (__uint128_t)(now - origin) * numer * DA_RATE /
                              ((__uint128_t)1000000000 * denom * DA_PERIOD);
        __uint128_t frames = periods * DA_PERIOD;
        *sample = (double)frames;
        *host = origin + (uint64_t)(frames * denom * 1000000000 / (numer * DA_RATE));
        *seed = stamp / 2;
        return true;
    }
    return false;
}
