// B0 only. A different signature requests an observe session. No mapping or HAL.
#include "../../Live/Wire.h"
#include <dispatch/dispatch.h>
#include <stdio.h>
int main(int argc, char **argv) {
    if (argc != 2 || strcmp(argv[1], "--observe"))
        return 64;
    dispatch_queue_t q = dispatch_get_main_queue();
    xpc_connection_t broker =
        xpc_connection_create_mach_service(SERVICE_NAME, q, XPC_CONNECTION_MACH_SERVICE_PRIVILEGED);
    if (!broker)
        return 65;
    xpc_connection_set_event_handler(broker, ^(xpc_object_t msg) {
      if (xpc_get_type(msg) == XPC_TYPE_ERROR) {
          puts("untrusted disconnected");
          exit(20);
      }
      puts("untrusted peer got a packet");
      exit(80);
    });
    xpc_connection_activate(broker);
    xpc_object_t request = packet(HELLO_AGENT, 0);
    xpc_dictionary_set_uint64(request, "mode", OBSERVE);
    send_owned(broker, request);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), q, ^{
      puts("untrusted timeout");
      exit(11);
    });
    dispatch_main();
}
