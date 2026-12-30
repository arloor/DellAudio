// Synthetic client -> real plugin interface -> shared pages -> independent
// renderer -> exact numeric checks. No Apple client APIs in either process.
#include "../Test.h"
#include "../../Driver/DellAudio.h"
#include "../../Engine/Engine.h"
#include "../../Tools/OfflineHarness/NullSink.h"
#include <math.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static unsigned notifications;
static OSStatus changed(AudioServerPlugInHostRef host, AudioObjectID obj, UInt32 n,
                        const AudioObjectPropertyAddress *addresses) {
    notifications++;
    return noErr;
}
static void rendezvous(int sock, bool send) {
    char token = 'x';
    CHECK((send ? write(sock, &token, 1) : read(sock, &token, 1)) == 1 && token == 'x');
}
static const AudioServerPlugInHostInterface fake = {.PropertiesChanged = changed};
static void set(AudioServerPlugInDriverRef d, UInt32 id, UInt32 key, const void *value) {
    AudioObjectPropertyAddress a = {key, kAudioObjectPropertyScopeGlobal, 0};
    OK((*d)->SetPropertyData(d, id, 0, &a, 0, NULL, 4, value));
}
static void mix(AudioServerPlugInDriverRef d, unsigned start, unsigned count, unsigned seed) {
    Frame data[1024];
    da_pattern(data, count, start, seed);
    AudioServerPlugInIOCycleInfo cycle = {.mOutputTime = {.mSampleTime = start, .mHostTime = start + 1}};
    OK((*d)->DoIOOperation(d, DA_DEVICE, DA_STREAM, 1, kAudioServerPlugInIOOperationWriteMix, count,
                           &cycle, data, NULL));
}
int main(int argc, char **argv) {
    uint32_t seed = argc > 1 ? strtoul(argv[1], NULL, 10) : 2725;
    alarm(30);
    Production *p = mmap(NULL, sizeof *p, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
    Feedback *f = mmap(NULL, sizeof *f, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
    CHECK(p != MAP_FAILED && f != MAP_FAILED);
    int sockets[2];
    OK(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets));
    da_init(p, f, 1, 1);
    Ring ring;
    CHECK(da_bind(&ring, p, sizeof *p, f, sizeof *f, 1, 1));
    pid_t child = fork();
    CHECK(child >= 0);
    if (!child) {
        alarm(20);
        close(sockets[0]);
        int sock = sockets[1];
        OK(mprotect(p, sizeof *p, PROT_READ));
        Renderer v = {.reader = ring, .gain = {.5, .5, 0, 0}, .prefill = 512};
        Frame out[512], ref[512];
        rendezvous(sock, false);
        CHECK(da_render(&v, out, 512, 1, .5, false));
        da_pattern(ref, 512, 0, seed);
        for (int i = 0; i < 512; i++)
            CHECK(out[i].l == .5f * ref[i].l && out[i].r == .5f * ref[i].r);
        rendezvous(sock, true);
        rendezvous(sock, false);
        CHECK(!da_render(&v, out, 512, 1, .5, false) && v.skipped == 512);
        for (int i = 0; i < 512; i++)
            CHECK(!out[i].l && !out[i].r);
        unsigned received = 0;
        while (!v.ended) {
            CHECK(da_render(&v, out, 512, 1, .5, false));
            unsigned count = 2400 - received < 512 ? 2400 - received : 512;
            da_pattern(ref, count, received, seed + 1);
            for (unsigned i = 0; i < count; i++) {
                double gain = .5 * fmin(1., (received + i + 1) / 240.);
                CHECK(fabs(out[i].l - gain * ref[i].l) < 1e-6 &&
                      fabs(out[i].r - gain * ref[i].r) < 1e-6);
            }
            for (unsigned i = count; i < 512; i++)
                CHECK(!out[i].l && !out[i].r);
            received += count;
        }
        CHECK(received == 2400 && v.padded == 160 && !v.underflows && !v.invalid);
        _exit(0);
    }
    close(sockets[1]);
    AudioServerPlugInDriverRef d = DellAudio_Create(NULL, kAudioServerPlugInTypeUUID);
    CHECK(d != NULL);
    OK((*d)->Initialize(d, &fake));
    OK((*d)->StartIO(d, DA_DEVICE, 1));
    CHECK(da_connect(&ring, true));
    float half = .5;
    UInt32 off = 0, on = 1;
    set(d, DA_VOLUME, kAudioLevelControlPropertyScalarValue, &half);
    set(d, DA_MUTE, kAudioBooleanControlPropertyValue, &off);
    mix(d, 0, 1024, seed);
    rendezvous(sockets[0], true);
    rendezvous(sockets[0], false);
    set(d, DA_MUTE, kAudioBooleanControlPropertyValue, &on);
    mix(d, 1024, 512, seed);
    set(d, DA_MUTE, kAudioBooleanControlPropertyValue, &off);
    mix(d, 0, 1000, seed + 1);
    mix(d, 1000, 1000, seed + 1);
    mix(d, 2000, 400, seed + 1);
    OK((*d)->StopIO(d, DA_DEVICE, 1));
    CHECK(da_link_idle() && atomic_load(&p->finished) && notifications == 6 && da_dropped() == 512);
    rendezvous(sockets[0], true);
    int status;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && !WEXITSTATUS(status));
    CHECK(atomic_load(&f->read) == 3424);
    close(sockets[0]);
    (*d)->Release(d);
    OK(munmap(p, sizeof *p));
    OK(munmap(f, sizeof *f));
    printf("PASS driver -> shared memory -> render -> NullSink: gain=0.5 skippedMuted=512 tail=2400 "
           "seed=%u\n",
           seed);
}
