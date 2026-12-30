#ifndef DA_LOGIN_H
#define DA_LOGIN_H
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <sys/types.h>
#include <stdbool.h>

// Never infer the active GUI session from a caller-supplied identifier.
uint32_t da_session_from_console(CFTypeRef value, uid_t owner);
uint32_t da_console_id(uid_t owner);
bool da_my_login(uid_t owner);
#endif
