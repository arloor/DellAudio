#include <stdbool.h>
#include <sys/types.h>
#include <stdint.h>

uint32_t da_login_session(uid_t owner);
bool da_agent_pid(pid_t pid, const char *executable);
