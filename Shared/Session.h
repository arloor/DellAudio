#ifndef DA_SESSION_H
#define DA_SESSION_H
#include "Protocol.h"
typedef enum { DRIVER_PEER = 1, SERVICE_PEER = 2 } PeerRole;
typedef struct {
    uint32_t bytes, version, role, reserved;
    uint64_t instance;
} Hello;
// Trusted transport metadata, never decoded from Hello. Populated by a test
// double in A. Establishing these facts on macOS is a B0 prerequisite.
typedef struct {
    PeerRole role;
    uint32_t uid;
    uint64_t login;
    bool trusted;
} Credentials;
typedef struct {
    uint32_t console;
    uint64_t login, driver, service, generation;
    double deadline;
    unsigned readyMask;
    bool active;
} Session;
bool da_hello(Session *, const Hello *, size_t, Credentials, double now);
bool da_ready(Session *, PeerRole, uint64_t instance, uint64_t gen, double now);
bool da_current(Session *, uint32_t console, uint64_t login, double now);
void da_end(Session *);
double da_retry(unsigned failures);
#endif
