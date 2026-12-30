#ifndef DA_ENGINE_H
#define DA_ENGINE_H
#include "../Shared/Protocol.h"
enum { DA_FADE = 240 };
typedef struct {
    float level, goal, step;
    uint32_t left;
} Gain;
float da_db(float scalar);
float da_scalar(float db);
void da_gain_set(Gain *, float scalar, bool muted);
void da_gain_apply(Gain *, Frame *, uint32_t frames);

// Converter lifetime belongs to the non-realtime control path.
typedef struct RateAdapter RateAdapter;
RateAdapter *da_adapter_create(void);
void da_adapter_destroy(RateAdapter *);
bool da_adapter_reset(RateAdapter *);
bool da_convert(RateAdapter *, Ring *, Frame *, uint32_t, double ratio, bool tail);
double da_actual_rate(const RateAdapter *);
double da_latency(const RateAdapter *);
uint64_t da_input_count(const RateAdapter *);

typedef struct {
    Ring reader;
    RateAdapter *adapter; // NULL is the transparent path, only for exact unity rate
    Gain gain;
    uint32_t prefill;
    bool ready, needsReset, ended;
    uint64_t underflows, skipped, rendered, padded, invalid, muted, waits;
    uint32_t muteSerial;
} Renderer;
bool da_render(Renderer *, Frame *, uint32_t, double ratio, float level, bool mute);
bool da_rearm(Renderer *); // control queue with callback quiescent

typedef struct {
    double inSample, inHost, outSample, outHost;
    double filtered, estimate, integral, ppm;
    bool started, discontinuity;
} Drift;
double da_drift(Drift *, double inSample, double inHost, double outSample, double outHost, double depth,
                double target, double dt);
#endif
