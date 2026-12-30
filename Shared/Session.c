#include "Session.h"
#include <math.h>
void da_end(Session *s) {
    s->driver = s->service = s->readyMask = 0;
    s->active = false;
    s->deadline = 0;
}
bool da_current(Session *s, uint32_t uid, uint64_t login, double now) {
    if (!isfinite(now) || !uid || !login || s->console != uid || s->login != login ||
        (!s->active && s->deadline && now >= s->deadline)) {
        da_end(s);
        return false;
    }
    return true;
}
bool da_hello(Session *s, const Hello *h, size_t n, Credentials c, double now) {
    if (!s || !h || n != sizeof *h || h->bytes != n || h->version != DA_VERSION || !h->instance ||
        h->reserved || !c.trusted || c.role != h->role || s->active || s->generation == UINT64_MAX ||
        !da_current(s, s->console, s->login, now))
        return false;
    if (c.role == DRIVER_PEER && !s->driver)
        s->driver = h->instance;
    else if (c.role == SERVICE_PEER && !s->service && c.uid == s->console && c.login == s->login)
        s->service = h->instance;
    else
        return false;
    if (!s->deadline)
        s->deadline = now + 2;
    if (s->driver && s->service)
        s->generation++;
    return true;
}
bool da_ready(Session *s, PeerRole role, uint64_t instance, uint64_t gen, double now) {
    if (!s || !s->driver || !s->service || s->generation != gen || s->active ||
        (role != DRIVER_PEER && role != SERVICE_PEER) || (s->readyMask & role) ||
        (role == DRIVER_PEER ? s->driver : s->service) != instance ||
        !da_current(s, s->console, s->login, now))
        return false;
    s->readyMask |= role;
    s->active = s->readyMask == (DRIVER_PEER | SERVICE_PEER);
    return true;
}
double da_retry(unsigned failures) {
    static const double seconds[] = {.25, .5, 1, 2, 5};
    return seconds[failures < 4 ? failures : 4];
}
