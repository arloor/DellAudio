"""Build a self-contained, device-free installer. Invoked in an isolated uv environment."""
from local_common import *
from enroll import EMPTY
from version import stamp,version
import shutil
import zipfile
import sysconfig
from importlib.metadata import distribution

os.umask(0o077)
os.chdir(ROOT)
session_dir(BUILD)
v,_=stamp()
name='DellAudio-macos-arm64'
appname='DellAudio Installer.app'
output=BUILD/'distribution'/v
session_dir(output)
with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
    work=Path(tmp)
    templates=work/'templates'
    run('/usr/bin/python3','-B','Scripts/package-local.py','--templates',templates)
    for f in ['Agent','Broker',*TARGETS]:
        require((templates/f).read_bytes().count(EMPTY)==1,'expected an unbound template')
    for f in ['Inspect','Control','SetupUI','DellAudio.app/Contents/MacOS/DellAudio','Agent','Broker',*TARGETS]:
        require(re.search(r'\bminos 14\.4\b',capture('/usr/bin/otool','-l',templates/f)), 'wrong deployment target: '+f)
    archive=work/'templates.zip'
    with zipfile.ZipFile(archive,'w',compression=zipfile.ZIP_DEFLATED) as z:
        for path in sorted(templates.rglob('*')):
            if path.is_file():
                z.write(path,path.relative_to(templates))
    app=work/appname
    resources=app/'Contents/Resources'
    mac=app/'Contents/MacOS'
    resources.mkdir(parents=True)
    mac.mkdir()
    run(sys.executable,'-m','PyInstaller','--clean','--onefile','--log-level','WARN',
        '--specpath',work,'--workpath',work/'obj','--distpath',mac,'--name','Installer',
        '--add-data',str(archive)+':.','Scripts/installer.py',
        env=dict(os.environ,PYINSTALLER_CONFIG_DIR=str(work/'cache')))
    shutil.copyfile(templates/'DellAudio.app/Contents/Resources/DellAudio.icns',resources/'DellAudio.icns')
    shutil.copyfile(Path(sysconfig.get_path('stdlib'))/'LICENSE.txt',resources/'Python-LICENSE.txt')
    dist=distribution('pyinstaller')
    for f in dist.files:
        if f.name=='COPYING.txt':
            shutil.copyfile(dist.locate_file(f),resources/'PyInstaller-COPYING.txt')
    shutil.copyfile('Vendor/AppleNullAudio/LICENSE.txt',resources/'Apple-LICENSE.txt')
    info=dict(CFBundleExecutable='Installer',CFBundleIdentifier=LABEL+'.installer',CFBundlePackageType='APPL',
              CFBundleName='DellAudio Installer',CFBundleShortVersionString=version().split('-')[0],
              CFBundleVersion=capture('git','rev-list','--count','HEAD').strip(),DellAudioVersion=v,
              CFBundleIconFile='DellAudio.icns',LSMinimumSystemVersion='14.4',LSUIElement=True)
    (app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    run('/usr/bin/xattr','-dr','com.apple.quarantine',app)
    run('/usr/bin/codesign','-fs','-','--timestamp=none',app)
    run('/usr/bin/codesign','--verify','--strict',app)
    exe=mac/'Installer'
    require(capture('lipo','-archs',exe).strip()=='arm64' and capture(exe,'-V').strip()==v and
            v in capture(exe,'--version'),'portable installer version or platform mismatch')
    run(exe,'--self-test')
    bundle=work/(name+'.zip')
    dmg=work/(name+'.dmg')
    run('/usr/bin/ditto','-c','-k','--norsrc','--keepParent',app,bundle)
    run(sys.executable,'Scripts/create-macos-dmg.py','--app',app,'--volname','DellAudio','--output',dmg)
    run('/usr/bin/hdiutil','verify',dmg,stdout=sp.DEVNULL)
    sums=work/'SHA256SUMS'
    sums.write_text(''.join(sha(f)+'  '+f.name+'\n' for f in [bundle,dmg]))
    for item in [bundle,dmg,sums]:
        os.replace(item,output/item.name)
print('PASS standalone macOS arm64 installer:',output)
