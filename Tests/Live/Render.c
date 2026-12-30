// Actual HAL entry points -> private XPC pages -> production AUHAL callback.
// No system listener, audio unit, client HAL call or physical sink in this binary.
#include "../Test.h"
#include "../../Live/Output.h"
#include "../../Driver/DellAudio.h"
#include "../../Driver/Live.h"
#include <math.h>
static unsigned changes;
void da_bridge_start(void) {}
void da_bridge_change(void) {
    changes++;
}
static OSStatus changed(AudioServerPlugInHostRef host, AudioObjectID obj, UInt32 n,
                        const AudioObjectPropertyAddress *addresses) {
    return noErr;
}
static const AudioServerPlugInHostInterface fake = {.PropertiesChanged = changed};
static AudioServerPlugInDriverRef driver;
static Mapping writer, reader;
static Output out;
static unsigned w, r;
static void set(unsigned id, unsigned key, const void *value) {
    AudioObjectPropertyAddress a = {key, kAudioObjectPropertyScopeGlobal, 0};
    OK((*driver)->SetPropertyData(driver, id, 0, &a, 0, NULL, 4, value));
}
static void controls(float level, UInt32 mute) {
    set(DA_VOLUME, kAudioLevelControlPropertyScalarValue, &level);
    set(DA_MUTE, kAudioBooleanControlPropertyValue, &mute);
}
enum { N = 512 };
static void mix(void) {
    Frame data[N];
    for (unsigned i = 0; i < N; i++)
        data[i] = (Frame){.5f, -.25f};
    AudioServerPlugInIOCycleInfo cycle = {
        .mOutputTime = {.mSampleTime = w, .mHostTime = 1000000000ull + llround(w * 1e9 / 48000)}};
    OK((*driver)->DoIOOperation(driver, DA_DEVICE, DA_STREAM, 1, kAudioServerPlugInIOOperationWriteMix,
                                N, &cycle, data, NULL));
    w += N;
}
static void render(float gain, unsigned planes) {
    float data[2 * N];
    memset(data, 0x77, sizeof data);
    struct {
        UInt32 count;
        AudioBuffer buffers[2];
    } list = {planes, {{2 / planes, sizeof(data) / planes, data}, {1, sizeof(data) / 2, data + N}}};
    AudioTimeStamp ts = {.mSampleTime = r,
                         .mHostTime = 1000000000ull + llround(r * 1e9 / 48000),
                         .mFlags = kAudioTimeStampHostTimeValid | kAudioTimeStampSampleTimeValid};
    AudioUnitRenderActionFlags flags = 0;
    OK(live_render(&out, &flags, &ts, 0, N, (AudioBufferList *)&list));
    if (!!(flags & kAudioUnitRenderAction_OutputIsSilence) != (gain == 0))
        fprintf(stderr, "block=%u gain=%.3f muted=%u state=%d level=%g expected-silent=%d flags=%u\n",
                r / N, gain, atomic_load(&reader.page->production.muted), out.render.ready,
                atomic_load(&out.applied), gain == 0, flags);
    CHECK(!!(flags & kAudioUnitRenderAction_OutputIsSilence) == (gain == 0));
    for (unsigned i = gain == 0 ? 0 : N - 32; i < N; i++) {
        float left = data[(2 / planes) * i], right = data[(2 / planes) * i + (planes == 1 ? 1 : N)];
        CHECK(fabs(left - .5f * gain) < 1e-6 && fabs(right + .25f * gain) < 1e-6);
    }
    r += N;
}
static void start(uint64_t generation, bool alreadyPlaying) {
    if (alreadyPlaying)
        OK((*driver)->StartIO(driver, DA_DEVICE, 1));
    xpc_object_t msg = offer_mapping(&writer, generation, da_next_epoch());
    CHECK(msg && accept_mapping(&reader, msg));
    xpc_release(msg);
    CHECK(da_stage(&writer));
    out = (Output){.render = {.reader = reader.ring, .adapter = da_adapter_create(), .prefill = 1024},
                   .secondsPerTick = 1e-9,
                   .page = reader.page};
    CHECK(out.render.adapter);
    if (!alreadyPlaying)
        OK((*driver)->StartIO(driver, DA_DEVICE, 1));
    CHECK(atomic_load(&reader.page->running));
    w = r = 0;
}
static void stop(void) {
    CHECK(!atomic_load(&reader.page->running) && atomic_load(&reader.page->production.finished));
    da_retire();
    CHECK(da_retired());
    render(0, 2);
    da_adapter_destroy(out.render.adapter);
    unmap_pair(&reader);
    unmap_pair(&writer);
}
static void malformed(void) {
    xpc_object_t msg = packet(HELLO_AGENT, 0);
    CHECK(!parse(msg));
    xpc_dictionary_set_uint64(msg, "mode", 999);
    CHECK(!parse(msg));
    xpc_dictionary_set_uint64(msg, "mode", 2);
    CHECK(!parse(msg));
    xpc_dictionary_set_uint64(msg, "mode", 4);
    CHECK(!parse(msg));
    xpc_dictionary_set_uint64(msg, "mode", LISTEN);
    CHECK(parse(msg) == HELLO_AGENT);
    xpc_dictionary_set_uint64(msg, "mode", OBSERVE);
    CHECK(parse(msg) == HELLO_AGENT);
    xpc_dictionary_set_uint64(msg, "uid", 1);
    CHECK(!parse(msg));
    xpc_release(msg);
    msg = offer_mapping(&writer, 1, 1);
    CHECK(msg);
    xpc_dictionary_set_uint64(msg, "generation", 2);
    CHECK(!accept_mapping(&reader, msg));
    xpc_dictionary_set_uint64(msg, "generation", 1);
    xpc_dictionary_set_value(msg, "production", xpc_dictionary_get_value(msg, "feedback"));
    CHECK(!accept_mapping(&reader, msg));
    xpc_release(msg);
    unmap_pair(&writer);
    CHECK(!reader.page && !reader.reply);
}
int main(void) {
    malformed();
    driver = DellAudio_Create(NULL, kAudioServerPlugInTypeUUID);
    CHECK(driver);
    OK((*driver)->Initialize(driver, &fake));
    for (unsigned k = 1; k <= 32; k++) {
        controls(0, 1);
        start(k, false);
        mix();
        render(0, 1);
        atomic_store(&out.allowed, true);
        mix();
        render(0, 2);
        CHECK(!atomic_load(&reader.page->production.written));
        controls(1, 0);
        mix();
        render(0, 1);
        controls(0, 1);
        mix();
        render(0, 1);
        controls(.1, 0);
        mix();
        render(0, 1);
        for (unsigned i = 0; i < 170; i++) {
            mix();
            render(.1, 1 + i % 2);
        }
        CHECK(!atomic_load(&out.clockResets) && !atomic_load(&out.underruns));
        controls(.5, 0);
        mix();
        render(.5, 1);
        controls(.5, 1);
        controls(.5, 0);
        mix();
        render(0, 2);
        mix();
        render(.5, 1);
        controls(0, 0);
        mix();
        render(0, 1);
        controls(.05, 0);
        mix();
        render(0, 2);
        mix();
        render(.05, 1);
        CHECK(!atomic_load(&out.bad));
        OK((*driver)->StopIO(driver, DA_DEVICE, 1));
        controls(.05, 1);
        render(0, 1); // A mute just after StopIO must veto the buffered tail.
        stop();
    }
    CHECK(changes == 64);
    start(33, false);
    atomic_store(&out.allowed, true);
    controls(.1, 0);
    mix();
    mix();
    render(.1, 1);
    float small[4] = {1, 1, 1, 1};
    AudioBufferList invalid = {1, {{2, sizeof small, small}}};
    AudioTimeStamp ts = {0};
    OK(live_render(&out, NULL, &ts, 0, N, &invalid));
    CHECK(!small[0] && !small[3] && !atomic_load(&out.allowed) && atomic_load(&out.bad) == 1);
    OK((*driver)->StopIO(driver, DA_DEVICE, 1));
    stop();
    for (unsigned i = 0; i < 3; ++i) {
        controls(0, 1);
        start(34+i, false);
        out.restoreLimit = i == 0 ? 0.05f : (i == 1 ? 0 : .625f);
        out.restoreUntil = UINT64_MAX;
        atomic_store(&out.authorizedRestore, true);
        atomic_store(&out.allowed, true);
        controls(i == 0 ? 1 : .625f, 0);
        mix(); mix();
        render(i < 2 ? 0 : .625f, 1);
        CHECK(atomic_load(&out.bad) == (i < 2));
        CHECK(atomic_load(&out.allowed) == (i == 2));
        OK((*driver)->StopIO(driver, DA_DEVICE, 1));
        stop();
    }
    // HAL may start a playing client before the menu receives the selection.
    controls(0, 1);
    start(37, true);
    controls(.05f, 0);
    mix();
    render(0, 1);
    out.restoreLimit = .05f;
    out.restoreUntil = UINT64_MAX;
    atomic_store(&out.authorizedRestore, true);
    atomic_store(&out.allowed, true);
    mix();
    render(.05f, 1);
    CHECK(!atomic_load(&out.bad));
    OK((*driver)->StopIO(driver, DA_DEVICE, 1));
    stop();
    (*driver)->Release(driver);
    puts("PASS live WriteMix -> XPC mappings -> FIR -> single gain -> callback; planar, interleaved, "
         "mute, zero, tail, revoke, full-scale and unmute fences, already playing at 5%, 37 starts");
}
