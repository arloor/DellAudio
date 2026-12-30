// No launchd registration. Both ends use private in-process anonymous XPC.
#include "../../Live/Wire.h"
#include <dispatch/dispatch.h>
#include <bsm/audit.h>
#include <stdio.h>
#include <assert.h>
static Mapping writer, reader;
static xpc_connection_t listener, client, wrong, platform;
static unsigned sessions;
static au_asid_t asid;
static char requirement[256];
static bool rejected, platformRejected;
static void done(void) {
    if (sessions == 40 && rejected && platformRejected) {
        puts("PASS anonymous XPC 40 fresh shared-memory round trips, UID/ASID, platform mismatch, wrong "
             "CDHash rejected");
        exit(0);
    }
}
static void begin(void) {
    xpc_object_t msg = offer_mapping(&writer, sessions + 1, 7);
    assert(msg);
    send_owned(client, msg);
}
int main(int argc, char **argv) {
    assert(argc == 2 && strlen(argv[1]) == 40);
    auditinfo_addr_t info = {0};
    assert(!getaudit_addr(&info, sizeof info));
    asid = info.ai_asid;
    snprintf(requirement, sizeof requirement, "cdhash H\"%s\"", argv[1]);
    dispatch_queue_t q = dispatch_get_main_queue();
    listener = xpc_connection_create(NULL, q);
    assert(listener);
    xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
      assert(xpc_get_type(peer) == XPC_TYPE_CONNECTION);
      assert(xpc_connection_get_euid(peer) == getuid());
      xpc_connection_set_target_queue(peer, q);
      assert(!xpc_connection_set_peer_code_signing_requirement(peer, requirement));
      xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
        if (xpc_get_type(event) == XPC_TYPE_ERROR)
            return;
        assert(xpc_connection_get_euid(peer) == getuid());
        assert(xpc_connection_get_asid(peer) == asid);
        if (parse(event) == PULSE) {
            xpc_object_t reply = xpc_dictionary_create_reply(event);
            assert(reply);
            send_owned(peer, reply);
            return;
        }
        assert(parse(event) == OFFER);
        assert(accept_mapping(&reader, event));
        assert(!accept_mapping(&reader, event));
        assert(writer.page != reader.page && reader.reply != writer.reply);
        send_owned(peer, packet(READY, reader.ring.generation));
      });
      xpc_connection_activate(peer);
    });
    xpc_connection_activate(listener);
    xpc_endpoint_t endpoint = xpc_endpoint_create(listener);
    client = xpc_connection_create_from_endpoint(endpoint);
    xpc_connection_set_target_queue(client, q);
    assert(!xpc_connection_set_peer_code_signing_requirement(client, requirement));
    xpc_connection_set_event_handler(client, ^(xpc_object_t msg) {
      assert(parse(msg) == READY && number(msg, "generation") == sessions + 1);
      assert(atomic_load(&writer.reply->echo) == writer.page->challenge);
      assert(da_open(&reader.ring));
      da_revoke(&writer.page->production);
      assert(!da_open(&reader.ring));
      unmap_pair(&writer);
      unmap_pair(&reader);
      if (++sessions < 40)
          begin();
      else
          done();
    });
    xpc_connection_activate(client);
    wrong = xpc_connection_create_from_endpoint(endpoint);
    xpc_connection_set_target_queue(wrong, q);
    assert(!xpc_connection_set_peer_code_signing_requirement(
        wrong, "cdhash H\"0000000000000000000000000000000000000000\""));
    xpc_connection_set_event_handler(wrong, ^(xpc_object_t msg) {
      if (msg == XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT) {
          rejected = true;
          done();
      }
    });
    xpc_connection_activate(wrong);
    xpc_object_t probe = packet(PULSE, 0);
    xpc_connection_send_message_with_reply(wrong, probe, q, ^(xpc_object_t reply) {
      assert(reply == XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT);
      rejected = true;
      done();
    });
    platform = xpc_connection_create_from_endpoint(endpoint);
    xpc_connection_set_target_queue(platform, q);
    assert(!xpc_connection_set_peer_platform_identity_requirement(
        platform, "com.apple.audio.Core-Audio-Driver-Service.helper"));
    xpc_connection_set_event_handler(platform, ^(xpc_object_t msg) {
      if (msg == XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT) {
          platformRejected = true;
          done();
      }
    });
    xpc_connection_activate(platform);
    xpc_connection_send_message_with_reply(platform, probe, q, ^(xpc_object_t reply) {
      assert(reply == XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT);
      platformRejected = true;
      done();
    });
    xpc_release(probe);
    xpc_release(endpoint);
    begin();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), q, ^{
      fprintf(stderr, "timeout sessions=%u rejected=%d\n", sessions, rejected);
      exit(2);
    });
    dispatch_main();
}
