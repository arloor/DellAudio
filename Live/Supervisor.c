#include "Supervisor.h"
#include <Security/Security.h>
#include <math.h>
#include <string.h>
#include <unistd.h>

// Only the OS parent can hold the other side of the inherited controller pipe.
// Match its actual running code against this build's exact CDHash. If it dies
// during evaluation getppid() changes and the result is discarded.
bool da_parent_is_signed(pid_t parent, const char *requirement) {
    if (parent < 2 || parent != getppid() || !requirement)
        return false;
    CFNumberRef pid = CFNumberCreate(NULL, kCFNumberSInt32Type, &parent);
    CFStringRef text = CFStringCreateWithCString(NULL, requirement, kCFStringEncodingASCII);
    CFDictionaryRef attrs = NULL;
    SecCodeRef code = NULL;
    SecRequirementRef rule = NULL;
    const void *keys[] = {kSecGuestAttributePid};
    const void *values[] = {pid};
    if (pid)
        attrs = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks,
                                   &kCFTypeDictionaryValueCallBacks);
    bool ok = attrs && text && SecRequirementCreateWithString(text, kSecCSDefaultFlags, &rule) == 0 &&
              SecCodeCopyGuestWithAttributes(NULL, attrs, kSecCSDefaultFlags, &code) == 0 &&
              SecCodeCheckValidity(code, kSecCSStrictValidate, rule) == 0 && parent == getppid();
    if (rule) CFRelease(rule);
    if (code) CFRelease(code);
    if (attrs) CFRelease(attrs);
    if (text) CFRelease(text);
    if (pid) CFRelease(pid);
    return ok;
}

// One eight-byte message, from the attested parent only. No reusable named
// endpoint, user file or command-line value can unlock the render callback.
bool da_parse_permit(const uint8_t *bytes, size_t length, Permit *result) {
    if (!bytes || !result || length != 8 || bytes[0] != 'D' || bytes[1] != 'A' ||
        bytes[2] != 1 || bytes[3] > 1)
        return false;
    uint32_t bits;
    memcpy(&bits, bytes + 4, 4);
    bits = CFSwapInt32LittleToHost(bits);
    float volume;
    memcpy(&volume, &bits, sizeof volume);
    if (!isfinite(volume) || volume < 0 || volume > 1)
        return false;
    *result = (Permit){volume, bytes[3] != 0};
    return true;
}
bool da_match_permit(Permit p, float level, uint32_t mute, float page, uint32_t quiet) {
    return isfinite(p.volume) && p.volume >= 0 && p.volume <= 1 &&
           level == p.volume && page == p.volume && mute == (uint32_t)p.muted &&
           quiet == (uint32_t)(p.muted || p.volume == 0);
}
