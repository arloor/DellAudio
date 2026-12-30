#include "Engine.h"
#include <math.h>
#include <string.h>
float da_db(float x) {
    return x > 0 ? fmaxf(-96, 20 * log10f(x)) : -96;
}
float da_scalar(float db) {
    return db <= -96 ? 0 : powf(10, db / 20);
}
void da_gain_set(Gain *g, float x, bool muted) {
    if (muted || !isfinite(x) || x <= 0 || x > 1) {
        *g = (Gain){0};
        return;
    }
    if (x == g->goal)
        return;
    g->goal = x;
    g->step = (x - g->level) / DA_FADE;
    g->left = DA_FADE;
}
void da_gain_apply(Gain *g, Frame *p, uint32_t n) {
    if (!g->goal) {
        memset(p, 0, n * sizeof *p);
        return;
    }
    for (uint32_t i = 0; i < n; i++) {
        if (g->left) {
            g->level += g->step;
            if (!--g->left)
                g->level = g->goal;
        }
        p[i].l = isfinite(p[i].l) ? p[i].l * g->level : 0;
        p[i].r = isfinite(p[i].r) ? p[i].r * g->level : 0;
    }
}
