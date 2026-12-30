#ifndef DA_PROTOCOL_H
#define DA_PROTOCOL_H
#include <stdbool.h>
#include <stddef.h>
#include <stdatomic.h>
#include <stdint.h>

// Both peers are arm64. No pointer or OS handle is part of the shared ABI.
enum {
    DA_MAGIC = 0x44414c52,
    DA_VERSION = 1,
    DA_RATE = 48000,
    DA_CHANNELS = 2,
    DA_CAPACITY = 8192,
    DA_MAX_BLOCK = 2048,
    DA_LINE = 128
};
typedef struct {
    float l, r;
} Frame;
typedef struct {
    uint64_t sequence; // absolute index of the block's first frame
    double sampleTime;
    uint64_t hostTime;
    uint32_t frameCount, muteSerial;
} Block;
typedef struct {
    uint32_t magic, version, layoutBytes, feedbackBytes;
    uint64_t sessionGeneration, streamEpoch;
    uint32_t rate, channels, capacity, reserved;
} Header;
typedef struct {
    Header header;
    _Alignas(DA_LINE) _Atomic uint64_t written;
    _Atomic uint64_t discardThrough;
    _Atomic uint32_t active, finished, muted, overflow, muteSerial;
    _Alignas(DA_LINE) Frame pcm[DA_CAPACITY];
    Block blocks[DA_CAPACITY]; // metadata only at block starts, same indexing as pcm
} Production;
typedef struct {
    _Alignas(DA_LINE) _Atomic uint64_t read;
    _Atomic uint32_t invalid;
} Feedback;

_Static_assert(sizeof(Frame) == 8 && sizeof(Block) == 32 && sizeof(Header) == 48, "ABI");
_Static_assert(offsetof(Production, written) == 128 && offsetof(Production, pcm) == 256 &&
                   offsetof(Production, blocks) == 65792 && sizeof(Production) == 327936 &&
                   sizeof(Feedback) == 128 && offsetof(Feedback, read) == 0,
               "ABI layout");
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2, "lock-free cursors");

// Local views retain bounds and expected identity independent of shared data.
typedef struct {
    Production *p;
    Feedback *f;
    uint64_t generation, epoch, position, seen;
    uint32_t remaining;
    Block stamp;
} Ring;

typedef enum { DA_OK, DA_EMPTY, DA_FULL, DA_INVALID, DA_CLOSED, DA_QUIET } RingResult;
void da_init(Production *, Feedback *, uint64_t generation, uint64_t epoch);
bool da_bind(Ring *, Production *, size_t, Feedback *, size_t, uint64_t generation, uint64_t epoch);
bool da_open(const Ring *);
void da_revoke(Production *);
void da_mute(Production *, bool);
RingResult da_push(Ring *, const Frame *, uint32_t, double, uint64_t);
RingResult da_depth(Ring *, uint32_t *);
RingResult da_pull(Ring *, Frame *, uint32_t);
RingResult da_skip(Ring *, uint32_t);
#endif
