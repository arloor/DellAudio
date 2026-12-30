#ifndef DA_OUTPUT_H
#define DA_OUTPUT_H
#include "../Engine/Engine.h"
#include "Wire.h"
#include <AudioToolbox/AudioToolbox.h>

typedef struct {
    AudioUnit unit;
    AudioDeviceID id;
    Renderer render;
    LivePage *page;
    Drift drift;
    double secondsPerTick, target, initialTarget, settleUntil, presentationOffset;
    bool timed, firstLevel;
    // Set before allowing the first callback. During the short restoration
    // fence a delayed OS full-volume write cannot exceed the signed permit.
    uint64_t restoreUntil;
    float restoreLimit;
    _Atomic bool allowed, drained, bindingChanged, authorizedRestore;
    _Atomic unsigned inside, depth;
    _Atomic uint64_t calls, validFrames, clockResets, bad, clipped, underruns;
    _Atomic uint64_t gapDiscarded, lastGapCallback;
    _Atomic float applied, ppm;
    Frame scratch[DA_MAX_BLOCK];
} Output;
bool target_ok(AudioDeviceID id);
bool virtual_ok(AudioDeviceID id, bool zero);
bool read_controls(AudioDeviceID id, float *volume, uint32_t *muted);
bool read_route(AudioDeviceID *target, AudioDeviceID *virt, bool zero, bool allowDirect);
bool verify_output(Output *);
bool open_output(Output *, Mapping *, AudioDeviceID);
void discard_renderer(Output *);
void close_output(Output *);
OSStatus live_render(void *, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32,
                     AudioBufferList *);
#endif
