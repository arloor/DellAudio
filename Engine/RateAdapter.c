// Fixed-footprint, causal, variable-rate polyphase low-pass filter for +/-500 ppm.
// One history per stream, one read-only coefficient bank prepared before I/O.
#include "Engine.h"
#include <arm_neon.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum { TAPS = 80, DELAY = TAPS / 2, PHASE_BITS = 13, PHASES = 1 << PHASE_BITS };
static const int64_t ONE = INT64_C(1) << 32;
static _Alignas(64) float coefficients[PHASES + 1][TAPS];
static pthread_once_t initialized = PTHREAD_ONCE_INIT;
struct RateAdapter {
    // Input consumed is ceil(next position). The next position relative to
    // the first unread sample therefore always lies in (-1,0].
    int64_t phase, step;
    uint64_t inputs;
    Frame data[TAPS + DA_MAX_BLOCK + 4];
};
static void prepare(void) {
    // Four-term Blackman-Harris. 21.84 kHz cutoff leaves a transition
    // between 20 kHz and the worst-case Nyquist frequency (23.988 kHz).
    for (int p = 0; p <= PHASES; p++) {
        double sum = 0, values[TAPS];
        for (int j = 0; j < TAPS; j++) {
            double x = j - (DELAY - 1) - (double)p / PHASES;
            double a = M_PI * x / DELAY;
            double window = .35875 + .48829 * cos(a) + .14128 * cos(2 * a) + .01168 * cos(3 * a);
            values[j] = window * (x == 0 ? .91 : sin(.91 * M_PI * x) / (M_PI * x));
            sum += values[j];
        }
        for (int j = 0; j < TAPS; j++)
            coefficients[p][j] = (float)(values[j] / sum);
    }
}
RateAdapter *da_adapter_create(void) {
    if (pthread_once(&initialized, prepare))
        return NULL;
    return calloc(1, sizeof(RateAdapter));
}
void da_adapter_destroy(RateAdapter *a) {
    free(a);
}
bool da_adapter_reset(RateAdapter *a) {
    if (!a)
        return false;
    memset(a, 0, sizeof *a);
    return true;
}
static inline Frame filter(const Frame *x, const float *coeff) {
    float32x4_t l0 = vdupq_n_f32(0), r0 = l0, l1 = l0, r1 = l0;
    for (int j = 0; j < TAPS; j += 8) {
        float32x4x2_t first = vld2q_f32((const float *)(x + j));
        float32x4x2_t second = vld2q_f32((const float *)(x + j + 4));
        float32x4_t c0 = vld1q_f32(coeff + j), c1 = vld1q_f32(coeff + j + 4);
        l0 = vfmaq_f32(l0, c0, first.val[0]);
        r0 = vfmaq_f32(r0, c0, first.val[1]);
        l1 = vfmaq_f32(l1, c1, second.val[0]);
        r1 = vfmaq_f32(r1, c1, second.val[1]);
    }
    return (Frame){vaddvq_f32(vaddq_f32(l0, l1)), vaddvq_f32(vaddq_f32(r0, r1))};
}
bool da_convert(RateAdapter *a, Ring *r, Frame *out, uint32_t n, double ratio, bool tail) {
    if (!a || !out || !n || n > DA_MAX_BLOCK || !isfinite(ratio) || ratio < .9995 || ratio > 1.0005)
        return false;
    int64_t step = llround(ratio * ONE), cursor = a->phase, end = cursor + n * step;
    uint32_t need = (uint32_t)((end + ONE - 1) >> 32), count = need;
    if (need > DA_MAX_BLOCK + 4)
        return false;
    if (tail) {
        uint32_t depth;
        if (da_depth(r, &depth) != DA_OK)
            return false;
        if (count > depth)
            count = depth;
    }
    Frame *input = a->data + TAPS;
    if (count && da_pull(r, input, count) != DA_OK)
        return false;
    for (unsigned i = 0; i < count; i++) {
        if (!isfinite(input[i].l))
            input[i].l = 0;
        if (!isfinite(input[i].r))
            input[i].r = 0;
    }
    if (count < need)
        memset(input + count, 0, (need - count) * sizeof(Frame));
    for (unsigned i = 0; i < n; i++, cursor += step) {
        // ARM64 arithmetic shift floors negative phase. Rounding to the
        // nearest phase includes the endpoint, with no linear interpolation.
        unsigned bank =
            (unsigned)(((uint64_t)(uint32_t)cursor + (ONE >> (PHASE_BITS + 1))) >> (32 - PHASE_BITS));
        out[i] = filter(a->data + 1 + (cursor >> 32), coefficients[bank]);
    }
    memmove(a->data, a->data + need, TAPS * sizeof(Frame));
    a->phase = end - need * ONE;
    a->step = step;
    a->inputs += count;
    return true;
}
double da_actual_rate(const RateAdapter *a) {
    return (double)a->step / ONE;
}
double da_latency(const RateAdapter *a) {
    return (double)DELAY / DA_RATE;
}
uint64_t da_input_count(const RateAdapter *a) {
    return a->inputs;
}
