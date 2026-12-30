#include "RealtimeStats.h"
#include <math.h>
void da_record(Timing *t, uint64_t ns) {
    t->count++;
    t->total += ns;
    if (t->max < ns)
        t->max = ns;
    t->bins[ns > 10000000 ? 10001 : (ns + 999) / 1000]++;
}
uint64_t da_percentile(const Timing *t, double q) {
    if (!t->count || q <= 0 || q > 1)
        return 0;
    uint64_t rank = (uint64_t)ceil(t->count * q);
    for (int i = 0; i < 10001; i++) {
        if (t->bins[i] >= rank)
            return (uint64_t)i * 1000;
        rank -= t->bins[i];
    }
    return t->max;
}
