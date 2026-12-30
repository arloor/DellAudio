#include "Output.h"
#include "Enrollment.h"
#include <CoreAudio/CoreAudio.h>
#include <math.h>
#include <stdio.h>
#define GLOBAL kAudioObjectPropertyScopeGlobal
#define OUTPUT kAudioObjectPropertyScopeOutput
#define SYS kAudioObjectSystemObject
#define PROP(id, key, scope, obj) read_prop(id, key, scope, &(obj), sizeof(obj))

static bool read_prop(AudioObjectID id, UInt32 key, UInt32 scope, void *out, UInt32 size) {
    AudioObjectPropertyAddress addr = {key, scope, kAudioObjectPropertyElementMain};
    UInt32 bytes = size;
    return !AudioObjectGetPropertyData(id, &addr, 0, NULL, &bytes, out) && size == bytes;
}
static bool uid_ok(AudioDeviceID id, CFStringRef expected) {
    CFStringRef uid = NULL;
    if (!id || !PROP(id, kAudioDevicePropertyDeviceUID, GLOBAL, uid) || !uid)
        return false;
    bool match = CFEqual(uid, expected);
    CFRelease(uid);
    return match;
}
static bool format_ok(AudioDeviceID id, UInt32 transport) {
    UInt32 bus, alive;
    Float64 rate;
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyStreams, OUTPUT, 0};
    UInt32 size = 0;
    AudioStreamID stream;
    AudioStreamBasicDescription fmt;
    return PROP(id, kAudioDevicePropertyDeviceIsAlive, GLOBAL, alive) && alive &&
           PROP(id, kAudioDevicePropertyTransportType, GLOBAL, bus) && bus == transport &&
           PROP(id, kAudioDevicePropertyNominalSampleRate, GLOBAL, rate) && rate == DA_RATE &&
           !AudioObjectGetPropertyDataSize(id, &addr, 0, NULL, &size) && size == sizeof stream &&
           PROP(id, kAudioDevicePropertyStreams, OUTPUT, stream) &&
           PROP(stream, kAudioStreamPropertyPhysicalFormat, GLOBAL, fmt) &&
           fmt.mFormatID == kAudioFormatLinearPCM && fmt.mChannelsPerFrame == 2 &&
           fmt.mSampleRate == DA_RATE;
}
static CFStringRef bound_uid(void) {
    static dispatch_once_t once;
    static CFStringRef value;
    dispatch_once(&once, ^{
        value = CFStringCreateWithCString(NULL, da_enrollment.display, kCFStringEncodingUTF8);
    });
    return value;
}
bool target_ok(AudioDeviceID id) {
    return bound_uid() && uid_ok(id, bound_uid()) && format_ok(id, kAudioDeviceTransportTypeDisplayPort);
}
bool read_controls(AudioDeviceID id, float *volume, uint32_t *muted) {
    return uid_ok(id, CFSTR(VIRTUAL_UID)) &&
           PROP(id, kAudioDevicePropertyMute, OUTPUT, *muted) && *muted <= 1 &&
           PROP(id, kAudioDevicePropertyVolumeScalar, OUTPUT, *volume) && isfinite(*volume) &&
           *volume >= 0 && *volume <= 1;
}
bool virtual_ok(AudioDeviceID id, bool zero) {
    UInt32 muted;
    Float32 volume;
    return read_controls(id, &volume, &muted) && format_ok(id, kAudioDeviceTransportTypeVirtual) &&
           (!zero || (muted && volume == 0));
}
bool read_route(AudioDeviceID *target, AudioDeviceID *virt, bool zero) {
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyTranslateUIDToDevice, GLOBAL, 0};
    CFStringRef uid = bound_uid();
    if (!uid || !CFStringGetLength(uid))
        return false;
    UInt32 size = sizeof *target;
    return !AudioObjectGetPropertyData(SYS, &addr, sizeof uid, &uid, &size, target) &&
           size == sizeof *target &&
           PROP(SYS, kAudioHardwarePropertyDefaultOutputDevice, GLOBAL, *virt) &&
           *target != *virt && target_ok(*target) && virtual_ok(*virt, zero);
}

static void device_changed(void *context, AudioUnit unit, AudioUnitPropertyID property,
                           AudioUnitScope scope, AudioUnitElement element) {
    Output *o = context;
    atomic_store(&o->allowed, false);
    atomic_store(&o->bindingChanged, true);
}
bool verify_output(Output *o) {
    if (!o->unit || atomic_load(&o->bindingChanged))
        return false;
    UInt32 bytes = sizeof(AudioDeviceID);
    AudioDeviceID actual = 0;
    return !AudioUnitGetProperty(o->unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                 0, &actual, &bytes) &&
           bytes == sizeof actual && actual == o->id && target_ok(actual);
}
#define TRY(call)                                                                                       \
    do {                                                                                                \
        OSStatus rc = (call);                                                                           \
        if (rc) {                                                                                       \
            fprintf(stderr, "AUHAL line=%d status=%d\n", __LINE__, (int)rc);                            \
            goto fail;                                                                                  \
        }                                                                                               \
    } while (0)
bool open_output(Output *o, Mapping *m, AudioDeviceID id) {
    AudioDeviceID target, virt;
    if (!read_route(&target, &virt, false) || target != id || o->page || !m->page)
        return false;
    if (o->unit && (o->id != id || !verify_output(o)))
        return false;
    AudioComponentDescription desc = {kAudioUnitType_Output, kAudioUnitSubType_HALOutput,
                                      kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent unit = AudioComponentFindNext(NULL, &desc);
    if (!unit)
        return false;
    o->id = id;
    o->page = m->page;
    o->timed = false;
    if (!o->unit)
        atomic_store(&o->bindingChanged, false);
    atomic_store(&o->drained, false);
    o->render = (Renderer){.reader = m->ring, .adapter = da_adapter_create(), .prefill = 1024};
    if (!o->render.adapter)
        return false;
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    o->secondsPerTick = (double)base.numer / base.denom * 1e-9;
    if (o->unit)
        return verify_output(o); // keep the same silent unit between epochs
    TRY(AudioComponentInstanceNew(unit, &o->unit));
    UInt32 off = 0, on = 1;
    TRY(AudioUnitSetProperty(o->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &off,
                             sizeof off));
    TRY(AudioUnitSetProperty(o->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &on,
                             sizeof on));
    TRY(AudioUnitSetProperty(o->unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                             &id, sizeof id));
    if (!verify_output(o))
        goto fail;
    AudioStreamBasicDescription fmt = {
        DA_RATE, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
    OSStatus status = AudioUnitSetProperty(o->unit, kAudioUnitProperty_StreamFormat,
                                           kAudioUnitScope_Input, 0, &fmt, sizeof fmt);
    if (status) {
        fmt.mFormatFlags |= kAudioFormatFlagIsNonInterleaved;
        fmt.mBytesPerPacket = fmt.mBytesPerFrame = 4;
        TRY(AudioUnitSetProperty(o->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                 &fmt, sizeof fmt));
    }
    AURenderCallbackStruct cb = {live_render, o};
    TRY(AudioUnitSetProperty(o->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                             &cb, sizeof cb));
    UInt32 max = DA_MAX_BLOCK, bytes = sizeof max;
    TRY(AudioUnitSetProperty(o->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global,
                             0, &max, bytes));
    TRY(AudioUnitInitialize(o->unit));
    TRY(AudioUnitGetProperty(o->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global,
                             0, &max, &bytes));
    if (!max || max > DA_MAX_BLOCK || !verify_output(o))
        goto fail;
    TRY(AudioUnitAddPropertyListener(o->unit, kAudioOutputUnitProperty_CurrentDevice, device_changed,
                                     o));
    // Callback gate remains closed until both binding checks and route readback succeed.
    uint64_t before = atomic_load(&o->calls);
    TRY(AudioOutputUnitStart(o->unit));
    for (unsigned i = 0; i < 500 && before == atomic_load(&o->calls); i++)
        usleep(1000);
    if (before == atomic_load(&o->calls) || atomic_load(&o->bad))
        goto fail;
    if (!verify_output(o) || !read_route(&target, &virt, false) || target != id)
        goto fail;
    return true;
fail:
    close_output(o);
    return false;
}
void close_output(Output *o) {
    atomic_store(&o->allowed, false);
    if (o->unit) {
        AudioOutputUnitStop(o->unit);
        AudioUnitRemovePropertyListenerWithUserData(o->unit, kAudioOutputUnitProperty_CurrentDevice,
                                                    device_changed, o);
        AudioUnitUninitialize(o->unit);
        if (AudioComponentInstanceDispose(o->unit))
            _exit(72);
        o->unit = NULL;
    }
    discard_renderer(o);
}
void discard_renderer(Output *o) {
    // No new callback is allowed to dereference the mapping. Let any callback
    // already inside it finish before retiring the page or SRC state.
    atomic_store(&o->allowed, false);
    for (unsigned i = 0; i < 1000 && atomic_load(&o->inside); i++)
        usleep(1000);
    if (atomic_load(&o->inside))
        _exit(71);
    da_adapter_destroy(o->render.adapter);
    o->render = (Renderer){0};
    o->page = NULL;
}
