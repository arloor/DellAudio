// Private stand-in for the speaker-free parent/Agent lifecycle test.
#include "../../Live/Supervisor.h"
#include "ParentRequirement.h"
#include <unistd.h>
#include <string.h>
#include <stdio.h>
#include <sys/stat.h>

int main(int argc, char **argv) {
    setvbuf(stdout,NULL,_IOLBF,0);
    if(argc!=2 || !da_parent_is_signed(getppid(),PARENT_REQUIREMENT)) return 68;
    if(!strcmp(argv[1],"--preview")) {
        puts("ready mode=2 generation=51 mapping=1+1 verified=1");
        puts("exit=0 reason=preview-silent callbacks=42 frames=0");
        return 0;
    }
    if(!strcmp(argv[1],"--calibrate-virtual")) {
        puts("virtual-only scalar=0.06250 measured=1.0000000");
        puts("virtual-only scalar=0.12500 measured=1.0000000");
        puts("exit=0 reason=unity-confirmed callbacks=0 frames=0");
        return 0;
    }
    struct stat st;
    if(strcmp(argv[1],"--managed") || fstat(0,&st) || !S_ISFIFO(st.st_mode)) return 2;
    // Split a line to exercise the stream reader.
    printf("ready mode=3 ");
    fflush(stdout);
    usleep(22000);
    puts("generation=7 mapping=1+1 verified=1");
    uint8_t bytes[16];
    Permit p;
    ssize_t n=read(0,bytes,sizeof bytes);
    if(n==0) return 0;
    if(n!=8 || !da_parse_permit(bytes,8,&p) ||
       !da_match_permit(p,p.volume,p.muted,p.volume,p.muted||p.volume==0)) return 32;
    if(p.volume==0.75f) return 32;
    puts("armed controls=verified");
    usleep(42000);
    puts("health calls=44 rendered=128 underruns=2 resets=1 clipped=0 invalid=0 gapDiscarded=91");
    if(p.volume==0.875f) return 31;
    if(read(0,bytes,sizeof bytes)!=0) return 33;
    puts("exit=0 reason=controller-closed callbacks=44 frames=256 underruns=2 clockResets=1 clipped=0 invalid=0 gapDiscarded=91");
    return 0;
}
