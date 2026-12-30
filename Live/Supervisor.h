#ifndef DA_SUPERVISOR_H
#define DA_SUPERVISOR_H
#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

typedef struct {
    float volume;
    bool muted;
} Permit;
bool da_parent_is_signed(pid_t parent, const char *requirement);
bool da_parse_permit(const uint8_t *bytes, size_t length, Permit *result);
bool da_match_permit(Permit permit, float control, uint32_t mute, float page, uint32_t quiet);
#endif
