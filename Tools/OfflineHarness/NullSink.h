#ifndef DA_SINK_H
#define DA_SINK_H
#include "../../Shared/Protocol.h"
typedef struct {
    uint64_t count, mismatch, nonfinite;
    double peak, error;
} NullSink;
void da_pattern(Frame *, uint32_t, uint64_t start, uint32_t seed);
void da_check(NullSink *, const Frame *, uint32_t, uint32_t seed);
#endif
