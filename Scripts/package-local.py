#!/usr/bin/python3
from local_common import *
import shutil
from enroll import enroll, sign
from version import stamp,version
import sys
os.umask(0o077)
os.chdir(ROOT)
require(os.getuid()!=0,'never build as root')
export=len(sys.argv)==3 and sys.argv[1]=='--templates'
require(export or sys.argv[1:] in ([],['--fixture']),'usage: package-local.py [--fixture | --templates PATH]')
fixture=sys.argv[1:]==['--fixture']
session_dir(BUILD)
session_dir(PRIVATE)
sources=source_hashes()
build=now()
headers=PRIVATE/('headers-'+build)
session_dir(headers)
templates=Path(sys.argv[2]) if export else headers/'templates'
templates.mkdir(mode=0o700)
os.environ['MACOSX_DEPLOYMENT_TARGET']='14.4'
package=templates
driver=package/'DellAudio.driver'
contents=driver/'Contents'
(contents/'MacOS').mkdir(parents=True)
(contents/'Resources').mkdir()
shutil.copyfile('Driver/Info.plist',contents/'Info.plist')
shutil.copyfile('Vendor/AppleNullAudio/LICENSE.txt',contents/'Resources/LICENSE.txt')
shutil.copyfile('Broker/'+BROKER+'.plist',package/(BROKER+'.plist'))
cc=['/usr/bin/clang','-std=gnu11','-Wall','-Wextra','-Werror','-Wno-unused-parameter',
    '-fvisibility=hidden','-fblocks','-O3','-I'+str(headers)]
swift=['/usr/bin/swiftc','-target','arm64-apple-macosx14.4','-O','-warnings-as-errors','-module-cache-path','build/modules','Live/Inspect.swift']
for name,files in [('Inspect',['Live/Preflight.swift']),('Control',['Live/Control.swift'])]:
    run(*swift,*files,'-o',package/name)
    sign(package/name)
run(*swift[:-1],'Tools/SetupUI.swift','-o',package/'SetupUI')
sign(package/'SetupUI')
loginlibs=['-framework','SystemConfiguration','-framework','CoreFoundation']
run(*cc,'Live/Identity.c','Live/Login.c',*loginlibs,'-o',package/'Identity')
sign(package/'Identity')
run(*cc,'Live/Measure.c','-o',package/'Measure')
sign(package/'Measure')
app=package/'DellAudio.app'
mac=app/'Contents/MacOS'
resources=app/'Contents/Resources'
mac.mkdir(parents=True)
resources.mkdir()
v,details=stamp()
info=dict(CFBundleShortVersionString=version().split('-')[0],DellAudioVersion=v,DellAudioBuildDetails=details,
          CFBundleExecutable='DellAudio',CFBundleIdentifier=DAILY,CFBundlePackageType='APPL',
          CFBundleVersion=capture('git','rev-list','--count','HEAD').strip(),CFBundleName='DellAudio',CFBundleDisplayName='DellAudio',
          CFBundleIconFile='DellAudio.icns',CFBundleDevelopmentRegion='zh_CN',
          CFBundleInfoDictionaryVersion='6.0',NSHighResolutionCapable=True,
          LSMinimumSystemVersion='14.4',LSUIElement=True,NSPrincipalClass='NSApplication')
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
run(*swift[:-1],'Tools/DailyIcon.swift','-o',headers/'Icon')
run(headers/'Icon',headers/'DellAudio.iconset')
run('/usr/bin/iconutil','-c','icns',headers/'DellAudio.iconset','-o',resources/'DellAudio.icns')
run(*cc,'-c','Daily/Bridge.c','-o',headers/'bridge.o')
run(*cc,'-c','Live/Login.c','-o',headers/'login.o')
run(*swift,'-whole-module-optimization','-import-objc-header','Daily/Bridge.h',
    'Service/RoutePolicy.swift','Service/StateStore.swift',*sorted(Path('Daily').glob('*.swift')),
    headers/'bridge.o',headers/'login.o',
    *loginlibs,'-o',mac/'DellAudio')
run(*cc,'Tests/Live/Reject.c','-o',package/'Untrusted')
sign(package/'Untrusted')
cc+=['Live/Enrollment.c']
run(*cc,*'Live/Agent.c Live/Login.c Live/Supervisor.c Live/AUHALOutput.c Live/Mapping.c Live/Render.c Shared/Ring.c Engine/Render.c Engine/Gain.c Engine/RateAdapter.c Engine/Drift.c'.split(),
    '-framework','AudioToolbox','-framework','CoreAudio','-framework','Security',*loginlibs,'-o',package/'Agent')
run(*cc,'Broker/main.c','Live/Login.c',*loginlibs,'-o',package/'Broker')
for model in TARGETS:
    run(*cc,'-DDA_LIVE','-DDA_NAME='+json.dumps(model+' (DellAudio)'),'-bundle',
        *'Driver/DellAudio.c Driver/DriverLink.c Driver/Bridge.c Live/Mapping.c Shared/Ring.c Shared/Clock.c Engine/Gain.c'.split(),
        '-framework','CoreFoundation','-o',package/model)
require(sources==source_hashes(),'source changed during build')
if export:
    sys.exit(0)
run(*cc,'Scripts/Uninstall.c','-o',templates/'Uninstall')
# Pin once. Never rebind to a different display when the original goes offline.
if fixture:
    t={'uid':'fixture.display','name':TARGETS[0]}
else:
    initial=PRIVATE/'initial.json'
    if not initial.exists():
        s=snapshot(package)
        # Bind the display independently of the selected outputs.
        target(s)
        require(s['console']==os.getuid(),'console owner')
        if s['dOut']==VUID:
            state=json.loads((STATE/'installation.json').read_bytes())
            require(state['user']==os.getuid()==s['console'] and target(s)['uid']==state['targetUID']
                    and (HELP/'receipt').read_text()==state['receipt'],'unrecognized active installation')
        atomic(initial,s)
    t=target(json.loads(initial.read_text()))
package=BUILD/('fixtures' if fixture else 'local')/build
enroll(templates,package,t,sources,fixture)
if fixture:
    print('PASS isolated test package (not installable)',flush=True)
    run('/usr/bin/python3','-Bu','Scripts/live-check.py',env=dict(os.environ,DA_FIXTURE_BUILD=build))
else:
    atomic(PRIVATE/'current.json',dict(build=build))
    print('PASS local packaging, hardened ad-hoc executables and signed driver |',t['name'],package)
