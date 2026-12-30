#include "../Test.h"
#include "../../Driver/DellAudio.h"
#include "../../Shared/Clock.h"
#include <math.h>
#include <string.h>

// Deliberately violate the SDK nullability annotations to test defensive error returns.
#pragma clang diagnostic ignored "-Wnonnull"

typedef AudioObjectPropertyAddress Address;
#define G kAudioObjectPropertyScopeGlobal
#define O kAudioObjectPropertyScopeOutput
#define I kAudioObjectPropertyScopeInput
#define A(k) (&(Address){k, G, 0})
#define PUT(id, k, v) (*d)->SetPropertyData(d, id, 0, A(k), 0, NULL, sizeof(v), &(v))
#define GET(id, k, v) (*d)->GetPropertyData(d, id, 0, A(k), 0, NULL, sizeof(v), &bytes, &(v))
#define MIX(k, n, c, p) (*d)->DoIOOperation(d, DA_DEVICE, DA_STREAM, 9, k, n, c, p, NULL)
#define WRITE kAudioServerPlugInIOOperationWriteMix

static AudioServerPlugInDriverRef d;
static UInt32 bytes, events[6], last[2], addresses;
static OSStatus changed(AudioServerPlugInHostRef h, AudioObjectID id, UInt32 n, const Address *a) {
    CHECK(h && id >= 1 && id <= 5 && n && n <= 2);
    events[id]++;
    addresses = n;
    for (unsigned i = 0; i < n; i++) {
        CHECK(a[i].mScope == G && !a[i].mElement && (*d)->HasProperty(d, id, 0, a + i));
        last[i] = a[i].mSelector;
    }
    return noErr;
}
static const AudioServerPlugInHostInterface fake = {.PropertiesChanged = changed};

static void factory(void) {
    CHECK(!DellAudio_Create(NULL, NULL));
    CHECK(!DellAudio_Create(NULL, IUnknownUUID));
    d = DellAudio_Create(NULL, kAudioServerPlugInTypeUUID);
    CHECK(d && *d && !(*d)->_reserved);
    CHECK((*d)->AddRef(d) == 2 && (*d)->Release(d) == 1);
    void *object = NULL;
    OK((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(IUnknownUUID), &object));
    CHECK(object == d && (*d)->Release(d) == 1);
    OK((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &object));
    CHECK(object == d && (*d)->Release(d) == 1);
    REJECT((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(kAudioServerPlugInTypeUUID), &object));
    CHECK(!object);
    REJECT((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(IUnknownUUID), NULL));
    REJECT((*d)->Initialize(NULL, &fake));
    REJECT((*d)->Initialize(d, NULL));
    OK((*d)->Initialize(d, &fake));
    AudioServerPlugInClientInfo client = {.mClientID = 9};
    OK((*d)->AddDeviceClient(d, DA_DEVICE, &client));
    OK((*d)->RemoveDeviceClient(d, DA_DEVICE, &client));
    REJECT((*d)->AddDeviceClient(d, DA_DEVICE, NULL));
    REJECT((*d)->CreateDevice(d, NULL, NULL, NULL));
    REJECT((*d)->DestroyDevice(d, DA_DEVICE));
    REJECT((*d)->PerformDeviceConfigurationChange(d, DA_DEVICE, 44100, NULL));
    REJECT((*d)->AbortDeviceConfigurationChange(d, DA_DEVICE, 96000, NULL));
    OK((*d)->PerformDeviceConfigurationChange(d, DA_DEVICE, 48000, NULL));
}
static void expect(UInt32 id, UInt32 key, UInt32 scope, const void *value, UInt32 n) {
    Address a = {key, scope, 0};
    CHECK((*d)->HasProperty(d, id, 0, &a));
    OK((*d)->GetPropertyDataSize(d, id, 0, &a, 0, NULL, &bytes));
    CHECK(bytes == n && n <= 128);
    unsigned char output[129] = {0};
    if (n)
        REJECT((*d)->GetPropertyData(d, id, 0, &a, 0, NULL, n - 1, &bytes, output));
    OK((*d)->GetPropertyData(d, id, 0, &a, 0, NULL, n, &bytes, output));
    CHECK(bytes == n && !output[n] && (!n || !memcmp(output, value, n)));
}
static void topology(void) {
    UInt32 ids[] = {2, 3, 4, 5},
           classes[] = {kAudioPlugInClassID, kAudioDeviceClassID, kAudioStreamClassID,
                        kAudioVolumeControlClassID, kAudioMuteControlClassID};
    UInt32 owners[] = {0, 1, 2, 2, 2}, value = 0;
    for (unsigned id = 1; id <= 5; id++) {
        expect(id, kAudioObjectPropertyClass, G, classes + id - 1, 4);
        expect(id, kAudioObjectPropertyOwner, G, owners + id - 1, 4);
        expect(id, kAudioObjectPropertyOwnedObjects, G, ids + (id != 1), id == 1 ? 4 : id == 2 ? 12 : 0);
        REJECT(PUT(id, kAudioObjectPropertyOwner, value));
        CHECK(!(*d)->HasProperty(d, id, 0, A('zzz!')));
        REJECT(GET(id, 'zzz!', value));
    }
    expect(1, kAudioPlugInPropertyDeviceList, G, ids, 4);
    expect(2, kAudioObjectPropertyOwnedObjects, O, ids + 1, 12);
    expect(2, kAudioObjectPropertyOwnedObjects, I, NULL, 0);
    expect(2, kAudioDevicePropertyStreams, G, ids + 1, 4);
    expect(2, kAudioDevicePropertyStreams, O, ids + 1, 4);
    expect(2, kAudioDevicePropertyStreams, I, NULL, 0);
    // HAL can report a property as present even when the scoped read fails.
    // Exercise discovery and the actual data read on all three scopes.
    const UInt32 scopes[] = {G, O, I};
    const UInt32 transport = kAudioDeviceTransportTypeVirtual, zero = 0, alive = 1;
    for (unsigned i = 0; i < sizeof scopes / sizeof scopes[0]; i++) {
        expect(DA_DEVICE, kAudioDevicePropertyTransportType, scopes[i], &transport, sizeof transport);
        expect(DA_DEVICE, kAudioDevicePropertyIsHidden, scopes[i], &zero, sizeof zero);
        expect(DA_DEVICE, kAudioDevicePropertyClockDomain, scopes[i], &zero, sizeof zero);
        expect(DA_DEVICE, kAudioDevicePropertyDeviceIsAlive, scopes[i], &alive, sizeof alive);
        Address type = {kAudioDevicePropertyTransportType, scopes[i], 0};
        Boolean settable = true;
        OK((*d)->IsPropertySettable(d, DA_DEVICE, 0, &type, &settable));
        CHECK(!settable);
        Address model = {kAudioDevicePropertyModelUID, scopes[i], 0};
        CFStringRef modelUID = NULL;
        OK((*d)->GetPropertyData(d, DA_DEVICE, 0, &model, 0, NULL, sizeof modelUID, &bytes, &modelUID));
        CHECK(bytes == sizeof modelUID && modelUID && CFEqual(modelUID, CFSTR(DA_MODEL)));
        CFRelease(modelUID);
    }
    Address invalidScope = {kAudioDevicePropertyTransportType, 'bad!', 0};
    CHECK(!(*d)->HasProperty(d, DA_DEVICE, 0, &invalidScope));
    Address inputRate = {kAudioDevicePropertyNominalSampleRate, I, 0};
    CHECK(!(*d)->HasProperty(d, DA_DEVICE, 0, &inputRate));
    expect(2, kAudioObjectPropertyControlList, G, ids + 2, 8);
    expect(2, kAudioObjectPropertyControlList, I, NULL, 0);
    expect(3, kAudioStreamPropertyDirection, G, &value, 4);
    value = O;
    for (unsigned id = 4; id <= 5; id++)
        expect(id, kAudioControlPropertyScope, G, &value, 4);
    value = 1;
    expect(2, kAudioDevicePropertyDeviceCanBeDefaultDevice, O, &value, 4);
    expect(2, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, O, &value, 4);
    value = 0;
    expect(2, kAudioDevicePropertyDeviceCanBeDefaultDevice, I, &value, 4);
    CFStringRef text;
    OK(GET(2, kAudioObjectPropertyName, text));
    CHECK(CFEqual(text, CFSTR(DA_NAME)));
    CFRelease(text);
    OK(GET(2, kAudioDevicePropertyModelUID, text));
    CHECK(CFEqual(text, CFSTR(DA_MODEL)));
    CFRelease(text);
    OK(GET(2, kAudioDevicePropertyDeviceUID, text));
    CHECK(CFEqual(text, CFSTR(DA_UID)));
    OK((*d)->GetPropertyData(d, 1, 0, A(kAudioPlugInPropertyTranslateUIDToDevice), sizeof text, &text, 4,
                             &bytes, &value));
    CHECK(value == 2);
    CFRelease(text);
    text = CFSTR("another.uid");
    OK((*d)->GetPropertyData(d, 1, 0, A(kAudioPlugInPropertyTranslateUIDToDevice), sizeof text, &text, 4,
                             &bytes, &value));
    CHECK(value == 0);
    REJECT(GET(1, kAudioPlugInPropertyTranslateUIDToDevice, value));
    CHECK(!(*d)->HasProperty(d, 2, 0, NULL) &&
          !(*d)->HasProperty(NULL, 2, 0, A(kAudioObjectPropertyName)));
    REJECT(GET(99, kAudioObjectPropertyClass, value));
    REJECT((*d)->GetPropertyDataSize(d, 2, 0, NULL, 0, NULL, &bytes));
    REJECT((*d)->GetPropertyDataSize(d, 2, 0, A(kAudioObjectPropertyName), 0, NULL, NULL));
    REJECT((*d)->GetPropertyData(d, 2, 0, A(kAudioObjectPropertyClass), 0, NULL, 4, &bytes, NULL));
    REJECT((*d)->GetPropertyData(d, 2, 0, A(kAudioObjectPropertyClass), 0, NULL, 4, NULL, &value));
    REJECT((*d)->SetPropertyData(d, 4, 0, A(kAudioLevelControlPropertyScalarValue), 0, NULL, 4, NULL));
    REJECT((*d)->SetPropertyData(d, 4, 0, A(kAudioLevelControlPropertyScalarValue), 0, NULL, 1, &value));
    REJECT((*d)->IsPropertySettable(d, 2, 0, A(kAudioObjectPropertyClass), NULL));
    Boolean writable = true;
    OK((*d)->IsPropertySettable(d, 2, 0, A(kAudioObjectPropertyClass), &writable));
    CHECK(!writable);
    OK((*d)->IsPropertySettable(d, 4, 0, A(kAudioLevelControlPropertyScalarValue), &writable));
    CHECK(writable);
    da_publish(false);
    da_publish(false);
    expect(1, kAudioPlugInPropertyDeviceList, G, NULL, 0);
    REJECT((*d)->StartIO(d, 2, 9));
    CHECK(events[1] == 1 && events[2] == 1);
    da_publish(true);
    CHECK(events[1] == 2 && events[2] == 2);
    expect(1, kAudioPlugInPropertyDeviceList, G, ids, 4);
}
static void formats(void) {
    double hz = 48000;
    expect(2, kAudioDevicePropertyNominalSampleRate, G, &hz, 8);
    OK(PUT(2, kAudioDevicePropertyNominalSampleRate, hz));
    hz = 44100;
    REJECT(PUT(2, kAudioDevicePropertyNominalSampleRate, hz));
    AudioStreamRangedDescription spec = {
        {48000, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0},
        {48000, 48000}};
    expect(2, kAudioDevicePropertyAvailableNominalSampleRates, G, &spec.mSampleRateRange,
           sizeof(AudioValueRange));
    expect(3, kAudioStreamPropertyAvailableVirtualFormats, G, &spec, sizeof spec);
    expect(3, kAudioStreamPropertyAvailablePhysicalFormats, G, &spec, sizeof spec);
    expect(3, kAudioStreamPropertyVirtualFormat, G, &spec.mFormat, sizeof spec.mFormat);
    expect(3, kAudioStreamPropertyPhysicalFormat, G, &spec.mFormat, sizeof spec.mFormat);
    OK(PUT(3, kAudioStreamPropertyVirtualFormat, spec.mFormat));
    spec.mFormat.mChannelsPerFrame = 1;
    REJECT(PUT(3, kAudioStreamPropertyVirtualFormat, spec.mFormat));
    spec.mFormat.mChannelsPerFrame = 2;
    spec.mFormat.mSampleRate = 96000;
    REJECT(PUT(3, kAudioStreamPropertyPhysicalFormat, spec.mFormat));
}
static void controls(void) {
    float scalar, db;
    UInt32 mute;
    OK(GET(4, kAudioLevelControlPropertyScalarValue, scalar));
    CHECK(scalar == 0);
    OK(GET(5, kAudioBooleanControlPropertyValue, mute));
    CHECK(mute == 1);
    for (unsigned i = 0; i <= 1000; i++) {
        db = scalar = i / 1000.f;
        OK(GET(4, kAudioLevelControlPropertyConvertScalarToDecibels, db));
        CHECK(fabs(db - (i == 0 ? -96 : 20 * log10(scalar))) < 0.00001);
        OK(GET(4, kAudioLevelControlPropertyConvertDecibelsToScalar, db));
        CHECK(fabs(db - scalar) < 1e-6);
    }
    scalar = .686;
    OK(PUT(4, kAudioLevelControlPropertyScalarValue, scalar));
    OK(PUT(4, kAudioLevelControlPropertyScalarValue, scalar));
    CHECK(events[4] == 1 && addresses == 2 && last[0] == kAudioLevelControlPropertyScalarValue &&
          last[1] == kAudioLevelControlPropertyDecibelValue);
    db = -6.0206;
    OK(PUT(4, kAudioLevelControlPropertyDecibelValue, db));
    OK(GET(4, kAudioLevelControlPropertyScalarValue, scalar));
    CHECK(fabs(scalar - .5) < 1e-6);
    float bad[] = {-1, 1.01, NAN, INFINITY, -INFINITY};
    for (int i = 0; i < 5; i++)
        REJECT(PUT(4, kAudioLevelControlPropertyScalarValue, bad[i]));
    mute = 0;
    OK(PUT(5, kAudioBooleanControlPropertyValue, mute));
    OK(PUT(5, kAudioBooleanControlPropertyValue, mute));
    CHECK(events[4] == 2 && events[5] == 1 && addresses == 1 &&
          last[0] == kAudioBooleanControlPropertyValue);
    mute = 2;
    REJECT(PUT(5, kAudioBooleanControlPropertyValue, mute));
}
static void timestamps(void) {
    DeviceClock c = {0};
    double sample = 0;
    uint64_t host = 0, seed = 0;
    da_anchor(&c, 100, 125, 3);
    CHECK(da_timestamp(&c, 100, &sample, &host, &seed) && !sample && host == 100 && seed == 1);
    CHECK(da_timestamp(&c, 100 + 24000000ull * 86400, &sample, &host, &seed));
    CHECK(sample == 48000. * 86400 && host == 100 + 24000000ull * 86400);
    da_anchor(&c, 200, 1, 1);
    CHECK(da_timestamp(&c, 200 + 64000000, &sample, &host, &seed));
    CHECK(sample == 3072 && host == 64000200 && seed == 2);
    atomic_store(&c.stamp, 5);
    CHECK(!da_timestamp(&c, 1000, &sample, &host, &seed));
    REJECT((*d)->GetZeroTimeStamp(d, 2, 9, NULL, &host, &seed));
    UInt64 before;
    OK((*d)->GetZeroTimeStamp(d, 2, 9, &sample, &before, &seed));
    OK((*d)->GetZeroTimeStamp(d, 2, 9, &sample, &host, &seed));
    CHECK(host >= before);
}
static Production p;
static Feedback f;
static void io(void) {
    AudioServerPlugInIOCycleInfo cycle = {.mOutputTime = {.mSampleTime = 123.5, .mHostTime = 456}};
    Frame data[] = {{.25f, -.75f}, {.0625f, .5f}}, result[2];
    Boolean will, place;
    OK((*d)->WillDoIOOperation(d, 2, 9, WRITE, &will, &place));
    CHECK(will && place);
    OK((*d)->WillDoIOOperation(d, 2, 9, kAudioServerPlugInIOOperationReadInput, &will, &place));
    CHECK(!will);
    REJECT((*d)->WillDoIOOperation(d, 2, 9, WRITE, NULL, &place));
    REJECT((*d)->DoIOOperation(d, 2, 4, 9, WRITE, 2, &cycle, data, NULL));
    REJECT(MIX(WRITE, 2, NULL, data));
    REJECT(MIX(WRITE, 0, &cycle, data));
    REJECT(MIX(WRITE, DA_MAX_BLOCK + 1, &cycle, data));
    REJECT(MIX(WRITE, 2, &cycle, NULL));
    REJECT(MIX(kAudioServerPlugInIOOperationReadInput, 2, &cycle, data));
    REJECT((*d)->StopIO(d, 2, 9));
    OK(MIX(WRITE, 2, &cycle, data));
    CHECK(da_dropped() == 2);
    UInt32 notices = events[2];
    OK((*d)->StartIO(d, 2, 9));
    uint64_t e = da_epoch();
    OK((*d)->StartIO(d, 2, 9));
    OK((*d)->StartIO(d, 2, 10));
    CHECK(da_epoch() == e && events[2] == notices + 1);
    UInt32 one = 1;
    expect(2, kAudioDevicePropertyDeviceIsRunning, G, &one, 4);
    Ring w, r;
    da_init(&p, &f, 1, e);
    CHECK(da_bind(&w, &p, sizeof p, &f, sizeof f, 1, e));
    r = w;
    CHECK(!da_connect(&w, false));
    OK(MIX(WRITE, 2, &cycle, data));
    CHECK(da_dropped() == 4);
    CHECK(da_connect(&w, true));
    OK((*d)->BeginIOOperation(d, 2, 9, WRITE, 2, &cycle));
    OK(MIX(WRITE, 2, &cycle, data));
    OK((*d)->EndIOOperation(d, 2, 9, WRITE, 2, &cycle));
    OK(da_pull(&r, result, 2));
    CHECK(!memcmp(result, data, sizeof data));
    CHECK(r.stamp.sampleTime == 123.5 && r.stamp.hostTime == 456 && r.stamp.frameCount == 2);
    UInt32 zero = 0;
    OK(PUT(3, kAudioStreamPropertyIsActive, zero));
    OK(MIX(WRITE, 2, &cycle, data));
    OK(PUT(3, kAudioStreamPropertyIsActive, one));
    OK(PUT(5, kAudioBooleanControlPropertyValue, one));
    OK(MIX(WRITE, 2, &cycle, data));
    CHECK(da_dropped() == 8 && atomic_load(&p.written) == 2);
    OK(PUT(5, kAudioBooleanControlPropertyValue, zero));
    OK(MIX(WRITE, 2, &cycle, data));
    REJECT((*d)->StopIO(d, 2, 11));
    OK((*d)->StopIO(d, 2, 9));
    OK((*d)->StopIO(d, 2, 10));
    CHECK(da_epoch() == e && events[2] == notices + 1);
    OK((*d)->StopIO(d, 2, 9));
    CHECK(da_epoch() == e + 1 && events[2] == notices + 2 && atomic_load(&p.finished));
    OK(da_pull(&r, result, 2));
    CHECK(!memcmp(result, data, sizeof data));
    expect(2, kAudioDevicePropertyDeviceIsRunning, G, &zero, 4);
    REJECT((*d)->StopIO(d, 2, 9));
    OK((*d)->StartIO(d, 2, 9));
    CHECK(!da_connect(&w, true));
    da_init(&p, &f, 2, da_epoch());
    CHECK(da_bind(&w, &p, sizeof p, &f, sizeof f, 2, da_epoch()) && da_connect(&w, true));
    CHECK(da_disconnect() == &w && da_link_idle() && !da_open(&w));
    OK((*d)->StopIO(d, 2, 9));
    for (unsigned i = 0; i < 1000; i++) {
        OK((*d)->StartIO(d, 2, i));
        OK((*d)->StopIO(d, 2, i));
    }
}
int main(void) {
    factory();
    topology();
    formats();
    controls();
    timestamps();
    io();
    CHECK((*d)->Release(d) == 0 && (*d)->Release(d) == 0);
    printf("PASS DriverHost checks=%lu transitions=%u discarded_frames=%llu\n", checks, events[2],
           da_dropped());
}
