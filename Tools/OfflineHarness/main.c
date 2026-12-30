#include "../../Tests/Test.h"
#include "../../Engine/Engine.h"
#include "NullSink.h"
#include <math.h>
#include <string.h>

enum { N = 512, WARM = 4096, FIT = 480000 };
static const double amp = 0.251188643150958;
static Production page;
static Feedback feedback;
static Ring writer;
static Renderer v;
static Frame in[DA_MAX_BLOCK], out[DA_MAX_BLOCK];
static uint64_t gen;
static uint32_t seed;
static void reset(bool convert) {
    if (v.adapter)
        da_adapter_destroy(v.adapter);
    da_init(&page, &feedback, ++gen, 1);
    CHECK(da_bind(&writer, &page, sizeof page, &feedback, sizeof feedback, gen, 1));
    da_mute(&page, false);
    v = (Renderer){.reader = writer,
                   .gain = {1, 1, 0, 0},
                   .prefill = 1,
                   .adapter = convert ? da_adapter_create() : NULL};
    if (convert)
        CHECK(v.adapter);
}
static void submit(unsigned n) {
    OK(da_push(&writer, in, n, writer.position, writer.position + 1));
}
static void exact(void) {
    reset(false);
    NullSink sink = {0};
    double maxError = 0;
    for (unsigned i = 0; i < 1024; i++) {
        unsigned n = (i * 971) % DA_MAX_BLOCK + 1;
        da_pattern(in, n, sink.count, seed);
        submit(n);
        CHECK(da_render(&v, out, n, 1, 1, false));
        CHECK(!memcmp(in, out, n * sizeof *in));
        da_check(&sink, out, n, seed);
    }
    CHECK(!sink.mismatch && !sink.nonfinite && v.reader.position == writer.position);
    for (unsigned k = 0; k < 5; k++) {
        for (unsigned i = 0; i < N; i++) {
            switch (k) {
            case 0:
                in[i] = (Frame){i == 7, 0};
                break;
            case 1:
                in[i] = (Frame){0, i >= 120};
                break;
            case 2:
                in[i] = (Frame){sinf(i * 2 * M_PI * 441 / DA_RATE), cosf(i * 2 * M_PI * 1709 / DA_RATE)};
                break;
            case 3:
                in[i] = (Frame){0, 0};
                break;
            default:
                in[i] = (Frame){i == 0 ? -1 : 1, i == N - 1 ? -1 : 1};
            }
        }
        submit(N);
        CHECK(da_render(&v, out, N, 1, 1, false));
        CHECK(!memcmp(in, out, N * sizeof *in));
        v.gain = (Gain){.5, .5, 0, 0};
        submit(N);
        CHECK(da_render(&v, out, N, 1, .5, false));
        for (unsigned i = 0; i < N; i++)
            maxError =
                fmax(maxError, fmax(fabs(out[i].l - .5 * in[i].l), fabs(out[i].r - .5 * in[i].r)));
        v.gain = (Gain){1, 1, 0, 0};
    }
    CHECK(maxError <= 1e-6);
    in[0] = (Frame){NAN, INFINITY};
    submit(1);
    CHECK(da_render(&v, out, 1, 1, 1, false) && !out[0].l && !out[0].r);
    for (unsigned k = 0; k < 2; k++) {
        submit(N);
        CHECK(!da_render(&v, out, N, 1, k ? 0 : .686, !k));
        for (unsigned i = 0; i < N; i++)
            CHECK(out[i].l == 0 && out[i].r == 0);
    }
    for (unsigned i = 0; i < N; i++)
        in[i] = (Frame){1, -1};
    submit(N);
    CHECK(da_render(&v, out, 120, 1, 1, false));
    CHECK(fabs(out[119].l - .5) < 1e-6);
    CHECK(da_render(&v, out, 240, 1, .25, false));
    CHECK(fabs(out[0].l - (.5 - .25 / 240)) < 1e-6 && out[239].l == .25 && out[239].r == -.25);
    for (unsigned i = 1; i < 240; i++)
        CHECK(out[i].l < out[i - 1].l);
    printf("exact frames=%llu mismatches=%llu peakError=%.3g halfError=%.3g fade=240\n", sink.count,
           sink.mismatch, sink.error, maxError);
}
static void faults(void) {
    reset(false);
    for (unsigned i = 0; i < N; i++)
        in[i] = (Frame){.75, -.5};
    submit(N);
    submit(N);
    da_mute(&page, true);
    da_mute(&page, false);
    in[0] = (Frame){.1, .1};
    submit(N);
    CHECK(!da_render(&v, out, N, 1, 1, false) && v.skipped == 2 * N);
    CHECK(da_render(&v, out, N, 1, 1, false) && fabs(out[0].l - .1 / 240) < 1e-6);
    CHECK(!da_render(&v, out, N, 1, 1, false) && v.underflows == 1);
    for (unsigned i = 0; i < N; i++)
        CHECK(!out[i].l && !out[i].r);
    v.prefill = 2 * N;
    submit(N);
    CHECK(!da_render(&v, out, N, 1, 1, false));
    submit(N);
    CHECK(da_render(&v, out, N, 1, 1, false));
    da_revoke(&page);
    CHECK(!da_render(&v, out, N, 1, 1, false));
    for (unsigned i = 0; i < N; i++)
        CHECK(!out[i].l && !out[i].r);

    reset(true);
    for (unsigned i = 0; i < N; i++)
        in[i] = (Frame){1, 1};
    submit(N);
    submit(N);
    CHECK(da_render(&v, out, N, 1.0002, 1, false));
    da_mute(&page, true);
    CHECK(!da_render(&v, out, N, 1.0002, 1, false) && v.needsReset);
    da_mute(&page, false);
    CHECK(da_rearm(&v));
    memset(in, 0, sizeof in);
    submit(N);
    submit(N);
    CHECK(da_render(&v, out, N, 1.0002, 1, false));
    for (unsigned i = 0; i < N; i++)
        CHECK(!out[i].l && !out[i].r);
    // Stop before the consumer is ready. Preserve both markers, pad only after the end.
    for (unsigned msec = 50; msec <= 200; msec *= 2) {
        reset(false);
        uint32_t length = msec * 48;
        unsigned sent = 0, received = 0;
        while (sent < length) {
            unsigned n = length - sent < N ? length - sent : N;
            da_pattern(in, n, sent, seed);
            submit(n);
            sent += n;
            if (sent >= DA_CAPACITY - N && sent < length) {
                CHECK(da_render(&v, out, N, 1, 1, false));
                da_pattern(in, N, received, seed);
                CHECK(!memcmp(in, out, N * sizeof *in));
                received += N;
            }
        }
        atomic_store(&page.finished, 1);
        while (!v.ended) {
            CHECK(da_render(&v, out, N, 1, 1, false));
            unsigned n = length - received < N ? length - received : N;
            da_pattern(in, n, received, seed);
            CHECK(!memcmp(in, out, n * sizeof *in));
            received += n;
            for (unsigned j = n; j < N; j++)
                CHECK(!out[j].l && !out[j].r);
        }
        CHECK(received == length && v.padded < N && !v.skipped);
    }

    // 250 ms of producer time with a stalled consumer. Require a new mapping.
    reset(false);
    unsigned refused = 0;
    for (unsigned i = 0; i < 12000; i += 480) {
        RingResult result = da_push(&writer, in, 480, i, i);
        if (result != DA_OK)
            refused += 480;
    }
    CHECK(atomic_load(&page.overflow) && refused == 3840 && !da_open(&v.reader));
    CHECK(!da_render(&v, out, N, 1, 1, false));
    uint64_t old = gen;
    reset(false);
    CHECK(gen != old && !writer.position);
    da_mute(&page, true);
    CHECK(da_push(&writer, in, N, 0, 0) == DA_QUIET && !da_render(&v, out, N, 1, .686, true));
    da_mute(&page, false);
    da_pattern(in, N, 0, seed + 1);
    submit(N);
    CHECK(da_render(&v, out, N, 1, 1, false));
    CHECK(out[N - 1].l == in[N - 1].l && out[N - 1].r == in[N - 1].r);
    Drift d = {0};
    da_drift(&d, 0, 0, 0, 0, N, N, .01);
    da_drift(&d, 48100, 1, 48000, 1, N, N, .01);
    CHECK(d.discontinuity);
    da_drift(&d, 0, 2, 0, 2, N, N, .01);
    CHECK(!d.discontinuity);
    da_drift(&d, 128, 2.2, 256, 3, N, N, .01);
    CHECK(d.discontinuity);
    for (unsigned i = 0; i < 1000; i++) {
        double before = d.ppm;
        double rate = da_drift(&d, i * 480, i * .01, i * 480, i * .01, 7000, N, .01);
        CHECK(rate <= 1.0005 && rate >= .9995 && fabs(before - d.ppm) <= .901 && fabs(d.integral) <= 75);
    }
    printf("faults stall_ms=250 refused=%u controlled_rebuffer_frames=%d tail_ms=50,100,200\n", refused,
           2 * N);
}

static float window[FIT];
static double tone(double hz, double ratio, float level, unsigned count, double *residual) {
    reset(true);
    unsigned total = WARM + count;
    double step = 2 * M_PI * hz / DA_RATE;
    for (unsigned done = 0; done < total;) {
        uint32_t depth;
        OK(da_depth(&v.reader, &depth));
        unsigned n = total - done < N ? total - done : N;
        while (depth < n + 8) {
            for (unsigned i = 0; i < N; i++)
                in[i] = (Frame){amp * sin((writer.position + i) * step), 0};
            submit(N);
            depth += N;
        }
        CHECK(da_render(&v, out, n, ratio, level, false));
        for (unsigned i = 0; i < n; i++) {
            CHECK(isfinite(out[i].l) && out[i].r == 0);
            if (done + i >= WARM)
                window[done + i - WARM] = out[i].l;
        }
        done += n;
    }
    // Rectangular window. Least-squares fit at the quantized converter rate with
    // independent quadratures, including the non-integer-cycle cross term.
    step *= da_actual_rate(v.adapter);
    double ss = 0, cc = 0, sc = 0, sy = 0, cy = 0;
    for (unsigned i = 0; i < count; i++) {
        double s = sin(i * step), c = cos(i * step), y = window[i];
        ss += s * s;
        cc += c * c;
        sc += s * c;
        sy += s * y;
        cy += c * y;
    }
    double a = (sy * cc - cy * sc) / (ss * cc - sc * sc), b = (cy * ss - sy * sc) / (ss * cc - sc * sc);
    if (residual) {
        double power = 0, noise = 0;
        for (unsigned i = 0; i < count; i++) {
            double ref = a * sin(i * step) + b * cos(i * step), delta = window[i] - ref;
            noise += delta * delta;
            power += ref * ref;
        }
        *residual = 10 * log10(noise / power);
    }
    return 20 * log10(hypot(a, b) / amp);
}
static void quality(double ratio) {
    double noise, db = tone(1000, ratio, 1, FIT, &noise);
    printf("tone ratio=%.10f actual=%.10f latency_ms=%.4f fit=%d residual_dB=%.4f gain_dB=%.5f\n", ratio,
           da_actual_rate(v.adapter), 1000 * da_latency(v.adapter), FIT, noise, db);
    CHECK(isfinite(noise) && noise <= -80 && fabs(db) <= .1);
    double low = 0, high = 0, worstLow = 0, worstHigh = 0;
    unsigned points = 0;
    for (unsigned j = 0; j <= 240; j++) {
        double hz = fmin(20000, 20 * pow(1000, j / 240.));
        double error = fabs(tone(hz, ratio, 1, 16384, NULL));
        points++;
        CHECK(isfinite(error));
        if (hz <= 18000 && error > low) {
            low = error;
            worstLow = hz;
        }
        if (hz > 18000 && error > high) {
            high = error;
            worstHigh = hz;
        }
    }
    for (unsigned hz = 18000; hz <= 20000; hz += 50) {
        double error = fabs(tone(hz, ratio, 1, 16384, NULL));
        points++;
        CHECK(isfinite(error));
        if (hz == 18000 && error > low) {
            low = error;
            worstLow = hz;
        }
        if (hz > 18000 && error > high) {
            high = error;
            worstHigh = hz;
        }
    }
    printf("sweep points=%u n=16384 warm=%d max20_18k_dB=%.6f at_Hz=%.2f max18_20k_dB=%.6f at_Hz=%.2f\n",
           points, WARM, low, worstLow, high, worstHigh);
    CHECK(low <= .1 && high <= .5);
}
// Continuous log sweep with the reference evaluated at fractional input time.
// A 200 ms leading guard gives the FIR a steady 20 Hz input before measurement.
static double chirp(double t) {
    const double k = log(1000.) / 8;
    double seconds = t / DA_RATE - .2;
    double cycles = seconds < 0 ? 20 * seconds : 20 * expm1(k * seconds) / k;
    return amp * sin(2 * M_PI * cycles);
}
static void continuous(double ratio) {
    reset(true);
    double time = 0, peak = 0, energy = 0, reference = 0;
    for (unsigned b = 0; b < 780; b++) {
        uint32_t depth;
        OK(da_depth(&v.reader, &depth));
        while (depth < N + 4) {
            for (unsigned j = 0; j < N; j++)
                in[j] = (Frame){chirp(writer.position + j), 0};
            submit(N);
            depth += N;
        }
        CHECK(da_render(&v, out, N, ratio, 1, false));
        double rate = da_actual_rate(v.adapter);
        for (unsigned j = 0; j < N; j++) {
            double t = time + j * rate - DA_RATE * da_latency(v.adapter);
            CHECK(out[j].r == 0 && isfinite(out[j].l));
            if (t < .2 * DA_RATE || t > 8.2 * DA_RATE)
                continue;
            double ref = chirp(t), delta = out[j].l - ref;
            peak = fmax(peak, fabs(delta));
            energy += delta * delta;
            reference += ref * ref;
        }
        time += N * rate;
    }
    printf("continuous sweep=20-20000Hz seconds=8 ratio=%.7f peak_abs=%.8f relative_rms_dB=%.4f\n",
           ratio, peak, 10 * log10(energy / reference));
    CHECK(peak < .001 && energy < reference * .000001);
}
// In-memory only. The fit excludes startup and uses the actual fixed-point step.
// Residual is relative to the fitted fundamental, not an analog noise measurement.
static void response(void) {
    const double ratios[] = {.9995, .9998, 1, 1.0002, 1.0005};
    const unsigned frequencies[] = {20, 100, 1000, 5000, 10000, 15000, 18000, 19000, 20000, 21000,
                                    21840, 22000, 23000};
    const float levels[] = {1, .03f};
    for (unsigned r = 0; r < sizeof ratios / sizeof ratios[0]; r++) {
        double ratio = ratios[r];
        quality(ratio);
        for (unsigned k = 0; k < sizeof levels / sizeof levels[0]; k++) {
            double expected = 20 * log10(levels[k]);
            for (unsigned j = 0; j < sizeof frequencies / sizeof frequencies[0]; j++) {
                unsigned hz = frequencies[j];
                double residual, db = tone(hz, ratio, levels[k], DA_RATE, &residual);
                CHECK(isfinite(db) && isfinite(residual));
                if (hz <= 20000)
                    CHECK(fabs(db - expected) < .01);
                printf("response ppm=%+.0f level=%.2f Hz=%u gain_dB=%.7f error_dB=%+.7f "
                       "residual_dB=%.3f\n",
                       1e6 * (ratio - 1), levels[k], hz, db, db - expected, residual);
            }
        }
    }
    da_adapter_destroy(v.adapter);
    puts("PASS response");
}
int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--response")) {
        response();
        return 0;
    }
    seed = argc > 1 ? strtoul(argv[1], NULL, 10) : 2725;
    exact();
    faults();
    quality(.9998);
    quality(1.0002);
    continuous(.9998);
    continuous(1.0002);
    da_adapter_destroy(v.adapter);
    printf("PASS OfflineHarness checks=%lu seed=%u\n", checks, seed);
}
