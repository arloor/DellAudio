#ifndef DA_BROKER_SESSION_H
#define DA_BROKER_SESSION_H
// Run on one serial control queue. Only the authenticated endpoint handler
// assigns a role. A packet never gets to declare its own credentials.
#include "../Live/Wire.h"
#include <sys/stat.h>
#include "Proof.h"
static xpc_connection_t driver, agent;
static uint64_t generation, highwater;
static unsigned mode;
static enum { WAITING, PREPARING, OFFERED, PAIRED, STREAMING } step;
static double due;

static bool console(void) {
    struct stat st;
    return !stat("/dev/console", &st) && st.st_uid == OWNER_UID;
}
static void end_session(void) {
    if (step != WAITING && driver)
        send_owned(driver, packet(REVOKE, generation));
    if (step != WAITING && agent)
        send_owned(agent, packet(REVOKE, generation));
    generation = 0;
    due = 0;
    step = WAITING;
}
static void prepare(void) {
    if (!agent || !driver || !console())
        return;
    xpc_object_t msg = packet(PREPARE, 0);
    xpc_dictionary_set_uint64(msg, "mode", mode);
    send_owned(driver, msg);
    step = PREPARING;
    due = monotonic() + 4;
}
static bool session_message(xpc_connection_t peer, xpc_object_t msg, bool isHost) {
    unsigned kind = parse(msg);
    if (!kind || !console())
        return false;
    uint64_t g = number(msg, "generation");
    if (kind == HELLO_DRIVER && isHost && !driver && !g) {
        size_t n = 0;
        const void *proof = xpc_dictionary_get_data(msg, "proof", &n);
        if (!proof || n != sizeof driverProof || timingsafe_bcmp(proof, driverProof, n))
            return false;
        driver = peer;
        prepare();
        return true;
    }
    if (kind == HELLO_AGENT && !isHost && !agent && !g) {
        agent = peer;
        mode = (unsigned)number(msg, "mode");
        prepare();
        return true;
    }
    if (!agent || !driver)
        return false;
    if (kind == OFFER && peer == driver && step == PREPARING && g > highwater) {
        highwater = generation = g;
        xpc_object_t next = packet(OFFER, g);
        xpc_dictionary_set_uint64(next, "epoch", number(msg, "epoch"));
        xpc_dictionary_set_value(next, "production", xpc_dictionary_get_value(msg, "production"));
        xpc_dictionary_set_value(next, "feedback", xpc_dictionary_get_value(msg, "feedback"));
        send_owned(agent, next);
        step = OFFERED;
        return true;
    }
    // Stop/start and end-of-tail can report the same generation concurrently.
    // Coalesce only an already retired REFRESH from a paired peer. No old data
    // or activation is accepted, and this path never creates another mapping.
    if (((kind == REFRESH && (peer == driver || peer == agent)) || (kind == PULSE && peer == driver)) &&
        g && g <= highwater && g != generation)
        return true;
    if (!g || g != generation)
        return false;
    if (peer == agent && step == OFFERED && kind == READY) {
        send_owned(driver, packet(READY, g));
        step = PAIRED;
        return true;
    }
    if (peer == driver && step == PAIRED && kind == ACTIVE) {
        send_owned(agent, packet(ACTIVE, g));
        step = STREAMING;
        due = 0;
        return true;
    }
    if (kind == PULSE && peer == driver && step == STREAMING && mode == LISTEN) {
        send_owned(agent, packet(PULSE, g));
        return true;
    }
    if (kind == REFRESH && step == STREAMING && (peer == driver || peer == agent)) {
        end_session();
        prepare();
        return true;
    }
    return false;
}
#endif
