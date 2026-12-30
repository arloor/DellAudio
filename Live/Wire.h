#ifndef DA_WIRE_H
#define DA_WIRE_H
#include "../Shared/Protocol.h"
#include <xpc/xpc.h>
#include <mach/mach_time.h>
#include <sys/mman.h>
#include <unistd.h>
#include <time.h>
#include <string.h>
#include <stdlib.h>

#define SERVICE_NAME "com.arloor.dellaudio.broker"
#define INSTALL_ROOT "/Library/PrivilegedHelperTools/com.arloor.dellaudio"
#define VIRTUAL_UID "com.arloor.dellaudio.output"
enum Mode { OBSERVE = 1, PREVIEW, LISTEN, CALIBRATE };
enum Kind { HELLO_DRIVER = 1, HELLO_AGENT, PREPARE, OFFER, READY, ACTIVE, REVOKE, REFRESH, PULSE };
enum { WIRE_VERSION = 2 };
typedef struct {
    Production production;
    uint64_t challenge;
    _Atomic float scalar;
    _Atomic uint32_t running;
    // Producer presentation time minus callback entry, in mach ticks.
    _Atomic int64_t writeLead;
} LivePage;
_Static_assert(offsetof(LivePage, production) == 0, "live page starts with the A protocol");
typedef struct {
    Feedback feedback;
    _Atomic uint64_t echo;
} LiveReply;
typedef struct {
    LivePage *page;
    LiveReply *reply;
    Ring ring;
} Mapping;
static inline size_t page_size(size_t bytes) {
    const size_t unit = (size_t)getpagesize();
    return (bytes + unit - 1) & ~(unit - 1);
}
static inline void unmap_pair(Mapping *m) {
    if (m->page)
        munmap(m->page, page_size(sizeof(LivePage)));
    if (m->reply)
        munmap(m->reply, page_size(sizeof(LiveReply)));
    *m = (Mapping){0};
}
static inline xpc_object_t packet(unsigned kind, uint64_t generation) {
    xpc_object_t message = xpc_dictionary_create_empty();
    xpc_dictionary_set_uint64(message, "version", WIRE_VERSION);
    xpc_dictionary_set_uint64(message, "kind", kind);
    xpc_dictionary_set_uint64(message, "generation", generation);
    return message;
}
static inline uint64_t number(xpc_object_t msg, const char *key) {
    return xpc_dictionary_get_uint64(msg, key);
}
static inline unsigned parse(xpc_object_t msg) {
    if (xpc_get_type(msg) != XPC_TYPE_DICTIONARY || number(msg, "version") != WIRE_VERSION ||
        !xpc_dictionary_get_value(msg, "generation") ||
        xpc_get_type(xpc_dictionary_get_value(msg, "generation")) != XPC_TYPE_UINT64)
        return 0;
    uint64_t kind = number(msg, "kind");
    size_t count = 3;
    switch (kind) {
    case HELLO_DRIVER:
        count = 4;
        size_t length;
        if (!xpc_dictionary_get_data(msg, "proof", &length) || length != 32)
            return 0;
        break;
    case HELLO_AGENT:
    case PREPARE:
        count = 4;
        if (number(msg, "mode") < OBSERVE || number(msg, "mode") > CALIBRATE)
            return 0;
        break;
    case OFFER:
        count = 6;
        if (!number(msg, "epoch"))
            return 0;
        for (unsigned i = 0; i < 2; i++) {
            xpc_object_t obj = xpc_dictionary_get_value(msg, i ? "feedback" : "production");
            if (!obj || xpc_get_type(obj) != XPC_TYPE_SHMEM)
                return 0;
        }
        break;
    case REVOKE:
    case READY:
    case ACTIVE:
    case REFRESH:
    case PULSE:
        break;
    default:
        return 0;
    }
    return xpc_dictionary_get_count(msg) == count ? (unsigned)kind : 0;
}
static inline void send_owned(xpc_connection_t peer, xpc_object_t msg) {
    xpc_connection_send_message(peer, msg);
    xpc_release(msg);
}
static inline double monotonic(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9;
}
xpc_object_t offer_mapping(Mapping *, uint64_t generation, uint64_t epoch);
bool accept_mapping(Mapping *, xpc_object_t);
#endif
