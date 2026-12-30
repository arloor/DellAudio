// Virtual 10 ms ticks. Apply the same session, queue and DSP contracts to
// injected outages. A replacement always has different pages and polarity.
#include "../Test.h"
#include "../../Engine/Engine.h"
#include "../../Shared/Session.h"
#include <math.h>

enum { N = 480 };
static Production pages[2];
static Feedback feedback[2];
static Frame in[N], out[N];
static Ring w;
static Renderer v;
static void connect(unsigned index, bool quiet) {
    da_init(&pages[index], &feedback[index], index + 1, index + 1);
    CHECK(da_bind(&w, &pages[index], sizeof pages[index], &feedback[index], sizeof feedback[index],
                  index + 1, index + 1));
    da_mute(w.p, quiet);
    da_adapter_destroy(v.adapter);
    v = (Renderer){.reader = w, .adapter = da_adapter_create(), .prefill = N * 2};
    CHECK(v.adapter);
    for (unsigned i = 0; i < N; i++)
        in[i] = index ? (Frame){-.25, .25} : (Frame){.25, -.25};
}
static void zeros(void) {
    for (unsigned i = 0; i < N; i++)
        CHECK(out[i].l == 0 && out[i].r == 0);
}
static void disruption(unsigned fault, bool muted) {
    connect(0, false);
    for (int i = 0; i < 10; i++) {
        OK(da_push(&w, in, N, i * N, i));
        bool ready = da_render(&v, out, N, 1, .5, false);
        CHECK(ready == (i != 0));
    }
    CHECK(out[479].l > .12f);
    Drift d = {0};
    switch (fault) {
    case 0: // overspeed
    case 1: // underspeed
        for (unsigned i = 0; i <= 100 && !d.discontinuity; i++) {
            double clock = i * N * (fault == 0 ? 1.002 : .998);
            da_drift(&d, clock, i * .01, i * N, i * .01, N * 2, N * 2, .01);
            OK(da_push(&w, in, N, clock, i));
            CHECK(da_render(&v, out, N, 1 + d.ppm * 1e-6, .5, false));
        }
        CHECK(d.discontinuity);
        break;
    case 2:
        for (unsigned i = 0; i < 25; i++)
            da_push(&w, in, N, i * N, i);
        CHECK(atomic_load(&w.p->overflow));
        break;
    case 3:
        pages[0].header.version++;
        CHECK(!da_open(&v.reader));
        break;
    case 4:
        atomic_store(&w.f->invalid, 1);
        break;
    case 5:
        da_drift(&d, 0, 0, 0, 0, N * 2, N * 2, .01);
        da_drift(&d, 480, 30, 480, 30, N * 2, N * 2, .01);
        CHECK(d.discontinuity);
        break;
    case 6:
        CHECK(!da_render(&v, out, N, 1, .5, false) && v.underflows == 1);
        zeros();
        break;
    }
    da_revoke(w.p);
    Ring old = w;
    const uint64_t end = atomic_load(&old.p->written);
    int retry = (int)llround(100 * da_retry(0));
    int stable = -1;
    for (int tick = 0; tick < 400; tick++) {
        if (tick == retry)
            connect(1, muted);
        if (tick >= retry) {
            RingResult result = da_push(&w, in, N, w.position, tick);
            CHECK(result == (muted ? DA_QUIET : DA_OK));
        }
        bool audible = da_render(&v, out, N, 1, .5, muted);
        if (tick < retry + 1 || muted) {
            CHECK(!audible);
            zeros();
            if (muted && tick == retry)
                stable = tick;
        } else {
            CHECK(audible && !v.invalid && !v.underflows);
            for (unsigned i = 320; i < N; i++) {
                CHECK(fabs(out[i].l + .125) < 1e-6 && fabs(out[i].r - .125) < 1e-6);
            }
            if (stable < 0)
                stable = tick;
        }
        CHECK(da_push(&old, in, N, end, tick) == DA_CLOSED && atomic_load(&old.p->written) == end);
    }
    CHECK(stable >= 0 && stable + 1 <= 200);
    printf("recovery fault=%u muted=%d stable_ms=%d stale=0\n", fault, muted, 10 * (stable + 1));
}
int main(void) {
    for (unsigned fault = 0; fault < 7; fault++) {
        disruption(fault, false);
        disruption(fault, true);
    }
    da_adapter_destroy(v.adapter);
    printf("PASS recovery scenarios=14 checks=%lu\n", checks);
}
