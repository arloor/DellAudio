#include "Enrollment.h"

// Separate translation unit, no LTO: users of this record load its signed data.
__attribute__((section("__DATA_CONST,__da_bind"), used))
const DAEnrollment da_enrollment = {.marker = "DellAudio.Enrollment.v1"};
