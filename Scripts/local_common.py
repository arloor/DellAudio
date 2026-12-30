"""Keep device-free fixtures, local builds and installed user state separate."""
import datetime
import hashlib
import json
import os
import pathlib
import plistlib
import re
import stat
import sys
import subprocess as sp
import tempfile
import time

Path = pathlib.Path
ROOT = (Path.home()/'Library/Application Support/DellAudio Packages' if getattr(sys,'frozen',False)
        else Path(__file__).resolve().parents[1])
if getattr(sys,'frozen',False) and sys.argv[1:]==['--self-test']:
    # macOS spells its temporary directory /var/... (a link to /private/var).
    ROOT=Path(sys._MEIPASS).resolve()/'fixture-root'
BUILD = ROOT/'build'
PRIVATE = BUILD/'private'
STATE = Path.home()/'Library/Application Support/DellAudio'
APP = Path.home()/'Applications/DellAudio.app'
LABEL = 'com.arloor.dellaudio'
DAILY = LABEL+'.daily'
LOGIN = Path.home()/'Library/LaunchAgents'/(DAILY+'.plist')
BROKER = LABEL+'.broker'
LA = LABEL+'.agent'
GUI = 'gui/'+str(os.getuid())
DRV = Path('/Library/Audio/Plug-Ins/HAL/DellAudio.driver')
HELP = Path('/Library/PrivilegedHelperTools')/LABEL
PLIST = Path('/Library/LaunchDaemons')/(BROKER+'.plist')
VUID = LABEL+'.output'
TARGETS = ('DELL U2723QE', 'DELL U2725QE')
DPORT = int.from_bytes(b'dprt','big')
FILES = {
    'DellAudio.driver/Contents/MacOS/DellAudio':(DRV/'Contents/MacOS/DellAudio','_coreaudiod','0750'),
    'DellAudio.driver/Contents/Info.plist':(DRV/'Contents/Info.plist','wheel','0644'),
    'DellAudio.driver/Contents/Resources/LICENSE.txt':(DRV/'Contents/Resources/LICENSE.txt','wheel','0644'),
    'DellAudio.driver/Contents/_CodeSignature/CodeResources':(DRV/'Contents/_CodeSignature/CodeResources','wheel','0644'),
    'Broker':(HELP/'Broker','nobody','0750'),
    'Agent':(HELP/'Agent','wheel','0755'),
    'broker.cdhash':(HELP/'broker.cdhash','wheel','0644'),
    BROKER+'.plist':(PLIST,'wheel','0644'),
}
def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)

def run(*args, **opts):
    return sp.run([str(a) for a in args],check=True,**opts)

def capture(*args, **opts):
    return run(*args,stdout=sp.PIPE,text=True,**opts).stdout

def sha(file):
    return hashlib.sha256(Path(file).read_bytes()).hexdigest()

def atomic(path, data):
    if not isinstance(data,bytes):
        data = (json.dumps(data,sort_keys=True,indent=2,ensure_ascii=False)+'\n').encode()
    fd, name = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as fp:
            fp.write(data)
            fp.flush()
            os.fsync(fp.fileno())
        os.replace(name,path)
    finally:
        if os.path.exists(name):
            os.unlink(name)

def session_dir(directory):
    directory.mkdir(mode=0o700,parents=True,exist_ok=True)
    st=directory.lstat()
    require(stat.S_ISDIR(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode & 0o077,
            'unsafe directory '+str(directory))

def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S.%fZ')

def source_hashes():
    entries=[ROOT/'VERSION',ROOT/'Makefile',ROOT/'Vendor/AppleNullAudio/LICENSE.txt']
    for directory in ('Live','Broker','Driver','Engine','Shared','Scripts','Tests/Live',
                      'Tests/Daily','Daily','Tools','Service'):
        entries.extend(p for p in (ROOT/directory).iterdir()
                       if p.is_file() and p.suffix in {'.c','.h','.swift','.py','.sh','.plist','.txt'})
    return {str(p.relative_to(ROOT)):sha(p) for p in sorted(entries)}

def current(*,testing=False):
    fixture=os.environ.get('DA_FIXTURE_BUILD') if testing else None
    require(fixture or (PRIVATE/'current.json').is_file(),'no local build, see make local-check')
    name=fixture or json.loads((PRIVATE/'current.json').read_text())['build']
    require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z',name),'unknown build')
    return BUILD/('fixtures' if fixture else 'local')/name

def loaded(label,domain=GUI):
    result=sp.run(['/bin/launchctl','print',domain+'/'+label],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    return result.returncode==0

def processes(command):
    rows = capture('/bin/ps','-Aww','-o','uid=,pid=,stat=,comm=').splitlines()
    result=[]
    for row in rows:
        fields=row.split(None,3)
        if len(fields)==4 and fields[3]==str(command) and int(fields[0])==os.getuid():
            result.append(dict(pid=int(fields[1]),state=fields[2]))
    return result

def snapshot(package):
    sample=json.loads(capture(package/'Inspect',timeout=8))
    sample.update(agentLoaded=loaded(LA),brokerLoaded=loaded(BROKER,'system'),
                  console=os.stat('/dev/console').st_uid,user=os.getuid(),
                  system=capture('/usr/bin/sw_vers','-productVersion').strip())
    return sample

def device(snap,uid):
    found=[x for x in snap['devices'] if x['uid']==uid and x['alive'] and x['streams']]
    require(uid and len(found)==1,'missing or ambiguous UID')
    return found[0]

def target(snap):
    found=[x for x in snap['devices'] if x['name'] in TARGETS and x.get('transport')==DPORT
           and x['alive'] and x['streams']==1 and x['inputs']==0 and x.get('channels')==2
           and x.get('hz')==48000 and x['uid'] and x['uid']!=VUID]
    require(len(found)==1,'expected exactly one live stereo 48 kHz DisplayPort output: '+' or '.join(TARGETS))
    t=found[0]
    require(sum(d['uid']==t['uid'] for d in snap['devices'])==1,'ambiguous display UID')
    return t

def check_outputs(snap):
    for key,label in (('dOut','媒体'),('sOut','系统提示音')):
        require(snap[key]!=VUID,'请将'+label+'切到 DellAudio 以外的任意输出设备')
        device(snap,snap[key])

def environment(snap):
    require(snap['console']==os.getuid()!=0 and snap['user']==os.getuid(),'console owner')
    require(not snap['agentLoaded'],'renderer active')
    check_outputs(snap)
    return target(snap)

def protected():
    result={}
    for path in [Path('/Library'),Path('/Library/Audio'),Path('/Library/Audio/Plug-Ins'),
                 DRV.parent,PLIST.parent,HELP.parent]:
        st=path.lstat()
        require(stat.S_ISDIR(st.st_mode) and st.st_uid==0 and not st.st_mode&0o022,
                'unsafe parent '+str(path))
        result[str(path)]={'uid':st.st_uid,'gid':st.st_gid,'mode':oct(stat.S_IMODE(st.st_mode))}
    return result

def codehash(path):
    info=capture('/usr/bin/codesign','-d','--verbose=4',path,stderr=sp.STDOUT)
    match=re.search('^CDHash=([a-f0-9]{40})$',info,re.M)
    require(match,'missing CDHash')
    return match[1]

def app_files(bundle):
    require(bundle.is_dir() and not bundle.is_symlink(),'invalid bundle')
    files={}
    for p in sorted(bundle.rglob('*')):
        require(not p.is_symlink() and (p.is_dir() or (p.is_file() and p.stat().st_nlink==1)),
                'invalid bundle content '+p.name)
        if p.is_file():
            files[str(p.relative_to(bundle))]=sha(p)
    return files

def verify_app(bundle,m):
    require(app_files(bundle)==m['appFiles'] and codehash(bundle)==m['app'],'application files differ')
    run('/usr/bin/codesign','--verify','--strict',bundle)
    return True

def verify(package):
    m=json.loads((package/'manifest.json').read_text())
    # Receipted builds predating the separate fixture directory lacked this flag.
    if 'fixture' not in m:
        require((PRIVATE/('prior-'+package.name)).read_text()==sha(package/'manifest.json'),
                'unverified old release')
        m['fixture']=False
    require(m.get('fixture') is (package.parent==BUILD/'fixtures') and
            package.parent in (BUILD/'fixtures',BUILD/'local'),'unexpected package type')
    require(set(m['files'])==set(FILES)|{'Control','Inspect','Identity','Untrusted','Measure'},'manifest differs')
    for name,digest in m['files'].items():
        file=package/name
        require(file.is_file() and not file.is_symlink() and sha(file)==digest,'modified '+name)
    for name in ['Agent','Broker','DellAudio.driver','Inspect','Control','Identity','Untrusted','Measure']:
        run('/usr/bin/codesign','--verify','--strict',package/name)
    verify_app(package/'DellAudio.app',m)
    require(m['build']==package.name and 'OWNER_ASID' not in m['login'],'stale identity pin')
    require(capture(package/'Identity').strip()==m['login'],'package is for another login')
    return m

def preflight(package,save=True):
    m=verify(package)
    require(not m['fixture'],'test builds cannot be installed')
    s=snapshot(package)
    s['parents']=protected()
    s['destinations']={str(p):os.path.lexists(p) for p in (DRV,PLIST,HELP)}
    require(not any(s['destinations'].values()) and not s['brokerLoaded'] and
            not any(x['uid']==VUID for x in s['devices']),'installation collision or stale service')
    if save:
        path=PRIVATE/('preflight-'+now()+'.json')
        atomic(path,s)
        print('Private inventory',path)
    t=target(s)
    console=capture('/bin/launchctl','print',GUI,timeout=5)
    asid=re.search(r'^\s*asid = (\d+)\s*$',console,re.M)
    require(asid and capture(package/'Identity','--session').strip()==asid[1],
            'application and GUI audit sessions differ')
    require(hashlib.sha256(t['uid'].encode()).hexdigest()==m['targetSHA256'] and t['name']==m['targetName'],
            'display binding changed')
    environment(s)
    print('PASS read-only preflight |',s['system'],t['name'],'| stereo 48 kHz | current outputs unchanged | paths clear')
    return s

if __name__=='__main__':
    os.umask(0o077)
    try:
        preflight(current())
    except RuntimeError as failure:
        raise SystemExit("BLOCKED "+str(failure))
