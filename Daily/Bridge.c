#include "Bridge.h"
#include "../Live/Login.h"
#include <bsm/audit.h>
#include <libproc.h>
#include <sys/proc.h>
#include <sys/proc_info.h>
#include <unistd.h>
#include <Security/Security.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <ctype.h>

uint32_t da_login_session(uid_t owner) {
    auditinfo_addr_t info = {0};
    if (owner == 0 || owner != getuid() || owner != geteuid() ||
        getaudit_addr(&info, sizeof info) || info.ai_auid != owner || !info.ai_asid)
        return 0;
    uint32_t console = da_console_id(owner);
    return console == (uint32_t)info.ai_asid ? console : 0;
}

bool da_lease_pid(pid_t pid, const char *executable, uint64_t *birth, int *stopped) {
    struct proc_bsdinfo i = {0};
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (pid <= 1 || !executable || !birth || !stopped ||
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, sizeof i) != sizeof i ||
        i.pbi_uid != getuid() || i.pbi_ruid != getuid() || i.pbi_pid != (uint32_t)pid ||
        !i.pbi_start_tvsec || proc_pidpath(pid, path, sizeof path) <= 0 || strcmp(path, executable))
        return false;
    *birth = i.pbi_start_tvsec * 1000000ull + i.pbi_start_tvusec;
    *stopped = i.pbi_status == SSTOP;
    return true;
}

// Only the exact pathname and the current user. Ambiguity is an error.
int da_owned_process(const char *executable) {
    int capacity = proc_listpids(PROC_UID_ONLY, getuid(), NULL, 0);
    if (capacity <= 0 || capacity > 4194304)
        return -1;
    capacity += 1024;
    pid_t *ids = calloc(1, (size_t)capacity);
    if (!ids) return -1;
    int bytes = proc_listpids(PROC_UID_ONLY, getuid(), ids, capacity);
    pid_t found = bytes <= 0 || bytes >= capacity ? -1 : 0;
    if (found != -1) {
        for (int i = 0; i < bytes / (int)sizeof(pid_t); ++i) {
            uint64_t birth = 0;
            int stopped;
            if (da_lease_pid(ids[i], executable, &birth, &stopped)) {
                if (found) { found = -1; break; }
                found = ids[i];
            }
        }
    }
    free(ids);
    return found;
}

bool da_local_signature(pid_t pid, const char *hash) {
    if (pid <= 1 || !hash || strlen(hash) != 40)
        return false;
    for (int i=0; i<40; ++i)
        if (!isxdigit(hash[i])) return false;
    CFStringRef spec = CFStringCreateWithFormat(NULL, NULL, CFSTR("cdhash H\"%s\""), hash);
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberSInt32Type, &pid);
    const void *keys[] = {kSecGuestAttributePid}, *values[] = {number};
    CFDictionaryRef attrs = number ? CFDictionaryCreate(NULL, keys, values, 1, NULL, NULL) : NULL;
    SecCodeRef code = NULL;
    SecRequirementRef req = NULL;
    bool ok = spec && attrs && !SecRequirementCreateWithString(spec, 0, &req) &&
              !SecCodeCopyGuestWithAttributes(NULL, attrs, 0, &code) &&
              !SecCodeCheckValidity(code, kSecCSStrictValidate, req);
    if (code) CFRelease(code);
    if (req) CFRelease(req);
    if (attrs) CFRelease(attrs);
    if (spec) CFRelease(spec);
    if (number) CFRelease(number);
    return ok;
}
