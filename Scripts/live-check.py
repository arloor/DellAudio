#!/usr/bin/python3
"""Run offline assertions only. No B0 invocation, routing or physical sink."""
from local_common import *
import runpy
os.umask(0o077)
os.chdir(ROOT)
package=current(testing=True)
m=verify(package)
hostID='com.apple.audio.Core-Audio-Driver-Service.helper'
host=Path('/System/Library/Frameworks/CoreAudio.framework/Versions/A/XPCServices')/(hostID+'.xpc')
run('/usr/bin/codesign','--verify','--strict','-R=anchor apple and identifier "'+hostID+'"',host)
require(hostID.encode() in (package/'Broker').read_bytes(),'missing exact host requirement')
print('PASS signed Apple Core Audio driver helper identity')
require(m['sources']==source_hashes(),'source differs from packaged sources')
(package/'checks.json').unlink(missing_ok=True)
out=BUILD/'tests'
out.mkdir(mode=0o700,exist_ok=True)
d=package/'DellAudio.driver/Contents/MacOS/DellAudio'
audit=runpy.run_path('Scripts/check-boundaries.py')
audit['realtime'](str(d))
for item in [d,package/'Broker',package/'Untrusted',package/'Measure']:
    symbols=capture('nm','-u',item)
    require(not re.search(r'_(?:Audio|AVAudio|dlopen|dlsym|posix_spawn|system$|popen|IOPM)',symbols,re.M),str(item)+' boundary')
    libs=capture('otool','-L',item)
    require(not re.search(r'/(?:AppKit|AudioToolbox|CoreAudio|AVFoundation|IOKit)\.framework',libs),'bad framework')
    require(capture('lipo','-archs',item).strip()=='arm64','wrong architecture')
    if item!=d:
        require(not re.search(r'_xpc_shmem_(?:map|create)|_mmap',symbols),'non-renderer can map')
require(capture('nm','-gU',d).split()[2:]==['_DellAudio_Create'],'unexpected export')
for item in ('Inspect','Control'):
    require('_AudioObjectSetPropertyData' not in capture('nm','-u',package/item),item+' not read-only')
for item in (package/'Agent',package/'Control'):
    require('_AudioServicesPlay' not in capture('nm','-u',item),'system sound')
plist=plistlib.loads((d.parents[1]/'Info.plist').read_bytes())
require(plist['AudioServerPlugIn_MachServices']==[BROKER] and plist['CFBundleIdentifier']==LABEL+'.driver','driver service list')
cfg=plistlib.loads((package/(BROKER+'.plist')).read_bytes())
require(cfg['UserName']==cfg['GroupName']=='nobody' and cfg['MachServices']=={BROKER:True}
        and cfg['ProgramArguments']==[str(HELP/'Broker')] and not cfg['KeepAlive'],'daemon policy')
for name,cd in [('Agent',m['agent']),('Broker',m['broker'])]:
    spec='=cdhash H"'+cd+'"'
    run('/usr/bin/codesign','-v','-R',spec,package/name)
    wrong=sp.run(['/usr/bin/codesign','-v','-R',spec,package/'Untrusted'],capture_output=True)
    require(wrong.returncode!=0,'wrong pin accepted')
require((package/'broker.cdhash').read_text()==m['broker'],'installed pin')
require(not re.search(r'_Audio(?:DeviceCreateIOProcID|DeviceStart|ObjectSetPropertyData)',
                      capture('nm','-u',package/'Agent')),'unexpected Agent device test or control write')
print('PASS driver, broker, read-only inspector and signing boundaries')
# Reuse the ARM64 traversal with the AUHAL callback as its root and DSP imports.
audit['realtime'](str(package/'Agent'),roots={'_live_render'},
    expected={'_da_render','_da_convert','_da_gain_apply','_da_drift'},
    extra={'_memmove','_memset','_llround','_ceil','_fmin','_fmax'})
cc=['/usr/bin/clang','-std=gnu11','-fblocks','-Wall','-Wextra','-Werror','-Wno-unused-parameter']
run(*cc,'-O2','Tests/Live/Anonymous.c','Live/Mapping.c','Shared/Ring.c','-o',out/'Anonymous')
run('/usr/bin/codesign','-f','-s','-','--timestamp=none','--options','runtime',out/'Anonymous',stderr=sp.PIPE)
cd=re.search(r'^CDHash=([0-9a-f]{40})$',capture('/usr/bin/codesign','-d','--verbose=4',
                                              out/'Anonymous',stderr=sp.STDOUT),re.M)[1]
run(out/'Anonymous',cd,timeout=8)
run('/usr/bin/python3','Tests/Live/PrivateXPC.py',timeout=20)
files='Tests/Live/Render.c Driver/DellAudio.c Driver/DriverLink.c Live/Render.c Live/Mapping.c Shared/Ring.c Shared/Clock.c Engine/Render.c Engine/RateAdapter.c Engine/Drift.c Engine/Gain.c'.split()
for name,flags in [('Release',['-O3']),('ASan-UBSan',['-O1','-fsanitize=address,undefined','-fno-sanitize-recover=all']),
                   ('TSan',['-O1','-fsanitize=thread'])]:
    bin=out/('Render-'+name)
    run(*cc,'-DDA_LIVE',*flags,*files,'-framework','CoreFoundation','-o',bin)
    syms=capture('nm','-u',bin)
    require(not re.search(r'_(?:Audio|xpc_connection|IOPM)',syms),'test contains real sink')
    run(bin,timeout=25)
    print('PASS',name)
lab=out/'lab-headers'
(lab/'binding.c').write_text('#include "Enrollment.h"\nconst DAEnrollment da_enrollment = {.display="fixture.display"};\n')
binary=out/'OutputHost'
inputs='Live/AUHALOutput.c Live/Render.c Engine/Render.c Engine/Gain.c Engine/RateAdapter.c Engine/Drift.c'
run(*cc,'-ILive',lab/'binding.c','-O2','Tests/Live/OutputHost.c',*inputs.split(),'Live/Mapping.c','Shared/Ring.c',
    '-framework','CoreFoundation','-o',binary)
imports=capture('nm','-u',binary)
libs=capture('otool','-L',binary)
require(not re.search(r'_(?:Audio|xpc_connection|IOPM)',imports) and
        not re.search(r'(?:CoreAudio|AudioToolbox|AVFoundation)\.framework',libs),'model must be device-free')
run(binary,timeout=12)
clock=out/'Clock'
run(*cc,'-O3','Tests/Live/Clock.c','Live/Render.c','Shared/Ring.c','Engine/Drift.c','Engine/Render.c',
    'Engine/Gain.c','Engine/RateAdapter.c','-o',clock)
require(not re.search(r'_(?:Audio|xpc_connection|IOPM)',capture('nm','-u',clock)),'clock test must be device-free')
for variation in ['nominal','offsets','display']:
    run('/usr/bin/nice','-n','12',clock,variation,timeout=180)
for flavor,flags in [('Release',['-O3']),('ASan-UBSan',['-O1','-fsanitize=address,undefined','-fno-sanitize-recover=all'])]:
    gap=out/('PlaybackGap-'+flavor)
    run(*cc,*flags,'Tests/Live/PlaybackGap.c','Live/Render.c','Shared/Ring.c','Engine/Drift.c',
        'Engine/Render.c','Engine/Gain.c','Engine/RateAdapter.c','-o',gap)
    require(not re.search(r'_(?:Audio|xpc_connection|IOPM)',capture('nm','-u',gap)),'gap test must be device-free')
    run(gap,timeout=25)
    print('PASS in-session gap recovery',flavor)
# The rollback matrix runs many individually bounded signed-copy transactions.
run('/usr/bin/python3','Tests/Live/Transactions.py',timeout=180)
run('/usr/bin/python3','-Bu','Tests/Daily/Check.py',timeout=160)
require(m['sources']==source_hashes(),'source changed during checks')
atomic(package/'checks.json',dict(result='PASS',manifest=sha(package/'manifest.json'),time=now()))
print('PASS offline DellAudio daily verification',package.name)
