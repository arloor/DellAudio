#include "../../Live/Login.h"
#include "../../Live/Supervisor.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#include <stdlib.h>

static CFNumberRef num(int n) {
    return CFNumberCreate(NULL, kCFNumberIntType, &n);
}
static CFMutableDictionaryRef dict(void) {
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                      &kCFTypeDictionaryValueCallBacks);
}
static void add(CFMutableDictionaryRef d, CFStringRef key, int value) {
    CFNumberRef n = num(value);
    CFDictionarySetValue(d, key, n);
    CFRelease(n);
}
int main(int argc, char **argv) {
    if (argc == 4 && !strcmp(argv[1], "child")) {
        return (da_parent_is_signed(getppid(), argv[2]) == !!atoi(argv[3])) ? 0 : 7;
    }
    assert(argc == 2);
    assert(da_my_login(getuid()) && !da_my_login(0) && !da_my_login(getuid()+1));
    assert(!da_session_from_console(NULL, 501));
    CFMutableDictionaryRef users = dict(), login = dict();
    CFMutableArrayRef array = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    add(users, CFSTR("UID"), 501);
    CFDictionarySetValue(users, CFSTR("SessionInfo"), array);
    CFArrayAppendValue(array, login);
    add(login, CFSTR("kCGSSessionUserIDKey"), 501);
    CFDictionarySetValue(login, CFSTR("kCGSSessionOnConsoleKey"), kCFBooleanTrue);
    CFDictionarySetValue(login, CFSTR("kCGSessionLoginDoneKey"), kCFBooleanTrue);
    for (int n = 10000; n < 11000; n++) {
        add(login, CFSTR("kSCSecuritySessionID"), n);
        assert(da_session_from_console(users, 501) == 0);
        add(login, CFSTR("kCGSSessionAuditIDKey"), n);
        assert(da_session_from_console(users, 501) == (unsigned)n);
        assert(!da_session_from_console(users, 502));
    }
    CFArrayAppendValue(array, login);
    assert(!da_session_from_console(users, 501));
    CFArrayRemoveValueAtIndex(array, 1);
    CFDictionarySetValue(login, CFSTR("kCGSSessionOnConsoleKey"), kCFBooleanFalse);
    assert(!da_session_from_console(users, 501));
    CFDictionarySetValue(login, CFSTR("kCGSSessionOnConsoleKey"), kCFBooleanTrue);
    CFDictionarySetValue(login, CFSTR("kCGSessionLoginDoneKey"), kCFBooleanFalse);
    assert(!da_session_from_console(users, 501));
    CFRelease(login); CFRelease(array); CFRelease(users);

    uint8_t buffer[8] = {'D','A',1,0,0,0,0,0};
    for (unsigned i = 0; i <= 1000; ++i) {
        float vol = i / 1000.f;
        memcpy(buffer+4,&vol,4);
        for (int mute=0;mute<2;mute++) {
            buffer[3] = mute;
            Permit p;
            assert(da_parse_permit(buffer, sizeof buffer, &p));
            assert(da_match_permit(p,vol,mute,vol,mute||!i));
            assert(!da_match_permit(p,vol,!mute,vol,mute||!i));
            assert(!da_match_permit(p,vol,mute,vol+.01f,mute||!i));
            assert(!da_match_permit(p,vol,mute,vol,!(mute||!i)));
        }
    }
    Permit p;
    buffer[3]=2; assert(!da_parse_permit(buffer,8,&p));
    buffer[3]=0; assert(!da_parse_permit(buffer,7,&p));
    float bads[] = {NAN, INFINITY, -1, 1.01f};
    for (unsigned i = 0; i < 4; ++i) {
        memcpy(buffer+4, bads+i,4);
        assert(!da_parse_permit(buffer,8,&p));
    }
    for (int i=0;i<2;++i) {
        pid_t pid = fork();
        assert(pid>=0);
        if (!pid) {
            execl(argv[0], argv[0], "child", i ? argv[1] : "identifier never.match.this", i ? "1":"0", NULL);
            _exit(9);
        }
        int status = -1;
        assert(waitpid(pid,&status,0)==pid && status==0);
    }
    puts("PASS active console; 1000 dynamic logins; inactive, partial and duplicate rejected; 2002 exact control pairs; parent CDHash match and mismatch");
}
