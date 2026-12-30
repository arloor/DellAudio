import os
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Scripts'))
from local_common import *
os.umask(0o077)
inc=BUILD/'tests/lab-headers'
inc.mkdir(exist_ok=True)
(inc/'Proof.h').write_text('#pragma once\nstatic const unsigned char driverProof[32]={1,2,3};\n')
name=LABEL+'.lab'
app=BUILD/'tests'/('Relay-'+now()+'.app')
def build(path,label,role=None):
    kind='XPC!' if role else 'APPL'
    mac=path/'Contents/MacOS'
    mac.mkdir(parents=True)
    exe=mac/label.split('.')[-1]
    info=dict(CFBundleExecutable=exe.name,CFBundleIdentifier=label,CFBundlePackageType=kind,
              CFBundleVersion='1',CFBundleShortVersionString='1.0',CFBundleInfoDictionaryVersion='6.0')
    if role:
        info.update(XPCService=dict(ServiceType='Application',RunLoopType='dispatch_main'))
    else:
        info.update(LSBackgroundOnly=True)
    (path/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    args=['-D'+role,'Shared/Ring.c','Live/Mapping.c'] if role else []
    run('/usr/bin/clang','-std=gnu11','-fblocks','-O2','-Wall','-Werror','-I'+str(inc),'Tests/Live/Service.c',*args,'-o',exe)
    imports=capture('nm','-u',exe)
    require(not re.search(r'_Audio|_xpc_connection_create_mach_service|_IOPM',imports),'unsafe import')
    if not role:
        require('_xpc_shmem_map' not in imports and '_mmap' not in imports,'relay maps data')
    run('/usr/bin/codesign','-f','-s','-','--timestamp=none','--options','runtime',path,stderr=sp.PIPE)
    run('/usr/bin/codesign','--verify','--strict',path)
    cd=re.search(r'^CDHash=([0-9a-f]{40})$',capture('/usr/bin/codesign','-d','--verbose=4',
                                                  path,stderr=sp.STDOUT),re.M)[1]
    return exe,cd
pins=[]
for suffix,role in [('.writer','WRITE_PEER'),('.reader','READ_PEER')]:
    service=name+suffix
    binary,pin=build(app/'Contents/XPCServices'/(service+'.xpc'),service,role)
    pins.append(pin)
binary,_=build(app,name)
run(binary,*pins,timeout=12)
