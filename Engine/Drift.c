#include "Engine.h"
#include <math.h>

static double clamp(double x, double limit) {
    return fmax(-limit, fmin(x, limit));
}
// Hosts are monotonic seconds of the first sample (not callback arrival).
// depth is observed just before rendering. Subtract the unelapsed portion of
// the latest producer block so unequal block sizes don't modulate playback.
double da_drift(Drift *d, double inSample, double inHost, double outSample, double outHost, double depth,
                double target, double dt) {
    if (!isfinite(inSample) || !isfinite(inHost) || !isfinite(outSample) || !isfinite(outHost) ||
        !isfinite(depth) || !isfinite(target) || !(dt > 0 && dt < 0.1) || depth < -DA_MAX_BLOCK ||
        depth > DA_CAPACITY || fabs(outHost - inHost) > 0.2) {
        *d = (Drift){.discontinuity = true};
        return 1;
    }
    if (!d->started) {
        *d = (Drift){.started = true,
                     .inHost = inHost,
                     .outHost = outHost,
                     .inSample = inSample,
                     .outSample = outSample};
    }
    double inputSec = inHost - d->inHost, outputSec = outHost - d->outHost;
    if (inputSec < 0 || outputSec < 0 || inSample < d->inSample || outSample < d->outSample ||
        inputSec > 1.2 || outputSec > 1.2) {
        *d = (Drift){.discontinuity = true};
        return 1;
    }
    if (inputSec >= 1 && outputSec >= 1) {
        double inputHz = (inSample - d->inSample) / inputSec;
        double outputHz = (outSample - d->outSample) / outputSec;
        double measured = (inputHz / outputHz - 1) * 1e6;
        if (!isfinite(measured) || fabs(measured) > 550 || fabs(outputHz - DA_RATE) > 100) {
            *d = (Drift){.discontinuity = true};
            return 1;
        }
        d->estimate += 0.65 * (measured - d->estimate);
        d->inSample = inSample;
        d->inHost = inHost;
        d->outSample = outSample;
        d->outHost = outHost;
    }
    d->filtered += dt / (1.5 + dt) * (depth - target - d->filtered);
    double control = d->estimate + 3 * d->filtered + d->integral;
    if (fabs(control) < 500 || control * d->filtered < 0)
        d->integral = clamp(d->integral + 0.15 * dt * d->filtered, 75);
    d->ppm += clamp(clamp(control, 500) - d->ppm, 90 * dt);
    return 1 + d->ppm * 1e-6;
}
