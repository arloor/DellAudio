"""Offline. Only fixture parents and children run. Do not launch packaged code."""
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Scripts'))
from local_common import *
os.umask(0o077)
os.chdir(ROOT)
out=BUILD/'tests'
out.mkdir(exist_ok=True)
cc=['/usr/bin/clang','-std=gnu11','-O2','-Wall','-Wextra','-Werror','-fblocks']
swift=['/usr/bin/swiftc','-O','-whole-module-optimization','-module-cache-path','build/modules','-warnings-as-errors']
system=['-framework','Security','-framework','SystemConfiguration','-framework','CoreFoundation']

def sign(binary):
    run('/usr/bin/codesign','-f','-s','-','--timestamp=none','--options','runtime',binary,stderr=sp.PIPE)
    run('/usr/bin/codesign','--verify','--strict',binary)
    return codehash(binary)

def no_audio(binary):
    require(not re.search(r'_Audio(Object|Unit|Component|Device)|_xpc_connection_create_mach_service',
                          capture('nm','-u',binary)),'unexpected real endpoint in '+binary.name)

proof=out/'IdentityCheck'
run(*cc,'Tests/Daily/Identity.c','Live/Login.c','Live/Supervisor.c',*system,'-o',proof)
no_audio(proof)
run(proof,'cdhash H"'+sign(proof)+'"',timeout=10)
directory=out/'process'
directory.mkdir(exist_ok=True)
renderer=Path('Daily/Renderer.swift').read_text()
require(renderer.count('info.st_uid == 0')==1,'missing root ownership check')
(directory/'Renderer.swift').write_text(renderer.replace('info.st_uid == 0','info.st_uid == getuid()'))
parent=out/'FixtureParent'
run(*swift,'Service/RoutePolicy.swift','Daily/Policy.swift','Daily/Presentation.swift',
    directory/'Renderer.swift','Tests/Daily/Process.swift','-o',parent)
no_audio(parent)
cd=sign(parent)
(directory/'ParentRequirement.h').write_text('#define PARENT_REQUIREMENT '+json.dumps('cdhash H"'+cd+'"')+'\n')
child=out/'FixtureChild'
run(*cc,'Tests/Daily/Child.c','-I'+str(directory),'Live/Supervisor.c',*system,'-o',child)
sign(child)
child.chmod(0o755)
no_audio(child)
require(sp.run([child,'--managed'],capture_output=True,timeout=3).returncode==68,'unapproved parent accepted')
run(parent,timeout=18)

# Exercise true process identity and suspension only against a private child
# whose unique path is compiled into the test. No real login service is used.
import signal
with tempfile.TemporaryDirectory(dir=out) as td:
    lab=Path(td)
    (lab/'Sleeper.c').write_text('#include <unistd.h>\nint main(void){sleep(45);return 0;}\n')
    player=lab/'FixturePlayer'
    run(*cc,lab/'Sleeper.c','-o',player)
    digest=sign(player)
    fake=lab/'registry'
    helper=lab/'helper'
    helper.write_text('stub')
    plist=lab/'stub.plist'
    plist.write_text('fixture')
    service=lab/'registered'
    service.touch()
    fake.write_text(f'''#!/bin/sh
set -eu
case "$1" in
 print) [ -f "{service}" ] || exit 113; echo "path = {plist}"; echo "program = {helper}" ;;
 bootout) /bin/rm "{service}" ;;
 bootstrap) /usr/bin/touch "{service}" ;;
 *) exit 65 ;;
esac
''')
    fake.chmod(0o700)
    files=Path('Daily/Files.swift').read_text()
    files=re.sub(r'    static let helper = .*','    static let helper = URL(fileURLWithPath:"'+str(helper)+'")',files)
    files=re.sub(r'    static let helperPlist = .*','    static let helperPlist = URL(fileURLWithPath:"'+str(plist)+'")',files)
    files=re.sub(r'    static let eq = .*','    static let eq = "'+str(player)+'"',files)
    source=Path('Daily/Legacy.swift').read_text().replace('/bin/launchctl',str(fake)).replace('/usr/bin/open','/usr/bin/false').replace('/Applications/eqMac.app',str(lab/'nonexistent'))
    require(all(x not in files+source for x in ['/bin/launchctl','/usr/bin/open','/Applications/eqMac.app']),'test references legacy system controls')
    (lab/'Files.swift').write_text(files)
    (lab/'Legacy.swift').write_text(source)
    for name,src in [('Bridge','Daily/Bridge.c'),('Login','Live/Login.c')]:
        run(*cc,'-c',src,'-o',lab/(name+'.o'))
    caller=lab/'LeaseTest'
    run(*swift,'-import-objc-header','Daily/Bridge.h','Service/RoutePolicy.swift','Live/Inspect.swift','Daily/Catalog.swift',
        'Daily/Policy.swift',lab/'Files.swift',lab/'Legacy.swift','Tests/Daily/Lease.swift',lab/'Bridge.o',lab/'Login.o',
        *system,'-o',caller)
    sign(caller)
    no_audio(caller)
    actor=sp.Popen([player],stdin=sp.DEVNULL,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    try:
        run(caller,lab,digest,actor.pid,timeout=16)
        require(actor.poll() is None and service.is_file(),'lease not restored')
    finally:
        if actor.poll() is None:
            actor.send_signal(signal.SIGCONT)
            actor.terminate()
        actor.wait(timeout=4)
    for artifact in (player,helper,plist,service):
        artifact.unlink()
    run(caller,lab,'unbound',0,timeout=10)
    require(not service.exists(),'standalone exit registered a service')
