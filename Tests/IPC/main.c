#include "../Test.h"
#include "../../Shared/Session.h"
#include "../../Tools/OfflineHarness/NullSink.h"
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static uint32_t seed;
static Production p;
static Feedback f;
static void handshake(void) {
    Session s = {.console = 501, .login = 7};
    Credentials driver = {DRIVER_PEER, 202, 0, true}, service = {SERVICE_PEER, 501, 7, true};
    Hello a = {sizeof a, DA_VERSION, DRIVER_PEER, 0, 42},
          b = {sizeof b, DA_VERSION, SERVICE_PEER, 0, 84};
    CHECK(!da_hello(&s, &a, sizeof a - 1, driver, 0));
    CHECK(!da_hello(&s, &a, sizeof a, service, 0));
    b.version++;
    CHECK(!da_hello(&s, &b, sizeof b, service, 0));
    b.version--;
    CHECK(!da_hello(&s, &b, sizeof b, (Credentials){SERVICE_PEER, 502, 7, true}, 0));
    CHECK(!da_hello(&s, &b, sizeof b, (Credentials){SERVICE_PEER, 501, 8, true}, 0));
    CHECK(!da_hello(&s, &b, sizeof b, (Credentials){SERVICE_PEER, 501, 7, false}, 0));
    CHECK(da_hello(&s, &a, sizeof a, driver, 0));
    CHECK(!da_current(&s, 501, 7, 2.01));
    CHECK(!s.driver && !s.active);
    for (unsigned i = 1; i <= 100; i++) {
        CHECK(da_hello(&s, &a, sizeof a, driver, 3));
        CHECK(da_hello(&s, &b, sizeof b, service, 3));
        CHECK(!da_hello(&s, &b, sizeof b, service, 3));
        CHECK(!da_ready(&s, DRIVER_PEER, 42, i - 1, 3.1));
        CHECK(!da_ready(&s, SERVICE_PEER, 89, i, 3.1));
        CHECK(da_ready(&s, DRIVER_PEER, 42, i, 3.1) && !s.active);
        CHECK(!da_ready(&s, DRIVER_PEER, 42, i, 3.1));
        CHECK(da_ready(&s, SERVICE_PEER, 84, i, 3.1) && s.active);
        CHECK(da_current(&s, 501, 7, 1000));
        CHECK(!da_current(&s, 501, 8, 1001) && !s.active);
    }
    CHECK(da_retry(0) == .25 && da_retry(1) == .5 && da_retry(2) == 1 && da_retry(3) == 2 &&
          da_retry(99) == 5);
}
static void invalid(void) {
    Ring r, w;
    Frame src[1024], dst[1024];
    da_init(&p, &f, 5, 3);
    CHECK(atomic_is_lock_free(&p.written) && atomic_is_lock_free(&f.read) &&
          atomic_is_lock_free(&p.active) && atomic_is_lock_free(&p.discardThrough));
    CHECK(!da_bind(&r, &p, sizeof p - 1, &f, sizeof f, 5, 3));
    CHECK(!da_bind(&r, &p, sizeof p, &f, sizeof f + 1, 5, 3));
    CHECK(!da_bind(&r, &p, sizeof p, &f, sizeof f, 4, 3));
    CHECK(!da_bind(&r, &p, sizeof p, &f, sizeof f, 5, 4));
    CHECK(!da_bind(&r, (Production *)((char *)&p + 1), sizeof p, &f, sizeof f, 5, 3));
    p.header.version++;
    CHECK(!da_bind(&r, &p, sizeof p, &f, sizeof f, 5, 3));
    p.header.version--;
    p.header.capacity++;
    CHECK(!da_bind(&r, &p, sizeof p, &f, sizeof f, 5, 3));
    p.header.capacity--;
    CHECK(da_bind(&r, &p, sizeof p, &f, sizeof f, 5, 3));
    w = r;
    da_pattern(src, 1024, 0, seed);
    CHECK(da_push(&w, src, 3, 0, 0) == DA_QUIET);
    da_mute(&p, false);
    CHECK(da_pull(&r, dst, 1) == DA_EMPTY);
    CHECK(da_push(&w, src, 1024, NAN, 0) == DA_INVALID);
    for (int i = 0; i < 8; i++)
        OK(da_push(&w, src, 1024, i * 1024, i));
    CHECK(da_push(&w, src, 1, 8192, 0) == DA_FULL && atomic_load(&f.read) == 0 && !da_open(&r));
    CHECK(!memcmp(p.pcm, src, sizeof src));
    for (unsigned i = 0; i < 8; i++) {
        da_init(&p, &f, 6 + i, 1);
        CHECK(da_bind(&r, &p, sizeof p, &f, sizeof f, 6 + i, 1));
        w = r;
        da_mute(&p, false);
        OK(da_push(&w, src, 100, 0, 0));
        switch (i) {
        case 0:
            p.blocks[0].sequence = 10;
            break;
        case 1:
            p.blocks[0].frameCount = 101;
            break;
        case 2:
            p.blocks[0].frameCount = 0;
            break;
        case 3:
            p.blocks[0].sampleTime = INFINITY;
            break;
        case 4:
            atomic_store(&p.written, UINT64_MAX);
            break;
        case 5:
            atomic_store(&f.read, 101);
            CHECK(da_push(&w, src, 20, 0, 0) == DA_INVALID);
            break;
        case 6:
            p.header.layoutBytes = 32;
            break;
        case 7:
            da_revoke(&p);
            break;
        }
        REJECT(da_pull(&r, dst, 1));
        CHECK(!da_open(&r));
    }
}
typedef struct {
    Ring ring;
    uint64_t frames;
    uint32_t seed;
} Worker;
static void *produce(void *ptr) {
    Worker *w = ptr;
    Frame data[1024];
    uint32_t random = w->seed;
    while (w->ring.position < w->frames) {
        uint64_t i = w->ring.position;
        random = random * 1664525u + 1013904223u;
        uint32_t n = 1 + (random >> 22);
        if (i + n > w->frames)
            n = (uint32_t)(w->frames - i);
        while (i - atomic_load(&w->ring.f->read) > DA_CAPACITY - n) {
            if (!da_open(&w->ring))
                return ptr;
            sched_yield();
        }
        da_pattern(data, n, i, w->seed);
        if (da_push(&w->ring, data, n, i, i + 100) != DA_OK)
            return ptr;
    }
    atomic_store(&w->ring.p->finished, 1);
    return NULL;
}
static void *consume(void *ptr) {
    Worker *w = ptr;
    Frame data[777];
    NullSink sink = {0};
    while (sink.count < w->frames) {
        uint32_t n = (uint32_t)(sink.count % 777 + 1);
        if (sink.count + n > w->frames)
            n = (uint32_t)(w->frames - sink.count);
        RingResult result = da_pull(&w->ring, data, n);
        if (result == DA_EMPTY) {
            sched_yield();
            continue;
        }
        if (result != DA_OK)
            return ptr;
        da_check(&sink, data, n, w->seed);
        Block b = w->ring.stamp;
        if (b.hostTime != b.sequence + 100 || b.sampleTime != b.sequence || sink.mismatch ||
            sink.nonfinite || b.sequence + b.frameCount - w->ring.remaining != sink.count)
            return ptr;
    }
    return NULL;
}
static void threaded(void) {
    Worker a = {.frames = 8000003, .seed = seed};
    da_init(&p, &f, 17, 2);
    CHECK(da_bind(&a.ring, &p, sizeof p, &f, sizeof f, 17, 2));
    da_mute(&p, false);
    Worker b = a;
    pthread_t writer, reader;
    OK(pthread_create(&writer, NULL, produce, &a));
    OK(pthread_create(&reader, NULL, consume, &b));
    void *ra, *rb;
    OK(pthread_join(writer, &ra));
    OK(pthread_join(reader, &rb));
    CHECK(!ra && !rb && b.ring.position == a.frames && a.ring.position == a.frames);
    printf("PASS threads frames=%llu lockFree=1 production=%zu feedback=%zu\n", a.frames, sizeof p,
           sizeof f);
}

#ifndef DA_THREADS_ONLY
// Remove each name before writing. The child is forked before allocation,
// so only SCM_RIGHTS can supply the two regions. No named service.
static int region(size_t bytes) {
    char path[] = "build/pages.XXXXXX";
    int fd = mkstemp(path);
    CHECK(fd >= 0 && !unlink(path) && !ftruncate(fd, bytes));
    return fd;
}
static void transfer(int sock, int fd[2], bool sending) {
    char payload = 'A';
    struct iovec io = {&payload, 1};
    union {
        struct cmsghdr alignment;
        char data[CMSG_SPACE(2 * sizeof(int))];
    } ctl = {0};
    struct msghdr msg = {
        .msg_iov = &io, .msg_iovlen = 1, .msg_control = ctl.data, .msg_controllen = sizeof ctl.data};
    if (sending) {
        struct cmsghdr *c = CMSG_FIRSTHDR(&msg);
        c->cmsg_level = SOL_SOCKET;
        c->cmsg_type = SCM_RIGHTS;
        c->cmsg_len = CMSG_LEN(2 * sizeof(int));
        memcpy(CMSG_DATA(c), fd, 2 * sizeof(int));
        CHECK(sendmsg(sock, &msg, 0) == 1);
    } else {
        CHECK(recvmsg(sock, &msg, 0) == 1 && !(msg.msg_flags & MSG_CTRUNC));
        struct cmsghdr *c = CMSG_FIRSTHDR(&msg);
        CHECK(c && c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS &&
              c->cmsg_len == CMSG_LEN(2 * sizeof(int)));
        memcpy(fd, CMSG_DATA(c), 2 * sizeof(int));
    }
}
static void syncByte(int sock, bool sending) {
    char msg = 'R';
    CHECK((sending ? write(sock, &msg, 1) : read(sock, &msg, 1)) == 1 && msg == 'R');
}
static void crossProcess(unsigned mode) {
    int pair[2];
    OK(socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    pid_t child = fork();
    CHECK(child >= 0);
    int sock = pair[child ? 0 : 1], fd[2];
    close(pair[child ? 1 : 0]);
    uint64_t gen = 100 + mode;
    if (child) {
        fd[0] = region(sizeof p);
        fd[1] = region(sizeof f);
    } else {
        alarm(45);
        transfer(sock, fd, false);
    }
    struct stat st[2];
    OK(fstat(fd[0], st));
    OK(fstat(fd[1], st + 1));
    CHECK(st[0].st_size == sizeof p && st[1].st_size == sizeof f);
    Production *prod = mmap(NULL, sizeof p, PROT_READ | (child ? PROT_WRITE : 0), MAP_SHARED, fd[0], 0);
    Feedback *fb = mmap(NULL, sizeof f, PROT_READ | PROT_WRITE, MAP_SHARED, fd[1], 0);
    CHECK(prod != MAP_FAILED && fb != MAP_FAILED);
    if (child) {
        da_init(prod, fb, gen, 4);
        da_mute(prod, false);
        transfer(sock, fd, true);
    }
    close(fd[0]);
    close(fd[1]);
    Worker x = {.frames = 300013, .seed = seed + mode};
    CHECK(da_bind(&x.ring, prod, sizeof p, fb, sizeof f, gen, 4));
    syncByte(sock, !child);
    if (!child) {
        if (mode == 1)
            _exit(23); // simulate consumer loss before any data
        if (mode == 2) {
            syncByte(sock, false);
            Frame one;
            CHECK(!da_open(&x.ring) && da_pull(&x.ring, &one, 1) == DA_CLOSED &&
                  !atomic_load(&prod->written));
        } else
            CHECK(!consume(&x));
        _exit(0);
    }
    if (mode == 2) {
        da_revoke(prod);
        Frame one = {0};
        CHECK(da_push(&x.ring, &one, 1, 0, 0) == DA_CLOSED);
        syncByte(sock, true);
    } else if (mode != 1)
        CHECK(!produce(&x));
    int status;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) &&
          WEXITSTATUS(status) == (mode == 1 ? 23 : 0));
    if (mode != 1 && mode != 2)
        CHECK(atomic_load(&fb->read) == x.frames);
    char eof;
    CHECK(read(sock, &eof, 1) == 0);
    da_revoke(prod);
    CHECK(!da_open(&x.ring));
    close(sock);
    OK(munmap(prod, sizeof p));
    OK(munmap(fb, sizeof f));
}
#endif
int main(int argc, char **argv) {
    alarm(100);
    seed = argc > 1 ? (uint32_t)strtoul(argv[1], NULL, 10) : 2725;
    handshake();
    invalid();
#ifndef DA_THREADS_ONLY
    for (unsigned i = 0; i < 24; i++)
        crossProcess(i);
    printf("PASS IPC sessions=24 payloads=22 consumer_exit=1 revoked=1 transport=SCM_RIGHTS\n");
#endif
    threaded();
    printf("PASS session/ABI checks=%lu seed=%u\n", checks, seed);
}
