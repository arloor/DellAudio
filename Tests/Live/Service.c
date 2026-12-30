// Application-private endpoints only. Relay uses the production Broker state
// machine after validating two lab-specific CDHashes. No device APIs.
#include "../../Live/Wire.h"
#include "Proof.h"
#include <assert.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#define WRITER "com.arloor.dellaudio.lab.writer"
#define READER "com.arloor.dellaudio.lab.reader"
#if defined(WRITE_PEER) || defined(READ_PEER)
static Mapping m;
static uint64_t previous;
static void message(xpc_connection_t peer, xpc_object_t event) {
    if (xpc_get_type(event) == XPC_TYPE_ERROR)
        exit(0);
    assert(xpc_connection_get_euid(peer) == getuid());
    unsigned kind = parse(event);
    uint64_t g = number(event, "generation");
    if (kind == PULSE && !g) {
#ifdef WRITE_PEER
        xpc_object_t msg = packet(HELLO_DRIVER, 0);
        xpc_dictionary_set_data(msg, "proof", driverProof, sizeof driverProof);
#else
        xpc_object_t msg = packet(HELLO_AGENT, 0);
        xpc_dictionary_set_uint64(msg, "mode", LISTEN);
#endif
        send_owned(peer, msg);
        return;
    }
#ifdef WRITE_PEER
    if (kind == PREPARE) {
        assert(!g && !m.page && number(event, "mode") == LISTEN);
        previous++;
        send_owned(peer, offer_mapping(&m, previous, previous + 7));
        return;
    }
    assert(g && g == previous);
    if (kind == READY) {
        assert(m.page && atomic_load(&m.reply->echo) == m.page->challenge);
        da_mute(&m.page->production, false);
        Frame block[512];
        for (unsigned i = 0; i < 512; i++)
            block[i] = (Frame){(float)(i + g), -(float)i};
        assert(da_push(&m.ring, block, 512, 0, 10) == DA_OK);
        send_owned(peer, packet(ACTIVE, g));
        return;
    }
    assert(kind == REVOKE && atomic_load(&m.reply->feedback.read) == 512);
    da_revoke(&m.page->production);
#else
    if (kind == OFFER) {
        assert(g > previous && accept_mapping(&m, event));
        previous = g;
        send_owned(peer, packet(READY, g));
        return;
    }
    assert(g && g == previous);
    if (kind == ACTIVE) {
        Frame block[512];
        assert(da_pull(&m.ring, block, 512) == DA_OK);
        for (unsigned i = 0; i < 512; i++)
            assert(block[i].l == (float)(i + g) && block[i].r == -(float)i);
        send_owned(peer, packet(REFRESH, g));
        if (g < 64)
            send_owned(peer, packet(REFRESH, g)); // concurrent duplicate from previous stream
        return;
    }
    assert(kind == REVOKE);
#endif
    unmap_pair(&m);
    if (g == 64)
        send_owned(peer, packet(PULSE, g));
}
static void accept_service(xpc_connection_t peer) {
    xpc_connection_set_target_queue(peer, dispatch_get_main_queue());
    xpc_connection_set_event_handler(peer, ^(xpc_object_t e) {
      message(peer, e);
    });
    xpc_connection_activate(peer);
}
int main(void) {
    xpc_main(accept_service);
}
#else
#define OWNER_UID getuid()
#include "../../Broker/Session.h"
static xpc_connection_t producer, consumer;
static unsigned complete;
static void relay(xpc_connection_t peer, xpc_object_t msg) {
    if (xpc_get_type(msg) == XPC_TYPE_ERROR) {
        fprintf(stderr, "Private service error: %s\n",
                xpc_dictionary_get_string(msg, XPC_ERROR_KEY_DESCRIPTION));
        exit(2);
    }
    uint64_t g = number(msg, "generation");
    assert(xpc_connection_get_euid(peer) == getuid() && xpc_connection_get_pid(peer) != getpid());
    unsigned kind = parse(msg);
    if (kind == PULSE && g == 64) {
        complete |= peer == producer ? 1 : 2;
        if (complete == 3) {
            assert(step == WAITING && highwater == 64 &&
                   xpc_connection_get_pid(producer) != xpc_connection_get_pid(consumer));
            printf("PASS private 3-process XPC with Broker session code, PIDs=%d/%d/%d, 64 signed "
                   "sessions, 32768 stereo frames, feedback, revoke\n",
                   xpc_connection_get_pid(producer), getpid(), xpc_connection_get_pid(consumer));
            xpc_connection_cancel(consumer);
            xpc_connection_cancel(producer);
            exit(0);
        }
        return;
    }
    if (kind == REFRESH && g == 64) {
        assert(generation == g && step == STREAMING && peer == consumer);
        end_session();
        return;
    }
    if (kind == READY) {
        assert(!session_message(producer, msg, true)); // wrong role, valid message
        xpc_object_t stale = packet(READY, g - 1);
        assert(!session_message(consumer, stale, false));
        xpc_release(stale);
    }
    assert(session_message(peer, msg, peer == producer));
    if (kind == HELLO_AGENT)
        assert(!session_message(peer, msg, false)); // no second consumer
    if (kind == OFFER)
        assert(!session_message(peer, msg, true)); // no replay
}
static xpc_connection_t connect_private(const char *name, const char *cd) {
    xpc_connection_t peer = xpc_connection_create(name, dispatch_get_main_queue());
    assert(peer && strlen(cd) == 40);
    char req[128];
    snprintf(req, sizeof req, "cdhash H\"%s\"", cd);
    assert(!xpc_connection_set_peer_code_signing_requirement(peer, req));
    xpc_connection_set_event_handler(peer, ^(xpc_object_t msg) {
      relay(peer, msg);
    });
    xpc_connection_activate(peer);
    return peer;
}
int main(int argc, char **argv) {
    assert(argc == 3);
    producer = connect_private(WRITER, argv[1]);
    consumer = connect_private(READER, argv[2]);
    send_owned(producer, packet(PULSE, 0));
    send_owned(consumer, packet(PULSE, 0));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      fprintf(stderr, "Private service timeout step=%u highwater=%llu\n", step, highwater);
      exit(3);
    });
    dispatch_main();
}
#endif
