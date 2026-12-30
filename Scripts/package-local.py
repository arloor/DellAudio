#!/usr/bin/python3
from local_common import *
import shutil
import secrets
import sys
os.umask(0o077)
os.chdir(ROOT)
require(os.getuid()!=0,'never build as root')
require(sys.argv[1:] in ([],['--fixture']),'usage: package-local.py [--fixture]')
fixture=sys.argv[1:]==['--fixture']
session_dir(BUILD)
session_dir(PRIVATE)
sources=source_hashes()
build=now()
package=BUILD/('fixtures' if fixture else 'local')/build
headers=PRIVATE/('headers-'+build)
session_dir(package)
session_dir(headers)
driver=package/'DellAudio.driver'
contents=driver/'Contents'
(contents/'MacOS').mkdir(parents=True)
(contents/'Resources').mkdir()
shutil.copyfile('Driver/Info.plist',contents/'Info.plist')
shutil.copyfile('Vendor/AppleNullAudio/LICENSE.txt',contents/'Resources/LICENSE.txt')
shutil.copyfile('Broker/'+BROKER+'.plist',package/(BROKER+'.plist'))
cc=['/usr/bin/clang','-std=gnu11','-Wall','-Wextra','-Werror','-Wno-unused-parameter',
    '-fvisibility=hidden','-fblocks','-O3','-I'+str(headers)]
swift=['/usr/bin/swiftc','-O','-warnings-as-errors','-module-cache-path','build/modules','Live/Inspect.swift']
def sign(name):
    path=package/name
    args=[] if name.endswith('.driver') else (['--options','runtime'] if name.endswith('.app')
                                               else ['-i',LABEL+'.'+name.lower(),'--options','runtime'])
    run('/usr/bin/codesign','-f','-s','-','--timestamp=none',*args,path,stderr=sp.PIPE)
    run('/usr/bin/codesign','--verify','--strict',path)
    return codehash(path)
def pin(name):
    cd=sign(name)
    text='cdhash H"'+cd+'"'
    (headers/(name+'Requirement.h')).write_text('#define '+name.upper()+'_REQUIREMENT '+json.dumps(text)+'\n')
    return cd
run(*swift,'Live/Preflight.swift','-o',package/'Inspect')
sign('Inspect')
# Pin once. Never rebind to a different display when the original goes offline.
if fixture:
    t={'uid':'fixture.display'}
else:
    initial=PRIVATE/'initial.json'
    if not initial.exists():
        s=snapshot(package)
        # A checkout may prepare a candidate while a verified previous
        # installation is playing. Only record identities, never change routes.
        if s['dOut']==VUID:
            state=json.loads((STATE/'installation.json').read_bytes())
            require(state['user']==os.getuid()==s['console'] and target(s)['uid']==state['targetUID']
                    and (HELP/'receipt').read_text()==state['receipt'],'unrecognized active installation')
        else:
            environment(s)
        atomic(initial,s)
    t=target(json.loads(initial.read_text()))
(headers/'Binding.h').write_text('#define BOUND_UID '+json.dumps(t['uid'])+'\n')
loginlibs=['-framework','SystemConfiguration','-framework','CoreFoundation']
run(*cc,'Live/Identity.c','Live/Login.c',*loginlibs,'-o',package/'Identity')
sign('Identity')
run(*cc,'Live/Measure.c','-o',package/'Measure')
sign('Measure')
login=capture(package/'Identity')
(headers/'Identity.h').write_text(login)
(headers/'Proof.h').write_text('static const unsigned char driverProof[32] = {'+
                               ','.join(str(x) for x in secrets.token_bytes(32))+'};\n')
run(*swift,'Live/Control.swift','-o',package/'Control')
sign('Control')
app=package/'DellAudio.app'
mac=app/'Contents/MacOS'
resources=app/'Contents/Resources'
mac.mkdir(parents=True)
resources.mkdir()
info=dict(CFBundleExecutable='DellAudio',CFBundleIdentifier=DAILY,CFBundlePackageType='APPL',
          CFBundleVersion='1',CFBundleName='DellAudio',CFBundleDisplayName='DellAudio',
          CFBundleIconFile='DellAudio.icns',CFBundleDevelopmentRegion='zh_CN',
          CFBundleInfoDictionaryVersion='6.0',NSHighResolutionCapable=True,
          LSMinimumSystemVersion='14.0',LSUIElement=True,NSPrincipalClass='NSApplication',
          DellAudioLocalBuild=build)
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
run(*swift[:-1],'Tools/DailyIcon.swift','-o',headers/'Icon')
run(headers/'Icon',headers/'DellAudio.iconset')
run('/usr/bin/iconutil','-c','icns',headers/'DellAudio.iconset','-o',resources/'DellAudio.icns')
run(*cc,'-c','Daily/Bridge.c','-o',headers/'bridge.o')
run(*cc,'-c','Live/Login.c','-o',headers/'login.o')
eqPin=None if fixture or not EQ.is_file() else codehash(EQ)
config='enum Build {\n    static let owner: UInt32 = '+str(os.getuid())+'\n'
for key,value in [('targetUID',t['uid']),('eqPin',eqPin or NO_EQ_PIN),('id',build)]:
    require(re.fullmatch(r'[A-Za-z0-9.\-]+',value),'invalid build parameter')
    config+='    static let '+key+' = '+json.dumps(value)+'\n'
(headers/'DailyBuild.swift').write_text(config+'}\n')
run(*swift,'-whole-module-optimization','-import-objc-header','Daily/Bridge.h',
    'Service/RoutePolicy.swift','Service/StateStore.swift',*sorted(Path('Daily').glob('*.swift')),
    headers/'DailyBuild.swift',headers/'bridge.o',headers/'login.o','-framework','Security',
    *loginlibs,'-o',mac/'DellAudio')
parent=sign('DellAudio.app')
(headers/'ParentRequirement.h').write_text('#define PARENT_REQUIREMENT '+json.dumps('cdhash H"'+parent+'"')+'\n')
run(*cc,*'Live/Agent.c Live/Login.c Live/Supervisor.c Live/AUHALOutput.c Live/Calibration.c Live/Mapping.c Live/Render.c Shared/Ring.c Engine/Render.c Engine/Gain.c Engine/RateAdapter.c Engine/Drift.c'.split(),
    '-framework','AudioToolbox','-framework','CoreAudio','-framework','Security',*loginlibs,'-o',package/'Agent')
agent=pin('Agent')
run(*cc,'Tests/Live/Reject.c','-o',package/'Untrusted')
sign('Untrusted')
run(*cc,'Broker/main.c','Live/Login.c',*loginlibs,'-o',package/'Broker')
broker=pin('Broker')
(package/'broker.cdhash').write_bytes(broker.encode())
run(*cc,'-DDA_LIVE','-bundle',*'Driver/DellAudio.c Driver/DriverLink.c Driver/Bridge.c Live/Mapping.c Shared/Ring.c Shared/Clock.c Engine/Gain.c'.split(),
    '-framework','CoreFoundation','-o',contents/'MacOS/DellAudio')
plugin=sign('DellAudio.driver')
digests={f:sha(package/f) for f in list(FILES)+['Inspect','Control','Identity','Untrusted','Measure']}
require(sources==source_hashes(),"source changed during build")
manifest=dict(sources=sources,build=build,login=login.strip(),files=digests,agent=agent,broker=broker,plugin=plugin,
              app=parent,appFiles=app_files(app),eqPin=eqPin,fixture=fixture,
              targetSHA256=hashlib.sha256(t['uid'].encode()).hexdigest(),
              destinations=[dict(name=k,destination=str(p),owner='root',group=g,mode=f) for k,(p,g,f) in FILES.items()])
atomic(package/'manifest.json',manifest)
verify(package)
if fixture:
    print('PASS isolated test package (not installable)',flush=True)
    run('/usr/bin/python3','-Bu','Scripts/live-check.py',env=dict(os.environ,DA_FIXTURE_BUILD=build))
else:
    atomic(PRIVATE/'current.json',dict(build=build))
    print('PASS local packaging, hardened ad-hoc executables and signed driver',package)
