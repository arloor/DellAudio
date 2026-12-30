#ifndef DA_CLOCK_H
#define DA_CLOCK_H
#include "Protocol.h"
enum { DA_PERIOD = 512 };
typedef struct {
    _Atomic uint64_t stamp, origin;
    _Atomic uint32_t numer, denom;
} DeviceClock;
void da_anchor(DeviceClock *, uint64_t, uint32_t, uint32_t);
bool da_timestamp(DeviceClock *, uint64_t, double *, uint64_t *, uint64_t *);
#endif
