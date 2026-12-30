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
run(parent,timeout=50)
