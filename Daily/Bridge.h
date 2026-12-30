#include <stdbool.h>
#include <sys/types.h>
#include <stdint.h>

uint32_t da_login_session(uid_t owner);
bool da_lease_pid(pid_t pid, const char *executable, uint64_t *birth, int *stopped);
int da_owned_process(const char *executable);
bool da_local_signature(pid_t pid, const char *hash);

