// All IPC, page management and retries live on a serial control queue.
#include "Live.h"
#include "Identity.h"
#include "BrokerRequirement.h"
#include "Proof.h"
#include <dispatch/dispatch.h>

static dispatch_queue_t queue;
static xpc_connection_t channel;
static unsigned mode, retries;
static Mapping pages;
static bool pending, active, refreshing;
static uint64_t serial;
static dispatch_source_t timer;
static void connect_broker(void);
static void make_offer(void);

static void retire(void) {
    da_retire();
    if (pages.page)
        da_revoke(&pages.page->production);
    active = false;
    pending = false;
    refreshing = false;
    if (da_retired())
        unmap_pair(&pages);
    else
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC * 2), queue, ^{
          if (!active && !pending && da_retired())
              unmap_pair(&pages);
        });
}
static void lost(void) {
    if (!channel)
        return;
    xpc_connection_t old = channel;
    channel = NULL;
    retire();
    xpc_connection_cancel(old);
    xpc_release(old);
    static const unsigned backoff[] = {250, 500, 1000, 2000, 5000};
    unsigned ms = backoff[retries];
    if (retries < 4)
        retries++;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * NSEC_PER_MSEC), queue, ^{
      connect_broker();
    });
}
static void make_offer(void) {
    if (!channel || pending || active)
        return;
    if (pages.page && !da_retired()) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_MSEC), queue, ^{
          make_offer();
        });
        return;
    }
    unmap_pair(&pages);
    uint64_t g = mach_continuous_time();
    if (g <= serial)
        g = serial + 1;
    serial = g;
    xpc_object_t msg = offer_mapping(&pages, g, da_next_epoch());
    if (!msg) {
        lost();
        return;
    }
    pending = true;
    send_owned(channel, msg);
}
static void request_refresh(void) {
    if (active && channel && !refreshing) {
        refreshing = true;
        send_owned(channel, packet(REFRESH, serial));
    }
}
static void receive(xpc_object_t event) {
    if (xpc_get_type(event) != XPC_TYPE_DICTIONARY || xpc_connection_get_euid(channel) != BROKER_UID) {
        lost();
        return;
    }
    unsigned kind = parse(event);
    uint64_t g = number(event, "generation");
    if (kind == REVOKE && (!g || g == serial)) {
        retire();
        return;
    }
    if (kind == PREPARE && !g && !active && !pending) {
        mode = (unsigned)number(event, "mode");
        make_offer();
        return;
    }
    if (kind == READY && g == serial && pending && pages.page &&
        atomic_load(&pages.reply->echo) == pages.page->challenge && da_open(&pages.ring)) {
        if ((mode == LISTEN || mode == CALIBRATE) && !da_stage(&pages)) {
            lost();
            return;
        }
        pending = false;
        active = true;
        retries = 0;
        send_owned(channel, packet(ACTIVE, g));
        return;
    }
    lost();
}
static void connect_broker(void) {
    if (channel)
        return;
    xpc_connection_t conn =
        xpc_connection_create_mach_service(SERVICE_NAME, queue, XPC_CONNECTION_MACH_SERVICE_PRIVILEGED);
    if (!conn)
        return;
    if (xpc_connection_set_peer_code_signing_requirement(conn, BROKER_REQUIREMENT)) {
        xpc_connection_set_event_handler(conn, ^(xpc_object_t msg) {
          (void)msg;
        });
        xpc_connection_cancel(conn);
        xpc_connection_activate(conn);
        xpc_release(conn);
        return;
    }
    channel = conn;
    xpc_connection_set_event_handler(conn, ^(xpc_object_t msg) {
      if (channel == conn)
          receive(msg);
    });
    xpc_connection_activate(conn);
    xpc_object_t msg = packet(HELLO_DRIVER, 0);
    xpc_dictionary_set_data(msg, "proof", driverProof, sizeof driverProof);
    send_owned(conn, msg);
}
void da_bridge_start(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      queue = dispatch_queue_create("com.arloor.dellaudio.driver.control", DISPATCH_QUEUE_SERIAL);
      timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
      dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC / 4,
                                NSEC_PER_MSEC * 30);
      dispatch_source_set_event_handler(timer, ^{
        if (active && pages.page && mode == LISTEN) {
            if (atomic_load(&pages.page->production.overflow))
                request_refresh();
            if (!atomic_load(&pages.page->running))
                da_retired();
        }
        if (!active && !pending && pages.page && da_retired())
            unmap_pair(&pages);
      });
      dispatch_activate(timer);
      dispatch_async(queue, ^{
        connect_broker();
      });
    });
}
void da_bridge_change(void) {
    if (!queue)
        return;
    dispatch_async(queue, ^{
      if (!active || mode == OBSERVE || mode == PREVIEW)
          return;
      if (mode == LISTEN && !refreshing && da_open(&pages.ring))
          send_owned(channel, packet(PULSE, serial));
      if (atomic_load(&pages.page->production.finished)) {
          // A clean stop drains at the reader. Rebuild on a new Start.
          if (atomic_load(&pages.page->running))
              request_refresh();
      } else if (pages.ring.epoch != da_next_epoch()) {
          if (da_retired() && atomic_load(&pages.page->running))
              request_refresh();
      }
    });
}
