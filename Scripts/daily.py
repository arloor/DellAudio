#!/usr/bin/python3
"""Clean installation for a single user. Default action is read-only. The app controls daily audio."""
import fcntl
import ctypes
import shutil
import sys
import admin
from local_common import *

BASE=STATE/'baseline.json'
JOURNAL=STATE/'transaction.json'
AGENT=HELP/'Agent'
EXECUTABLE=APP/'Contents/MacOS/DellAudio'
ACK=STATE/'menu-ready.json'
ACTION_LOG=STATE/'actions.log'
def save(**fields):
    journal.update(fields)
    atomic(JOURNAL,journal)

def log(message):
    print(message,flush=True)
    with ACTION_LOG.open('a') as out:
        out.write(now()+' '+message+'\n')

def until(callback,seconds=10):
    end=time.monotonic()+seconds
    while True:
        if callback():
            return True
        if time.monotonic()>=end:
            return False
        time.sleep(.12)

def inventory():
    return json.loads(capture(package/'Inspect',timeout=6))

def baseline():
    return json.loads(BASE.read_bytes())

def control(action,*args):
    run(package/'Control',action,BASE,*args,timeout=10)

def receipt():
    p=HELP/'receipt'
    return p.is_file() and not p.is_symlink() and p.stat().st_uid==0 and not p.stat().st_mode&0o022 and \
           p.read_text()==sha(package/'manifest.json')

def installed():
    require(receipt() and DRV.is_dir() and PLIST.is_file() and loaded(BROKER,'system'),
            'missing or mismatched installation')
    require(sha(AGENT)==manifest['files']['Agent'],'installed Agent mismatch')
    run('/usr/bin/codesign','--verify','--strict',AGENT)

def virtual_present():
    return any(d['uid']==VUID for d in inventory()['devices'])

def topology(s):
    base=baseline()
    require(target(s)['uid']==target(base)['uid'] and s['microphone']==base['microphone'],'target or microphone changed')
    for d in base['devices']:
        if d.get('transport')==BUILTIN and d['streams']:
            now=device(s,d['uid'])
            require(now.get('muted') is True and now.get('scalar')==0,'built-in safety state changed')

def original_ok():
    s=inventory()
    base=baseline()
    try:
        topology(s)
        previous=device(base,base['dOut'])
        active=device(s,s['dOut'])
        if previous['uid']==target(base)['uid']:
            return s['dOut']==base['dOut'] and s['sOut']==base['sOut'] and all(
                previous.get(k)==active.get(k) for k in ('scalar','muted'))
        return s['dOut']==base['dOut'] and s['sOut']==base['sOut'] and previous['muted']==active['muted'] \
            and abs(previous['scalar']-active['scalar'])<.002
    except (RuntimeError, KeyError):
        return False

def trace_agent(flag,timeout=10,negative=False,binary=AGENT):
    result=sp.run([binary,flag],stdout=sp.PIPE,stderr=sp.STDOUT,text=True,timeout=timeout)
    text=result.stdout.strip()
    log(flag+' '+text.replace('\n',' | '))
    if negative:
        require(result.returncode in (11,20) and 'ready mode=' not in text and 'mapping=' not in text,
                'unexpected result for negative test')
    else:
        require(result.returncode==0 and 'exit=0' in text,'Agent failed '+flag)
    return text

def observe():
    installed()
    require(not journal.get('paused') and not journal.get('legacyPaused') and not loaded(LA),'busy session')
    require(original_ok(),'initial routes or levels differ')
    control('inspect')
    atomic(STATE/('observe-before-'+now()+'.json'),snapshot(package))
    save(observed=False)
    trace_agent('--invalid-protocol',negative=True)
    trace_agent('--observe',negative=True,binary=package/'Untrusted')
    previous=0
    for i in range(20):
        path=STATE/('observe-'+now()+'.log')
        with path.open('w') as fp:
            child=sp.Popen([AGENT,'--hold'],stdout=fp,stderr=sp.STDOUT)
            try:
                require(until(lambda: child.poll() is not None or 'ready mode=1 ' in path.read_text(),7),
                        'observe timeout')
                m=re.search(r'ready mode=1 generation=(\d+).*verified=1',path.read_text())
                require(m and int(m[1])>previous and child.poll() is None,'observe did not get a fresh mapping')
                previous=int(m[1])
                if i==0:
                    trace_agent('--observe',negative=True)
                require(child.poll() is None,'holder evicted')
            finally:
                # Kill this dedicated probe only, never the physical renderer or an old program.
                if child.poll() is None:
                    child.kill()
                child.wait(timeout=3)
        time.sleep(.12)
    text=trace_agent('--observe')
    require('observe-complete' in text and 'callbacks=0 frames=0' in text,'unexpected I/O')
    control('inspect')
    require(original_ok(),'routes or volume changed during B0')
    atomic(STATE/('observe-after-'+now()+'.json'),snapshot(package))
    save(observed=True,observedAt=now())
    log('PASS B0 | 20 new generations after probe exits | wrong signer, bad protocol, duplicate rejected | no physical output')

def recover_after_restart():
    if until(original_ok,6):
        return
    s=snapshot(package)
    base=baseline()
    topology(s)
    if (s['dOut']==s['sOut']==base['sOut'] and len(s['eqMac'])==1 and
        not any(d['uid']==base['dOut'] for d in s['devices']) and s['legacyFiles']==base['legacyFiles']):
        log('Core Audio restarted but eqMac has no output. Reopening the verified app to restore the original route.')
        pid=s['eqMac'][0]['pid']
        control('quit-stale-eq',pid)
        require(until(lambda: not any(p['pid']==pid for p in processes(EQ)),8),'old eqMac did not exit')
        if not processes(EQ):
            run('/usr/bin/open','-gj','/Applications/eqMac.app')
    require(until(original_ok,28),'legacy route did not recover after Core Audio restart')
    log('Original eqMac route, volume, mute, alerts and input verified after restart')


def safe_dir(path):
    st=path.lstat()
    require(stat.S_ISDIR(st.st_mode) and st.st_uid==os.getuid() and
            not st.st_mode&0o022 and path.resolve()==path,'unsafe directory '+str(path))

def private_file(path):
    st=path.lstat()
    require(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and st.st_nlink==1 and
            stat.S_IMODE(st.st_mode)==0o600 and st.st_size<=65536,'unsafe record '+path.name)
    return path.read_bytes()

def checked_release(p):
    m=verify(p)
    require(not m['fixture'],'fixture packages cannot be installed')
    checks=json.loads((p/'checks.json').read_bytes())
    require(checks['result']=='PASS' and checks['manifest']==sha(p/'manifest.json'),
            'run make local-check for this package first')
    require(m['sources']==source_hashes() and m['eqPin']==(codehash(EQ) if EQ.is_file() else None),'inputs changed since build')
    return m

def legacy_level(s):
    level=device(s,s['dOut'])
    return dict(scalar=level['scalar'],muted=level['muted'])

def baseline_record(s):
    uid=target(s)['uid']
    b=[d for d in s['devices'] if d.get('transport')==BUILTIN and d['streams']]
    require(len(b)==1 and b[0]['muted'] and b[0]['scalar']==0,'unexpected builtin')
    old=device(s,s['dOut'])
    digests=s['legacyFiles']
    level=dict(scalar=0,muted=True)
    require(s['sOut']==uid,'expected display for alerts')
    if old['uid']!=uid:
        require(old['name']==EQ_OUTPUT and old['uid']=='EQMOutputCapture' and str(EQ) in digests and
                0<=old['scalar']<=1 and type(old['muted'])==bool,'unexpected legacy baseline')
        level=legacy_level(s)
    return dict(build=manifest['build'],user=os.getuid(),targetUID=uid,eqUID='EQMOutputCapture',
                builtinUID=b[0]['uid'],eqLevel=level,eqSHA=digests.get(str(EQ)),
                helperSHA=digests.get(str(ROLD)),plistSHA=digests.get(str(RESTORE)),
                directBaseline=old['uid']==uid,receipt=sha(package/'manifest.json'))

def login_item():
    return dict(Label=DAILY,ProgramArguments=[str(EXECUTABLE),'--login'],RunAtLoad=True,
                KeepAlive=dict(SuccessfulExit=False),ThrottleInterval=15,
                LimitLoadToSessionType='Aqua',ProcessType='Interactive',Umask=0o077)

def assess():
    if APP.parent.exists(): safe_dir(APP.parent)
    if LOGIN.parent.exists(): safe_dir(LOGIN.parent)
    safe_dir(STATE.parent)
    require(not any(os.path.lexists(p) for p in (APP,LOGIN,STATE)) and not loaded(DAILY)
            and not processes(EXECUTABLE),'daily installation collision')
    s=preflight(package,save=False)
    recorded=json.loads(private_file(PRIVATE/'initial.json'))
    require(s['microphone']==recorded['microphone'] and s['legacyFiles']==recorded['legacyFiles']
            and target(s)['uid']==target(recorded)['uid'] and not processes(AGENT),
            'original display, input or legacy installation changed')
    baseline_record(s)
    return s

def publish(source,destination):
    # RENAME_EXCL on macOS rejects collisions, including dangling symlinks.
    rename=ctypes.CDLL(None,use_errno=True).renamex_np
    rename.argtypes=[ctypes.c_char_p,ctypes.c_char_p,ctypes.c_uint]
    rename.restype=ctypes.c_int
    if rename(os.fsencode(source),os.fsencode(destination),4)!=0:
        raise OSError(ctypes.get_errno(),'cannot publish '+destination.name)

def copy_app():
    safe_dir(APP.parent)
    with tempfile.TemporaryDirectory(dir=APP.parent,prefix='.dellaudio-') as tmp:
        source=Path(tmp)/APP.name
        shutil.copytree(package/APP.name,source,copy_function=shutil.copy)
        verify_app(source,manifest)
        publish(source,APP)
    verify_app(APP,manifest)
    with tempfile.TemporaryDirectory(dir=LOGIN.parent,prefix='.dellaudio-') as tmp:
        source=Path(tmp)/LOGIN.name
        atomic(source,plistlib.dumps(login_item()))
        publish(source,LOGIN)
    require(plistlib.loads(private_file(LOGIN))==login_item(),'login registration differs')

def menu_ready():
    if not ACK.is_file() or not loaded(DAILY):
        return False
    ready=json.loads(private_file(ACK))
    running=processes(EXECUTABLE)
    return (ready.get('receipt')==sha(package/'manifest.json') and ready.get('build')==manifest['build']
            and len(running)==1 and str(running[0]['pid'])==ready.get('pid') and 'T' not in running[0]['state'])

def remove_user_items():
    if loaded(DAILY):
        verify_app(APP,manifest)
        job=capture('/bin/launchctl','print',GUI+'/'+DAILY)
        lines=[line.strip() for line in job.splitlines()]
        require('program = '+str(EXECUTABLE) in lines and 'path = '+str(LOGIN) in lines,
                'unrecognized login service')
        run('/bin/launchctl','bootout',GUI+'/'+DAILY,timeout=15)
    require(until(lambda: not loaded(DAILY) and not processes(EXECUTABLE),6),'menu still open')
    if os.path.lexists(LOGIN):
        require(plistlib.loads(private_file(LOGIN))==login_item(),'unrecognized login item')
        LOGIN.unlink()
    if os.path.lexists(APP):
        verify_app(APP,manifest)
        with tempfile.TemporaryDirectory(dir=APP.parent,prefix='.dellaudio-retire-') as tmp:
            publish(APP,Path(tmp)/APP.name)


def refresh(want):
    def ready():
        try:
            return virtual_present()==want
        except (OSError,sp.SubprocessError):
            return False
    if not until(ready,5):
        log('Waiting for a changed device list. Requesting one Core Audio restart.')
        admin.authorize(package,'restart')
        require(until(ready,18),'Core Audio did not refresh the device list')
    recover_after_restart()
    require(original_ok(),'legacy routes or controls did not recover')

def remove_system():
    if receipt():
        require(not loaded(LA) and not processes(AGENT),'renderer still active')
        require(VUID not in (inventory()['dOut'],inventory()['sOut']),
                'virtual route still selected, restore eqMac before removal')
        admin.authorize(package,'remove')
    require(not any(os.path.lexists(p) for p in (DRV,HELP,PLIST)) and not loaded(BROKER,'system'),
            'unrecognized system components')
    refresh(False)

def change_over(prior=None):
    # Keep the original output selected through B0 and the first GUI launch.
    owned_menu=False
    try:
        require(original_ok() and not processes(AGENT) and not loaded(LA),'original route unavailable')
        save(step='install-started')
        if prior is None:
            admin.authorize(package,'install')
        else:
            admin.authorize(package,'replace',prior)
        installed()
        save(active=True,step='new-system-components')
        refresh(True)
        observe()
        fresh=snapshot(package)
        environment(fresh)
        require(original_ok() and fresh['legacyFiles']==baseline()['legacyFiles'] and
                not processes(AGENT),'post-B0 state differs')
        save(step='B0-passed')
        require(not any(os.path.lexists(p) for p in (APP,LOGIN)) and not loaded(DAILY),'login item collision')
        owned_menu=True
        copy_app()
        run('/bin/launchctl','bootstrap',GUI,LOGIN,timeout=12)
        require(until(menu_ready,13),'menu did not confirm the signed release')
        require(original_ok() and not processes(AGENT) and not (STATE/'lease.json').exists(),
                'unexpected takeover during onboarding')
        save(active=True,step='menu-ready')
        log('PASS B0 and menu ready. The original output remains selected. First silent check is available from the menu.')
    except BaseException:
        save(step='recovering')
        if (STATE/'lease.json').exists():
            raise RuntimeError('A manual handoff has begun. Use the menu to return to eqMac before retrying.')
        if owned_menu:
            remove_user_items()
        if prior is not None:
            # The caller owns the previous files and registration.
            raise
        remove_system()
        save(active=False,step='restored')
        log('PASS removal verified, original routes and level restored')
        raise

def archive_state():
    safe_dir(STATE)
    path=STATE.with_name('DellAudio.history-'+now())
    publish(STATE,path)
    print('Kept private installation record',path)

def install():
    base=assess()
    for parent in (APP.parent,LOGIN.parent):
        parent.mkdir(mode=0o700,exist_ok=True)
        safe_dir(parent)
    begin_install(base)

def begin_install(base,prior=None):
    STATE.mkdir(mode=0o700)
    safe_dir(STATE)
    atomic(BASE,base)
    # Save the expected receipt before making any privileged change.
    atomic(STATE/'installation.json',baseline_record(base))
    save(active=False,observed=False,step='original',build=manifest['build'])
    try:
        change_over(prior)
    except BaseException:
        if journal.get('step')=='restored':
            archive_state()
        raise

def uninstall():
    safe_dir(STATE)
    require(not processes(EXECUTABLE) and not processes(AGENT),
            '请先在菜单栏交还输出并退出 DellAudio')
    if (STATE/'lease.json').exists():
        lease=json.loads(private_file(STATE/'lease.json'))
        require(lease.get('build')==manifest['build'] and
                not any(lease.get(x) for x in ('eq','helper','ownsLegacy','reverting')),
                '尚未交还输出，请先从菜单切回原设备')
    require(not loaded(LA),'legacy renderer still running')
    safe=snapshot(package)
    topology(safe)
    environment(safe)
    # An optional legacy app may have been removed after installation. Never
    # restart a changed app while removing this driver's verified files.
    old=baseline()
    if safe['dOut']!=target(safe)['uid']:
        require(safe['legacyFiles'].get(str(EQ))==old['legacyFiles'].get(str(EQ)),
                'eqMac identity changed')
    if old.get('restoreLoaded') and str(RESTORE) in safe['legacyFiles']:
        require(safe['restoreLoaded'],'restore service not yet resumed')
    # Keep any legitimate volume changes the user made after switching back.
    atomic(STATE/('before-uninstall-'+now()+'.json'),safe)
    atomic(BASE,safe)
    remove_system()
    remove_user_items()
    save(active=False,step='removed')
    log('PASS daily service and menu removed, original output verified')
    archive_state()

def main(args):
    global package,manifest,journal
    os.umask(0o077)
    os.chdir(ROOT)
    require(os.getuid()!=0 and os.getuid()==os.stat('/dev/console').st_uid,'console owner only')
    journal={}
    if args==['uninstall','--confirmed-removal']:
        journal=json.loads(private_file(JOURNAL))
        require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z',journal['build']),'unknown release')
        package=BUILD/'local'/journal['build']
        manifest=verify(package)
        require(sha(package/'manifest.json')==json.loads(private_file(STATE/'installation.json'))['receipt'],
                'refuse to remove unrelated installation')
        uninstall()
        return
    package=current()
    manifest=checked_release(package)
    if not args or args==['preflight']:
        assess()
        print('PASS checked build, expected devices, original services and free destinations')
        return
    require(args==['install','--confirmed-switch'],'read-only by default; a confirmed handoff is required')
    with (PRIVATE/'switch.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        install()

if __name__=='__main__':
    try:
        main(sys.argv[1:])
    except (RuntimeError,OSError,ValueError,KeyError,sp.SubprocessError) as error:
        raise SystemExit('STOP '+str(error))

