// Isolated experiment. Only an Apple format converter, rendered synchronously by the caller.
#include <AudioToolbox/AudioToolbox.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#define CHECK(call)                                                                                     \
    do {                                                                                                \
        OSStatus e = (call);                                                                            \
        if (e) {                                                                                        \
            fprintf(stderr, "line %d OSStatus %d\n", __LINE__, (int)e);                                 \
            return 1;                                                                                   \
        }                                                                                               \
    } while (0)

static float source[8192 * 2];
static uint64_t cursor;
static UInt32 peakPull;
static OSStatus pull(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                     UInt32 n, AudioBufferList *io) {
    if (!io || io->mNumberBuffers != 2 || n > 8192)
        return kAudio_ParamError;
    if (peakPull < n)
        peakPull = n;
    for (int ch = 0; ch < 2; ch++) {
        AudioBuffer *b = io->mBuffers + ch;
        if (!b->mData)
            b->mData = source + ch * 8192;
        else if (b->mDataByteSize < n * 4)
            return kAudio_ParamError;
        b->mDataByteSize = n * 4;
        float *p = b->mData;
        for (unsigned i = 0; i < n; i++) {
            p[i] = ch ? 0 : sinf(2 * M_PI * ((cursor + i) % 48) / 48.0) * 0.25118864;
        }
        cursor += n * !ch;
    }
    return noErr;
}

int main(void) {
    AudioComponentDescription desc = {kAudioUnitType_FormatConverter, kAudioUnitSubType_Varispeed,
                                      kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent unit = AudioComponentFindNext(NULL, &desc);
    if (!unit)
        return 2;
    AudioUnit au;
    CHECK(AudioComponentInstanceNew(unit, &au));
    AudioStreamBasicDescription fmt = {48000,
                                       kAudioFormatLinearPCM,
                                       kAudioFormatFlagsNativeFloatPacked |
                                           kAudioFormatFlagIsNonInterleaved,
                                       4,
                                       1,
                                       4,
                                       2,
                                       32,
                                       0};
    CHECK(AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt,
                               sizeof fmt));
    CHECK(AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &fmt,
                               sizeof fmt));
    AURenderCallbackStruct cb = {pull, NULL};
    CHECK(AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb,
                               sizeof cb));
    CHECK(AudioUnitInitialize(au));
    Float64 latency = 0;
    UInt32 sz = sizeof latency;
    CHECK(
        AudioUnitGetProperty(au, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &latency, &sz));
    AudioTimeStamp ts = {.mFlags = kAudioTimeStampSampleTimeValid};
    float steps[] = {1, 1.0002f, 0.9998f, 1.000001f, 1};
    for (unsigned k = 0; k < 5; k++) {
        float actual;
        CHECK(AudioUnitSetParameter(au, kVarispeedParam_PlaybackRate, kAudioUnitScope_Global, 0,
                                    steps[k], 0));
        CHECK(
            AudioUnitGetParameter(au, kVarispeedParam_PlaybackRate, kAudioUnitScope_Global, 0, &actual));
        uint64_t base = cursor;
        double ss = 0, cc = 0, sc = 0, sy = 0, cy = 0, yy = 0;
        peakPull = 0;
        for (unsigned j = 0; j < 1000; j++) {
            float out[1024];
            struct {
                UInt32 count;
                AudioBuffer buffers[2];
            } buf = {2, {{1, 2048, out}, {1, 2048, out + 512}}};
            AudioUnitRenderActionFlags flags = 0;
            CHECK(AudioUnitRender(au, &flags, &ts, 0, 512, (AudioBufferList *)&buf));
            if (buf.buffers[0].mDataByteSize < 2048)
                return 3;
            if (j >= 100)
                for (unsigned i = 0; i < 512; i++) {
                    double ph = (j * 512 + i) * (2 * M_PI / 48) * actual;
                    double s = sin(ph), c = cos(ph), y = out[i];
                    ss += s * s;
                    cc += c * c;
                    sc += s * c;
                    sy += s * y;
                    cy += c * y;
                    yy += y * y;
                }
            ts.mSampleTime += 512;
        }
        double a = (sy * cc - cy * sc) / (ss * cc - sc * sc),
               b = (cy * ss - sy * sc) / (ss * cc - sc * sc);
        printf("request=%.10g read=%.10g source=%llu expected=%.3f peakPull=%u latency=%.6f "
               "residual_dB=%.2f\n",
               steps[k], actual, cursor - base, 512000. * actual, (unsigned)peakPull, latency,
               10 * log10(fmax(1e-16, (yy - a * sy - b * cy) / yy)));
    }
    CHECK(AudioUnitUninitialize(au));
    CHECK(AudioComponentInstanceDispose(au));
    return 0;
}
