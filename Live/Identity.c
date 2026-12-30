#include "Login.h"
#include <stdio.h>
#include <unistd.h>
#include <pwd.h>
#include <string.h>

int main(int argc, char **argv) {
    uid_t owner = getuid();
    if (!da_my_login(owner))
        return 1;
    if (argc == 2 && !strcmp(argv[1], "--session")) {
        uint32_t asid = da_console_id(owner);
        if (!asid)
            return 1;
        printf("%u\n", asid);
        return 0;
    }
    if (argc != 1)
        return 64;
    struct passwd *core = getpwnam("_coreaudiod");
    if (!core)
        return 1;
    uid_t host = core->pw_uid;
    struct passwd *daemon = getpwnam("nobody");
    if (!daemon)
        return 1;
    printf("#define OWNER_UID %uu\n#define HOST_UID %uu\n#define BROKER_UID %uu\n",
           owner, host, daemon->pw_uid);
    return 0;
}
