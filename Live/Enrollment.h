#ifndef DA_ENROLLMENT_H
#define DA_ENROLLMENT_H
#include <stdint.h>

// Install-time data, never instructions. Scripts/enroll.py fills exactly one
// empty __da_bind record per component, then seals it with that component's
// signature. The public template has neither credentials nor a valid peer.
typedef struct {
    char marker[32];
    uint32_t owner, host, broker;
    unsigned char proof[32];
    char peer[64];
    char display[512];
} DAEnrollment;
_Static_assert(sizeof(DAEnrollment) == 652, "enrollment ABI");
extern const DAEnrollment da_enrollment;
#define OWNER_UID da_enrollment.owner
#define HOST_UID da_enrollment.host
#define BROKER_UID da_enrollment.broker
#define driverProof da_enrollment.proof
#endif
