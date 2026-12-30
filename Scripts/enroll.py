"""Turn a device-independent template into one private, mutually pinned build."""
from local_common import *
import secrets
import shutil
import struct

RECORD = struct.Struct('<32sIII32s64s512s')  # Live/Enrollment.h
MARKER = b'DellAudio.Enrollment.v1'
EMPTY = RECORD.pack(MARKER,0,0,0,b'',b'',b'')
TOOLS = ('Inspect','Control','Identity','Untrusted','Measure')
PLUGIN = 'DellAudio.driver/Contents/MacOS/DellAudio'

def embed_uninstaller(app,templates):
    # LaunchServices runs this independently of the menu's launchd job. The
    # frozen installer contains unbound templates, never another copy of itself.
    helpers=app/'Contents/Helpers'
    bundle=helpers/'Uninstall.app'
    exe=bundle/'Contents/MacOS/Uninstall'
    bundle_helpers=bundle/'Contents/Helpers'
    resources=bundle/'Contents/Resources'
    exe.parent.mkdir(parents=True)
    bundle_helpers.mkdir()
    resources.mkdir()
    shutil.copy(templates/'Inspect',helpers/'Inspect')
    shutil.copy(templates/'SetupUI',bundle_helpers/'SetupUI')
    (bundle_helpers/'SetupUI').chmod(0o700)
    sign(bundle_helpers/'SetupUI')
    if getattr(sys,'frozen',False):
        binary=Path(sys.executable)
        shutil.copy(binary,exe)
        for name in ('Python-LICENSE.txt','PyInstaller-COPYING.txt','Apple-LICENSE.txt'):
            shutil.copy(binary.parents[1]/'Resources'/name,resources/name)
    else:
        shutil.copy(templates/'Uninstall',exe)
        for name in ('daily','admin','local_common','removal','uninstall_ui'):
            shutil.copy(ROOT/'Scripts'/(name+'.py'),resources)
    info=dict(CFBundleIdentifier=LABEL+'.uninstall',CFBundleName='DellAudio Uninstaller',
              CFBundleExecutable='Uninstall',CFBundlePackageType='APPL',LSUIElement=True,
              CFBundleVersion='1',LSMinimumSystemVersion='14.4')
    (bundle/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    # PyInstaller loads its own ad-hoc runtime (same signing policy as Installer).
    run('/usr/bin/codesign','-fs','-','--timestamp=none',bundle,stderr=sp.PIPE)
    run('/usr/bin/codesign','--verify','--strict','--deep',bundle)

def sign(path):
    args=[] if path.suffix=='.driver' else ['--options','runtime']
    if not path.suffix:
        args+=['-i',LABEL+'.'+path.name.lower()]
    run('/usr/bin/codesign','-f','-s','-','--timestamp=none',*args,path,stderr=sp.PIPE)
    run('/usr/bin/codesign','--verify','--strict',path)
    return codehash(path)

def enroll(templates,package,t,sources,fixture):
    uid=t['uid'].encode()
    require(t['name'] in TARGETS and 0<len(uid)<512 and b'\0' not in uid,'invalid display')
    session_dir(package.parent)
    package.mkdir(mode=0o700)
    for name in [*TOOLS, BROKER+'.plist']:
        shutil.copy(templates/name,package/name)
    login=capture(package/'Identity').strip()
    ids=[int(x) for x in re.findall(r'^#define (?:OWNER|HOST|BROKER)_UID (\d+)u$',login,re.M)]
    require(len(ids)==3 and ids[0]==os.getuid()!=0 and all(ids),'unexpected login')
    proof=secrets.token_bytes(32)
    def bind(name,destination,peer):
        # Use a fresh inode, never write through a running/mapped executable.
        data=(templates/name).read_bytes()
        require(data.count(EMPTY)==1 and re.fullmatch('[a-f0-9]{40}',peer),'invalid template or pin')
        record=RECORD.pack(MARKER,*ids,b'' if name=='Agent' else proof,
                           ('cdhash H"'+peer+'"').encode(),uid if name=='Agent' else b'')
        with destination.open('xb') as out:
            out.write(data.replace(EMPTY,record))
        destination.chmod(0o700)
    app=package/APP.name
    shutil.copytree(templates/APP.name,app,copy_function=shutil.copy)
    embed_uninstaller(app,templates)
    plist=app/'Contents/Info.plist'
    info=plistlib.loads(plist.read_bytes())
    info.update(DellAudioOwner=os.getuid(),DellAudioLocalBuild=package.name,
                DellAudioTargetUID=t['uid'],DellAudioTargetName=t['name'])
    plist.write_bytes(plistlib.dumps(info))
    run('/usr/bin/xattr','-dr','com.apple.quarantine',app)
    parent=sign(app)
    bind('Agent',package/'Agent',parent)
    agent=sign(package/'Agent')
    bind('Broker',package/'Broker',agent)
    broker=sign(package/'Broker')
    (package/'broker.cdhash').write_text(broker)
    shutil.copytree(templates/DRV.name,package/DRV.name,copy_function=shutil.copy)
    (package/PLUGIN).parent.mkdir(exist_ok=True)
    bind(t['name'],package/PLUGIN,broker)
    plugin=sign(package/DRV.name)
    manifest=dict(sources=sources,build=package.name,login=login,files={f:sha(package/f) for f in [*FILES,*TOOLS]},
                  agent=agent,broker=broker,plugin=plugin,app=parent,appFiles=app_files(app),
                  targetName=t['name'],targetSHA256=hashlib.sha256(uid).hexdigest(),fixture=fixture,
                  version=info['DellAudioVersion'],destinations=[dict(name=k,destination=str(p),owner='root',group=g,mode=f)
                                                               for k,(p,g,f) in FILES.items()])
    atomic(package/'manifest.json',manifest)
    return verify(package)
