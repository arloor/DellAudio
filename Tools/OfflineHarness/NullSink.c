#include "NullSink.h"
#include <math.h>
// Exact, reversible 2x16-bit ordinal within an eight-hour run.
static Frame sample(uint64_t index, uint32_t seed) {
    uint32_t x = (uint32_t)index * 2654435761u + seed;
    return (Frame){((int)(x & 65535) - 32768) * 0x1p-16f, ((int)(x >> 16) - 32768) * 0x1p-16f};
}
void da_pattern(Frame *dst, uint32_t n, uint64_t start, uint32_t seed) {
    for (unsigned i = 0; i < n; i++)
        dst[i] = sample(start + i, seed);
}
void da_check(NullSink *sink, const Frame *src, uint32_t n, uint32_t seed) {
    for (unsigned i = 0; i < n; i++) {
        Frame s = src[i], ref = sample(sink->count++, seed);
        sink->mismatch += s.l != ref.l || s.r != ref.r;
        sink->nonfinite += !isfinite(s.l) || !isfinite(s.r);
        sink->peak = fmax(sink->peak, fmax(fabs(s.l), fabs(s.r)));
        sink->error = fmax(sink->error, fmax(fabs(s.l - ref.l), fabs(s.r - ref.r)));
    }
}
