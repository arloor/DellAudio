#include "Login.h"
#include <SystemConfiguration/SystemConfiguration.h>
#include <bsm/audit.h>
#include <sys/stat.h>
#include <unistd.h>

static uint32_t positive(CFDictionaryRef d, CFStringRef key) {
    CFNumberRef number = CFDictionaryGetValue(d, key);
    int64_t value;
    return number && CFGetTypeID(number) == CFNumberGetTypeID() && !CFNumberIsFloatType(number) &&
                   CFNumberGetValue(number, kCFNumberSInt64Type, &value) && value > 0 && value < UINT32_MAX
               ? (uint32_t)value : 0;
}

uint32_t da_session_from_console(CFTypeRef value, uid_t owner) {
    if (!owner || !value || CFGetTypeID(value) != CFDictionaryGetTypeID() ||
        positive(value, CFSTR("UID")) != owner)
        return 0;
    CFArrayRef list = CFDictionaryGetValue(value, CFSTR("SessionInfo"));
    if (!list || CFGetTypeID(list) != CFArrayGetTypeID() || CFArrayGetCount(list) > 128)
        return 0;
    uint32_t found = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(list); ++i) {
        CFDictionaryRef item = CFArrayGetValueAtIndex(list, i);
        if (!item || CFGetTypeID(item) != CFDictionaryGetTypeID())
            return 0;
        if (CFDictionaryGetValue(item, CFSTR("kCGSSessionOnConsoleKey")) != kCFBooleanTrue)
            continue;
        uint32_t audit = positive(item, CFSTR("kCGSSessionAuditIDKey"));
        if (found || !audit || audit != positive(item, CFSTR("kSCSecuritySessionID")) ||
            positive(item, CFSTR("kCGSSessionUserIDKey")) != owner ||
            CFDictionaryGetValue(item, CFSTR("kCGSessionLoginDoneKey")) != kCFBooleanTrue)
            return 0;
        found = audit;
    }
    return found;
}

uint32_t da_console_id(uid_t owner) {
    struct stat st;
    if (!owner || stat("/dev/console", &st) || st.st_uid != owner)
        return 0;
    CFStringRef key = SCDynamicStoreKeyCreateConsoleUser(NULL);
    if (!key)
        return 0;
    CFPropertyListRef state = SCDynamicStoreCopyValue(NULL, key);
    CFRelease(key);
    if (!state)
        return 0;
    uint32_t result = da_session_from_console(state, owner);
    CFRelease(state);
    return result && !stat("/dev/console", &st) && st.st_uid == owner ? result : 0;
}

bool da_my_login(uid_t owner) {
    auditinfo_addr_t self = {0};
    if (getuid() != owner || geteuid() != owner || getaudit_addr(&self, sizeof self) ||
        self.ai_auid != owner || !self.ai_asid)
        return false;
    return da_console_id(owner) == (uint32_t)self.ai_asid;
}
