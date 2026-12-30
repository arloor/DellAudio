#ifndef DA_LINK_H
#define DA_LINK_H
#include "../Shared/Protocol.h"

// Control calls are serialized. A detached mapping is safe to release only
// after da_link_idle(), and after the independent consumer has left its view.
bool da_attach(Ring *writer, uint64_t epoch, bool confirmed, bool quiet);
Ring *da_detach(bool drain);
bool da_link_idle(void);
void da_link_quiet(bool);
void da_mix(const Frame *, uint32_t, double, uint64_t, uint64_t epoch);
uint64_t da_dropped(void);
#endif
