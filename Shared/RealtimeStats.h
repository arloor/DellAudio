#ifndef DA_STATS_H
#define DA_STATS_H
#include <stdint.h>
// 1 us buckets up to 10 ms, saturation bucket and exact maximum.
typedef struct {
    uint64_t count, total, max, bins[10002];
} Timing;
void da_record(Timing *, uint64_t ns);
uint64_t da_percentile(const Timing *, double quantile);
#endif
