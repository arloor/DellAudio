#ifndef DA_LIVE_H
#define DA_LIVE_H
#include "../Live/Wire.h"
void da_bridge_start(void);
void da_bridge_change(void);
uint64_t da_next_epoch(void);
bool da_stage(Mapping *m);
void da_retire(void);
bool da_retired(void);
#endif
