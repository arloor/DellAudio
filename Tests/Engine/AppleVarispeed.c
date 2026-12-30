#include "../../Engine/Engine.h"
#include <AudioToolbox/AudioToolbox.h>
#include <math.h>
#include <stdlib.h>

enum { MAX_PULL = DA_MAX_BLOCK + 256 };
typedef struct {
    UInt32 count;
    AudioBuffer channels[2];
} StereoList;
struct RateAdapter {
    AudioUnit unit;
    AudioTimeStamp ts;
    Ring *reader;
    float requested;
    double latency;
    uint64_t inputs;
    bool tail;
    Frame input[MAX_PULL];
    float planar[2][MAX_PULL], output[2][DA_MAX_BLOCK];
};
static OSStatus pull(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                     UInt32 n, AudioBufferList *io) {
    RateAdapter *a = ctx;
    if (!io || io->mNumberBuffers != 2 || !n || n > MAX_PULL || !a->reader)
        return kAudio_ParamError;
    uint32_t count = n;
    if (a->tail) {
        uint32_t left;
        if (da_depth(a->reader, &left) != DA_OK)
            return kAudio_ParamError;
        if (count > left)
            count = left;
    }
    if (count && da_pull(a->reader, a->input, count) != DA_OK)
        return kAudio_ParamError;
    a->inputs += count;
    for (unsigned c = 0; c < 2; c++) {
        AudioBuffer *b = io->mBuffers + c;
        if (!b->mData)
            b->mData = a->planar[c];
        else if (b->mDataByteSize < n * sizeof(float))
            return kAudio_ParamError;
        b->mDataByteSize = n * sizeof(float);
        float *p = b->mData;
        for (unsigned i = 0; i < count; i++) {
            float x = c ? a->input[i].r : a->input[i].l;
            p[i] = isfinite(x) ? x : 0;
        }
        for (unsigned i = count; i < n; i++)
            p[i] = 0;
    }
    return noErr;
}
RateAdapter *da_adapter_create(void) {
    const AudioComponentDescription desc = {kAudioUnitType_FormatConverter, kAudioUnitSubType_Varispeed,
                                            kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent converter = AudioComponentFindNext(NULL, &desc);
    if (!converter)
        return NULL;
    RateAdapter *a = calloc(1, sizeof *a);
    if (!a)
        return NULL;
    AudioStreamBasicDescription fmt = {DA_RATE,
                                       kAudioFormatLinearPCM,
                                       kAudioFormatFlagsNativeFloatPacked |
                                           kAudioFormatFlagIsNonInterleaved,
                                       4,
                                       1,
                                       4,
                                       2,
                                       32,
                                       0};
    AURenderCallbackStruct cb = {pull, a};
    UInt32 max = DA_MAX_BLOCK, bytes = sizeof a->latency;
    if (AudioComponentInstanceNew(converter, &a->unit) ||
        AudioUnitSetProperty(a->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global,
                             0, &max, sizeof max) ||
        AudioUnitSetProperty(a->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt,
                             sizeof fmt) ||
        AudioUnitSetProperty(a->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &fmt,
                             sizeof fmt) ||
        AudioUnitSetProperty(a->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                             &cb, sizeof cb) ||
        AudioUnitInitialize(a->unit) ||
        AudioUnitGetProperty(a->unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &a->latency,
                             &bytes)) {
        da_adapter_destroy(a);
        return NULL;
    }
    a->ts.mFlags = kAudioTimeStampSampleTimeValid;
    return a;
}
void da_adapter_destroy(RateAdapter *a) {
    if (!a)
        return;
    if (a->unit) {
        AudioUnitUninitialize(a->unit);
        AudioComponentInstanceDispose(a->unit);
    }
    free(a);
}
bool da_adapter_reset(RateAdapter *a) {
    a->ts.mSampleTime = 0;
    a->inputs = 0;
    a->requested = 0;
    return !AudioUnitReset(a->unit, kAudioUnitScope_Global, 0);
}
bool da_convert(RateAdapter *a, Ring *r, Frame *out, uint32_t n, double ratio, bool tail) {
    if (!n || n > DA_MAX_BLOCK || !isfinite(ratio) || ratio < 0.999499 || ratio > 1.000501)
        return false;
    if (a->requested != (float)ratio) {
        if (AudioUnitSetParameter(a->unit, kVarispeedParam_PlaybackRate, kAudioUnitScope_Global, 0,
                                  (float)ratio, 0))
            return false;
        a->requested = (float)ratio;
    }
    StereoList list = {2, {{1, n * 4, a->output[0]}, {1, n * 4, a->output[1]}}};
    AudioUnitRenderActionFlags flags = 0;
    a->reader = r;
    a->tail = tail;
    OSStatus result = AudioUnitRender(a->unit, &flags, &a->ts, 0, n, (AudioBufferList *)&list);
    a->reader = NULL;
    if (result || list.channels[0].mDataByteSize < n * 4 || list.channels[1].mDataByteSize < n * 4)
        return false;
    a->ts.mSampleTime += n;
    for (unsigned i = 0; i < n; i++)
        out[i] = (Frame){a->output[0][i], a->output[1][i]};
    return true;
}
double da_actual_rate(const RateAdapter *a) {
    return a->requested;
}
double da_latency(const RateAdapter *a) {
    return a->latency;
}
uint64_t da_input_count(const RateAdapter *a) {
    return a->inputs;
}
