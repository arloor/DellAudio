#include "Output.h"
#include "Identity.h"
#include "Login.h"
#include "Supervisor.h"
#include "ParentRequirement.h"
#include <dispatch/dispatch.h>
#include <bsm/audit.h>
#include <sys/stat.h>
#include <signal.h>
#include <stdio.h>
#include <fcntl.h>
#include <ctype.h>

static Mapping mapping;
static Output output;
static xpc_connection_t broker;
static AudioDeviceID physical, virtualDevice;
static unsigned mode;
static bool active, everReady, holding, invalidProtocol, approved;
static pid_t supervisor;
static dispatch_source_t controlPipe;
static double permitDeadline;
static double since, deadline, idleSince;
static uint64_t latest;
static dispatch_source_t monitor;
static AudioObjectPropertyListenerBlock changed;
extern bool calibrate(Mapping *, AudioDeviceID);
static bool current_user(void) {
    struct stat st;
    return (!supervisor || supervisor == getppid()) && getuid() == OWNER_UID &&
           geteuid() == OWNER_UID && !stat("/dev/console", &st) &&
           st.st_uid == OWNER_UID;
}
static void retire(bool keepUnit) {
    atomic_store(&output.allowed, false);
    if (mapping.reply)
        atomic_store(&mapping.reply->feedback.invalid, 1);
    if (keepUnit)
        discard_renderer(&output);
    else
        close_output(&output);
    unmap_pair(&mapping);
    active = false;
}
static void finish(int code, const char *reason) {
    atomic_store(&output.allowed, false);
    approved = false;
    retire(false);
    printf("exit=%d reason=%s callbacks=%llu frames=%llu underruns=%llu clockResets=%llu invalid=%llu "
           "clipped=%llu gapDiscarded=%llu lastGapCallback=%llu\n",
           code, reason, atomic_load(&output.calls), atomic_load(&output.validFrames),
           atomic_load(&output.underruns), atomic_load(&output.clockResets), atomic_load(&output.bad),
           atomic_load(&output.clipped), atomic_load(&output.gapDiscarded),
           atomic_load(&output.lastGapCallback));
    fflush(stdout);
    exit(code);
}
static bool route(bool zero) {
    AudioDeviceID t = 0, v = 0;
    return current_user() && read_route(&t, &v, zero, approved && mode == LISTEN) && t == physical && v == virtualDevice;
}
static void accept_control(void) {
    uint8_t bytes[16] = {0};
    ssize_t count = read(STDIN_FILENO, bytes, sizeof bytes);
    if (count < 0 && (errno == EAGAIN || errno == EINTR))
        return;
    if (!count)
        finish(0, "controller-closed");
    Permit p;
    float volume = 0;
    uint32_t mute = 1;
    if (count < 0 || !active || !everReady || approved || mode != LISTEN ||
        !da_parse_permit(bytes, (size_t)count, &p) || monotonic() > permitDeadline ||
        !da_my_login(OWNER_UID) || !route(false) || !output.unit || !verify_output(&output) ||
        !da_open(&mapping.ring) || !read_controls(virtualDevice, &volume, &mute) ||
        !da_match_permit(p, volume, mute, atomic_load(&mapping.page->scalar),
                         atomic_load(&mapping.page->production.muted)) || !route(false))
        finish(32, "unverified-restore");
    // The first transfer always starts with a zero DSP gain. Only the
    // verified, read-back level can start a previously enrolled session.
    approved = true;
    output.restoreLimit = p.muted ? 0 : p.volume;
    output.restoreUntil = mach_absolute_time() + (uint64_t)(.16 / output.secondsPerTick);
    atomic_store(&output.authorizedRestore, true);
    atomic_store(&output.allowed, true);
    puts("armed controls=verified");
}
static bool watch_controller(void) {
    struct stat st;
    int flags = fcntl(STDIN_FILENO, F_GETFL);
    if (flags < 0 || fstat(STDIN_FILENO, &st) || !S_ISFIFO(st.st_mode) ||
        fcntl(STDIN_FILENO, F_SETFL, flags | O_NONBLOCK))
        return false;
    controlPipe = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0,
                                         dispatch_get_main_queue());
    if (!controlPipe)
        return false;
    dispatch_source_set_event_handler(controlPipe, ^{ accept_control(); });
    dispatch_activate(controlPipe);
    return true;
}
static void watch(AudioObjectID object, UInt32 key, UInt32 scope) {
    AudioObjectPropertyAddress a = {key, scope, 0};
    if (AudioObjectAddPropertyListenerBlock(object, &a, dispatch_get_main_queue(), changed))
        finish(30, "listener");
}
static void monitor_route(void) {
    changed = ^(UInt32 n, const AudioObjectPropertyAddress *addrs) {
      // A topology change never resolves to the new default or a same-name device.
      if (!route(false))
          finish(31, "target-or-route-changed");
    };
    UInt32 global = kAudioObjectPropertyScopeGlobal;
    watch(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, global);
    watch(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultSystemOutputDevice, global);
    watch(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, global);
    watch(physical, kAudioDevicePropertyDeviceIsAlive, global);
    watch(physical, kAudioDevicePropertyNominalSampleRate, global);
    watch(physical, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput);
    watch(physical, kAudioDevicePropertyBufferFrameSize, global);
}
static void activity(double now) {
    if (!active || mode != LISTEN || !approved)
        return;
    Production *p = &mapping.page->production;
    bool running = atomic_load(&mapping.page->running);
    if (!da_open(&mapping.ring) || (running && atomic_load(&p->finished))) {
        atomic_store(&output.allowed, false);
        return;
    }
    bool payload = atomic_load(&p->written) > atomic_load(&mapping.reply->feedback.read) &&
                   !atomic_load(&p->muted) && !atomic_load(&output.drained);
    if (running || payload) {
        idleSince = 0;
        if (!output.unit) {
            if (!route(false) || !open_output(&output, &mapping, physical) || !route(false))
                finish(27, "idle-rebind");
            atomic_store(&output.allowed, true);
            puts("resumed verified binding");
        }
    } else {
        if (!idleSince)
            idleSince = now;
        if (output.unit && now - idleSince >= 3 && !atomic_load(&p->finished)) {
            close_output(&output);
            puts("idle 3s, physical I/O stopped");
        }
    }
}
static void tick(void) {
    double now = monotonic();
    if (!current_user() || !da_my_login(OWNER_UID))
        finish(10, "inactive-console");
    if (mode == LISTEN && everReady && !approved && now > permitDeadline)
        finish(33, "controller-timeout");
    if (!active) {
        if (now > deadline)
            finish(11, "handshake-timeout");
        return;
    }
    if (mode == OBSERVE) {
        if (!da_open(&mapping.ring) || atomic_load(&mapping.page->production.written))
            finish(12, "unexpected-PCM");
        if ((!holding && now - since > .08) || now - since > 8)
            finish(0, "observe-complete");
        return;
    }
    activity(now);
    if (!route(mode == PREVIEW) || (output.unit && !verify_output(&output)) ||
        atomic_load(&output.bad) || (mode == PREVIEW && !output.unit))
        finish(13, "device-or-buffer");
    if (mode == PREVIEW && now - since > .65) {
        if (!atomic_load(&output.calls) || atomic_load(&output.validFrames) ||
            atomic_load(&output.applied))
            finish(14, "preview-gate");
        finish(0, "preview-silent");
    }
    if (mode == LISTEN && !atomic_load(&mapping.page->running) &&
        atomic_load(&mapping.page->production.finished) &&
        (atomic_load(&output.drained) || atomic_load(&mapping.page->production.muted) ||
         !atomic_load(&mapping.page->production.written))) {
        // The old epoch cannot accept another write. Prepare before the next StartIO.
        atomic_store(&output.drained, false);
        send_owned(broker, packet(REFRESH, latest));
    }
    if (mode == LISTEN && now - since > 10) {
        printf("health calls=%llu rendered=%llu underruns=%llu resets=%llu invalid=%llu clipped=%llu "
               "q=%u ppm=%.2f gain=%.4f gapDiscarded=%llu lastGapCallback=%llu\n",
               atomic_load(&output.calls), atomic_load(&output.validFrames),
               atomic_load(&output.underruns), atomic_load(&output.clockResets),
               atomic_load(&output.bad), atomic_load(&output.clipped), atomic_load(&output.depth),
               atomic_load(&output.ppm), atomic_load(&output.applied),
               atomic_load(&output.gapDiscarded), atomic_load(&output.lastGapCallback));
        since = now;
    }
}
static void event(xpc_object_t msg) {
    if (xpc_get_type(msg) != XPC_TYPE_DICTIONARY || xpc_connection_get_euid(broker) != BROKER_UID ||
        !current_user())
        finish(20, "broker-disconnected");
    if (invalidProtocol)
        finish(80, "unexpected-packet");
    uint64_t g = number(msg, "generation");
    switch (parse(msg)) {
    case PULSE:
        if (!active || g != latest || mode != LISTEN)
            finish(28, "bad-activity");
        activity(monotonic());
        break;
    case REVOKE:
        if (g && g != latest)
            finish(21, "wrong-revocation");
        retire(mode == LISTEN);
        deadline = monotonic() + 5;
        break;
    case OFFER:
        if (!g || g <= latest || !accept_mapping(&mapping, msg))
            finish(22, "invalid-offer");
        latest = g;
        send_owned(broker, packet(READY, g));
        break;
    case ACTIVE:
        if (!g || g != latest || active || !da_open(&mapping.ring) || !mapping.page ||
            atomic_load(&mapping.reply->echo) != mapping.page->challenge)
            finish(23, "invalid-activation");
        active = true;
        since = monotonic();
        if (mode == CALIBRATE) {
            bool ok = route(true) && calibrate(&mapping, virtualDevice);
            finish(ok ? 0 : 24, ok ? "unity-confirmed" : "gain-unverified");
        }
        if (mode != OBSERVE && (!everReady || output.unit || atomic_load(&mapping.page->running))) {
            if (!route(!everReady) || !open_output(&output, &mapping, physical) || !route(!everReady))
                finish(25, "output-binding");
            atomic_store(&output.allowed, mode == LISTEN && approved);
        }
        if (!everReady && mode == LISTEN)
            permitDeadline = monotonic() + 6;
        everReady = true;
        activity(since);
        printf("ready mode=%u generation=%llu mapping=%zu+%zu verified=1\n", mode, g,
               page_size(sizeof(LivePage)), page_size(sizeof(LiveReply)));
        break;
    default:
        finish(26, "invalid-message");
    }
}
static bool broker_requirement(void) {
    // Root owns both the installed executable and this pin. No caller-supplied requirement.
    char hash[41] = {0}, req[96];
    int fd = open(INSTALL_ROOT "/broker.cdhash", O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    struct stat st;
    if (fd < 0)
        return false;
    bool ok = !fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == 0 && !(st.st_mode & 022) &&
              st.st_size == 40 && read(fd, hash, 40) == 40;
    close(fd);
    if (!ok)
        return false;
    for (int i = 0; i < 40; i++)
        if (!isxdigit((unsigned char)hash[i]))
            return false;
    snprintf(req, sizeof req, "cdhash H\"%s\"", hash);
    return !xpc_connection_set_peer_code_signing_requirement(broker, req);
}
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc != 2)
        return 64;
    if (!strcmp(argv[1], "--observe"))
        mode = OBSERVE;
    else if (!strcmp(argv[1], "--invalid-protocol")) {
        mode = OBSERVE;
        invalidProtocol = true;
    } else if (!strcmp(argv[1], "--hold")) {
        mode = OBSERVE;
        holding = true;
    } else if (!strcmp(argv[1], "--preview"))
        mode = PREVIEW;
    else if (!strcmp(argv[1], "--managed"))
        mode = LISTEN;
    else if (!strcmp(argv[1], "--calibrate-virtual"))
        mode = CALIBRATE;
    else
        return 64;
    if (!current_user() || !da_my_login(OWNER_UID))
        return 65;
    if (mode == LISTEN || mode == CALIBRATE) {
        supervisor = getppid();
        if (!da_parent_is_signed(supervisor, PARENT_REQUIREMENT) ||
            (mode == LISTEN && !watch_controller()))
            return 68;
    }
    if (mode != OBSERVE) {
        if (!read_route(&physical, &virtualDevice, true, false))
            return 66;
        monitor_route();
    }
    broker = xpc_connection_create_mach_service(SERVICE_NAME, dispatch_get_main_queue(),
                                                XPC_CONNECTION_MACH_SERVICE_PRIVILEGED);
    if (!broker || !broker_requirement())
        return 67;
    xpc_connection_set_event_handler(broker, ^(xpc_object_t msg) {
      event(msg);
    });
    xpc_connection_activate(broker);
    xpc_object_t hello = packet(HELLO_AGENT, 0);
    xpc_dictionary_set_uint64(hello, "mode", mode);
    if (invalidProtocol)
        xpc_dictionary_set_uint64(hello, "version", WIRE_VERSION + 1);
    send_owned(broker, hello);
    deadline = monotonic() + 6;
    monitor = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(monitor, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                              250 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(monitor, ^{
      tick();
    });
    dispatch_activate(monitor);
    signal(SIGTERM, SIG_IGN);
    dispatch_source_t stop =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(stop, ^{
      finish(0, "requested");
    });
    dispatch_activate(stop);
    dispatch_main();
}
