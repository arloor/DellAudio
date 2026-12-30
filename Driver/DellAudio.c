// Derived from Apple NullAudio.c, Copyright © 2024 Apple Inc.
// See Vendor/AppleNullAudio/LICENSE.txt. Static output only, fixed-format clock.
#include "DellAudio.h"
#ifdef DA_LIVE
#include "Live.h"
static LivePage *livePage;
#endif
#include "../Shared/Clock.h"
#include "../Engine/Engine.h"
#include <mach/mach_time.h>
#include <os/lock.h>
#include <math.h>
#include <string.h>

void *DellAudio_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);
static HRESULT DellAudio_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface);
static ULONG DellAudio_AddRef(void *inDriver);
static ULONG DellAudio_Release(void *inDriver);
static OSStatus DellAudio_Initialize(AudioServerPlugInDriverRef inDriver,
                                     AudioServerPlugInHostRef inHost);
static OSStatus DellAudio_CreateDevice(AudioServerPlugInDriverRef inDriver,
                                       CFDictionaryRef inDescription,
                                       const AudioServerPlugInClientInfo *inClientInfo,
                                       AudioObjectID *outDeviceObjectID);
static OSStatus DellAudio_DestroyDevice(AudioServerPlugInDriverRef inDriver,
                                        AudioObjectID inDeviceObjectID);
static OSStatus DellAudio_AddDeviceClient(AudioServerPlugInDriverRef inDriver,
                                          AudioObjectID inDeviceObjectID,
                                          const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus DellAudio_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver,
                                             AudioObjectID inDeviceObjectID,
                                             const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus DellAudio_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                           AudioObjectID inDeviceObjectID,
                                                           UInt64 inChangeAction, void *inChangeInfo);
static OSStatus DellAudio_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                         AudioObjectID inDeviceObjectID,
                                                         UInt64 inChangeAction, void *inChangeInfo);
static Boolean DellAudio_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                     pid_t inClientProcessID,
                                     const AudioObjectPropertyAddress *inAddress);
static OSStatus DellAudio_IsPropertySettable(AudioServerPlugInDriverRef inDriver,
                                             AudioObjectID inObjectID, pid_t inClientProcessID,
                                             const AudioObjectPropertyAddress *inAddress,
                                             Boolean *outIsSettable);
static OSStatus DellAudio_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver,
                                              AudioObjectID inObjectID, pid_t inClientProcessID,
                                              const AudioObjectPropertyAddress *inAddress,
                                              UInt32 inQualifierDataSize, const void *inQualifierData,
                                              UInt32 *outDataSize);
static OSStatus DellAudio_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                          pid_t inClientProcessID,
                                          const AudioObjectPropertyAddress *inAddress,
                                          UInt32 inQualifierDataSize, const void *inQualifierData,
                                          UInt32 inDataSize, UInt32 *outDataSize, void *outData);
static OSStatus DellAudio_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                          pid_t inClientProcessID,
                                          const AudioObjectPropertyAddress *inAddress,
                                          UInt32 inQualifierDataSize, const void *inQualifierData,
                                          UInt32 inDataSize, const void *inData);
static OSStatus DellAudio_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                  UInt32 inClientID);
static OSStatus DellAudio_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                 UInt32 inClientID);
static OSStatus DellAudio_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver,
                                           AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                           Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed);
static OSStatus DellAudio_WillDoIOOperation(AudioServerPlugInDriverRef inDriver,
                                            AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                            UInt32 inOperationID, Boolean *outWillDo,
                                            Boolean *outWillDoInPlace);
static OSStatus DellAudio_BeginIOOperation(AudioServerPlugInDriverRef inDriver,
                                           AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                           UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                           const AudioServerPlugInIOCycleInfo *inIOCycleInfo);
static OSStatus DellAudio_DoIOOperation(AudioServerPlugInDriverRef inDriver,
                                        AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID,
                                        UInt32 inClientID, UInt32 inOperationID,
                                        UInt32 inIOBufferFrameSize,
                                        const AudioServerPlugInIOCycleInfo *inIOCycleInfo,
                                        void *ioMainBuffer, void *ioSecondaryBuffer);
static OSStatus DellAudio_EndIOOperation(AudioServerPlugInDriverRef inDriver,
                                         AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                         UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                         const AudioServerPlugInIOCycleInfo *inIOCycleInfo);
static AudioServerPlugInDriverInterface gAudioServerPlugInDriverInterface = {
    NULL,
    DellAudio_QueryInterface,
    DellAudio_AddRef,
    DellAudio_Release,
    DellAudio_Initialize,
    DellAudio_CreateDevice,
    DellAudio_DestroyDevice,
    DellAudio_AddDeviceClient,
    DellAudio_RemoveDeviceClient,
    DellAudio_PerformDeviceConfigurationChange,
    DellAudio_AbortDeviceConfigurationChange,
    DellAudio_HasProperty,
    DellAudio_IsPropertySettable,
    DellAudio_GetPropertyDataSize,
    DellAudio_GetPropertyData,
    DellAudio_SetPropertyData,
    DellAudio_StartIO,
    DellAudio_StopIO,
    DellAudio_GetZeroTimeStamp,
    DellAudio_WillDoIOOperation,
    DellAudio_BeginIOOperation,
    DellAudio_DoIOOperation,
    DellAudio_EndIOOperation};
static AudioServerPlugInDriverInterface *gAudioServerPlugInDriverInterfacePtr =
    &gAudioServerPlugInDriverInterface;
static AudioServerPlugInDriverRef gAudioServerPlugInDriverRef = &gAudioServerPlugInDriverInterfacePtr;

typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectPropertyAddress Address;
typedef AudioObjectID ID;
#define GLOBAL kAudioObjectPropertyScopeGlobal
#define OUTPUT kAudioObjectPropertyScopeOutput
#define INPUT kAudioObjectPropertyScopeInput
#define CHECK_DRIVER(d)                                                                                 \
    if ((d) != gAudioServerPlugInDriverRef)                                                             \
    return kAudioHardwareBadObjectError
#define CHECK_DEVICE(d, id)                                                                             \
    CHECK_DRIVER(d);                                                                                    \
    if ((id) != DA_DEVICE)                                                                              \
    return kAudioHardwareBadDeviceError
static os_unfair_lock control = OS_UNFAIR_LOCK_INIT;
static _Atomic(AudioServerPlugInHostRef) host;
static _Atomic UInt32 refs;
static _Atomic bool visible = true, enabled = true, muted = true;
static _Atomic float volume;
static _Atomic uint64_t epoch;
static _Atomic UInt32 running;
static DeviceClock deviceClock;
static mach_timebase_info_data_t timebase;
static struct {
    UInt32 client, count;
} clients[128];

void *DellAudio_Create(CFAllocatorRef allocator, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID))
        return NULL;
    DellAudio_AddRef(gAudioServerPlugInDriverRef);
    return gAudioServerPlugInDriverRef;
}
static HRESULT DellAudio_QueryInterface(void *driver, REFIID uuid, LPVOID *out) {
    if (!out)
        return E_POINTER;
    *out = NULL;
    if (driver != gAudioServerPlugInDriverRef)
        return E_NOINTERFACE;
    CFUUIDRef request = CFUUIDCreateFromUUIDBytes(NULL, uuid);
    if (!request)
        return E_NOINTERFACE;
    bool valid =
        CFEqual(request, IUnknownUUID) || CFEqual(request, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(request);
    if (!valid)
        return E_NOINTERFACE;
    DellAudio_AddRef(driver);
    *out = driver;
    return S_OK;
}
static ULONG DellAudio_AddRef(void *driver) {
    if (driver != gAudioServerPlugInDriverRef)
        return 0;
    UInt32 n = atomic_load(&refs);
    while (n < UINT32_MAX && !atomic_compare_exchange_weak(&refs, &n, n + 1)) {
    }
    return n == UINT32_MAX ? n : n + 1;
}
static ULONG DellAudio_Release(void *driver) {
    if (driver != gAudioServerPlugInDriverRef)
        return 0;
    UInt32 n = atomic_load(&refs);
    while (n && !atomic_compare_exchange_weak(&refs, &n, n - 1)) {
    }
    return n ? n - 1 : 0;
}
static OSStatus DellAudio_Initialize(Driver d, AudioServerPlugInHostRef h) {
    CHECK_DRIVER(d);
    if (!h || !h->PropertiesChanged)
        return kAudioHardwareIllegalOperationError;
    os_unfair_lock_lock(&control);
    mach_timebase_info(&timebase);
    da_anchor(&deviceClock, mach_absolute_time(), timebase.numer, timebase.denom);
    atomic_store(&host, h);
    os_unfair_lock_unlock(&control);
#ifdef DA_LIVE
    da_bridge_start();
#endif
    return noErr;
}
static void notify(ID id, UInt32 first, UInt32 second) {
    AudioServerPlugInHostRef h = atomic_load(&host);
    Address a[] = {{first, GLOBAL, 0}, {second, GLOBAL, 0}};
    if (h)
        h->PropertiesChanged(h, id, second ? 2 : 1, a);
}
void da_publish(bool show) {
    os_unfair_lock_lock(&control);
    bool old = atomic_exchange(&visible, show);
    if (!show)
        da_detach(false);
    os_unfair_lock_unlock(&control);
    if (old == show)
        return;
    notify(DA_PLUGIN, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyOwnedObjects);
    notify(DA_DEVICE, kAudioDevicePropertyDeviceIsAlive, 0);
}
uint64_t da_epoch(void) {
    return atomic_load(&epoch);
}
static bool quiet(void) {
    return muted || volume == 0 || !enabled;
}
#ifndef DA_LIVE
bool da_connect(Ring *r, bool confirmed) {
    os_unfair_lock_lock(&control);
    bool ok = visible && running && da_attach(r, da_epoch(), confirmed, quiet());
    os_unfair_lock_unlock(&control);
    return ok;
}
Ring *da_disconnect(void) {
    os_unfair_lock_lock(&control);
    Ring *old = da_detach(false);
    os_unfair_lock_unlock(&control);
    return old;
}
#else
// Prepare the next activation before HAL starts so a short first sound is retained.
uint64_t da_next_epoch(void) {
    os_unfair_lock_lock(&control);
    uint64_t next = da_epoch() + (!running);
    os_unfair_lock_unlock(&control);
    return next;
}
bool da_stage(Mapping *m) {
    os_unfair_lock_lock(&control);
    bool ok = visible && !livePage && da_attach(&m->ring, da_epoch() + (!running), true, quiet());
    if (ok) {
        livePage = m->page;
        atomic_store(&livePage->scalar, volume);
        atomic_store(&livePage->running, running > 0);
    }
    os_unfair_lock_unlock(&control);
    return ok;
}
void da_retire(void) {
    os_unfair_lock_lock(&control);
    if (livePage)
        da_revoke(&livePage->production);
    livePage = NULL;
    da_detach(false);
    os_unfair_lock_unlock(&control);
}
bool da_retired(void) {
    os_unfair_lock_lock(&control);
    bool result = da_link_idle();
    os_unfair_lock_unlock(&control);
    return result;
}
#endif
static OSStatus DellAudio_CreateDevice(Driver d, CFDictionaryRef desc,
                                       const AudioServerPlugInClientInfo *c, ID *out) {
    CHECK_DRIVER(d);
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus DellAudio_DestroyDevice(Driver d, ID id) {
    CHECK_DEVICE(d, id);
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus DellAudio_AddDeviceClient(Driver d, ID id, const AudioServerPlugInClientInfo *c) {
    CHECK_DEVICE(d, id);
    return c ? noErr : kAudioHardwareIllegalOperationError;
}
static OSStatus DellAudio_RemoveDeviceClient(Driver d, ID id, const AudioServerPlugInClientInfo *c) {
    return DellAudio_AddDeviceClient(d, id, c);
}
static OSStatus DellAudio_PerformDeviceConfigurationChange(Driver d, ID id, UInt64 change, void *info) {
    CHECK_DEVICE(d, id);
    return change == DA_RATE ? noErr : kAudioHardwareUnsupportedOperationError;
}
static OSStatus DellAudio_AbortDeviceConfigurationChange(Driver d, ID id, UInt64 change, void *info) {
    return DellAudio_PerformDeviceConfigurationChange(d, id, change, info);
}

static const AudioStreamBasicDescription format = {
    DA_RATE, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
typedef struct {
    UInt32 bytes;
    Boolean writable;
} Spec;
static OSStatus describe(Driver d, ID id, const Address *a, Spec *s) {
    CHECK_DRIVER(d);
    if (!a || !s)
        return kAudioHardwareIllegalOperationError;
    if (id < DA_PLUGIN || id > DA_MUTE)
        return kAudioHardwareBadObjectError;
    UInt32 k = a->mSelector, scope = a->mScope;
    if (a->mElement && !(id == DA_DEVICE && k == kAudioObjectPropertyElementName && a->mElement <= 2))
        return kAudioHardwareUnknownPropertyError;
    if (scope != GLOBAL && (id != DA_DEVICE || (scope != INPUT && scope != OUTPUT)))
        return kAudioHardwareUnknownPropertyError;
    *s = (Spec){sizeof(UInt32), false};
    if (scope == GLOBAL)
        switch (k) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
            return noErr;
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyManufacturer:
            s->bytes = sizeof(CFStringRef);
            return noErr;
        case kAudioObjectPropertyOwnedObjects:
            s->bytes = sizeof(ID) * (id == DA_PLUGIN ? (unsigned)visible : id == DA_DEVICE ? 3 : 0);
            return noErr;
        }
    if (id == DA_PLUGIN)
        switch (k) {
        case kAudioPlugInPropertyDeviceList:
            s->bytes = visible ? sizeof(ID) : 0;
            return noErr;
        case kAudioPlugInPropertyTranslateUIDToDevice:
            return noErr;
        case kAudioPlugInPropertyResourceBundle:
            s->bytes = sizeof(CFStringRef);
            return noErr;
        }
    if (id == DA_DEVICE) {
        switch (k) {
        case kAudioObjectPropertyOwnedObjects:
            s->bytes = scope == INPUT ? 0 : 3 * sizeof(ID);
            return noErr;
        case kAudioDevicePropertyStreams:
            s->bytes = scope == INPUT ? 0 : sizeof(ID);
            return noErr;
        case kAudioObjectPropertyControlList:
            s->bytes = scope == INPUT ? 0 : 2 * sizeof(ID);
            return noErr;
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertySafetyOffset:
            return noErr;
        }
        if (scope == OUTPUT)
            switch (k) {
            case kAudioObjectPropertyElementName:
                s->bytes = sizeof(CFStringRef);
                return noErr;
            case kAudioDevicePropertyPreferredChannelsForStereo:
                s->bytes = 2 * sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyPreferredChannelLayout:
                s->bytes = offsetof(AudioChannelLayout, mChannelDescriptions) +
                           2 * sizeof(AudioChannelDescription);
                return noErr;
            }
        if (scope == GLOBAL)
            switch (k) {
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID:
                s->bytes = sizeof(CFStringRef);
                return noErr;
            case kAudioDevicePropertyTransportType:
            case kAudioDevicePropertyRelatedDevices:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyDeviceIsRunning:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyZeroTimeStampPeriod:
                return noErr;
            case kAudioDevicePropertyNominalSampleRate:
                *s = (Spec){sizeof(Float64), true};
                return noErr;
            case kAudioDevicePropertyAvailableNominalSampleRates:
                s->bytes = sizeof(AudioValueRange);
                return noErr;
            }
    }
    if (id == DA_STREAM)
        switch (k) {
        case kAudioStreamPropertyIsActive:
            s->writable = true;
            return noErr;
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel:
        case kAudioStreamPropertyLatency:
            return noErr;
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
            *s = (Spec){sizeof format, true};
            return noErr;
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats:
            s->bytes = sizeof(AudioStreamRangedDescription);
            return noErr;
        }
    if (id == DA_VOLUME || id == DA_MUTE) {
        if (k == kAudioControlPropertyScope || k == kAudioControlPropertyElement)
            return noErr;
        if (id == DA_MUTE && k == kAudioBooleanControlPropertyValue) {
            s->writable = true;
            return noErr;
        }
        if (id == DA_VOLUME)
            switch (k) {
            case kAudioLevelControlPropertyScalarValue:
            case kAudioLevelControlPropertyDecibelValue:
                s->writable = true;
                return noErr;
            case kAudioLevelControlPropertyDecibelRange:
                s->bytes = sizeof(AudioValueRange);
                return noErr;
            case kAudioLevelControlPropertyConvertScalarToDecibels:
            case kAudioLevelControlPropertyConvertDecibelsToScalar:
                return noErr;
            }
    }
    return kAudioHardwareUnknownPropertyError;
}
static Boolean DellAudio_HasProperty(Driver d, ID id, pid_t pid, const Address *a) {
    Spec s;
    return !describe(d, id, a, &s);
}
static OSStatus DellAudio_IsPropertySettable(Driver d, ID id, pid_t pid, const Address *a,
                                             Boolean *out) {
    if (!out)
        return kAudioHardwareIllegalOperationError;
    Spec s;
    OSStatus e = describe(d, id, a, &s);
    if (!e)
        *out = s.writable;
    return e;
}
static OSStatus DellAudio_GetPropertyDataSize(Driver d, ID id, pid_t pid, const Address *a, UInt32 qn,
                                              const void *q, UInt32 *size) {
    if (!size || (qn && !q))
        return kAudioHardwareIllegalOperationError;
    Spec s;
    OSStatus e = describe(d, id, a, &s);
    if (!e)
        *size = s.bytes;
    return e;
}
static OSStatus DellAudio_GetPropertyData(Driver d, ID id, pid_t pid, const Address *a, UInt32 qn,
                                          const void *q, UInt32 bytes, UInt32 *size, void *out) {
    if (!size || (!q && qn))
        return kAudioHardwareIllegalOperationError;
    *size = 0;
    Spec s;
    OSStatus e = describe(d, id, a, &s);
    if (e)
        return e;
    if (!s.bytes)
        return noErr;
    if (!out)
        return kAudioHardwareIllegalOperationError;
    if (bytes < s.bytes)
        return kAudioHardwareBadPropertySizeError;
    UInt32 k = a->mSelector;
    static const UInt32 classes[] = {0,
                                     kAudioPlugInClassID,
                                     kAudioDeviceClassID,
                                     kAudioStreamClassID,
                                     kAudioVolumeControlClassID,
                                     kAudioMuteControlClassID};
    static const ID owned[] = {DA_STREAM, DA_VOLUME, DA_MUTE};
    UInt32 value = 0;
    CFStringRef str = NULL;
    AudioValueRange range = {DA_RATE, DA_RATE};
    AudioStreamRangedDescription ranged = {format, range};
    struct {
        AudioChannelLayoutTag tag;
        AudioChannelBitmap bitmap;
        UInt32 channels;
        AudioChannelDescription desc[2];
    } layout = {
        kAudioChannelLayoutTag_UseChannelDescriptions,
        0,
        2,
        {{.mChannelLabel = kAudioChannelLabel_Left}, {.mChannelLabel = kAudioChannelLabel_Right}}};
    const UInt32 stereo[] = {1, 2};
    double hz = DA_RATE;
    float scalar = volume;
    const void *data = &value;
    switch (k) {
    case kAudioObjectPropertyBaseClass:
        value = id == DA_VOLUME ? kAudioLevelControlClassID
                : id == DA_MUTE ? kAudioBooleanControlClassID
                                : kAudioObjectClassID;
        break;
    case kAudioObjectPropertyClass:
        value = classes[id];
        break;
    case kAudioObjectPropertyOwner:
        value = id == DA_PLUGIN ? kAudioObjectUnknown : id == DA_DEVICE ? DA_PLUGIN : DA_DEVICE;
        break;
    case kAudioObjectPropertyName:
        str = id == DA_PLUGIN   ? CFSTR("DellAudio")
              : id == DA_DEVICE ? CFSTR(DA_NAME)
              : id == DA_STREAM ? CFSTR("Stereo Output")
              : id == DA_VOLUME ? CFSTR("Volume")
                                : CFSTR("Mute");
        break;
    case kAudioObjectPropertyElementName:
        str = a->mElement == 1 ? CFSTR("Left") : a->mElement == 2 ? CFSTR("Right") : CFSTR("Main");
        break;
    case kAudioObjectPropertyManufacturer:
        str = CFSTR("arloor");
        break;
    case kAudioObjectPropertyOwnedObjects:
        if (id == DA_DEVICE)
            data = owned;
        else
            value = DA_DEVICE;
        break;
    case kAudioPlugInPropertyDeviceList:
    case kAudioDevicePropertyRelatedDevices:
        value = DA_DEVICE;
        break;
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        if (!q || qn != sizeof(CFStringRef))
            return kAudioHardwareBadPropertySizeError;
        CFStringRef uid;
        memcpy(&uid, q, sizeof uid);
        if (!uid || CFGetTypeID(uid) != CFStringGetTypeID())
            return kAudioHardwareIllegalOperationError;
        value = visible && CFEqual(uid, CFSTR(DA_UID)) ? DA_DEVICE : kAudioObjectUnknown;
        break;
    }
    case kAudioPlugInPropertyResourceBundle:
        str = CFSTR("");
        break;
    case kAudioDevicePropertyDeviceUID:
        str = CFSTR(DA_UID);
        break;
    case kAudioDevicePropertyModelUID:
        str = CFSTR(DA_MODEL);
        break;
    case kAudioDevicePropertyTransportType:
        value = kAudioDeviceTransportTypeVirtual;
        break;
    case kAudioDevicePropertyDeviceIsAlive:
        value = visible;
        break;
    case kAudioDevicePropertyDeviceIsRunning:
        value = running > 0;
        break;
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        value = a->mScope != INPUT;
        break;
    case kAudioDevicePropertyStreams:
        value = DA_STREAM;
        break;
    case kAudioObjectPropertyControlList:
        data = owned + 1;
        break;
    case kAudioDevicePropertyNominalSampleRate:
        data = &hz;
        break;
    case kAudioDevicePropertyAvailableNominalSampleRates:
        data = &range;
        break;
    case kAudioDevicePropertyPreferredChannelsForStereo:
        data = stereo;
        break;
    case kAudioDevicePropertyPreferredChannelLayout:
        data = &layout;
        break;
    case kAudioDevicePropertyZeroTimeStampPeriod:
        value = DA_PERIOD;
        break;
    case kAudioStreamPropertyIsActive:
        value = enabled;
        break;
    case kAudioStreamPropertyTerminalType:
        value = kAudioStreamTerminalTypeSpeaker;
        break;
    case kAudioStreamPropertyStartingChannel:
        value = 1;
        break;
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
        data = &format;
        break;
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats:
        data = &ranged;
        break;
    case kAudioControlPropertyScope:
        value = OUTPUT;
        break;
    case kAudioBooleanControlPropertyValue:
        value = muted;
        break;
    case kAudioLevelControlPropertyScalarValue:
        data = &scalar;
        break;
    case kAudioLevelControlPropertyDecibelValue:
        scalar = da_db(scalar);
        data = &scalar;
        break;
    case kAudioLevelControlPropertyDecibelRange:
        range = (AudioValueRange){-96, 0};
        data = &range;
        break;
    case kAudioLevelControlPropertyConvertScalarToDecibels:
    case kAudioLevelControlPropertyConvertDecibelsToScalar: {
        memcpy(&scalar, out, sizeof scalar);
        bool toDB = k == kAudioLevelControlPropertyConvertScalarToDecibels;
        if (!isfinite(scalar) || (toDB ? (scalar < 0 || scalar > 1) : (scalar < -96 || scalar > 0)))
            return kAudioHardwareIllegalOperationError;
        scalar = toDB ? da_db(scalar) : da_scalar(scalar);
        data = &scalar;
        break;
    }
    default:
        break; // zero-valued direction, latency, offset, clock domain, hidden and main element
    }
    if (str) {
        CFRetain(str);
        data = &str;
    }
    memcpy(out, data, s.bytes);
    *size = s.bytes;
    return noErr;
}
static OSStatus DellAudio_SetPropertyData(Driver d, ID id, pid_t pid, const Address *a, UInt32 qn,
                                          const void *q, UInt32 bytes, const void *in) {
    Spec s;
    OSStatus e = describe(d, id, a, &s);
    if (e)
        return e;
    if (!s.writable || !in || (qn && !q))
        return kAudioHardwareIllegalOperationError;
    if (bytes != s.bytes)
        return kAudioHardwareBadPropertySizeError;
    UInt32 k = a->mSelector;
    if (k == kAudioDevicePropertyNominalSampleRate) {
        Float64 hz;
        memcpy(&hz, in, sizeof hz);
        return hz == DA_RATE ? noErr : kAudioHardwareIllegalOperationError;
    }
    if (k == kAudioStreamPropertyVirtualFormat || k == kAudioStreamPropertyPhysicalFormat)
        return memcmp(&format, in, sizeof format) ? kAudioDeviceUnsupportedFormatError : noErr;
    UInt32 flag;
    float x;
    memcpy(&flag, in, sizeof flag);
    memcpy(&x, in, sizeof x);
    if (id == DA_VOLUME) {
        bool db = k == kAudioLevelControlPropertyDecibelValue;
        if (!isfinite(x) || (db ? (x < -96 || x > 0) : (x < 0 || x > 1)))
            return kAudioHardwareIllegalOperationError;
        if (db)
            x = da_scalar(x);
    } else if (flag > 1)
        return kAudioHardwareIllegalOperationError;
    os_unfair_lock_lock(&control);
    bool changed;
    if (id == DA_VOLUME)
        changed = atomic_exchange(&volume, x) != x;
    else if (id == DA_MUTE)
        changed = atomic_exchange(&muted, flag) != flag;
    else
        changed = atomic_exchange(&enabled, flag) != flag;
#ifdef DA_LIVE
    if (changed && livePage) {
        atomic_store(&livePage->scalar, volume);
        // StopIO detached the producer, but the consumer may still be draining.
        // Keep the final mute fence live until the entire mapping is retired.
        da_mute(&livePage->production, quiet());
    }
#endif
    if (changed)
        da_link_quiet(quiet());
    os_unfair_lock_unlock(&control);
    if (changed) {
        if (id == DA_VOLUME)
            notify(id, kAudioLevelControlPropertyScalarValue, kAudioLevelControlPropertyDecibelValue);
        else
            notify(id, k, 0);
    }
    return noErr;
}

static OSStatus transition(Driver d, ID id, UInt32 client, bool start) {
    CHECK_DEVICE(d, id);
    os_unfair_lock_lock(&control);
    const unsigned len = sizeof clients / sizeof clients[0];
    unsigned slot = len;
    for (unsigned i = 0; i < len; i++) {
        if (clients[i].count && clients[i].client == client) {
            slot = i;
            break;
        }
        if (!clients[i].count && start)
            slot = i;
    }
    if (slot == len || (start && (!visible || running == UINT32_MAX || !host))) {
        os_unfair_lock_unlock(&control);
        return kAudioHardwareIllegalOperationError;
    }
    bool edge;
    if (start) {
        clients[slot].client = client;
        clients[slot].count++;
        edge = !running;
        if (edge) {
            atomic_fetch_add(&epoch, 1);
            da_anchor(&deviceClock, mach_absolute_time(), timebase.numer, timebase.denom);
        }
        atomic_fetch_add(&running, 1);
    } else {
        clients[slot].count--;
        edge = atomic_fetch_sub(&running, 1) == 1;
        if (edge) {
            da_detach(true);
            atomic_fetch_add(&epoch, 1);
        }
    }
#ifdef DA_LIVE
    if (edge && livePage) {
        // A rapid new Start must never render the prior epoch's tail.
        if (start && livePage->production.header.streamEpoch != da_epoch())
            da_revoke(&livePage->production);
        atomic_store(&livePage->running, running > 0);
    }
#endif
    os_unfair_lock_unlock(&control);
    if (edge) {
        notify(DA_DEVICE, kAudioDevicePropertyDeviceIsRunning, 0);
#ifdef DA_LIVE
        da_bridge_change();
#endif
    }
    return noErr;
}
static OSStatus DellAudio_StartIO(Driver d, ID id, UInt32 client) {
    return transition(d, id, client, true);
}
static OSStatus DellAudio_StopIO(Driver d, ID id, UInt32 client) {
    return transition(d, id, client, false);
}

// Realtime entry points. No client HAL or control lock below this line.
static OSStatus DellAudio_GetZeroTimeStamp(Driver d, ID id, UInt32 client, Float64 *sample,
                                           UInt64 *ticks, UInt64 *seed) {
    CHECK_DEVICE(d, id);
    return da_timestamp(&deviceClock, mach_absolute_time(), sample, ticks, seed)
               ? noErr
               : kAudioHardwareIllegalOperationError;
}
static OSStatus DellAudio_WillDoIOOperation(Driver d, ID id, UInt32 client, UInt32 op, Boolean *will,
                                            Boolean *inPlace) {
    CHECK_DEVICE(d, id);
    if (!will || !inPlace)
        return kAudioHardwareIllegalOperationError;
    *will = op == kAudioServerPlugInIOOperationWriteMix;
    *inPlace = *will;
    return noErr;
}
static OSStatus DellAudio_BeginIOOperation(Driver d, ID id, UInt32 client, UInt32 op, UInt32 n,
                                           const AudioServerPlugInIOCycleInfo *cycle) {
    CHECK_DEVICE(d, id);
    if (op == kAudioServerPlugInIOOperationThread || op == kAudioServerPlugInIOOperationCycle)
        return noErr;
    if (op != kAudioServerPlugInIOOperationWriteMix)
        return kAudioHardwareUnsupportedOperationError;
    return !cycle || !n || n > DA_MAX_BLOCK ? kAudioHardwareIllegalOperationError : noErr;
}
static OSStatus DellAudio_DoIOOperation(Driver d, ID id, ID stream, UInt32 client, UInt32 op, UInt32 n,
                                        const AudioServerPlugInIOCycleInfo *cycle, void *main,
                                        void *secondary) {
    CHECK_DEVICE(d, id);
    if (stream != DA_STREAM)
        return kAudioHardwareBadObjectError;
    if (op != kAudioServerPlugInIOOperationWriteMix)
        return kAudioHardwareUnsupportedOperationError;
    if (!cycle || !n || n > DA_MAX_BLOCK || !main || !isfinite(cycle->mOutputTime.mSampleTime))
        return kAudioHardwareIllegalOperationError;
    uint64_t e = da_epoch();
    da_mix(main, n, cycle->mOutputTime.mSampleTime, cycle->mOutputTime.mHostTime,
           running && visible && enabled ? e : 0);
    return noErr;
}
static OSStatus DellAudio_EndIOOperation(Driver d, ID id, UInt32 client, UInt32 op, UInt32 n,
                                         const AudioServerPlugInIOCycleInfo *cycle) {
    return DellAudio_BeginIOOperation(d, id, client, op, n, cycle);
}
