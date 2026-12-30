// A virtual-only IOProc model. Refuses every object except the synthetic
// virtual ID. No platform audio symbols are imported by this process.
#include "../../Live/Output.h"
#include <assert.h>
#include <stdio.h>
#include <pthread.h>
#include <math.h>
enum { VIRTUAL = 235 };
static Mapping writer, reader;
static AudioDeviceIOProc callback;
static void *context;
static pthread_t producer;
static _Atomic bool active;
static bool scale;
extern bool calibrate(Mapping *, AudioDeviceID);
bool virtual_ok(AudioDeviceID id, bool zero) {
    return id == VIRTUAL && (!zero || (atomic_load(&writer.page->production.muted) &&
                                       !atomic_load(&writer.page->scalar)));
}
OSStatus AudioObjectSetPropertyData(AudioObjectID obj, const AudioObjectPropertyAddress *a, UInt32 size,
                                    const void *q, UInt32 bytes, const void *ptr) {
    assert(obj == VIRTUAL && bytes == 4 && ptr && a->mScope == kAudioObjectPropertyScopeOutput);
    if (a->mSelector == kAudioDevicePropertyMute)
        da_mute(&writer.page->production, *(const UInt32 *)ptr != 0);
    else {
        assert(a->mSelector == kAudioDevicePropertyVolumeScalar);
        atomic_store(&writer.page->scalar, *(const float *)ptr);
    }
    return 0;
}
OSStatus AudioDeviceCreateIOProcID(AudioDeviceID obj, AudioDeviceIOProc cb, void *ctx,
                                   AudioDeviceIOProcID *id) {
    assert(obj == VIRTUAL && !callback);
    callback = cb;
    context = ctx;
    *id = cb;
    return 0;
}
OSStatus AudioDeviceDestroyIOProcID(AudioDeviceID obj, AudioDeviceIOProcID id) {
    assert(obj == VIRTUAL && id == callback && !atomic_load(&active));
    callback = NULL;
    context = NULL;
    return 0;
}
static void *pump(void *arg) {
    uint32_t start = 0;
    while (atomic_load(&active)) {
        Frame data[480];
        AudioBufferList buffers = {1, {{2, sizeof data, data}}};
        AudioTimeStamp ts = {.mSampleTime = start, .mHostTime = start + 1};
        AudioBufferList empty = {0};
        assert(!callback(VIRTUAL, &ts, &empty, &ts, &buffers, &ts, context));
        float level = atomic_load(&writer.page->scalar);
        for (unsigned i = 0; i < 480; i++) {
            assert(fabs(data[i].l) <= .001001 && data[i].l == -data[i].r);
            if (scale) {
                data[i].l *= level;
                data[i].r *= level;
            }
        }
        RingResult result = da_push(&writer.ring, data, 480, start, start + 1);
        assert(result == DA_OK || result == DA_QUIET);
        start += 480;
        usleep(3000);
    }
    return NULL;
}
OSStatus AudioDeviceStart(AudioDeviceID obj, AudioDeviceIOProcID id) {
    assert(obj == VIRTUAL && id == callback);
    atomic_store(&active, true);
    return pthread_create(&producer, NULL, pump, NULL);
}
OSStatus AudioDeviceStop(AudioDeviceID obj, AudioDeviceIOProcID id) {
    assert(obj == VIRTUAL && id == callback);
    atomic_store(&active, false);
    return pthread_join(producer, NULL);
}
int main(void) {
    for (unsigned i = 0; i < 2; i++) {
        xpc_object_t msg = offer_mapping(&writer, i + 1, 1);
        assert(msg && accept_mapping(&reader, msg));
        xpc_release(msg);
        scale = i == 1;
        assert(!calibrate(&reader, 7));
        assert(calibrate(&reader, VIRTUAL) == !scale);
        assert(virtual_ok(VIRTUAL, true) && !callback);
        unmap_pair(&reader);
        unmap_pair(&writer);
    }
    puts("PASS virtual-only gain oracle: both unity points, prior scaling rejected, zero/mute on "
         "success and failure");
}
