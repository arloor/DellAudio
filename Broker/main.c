// No CoreAudio, no page mapping. Forward freshly constructed control packets only.
#include "../Live/Wire.h"
#include "../Live/Enrollment.h"
#include "../Live/Login.h"
#include <dispatch/dispatch.h>
#include <sys/stat.h>
#include <stdio.h>

#define APPLE_HOST "com.apple.audio.Core-Audio-Driver-Service.helper"
#include "Session.h"
static unsigned clients;
static uint32_t boundLogin;
static bool handle(xpc_connection_t peer, xpc_object_t msg, bool isHost) {
    if (xpc_get_type(msg) != XPC_TYPE_DICTIONARY ||
        xpc_connection_get_euid(peer) != (isHost ? HOST_UID : OWNER_UID))
        return false;
    if (!isHost) {
        const uint32_t current = da_console_id(OWNER_UID);
        const au_asid_t audit = xpc_connection_get_asid(peer);
        if (!current || audit <= 0 || (uint32_t)audit != current || (agent && boundLogin != current))
            return false;
        if (!agent)
            boundLogin = current;
    }
    return session_message(peer, msg, isHost);
}
static void accept_peer(xpc_connection_t peer) {
    // Pin one role before activation. XPC checks its signature on every message;
    // a different UID or a failure to install the requirement rejects the peer.
    uid_t uid = xpc_connection_get_euid(peer);
    bool isHost = uid == HOST_UID;
    if (clients >= 16 || (!isHost && uid != OWNER_UID) ||
        (isHost ? xpc_connection_set_peer_platform_identity_requirement(peer, APPLE_HOST)
                : xpc_connection_set_peer_code_signing_requirement(peer, da_enrollment.peer))) {
        xpc_connection_cancel(peer);
        return;
    }
    clients++;
    xpc_connection_set_target_queue(peer, dispatch_get_main_queue());
    xpc_retain(peer);
    __block bool greeted = false;
    xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
      if (event == XPC_ERROR_CONNECTION_INVALID) {
          if (driver == peer || agent == peer) {
              if (driver == peer)
                  driver = NULL;
              if (agent == peer)
                  agent = NULL;
              end_session();
          }
          clients--;
          xpc_release(peer);
          return;
      }
      if (!handle(peer, event, isHost)) {
          xpc_connection_cancel(peer);
          return;
      }
      greeted = true;
    });
    xpc_retain(peer);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (!greeted)
          xpc_connection_cancel(peer);
      xpc_release(peer);
    });
    xpc_connection_activate(peer);
}
int main(void) {
    if (geteuid() != BROKER_UID || !geteuid())
        return 2;
    xpc_connection_t listener = xpc_connection_create_mach_service(
        SERVICE_NAME, dispatch_get_main_queue(), XPC_CONNECTION_MACH_SERVICE_LISTENER);
    if (!listener)
        return 4;
    xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
      if (xpc_get_type(peer) == XPC_TYPE_CONNECTION)
          accept_peer(peer);
    });
    dispatch_source_t timer =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC / 2,
                              NSEC_PER_MSEC * 30);
    dispatch_source_set_event_handler(timer, ^{
      if (!driver && !agent)
          return;
      if (!console() || (agent && (!boundLogin || da_console_id(OWNER_UID) != boundLogin)) ||
          (due && monotonic() > due)) {
          end_session();
          if (agent)
              xpc_connection_cancel(agent);
          if (driver)
              xpc_connection_cancel(driver);
      }
    });
    dispatch_activate(timer);
    xpc_connection_activate(listener);
    dispatch_main();
}
