// Explicit opt-in only, after B0. Exclusively address the project's virtual
// output. No physical output unit exists in this mode. Never follow a default.
#include "Output.h"
#include <math.h>
#include <stdio.h>
static _Atomic bool enabled;
static _Atomic uint32_t failed;
static double phase;
static OSStatus provide(AudioDeviceID id, const AudioTimeStamp *now, const AudioBufferList *input,
                        const AudioTimeStamp *inTime, AudioBufferList *output,
                        const AudioTimeStamp *outTime, void *ctx) {
    if (!output)
        return kAudio_ParamError;
    for (unsigned i = 0; i < output->mNumberBuffers; i++) {
        AudioBuffer *b = &output->mBuffers[i];
        if (b->mData)
            memset(b->mData, 0, b->mDataByteSize);
    }
    if (!atomic_load(&enabled))
        return noErr;
    if (id != *(AudioDeviceID *)ctx || !output->mNumberBuffers || output->mNumberBuffers > 2)
        goto bad;
    unsigned ch = output->mNumberBuffers == 1 ? 2 : 1;
    unsigned n = output->mBuffers[0].mDataByteSize / (4 * ch);
    if (!n || n > DA_MAX_BLOCK)
        goto bad;
    for (unsigned i = 0; i < output->mNumberBuffers; i++) {
        AudioBuffer *b = &output->mBuffers[i];
        if (!b->mData || b->mNumberChannels != ch || b->mDataByteSize != n * 4 * ch)
            goto bad;
    }
    float *left = output->mBuffers[0].mData;
    float *right = ch == 1 ? output->mBuffers[1].mData : left + 1;
    for (unsigned i = 0; i < n; i++) {
        left[ch * i] = .001 * sin(phase);
        right[ch * i] = -.001 * sin(phase);
        phase += 2 * M_PI / 48;
        if (phase >= 2 * M_PI)
            phase -= 2 * M_PI;
    }
    return noErr;
bad:
    atomic_store(&failed, 1);
    return kAudio_ParamError;
}
static bool control(AudioDeviceID id, UInt32 key, const void *value) {
    if (!virtual_ok(id, false))
        return false;
    AudioObjectPropertyAddress addr = {key, kAudioObjectPropertyScopeOutput, 0};
    return AudioObjectSetPropertyData(id, &addr, 0, NULL, 4, value) == 0;
}
static bool measure(Mapping *m, AudioDeviceID id, float scalar) {
    UInt32 off = 0;
    if (!control(id, kAudioDevicePropertyVolumeScalar, &scalar) ||
        !control(id, kAudioDevicePropertyMute, &off))
        return false;
    double end = monotonic() + 3, sum = 0, leak = 0;
    unsigned count = 0;
    Frame data[480];
    while (monotonic() < end && !atomic_load(&failed)) {
        uint32_t depth;
        if (da_depth(&m->ring, &depth) != DA_OK || !virtual_ok(id, false))
            return false;
        if (depth < 480) {
            usleep(2000);
            continue;
        }
        if (da_pull(&m->ring, data, 480) != DA_OK)
            return false;
        if (count >= 9600)
            for (unsigned i = 0; i < 480; i++) {
                double l = data[i].l, r = data[i].r;
                sum += l * l;
                leak += (l + r) * (l + r);
            }
        count += 480;
        if (count >= 28800) {
            double multiplier = sqrt(sum * 2 / 19200) / .001;
            printf("virtual-only scalar=%.5f measured=%.7f\n", scalar, multiplier);
            return fabs(multiplier - 1) < .01 && leak < sum * 1e-6 &&
                   fabs(atomic_load(&m->page->scalar) - scalar) < .002;
        }
    }
    return false;
}
bool calibrate(Mapping *m, AudioDeviceID id) {
    AudioDeviceIOProcID proc = NULL;
    if (!virtual_ok(id, true) || AudioDeviceCreateIOProcID(id, provide, &id, &proc))
        return false;
    bool ok = false;
    if (virtual_ok(id, true) && !AudioDeviceStart(id, proc)) {
        atomic_store(&enabled, true);
        ok = measure(m, id, .0625f) && measure(m, id, .125f);
        atomic_store(&enabled, false);
        UInt32 on = 1;
        float zero = 0;
        bool muted = control(id, kAudioDevicePropertyMute, &on);
        bool quiet = control(id, kAudioDevicePropertyVolumeScalar, &zero);
        if (AudioDeviceStop(id, proc) || !muted || !quiet)
            ok = false;
    }
    if (AudioDeviceDestroyIOProcID(id, proc))
        ok = false;
    return ok && virtual_ok(id, true);
}
