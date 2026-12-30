// Link the shipping AUHAL control code ONLY to this model. Test runner checks
// imports and frameworks before execution. No AudioToolbox/CoreAudio linkage.
#include "../../Live/Output.h"
#include "Binding.h"
#include <assert.h>
#include <stdio.h>
enum { DISPLAY = 95, VIRTUAL = 310, SPEAKER = 7, STREAM = 1000 };
enum fault {
    OK,
    MISSING,
    FOREIGN_UID,
    BUILTIN,
    BAD_FORMAT,
    MANUAL,
    ALERT,
    FALLBACK_BEFORE,
    FALLBACK_AFTER,
    TOO_LARGE,
    PLANAR,
    BAD_SCALAR,
    BAD_MUTE,
    MULTI,
    OFFLINE,
    SAMPLE_RATE
};
static enum fault fault;
static UInt32 bound;
static bool running;
static int starts, instances;
static AURenderCallbackStruct callback;
static AudioUnitPropertyListenerProc listener;
static void *context;
static bool foreignAlert;
static float data[1024];
static char unitID;
static AudioUnit unit = (AudioUnit)&unitID;
OSStatus AudioObjectGetPropertyDataSize(AudioObjectID obj, const AudioObjectPropertyAddress *a,
                                        UInt32 size, const void *q, UInt32 *bytes) {
    assert(a->mSelector == kAudioDevicePropertyStreams && a->mScope == kAudioObjectPropertyScopeOutput);
    *bytes = fault == MULTI ? 8 : 4;
    return 0;
}
OSStatus AudioObjectGetPropertyData(AudioObjectID obj, const AudioObjectPropertyAddress *a, UInt32 size,
                                    const void *q, UInt32 *bytes, void *ptr) {
#define SEND(V)                                                                                         \
    do {                                                                                                \
        __typeof__(V) val = (V);                                                                        \
        assert(*bytes == sizeof val);                                                                   \
        memcpy(ptr, &val, sizeof val);                                                                  \
        return 0;                                                                                       \
    } while (0)
    switch (a->mSelector) {
    case kAudioHardwarePropertyTranslateUIDToDevice:
        assert(obj == kAudioObjectSystemObject && q && size == sizeof(CFStringRef));
        assert(CFEqual(*(const CFStringRef *)q, CFSTR(BOUND_UID)));
        SEND((UInt32)(fault == MISSING ? 0 : DISPLAY));
    case kAudioHardwarePropertyDefaultOutputDevice:
        SEND((UInt32)(fault == MANUAL ? SPEAKER : VIRTUAL));
    case kAudioHardwarePropertyDefaultSystemOutputDevice:
        SEND((UInt32)(foreignAlert ? SPEAKER : fault == ALERT ? DISPLAY : VIRTUAL));
    case kAudioDevicePropertyDeviceUID: {
        CFStringRef name = obj == VIRTUAL                           ? CFSTR(VIRTUAL_UID)
                           : obj == DISPLAY && fault != FOREIGN_UID ? CFSTR(BOUND_UID)
                                                                    : CFSTR("foreign");
        CFRetain(name);
        SEND(name);
    }
    case kAudioDevicePropertyDeviceIsAlive:
        SEND((UInt32)(fault != OFFLINE));
    case kAudioDevicePropertyTransportType:
        SEND((UInt32)(obj == VIRTUAL     ? kAudioDeviceTransportTypeVirtual
                      : fault == BUILTIN ? kAudioDeviceTransportTypeBuiltIn
                                         : kAudioDeviceTransportTypeDisplayPort));
    case kAudioDevicePropertyNominalSampleRate:
        SEND((Float64)(fault == SAMPLE_RATE ? 44100 : 48000));
    case kAudioDevicePropertyStreams:
        SEND((UInt32)(obj + STREAM));
    case kAudioStreamPropertyPhysicalFormat: {
        AudioStreamBasicDescription d = {.mFormatID = kAudioFormatLinearPCM,
                                         .mChannelsPerFrame = fault == BAD_FORMAT ? 1 : 2,
                                         .mSampleRate = 48000,
                                         .mBitsPerChannel = 24};
        SEND(d);
    }
    case kAudioDevicePropertyMute:
        assert(obj == VIRTUAL);
        SEND((UInt32)(fault != BAD_MUTE));
    case kAudioDevicePropertyVolumeScalar:
        assert(obj == VIRTUAL);
        SEND((Float32)(fault == BAD_SCALAR ? .9 : 0));
    default:
        return -1;
    }
}
AudioComponent AudioComponentFindNext(AudioComponent prev, const AudioComponentDescription *desc) {
    assert(!prev && desc->componentType == kAudioUnitType_Output &&
           desc->componentSubType == kAudioUnitSubType_HALOutput &&
           desc->componentManufacturer == kAudioUnitManufacturer_Apple);
    return (AudioComponent)&unitID;
}
OSStatus AudioComponentInstanceNew(AudioComponent c, AudioComponentInstance *p) {
    assert(!instances++);
    *p = unit;
    bound = SPEAKER;
    return 0;
}
OSStatus AudioComponentInstanceDispose(AudioComponentInstance u) {
    assert(u == unit && !running && instances-- == 1);
    return 0;
}
OSStatus AudioUnitSetProperty(AudioUnit u, AudioUnitPropertyID key, AudioUnitScope scope,
                              AudioUnitElement element, const void *value, UInt32 bytes) {
    assert(u == unit && !running && value);
    switch (key) {
    case kAudioOutputUnitProperty_EnableIO:
        if (element)
            assert(scope == kAudioUnitScope_Input && !*(UInt32 *)value);
        else
            assert(scope == kAudioUnitScope_Output && *(UInt32 *)value);
        break;
    case kAudioOutputUnitProperty_CurrentDevice:
        assert(scope == kAudioUnitScope_Global && !element && *(UInt32 *)value == DISPLAY);
        if (fault != FALLBACK_BEFORE)
            bound = DISPLAY;
        break;
    case kAudioUnitProperty_StreamFormat: {
        AudioStreamBasicDescription fmt = *(AudioStreamBasicDescription *)value;
        assert(scope == kAudioUnitScope_Input && !element && fmt.mSampleRate == 48000 &&
               fmt.mChannelsPerFrame == 2);
        if (fault == PLANAR && !(fmt.mFormatFlags & kAudioFormatFlagIsNonInterleaved))
            return -1;
        break;
    }
    case kAudioUnitProperty_SetRenderCallback:
        callback = *(AURenderCallbackStruct *)value;
        break;
    case kAudioUnitProperty_MaximumFramesPerSlice:
        assert(*(UInt32 *)value == DA_MAX_BLOCK);
        break;
    default:
        return -1;
    }
    return 0;
}
OSStatus AudioUnitGetProperty(AudioUnit u, AudioUnitPropertyID key, AudioUnitScope scope,
                              AudioUnitElement element, void *ptr, UInt32 *bytes) {
    assert(u == unit && scope == kAudioUnitScope_Global);
    if (key == kAudioOutputUnitProperty_CurrentDevice)
        SEND(bound);
    assert(key == kAudioUnitProperty_MaximumFramesPerSlice);
    SEND((UInt32)(fault == TOO_LARGE ? 4096 : 1024));
}
OSStatus AudioUnitInitialize(AudioUnit u) {
    return 0;
}
OSStatus AudioUnitUninitialize(AudioUnit u) {
    return 0;
}
OSStatus AudioUnitAddPropertyListener(AudioUnit u, AudioUnitPropertyID key,
                                      AudioUnitPropertyListenerProc fn, void *ctx) {
    assert(u == unit && key == kAudioOutputUnitProperty_CurrentDevice);
    listener = fn;
    context = ctx;
    return 0;
}
OSStatus AudioUnitRemovePropertyListenerWithUserData(AudioUnit u, AudioUnitPropertyID key,
                                                     AudioUnitPropertyListenerProc fn, void *ctx) {
    listener = NULL;
    return 0;
}
static void silence(void) {
    memset(data, 0xff, sizeof data);
    AudioBufferList list = {1, {{2, sizeof data, data}}};
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp ts = {0};
    assert(!callback.inputProc(callback.inputProcRefCon, &flags, &ts, 0, 512, &list));
    assert(flags & kAudioUnitRenderAction_OutputIsSilence);
    for (unsigned i = 0; i < 1024; i++)
        assert(data[i] == 0);
}
OSStatus AudioOutputUnitStart(AudioUnit u) {
    assert(u == unit && bound == DISPLAY && !running);
    ++starts;
    running = true;
    if (fault == FALLBACK_AFTER)
        bound = SPEAKER;
    silence();
    return 0;
}
OSStatus AudioOutputUnitStop(AudioUnit u) {
    running = false;
    return 0;
}
int main(void) {
    Mapping m = {0};
    xpc_object_t offer = offer_mapping(&m, 1, 1);
    assert(offer);
    xpc_release(offer);
    for (fault = OK; fault <= SAMPLE_RATE; fault++) {
        Output o = {0};
        AudioDeviceID display, virt;
        if (fault == ALERT) {
            assert(!read_route(&display, &virt, true, true));
            assert(!read_route(&display, &virt, false, false));
            assert(read_route(&display, &virt, false, true) && display == DISPLAY && virt == VIRTUAL);
            foreignAlert = true;
            assert(!read_route(&display, &virt, false, true));
            foreignAlert = false;
        }
        bool pass = read_route(&display, &virt, true, false);
        bool valid = fault == OK || fault == PLANAR;
        assert(pass ==
               (valid || fault == FALLBACK_BEFORE || fault == FALLBACK_AFTER || fault == TOO_LARGE));
        assert(!open_output(&o, &m, SPEAKER));
        if (pass) {
            assert(display == DISPLAY && virt == VIRTUAL);
            assert(open_output(&o, &m, display) == valid);
        }
        if (valid) {
            assert(verify_output(&o) && bound == DISPLAY && !atomic_load(&o.allowed));
            discard_renderer(&o);
            silence();
            assert(open_output(&o, &m, display) && running && instances == 1);
            atomic_store(&o.allowed, true);
            bound = SPEAKER;
            listener(context, unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0);
            assert(!atomic_load(&o.allowed) && !verify_output(&o));
            silence();
        }
        close_output(&o);
        assert(!running && !instances && !o.page && !atomic_load(&o.allowed));
    }
    assert(starts == 3);
    unmap_pair(&m);
    puts("PASS modeled AUHAL 16 conditions: UID, wrong route, device loss, pre/post-start fallback, "
         "gate, silent callbacks, rebinding");
}
