"""Signed package and isolated test suite. The installed audio stack is never invoked."""
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Scripts'))
from local_common import *
import admin

os.umask(0o077)
os.chdir(ROOT)
package=current(testing=True)
m=verify(package)
out=BUILD/'tests'
out.mkdir(exist_ok=True)
swift=['/usr/bin/swiftc','-O','-whole-module-optimization','-module-cache-path','build/modules','-warnings-as-errors']
app=package/'DellAudio.app'
exe=app/'Contents/MacOS/DellAudio'
info=plistlib.loads((app/'Contents/Info.plist').read_bytes())
require(info['CFBundleIdentifier']==DAILY and info['LSUIElement'] and
        info['DellAudioLocalBuild']==m['build'] and not any(k.endswith('UsageDescription') for k in info),'bundle metadata')
require(capture('lipo','-archs',exe).strip()=='arm64','menu architecture')
require('runtime' in capture('codesign','-d','--verbose=4',app,stderr=sp.STDOUT),'menu hardened runtime missing')
require(('cdhash H"'+m['app']+'"').encode() in (package/'Agent').read_bytes(),'agent not bound to controller')
require(('cdhash H"'+m['agent']+'"').encode() in (package/'Broker').read_bytes(),'broker not bound to agent')
require((m['eqPin'] or NO_EQ_PIN).encode() in exe.read_bytes(),'optional eqMac binding missing')
require(m['appFiles'].keys()=={'Contents/MacOS/DellAudio','Contents/Info.plist','Contents/Resources/DellAudio.icns',
                               'Contents/_CodeSignature/CodeResources'},'unexpected signed application resources')
require('OWNER_ASID' not in m['login'] and 'OWNER_UID' in m['login'],'login hardcoded')
require(not re.search(r'_Audio(Unit|DeviceStart|Component|ServicesPlay)|_xpc_connection_create_mach_service|_IOPM',
                      capture('nm','-u',exe)),'menu must not render audio or contact the system broker')
require('--listen' not in capture('strings',package/'Agent'),'old listening mode reachable')
print('PASS daily menu and agent signature chain, local release stamp, no menu playback, no old listening mode')
with tempfile.TemporaryDirectory(dir=out) as tmp:
    icons=Path(tmp)/'unpacked.iconset'
    run('/usr/bin/iconutil','-c','iconset',app/'Contents/Resources/DellAudio.icns','-o',icons)
    run(*swift,'Tests/Daily/Artwork.swift','-o',out/'Artwork')
    run(out/'Artwork',icons)
    # Transactions.py compiles the prompts against a temporary registry.
    for action in ('install','remove','restart'):
        payload=admin.program(package,action)
        require(str(APP) not in payload and str(ROOT) not in payload,
                'privileged script refers to user code')
print('PASS administrator payload paths are independent of the checkout')

def isolated(name,files,extra=()):
    binary=out/name
    run(*swift,*extra,'Service/RoutePolicy.swift',*files,'-o',binary)
    symbols=capture('nm','-u',binary)
    require(not re.search(r'_Audio(Object|Unit|Component|Device)|_launchctl|_kill$|_posix_spawn|_xpc_connection_create_mach_service',
                          symbols,re.M),'unexpected hardware endpoint in '+name)
    run(binary,timeout=45)

inputs=['Service/StateStore.swift','Live/Inspect.swift','Daily/Policy.swift','Daily/Presentation.swift',
        'Daily/Catalog.swift','Daily/ControlPlane.swift','Daily/Controller.swift','Daily/Files.swift',
        'Tests/Daily/Fixtures.swift','Tests/Daily/Main.swift']
isolated('PanelTest',['Daily/Menu.swift','Daily/Presentation.swift','Tests/Daily/Panel.swift'])
isolated('ControllerTest',inputs)
run('/usr/bin/python3','-B','Tests/Daily/Interop.py',timeout=45)
run('/usr/bin/python3','-B','Tests/Daily/Installation.py',timeout=25)
print('PASS offline daily controller, AppKit, pipe and installation integration')
