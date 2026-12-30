#include "../Test.h"
#include "../../Driver/DriverLink.h"
#include "../../Shared/Clock.h"
#include <pthread.h>
#include <sched.h>
#include <sys/mman.h>
#include <unistd.h>

static _Atomic bool done;
static _Atomic uint64_t phase, observed;
static DeviceClock anchor;
static void *callback(void *arg) {
    Frame data[64];
    uint64_t previous = 0;
    while (!atomic_load(&done)) {
        double sample;
        uint64_t host, seed;
        if (da_timestamp(&anchor, INT64_MAX, &sample, &host, &seed)) {
            if (seed < previous || host > INT64_MAX || sample < 0)
                return arg;
            previous = seed;
        }
        uint64_t e = atomic_load(&phase);
        if (!e) {
            atomic_store(&observed, 0);
            sched_yield();
            continue;
        }
        for (int i = 0; i < 64; i++)
            data[i] = (Frame){(float)e, -(float)e};
        da_mix(data, 64, e, e, e);
        atomic_store(&observed, e);
    }
    return NULL;
}
int main(void) {
    alarm(90);
    pthread_t worker;
    OK(pthread_create(&worker, NULL, callback, &worker));
    uint64_t complete = 0, overloads = 0;
    for (uint64_t i = 1; i <= 1000; i++) {
        Production *p = mmap(NULL, sizeof *p, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        Feedback *f = mmap(NULL, sizeof *f, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        CHECK(p != MAP_FAILED && f != MAP_FAILED);
        da_init(p, f, i, i);
        Ring w;
        CHECK(da_bind(&w, p, sizeof *p, f, sizeof *f, i, i));
        da_anchor(&anchor, i, 125, 3);
        CHECK(da_attach(&w, i, true, false));
        atomic_store(&phase, i);
        while (atomic_load(&observed) != i)
            sched_yield();
        bool drain = i % 2 == 0;
        CHECK(da_detach(drain) == &w);
        atomic_store(&phase, 0);
        while (!da_link_idle())
            sched_yield();
        CHECK(atomic_load(&p->finished) == drain && atomic_load(&p->active) == drain);
        uint64_t n = atomic_load(&p->written);
        CHECK(n && n <= DA_CAPACITY && !(n % 64));
        for (uint64_t j = 0; j < n; j++)
            CHECK(p->pcm[j].l == i && p->pcm[j].r == -(float)i);
        complete += n;
        overloads += atomic_load(&p->overflow);
        OK(munmap(p, sizeof *p));
        OK(munmap(f, sizeof *f));
        while (atomic_load(&observed))
            sched_yield();
    }
    atomic_store(&done, true);
    void *result;
    OK(pthread_join(worker, &result));
    CHECK(!result);
    printf("PASS concurrent retirement sessions=1000 frames=%llu deliberate_backpressure=%llu\n",
           complete, overloads);
}
