#include "Bridge.h"
#include "../Live/Login.h"
#include <bsm/audit.h>
#include <libproc.h>
#include <string.h>
#include <sys/proc_info.h>
#include <unistd.h>

uint32_t da_login_session(uid_t owner) {
    auditinfo_addr_t info = {0};
    if (owner == 0 || owner != getuid() || owner != geteuid() ||
        getaudit_addr(&info, sizeof info) || info.ai_auid != owner || !info.ai_asid)
        return 0;
    uint32_t console = da_console_id(owner);
    return console == (uint32_t)info.ai_asid ? console : 0;
}

bool da_agent_pid(pid_t pid, const char *executable) {
    struct proc_bsdinfo info = {0};
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    return pid > 1 && executable &&
           proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) == sizeof info &&
           info.pbi_uid == getuid() && info.pbi_ruid == getuid() && info.pbi_pid == (uint32_t)pid &&
           info.pbi_start_tvsec && proc_pidpath(pid, path, sizeof path) > 0 && !strcmp(path, executable);
}
