"""Upgrade an existing local daily installation. Never initiate a live handoff."""
import fcntl
import shutil
import sys
import admin
import daily as d
from local_common import *

def prior_package(checkout):
    record=json.loads(d.private_file(STATE/'installation.json'))
    name=record['build']
    require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z',name),'unknown installed version')
    receipt=HELP/'receipt'
    require(receipt.is_file() and not receipt.is_symlink() and receipt.stat().st_uid==0 and
            not receipt.stat().st_mode&0o022 and receipt.read_text()==record['receipt'],
            'installed receipt mismatch')
    source=checkout.resolve()/'build/local'/name
    prior=BUILD/'local'/name
    require(prior!=d.package and sha(source/'manifest.json')==record['receipt'],'wrong previous checkout')
    # Import only the exact previously receipted components into a private folder.
    if not prior.exists():
        with tempfile.TemporaryDirectory(dir=prior.parent) as tmp:
            path=Path(tmp)/name
            path.mkdir()
            for filename in [*FILES,'Control','Inspect','Identity','Untrusted','Measure','manifest.json']:
                dest=path/filename
                dest.parent.mkdir(parents=True,exist_ok=True)
                shutil.copyfile(source/filename,dest)
                shutil.copymode(source/filename,dest)
            require(app_files(source/APP.name)==json.loads((path/'manifest.json').read_bytes())['appFiles'],
                    'previous app contents changed')
            shutil.copytree(source/APP.name,path/APP.name,copy_function=shutil.copy)
            d.publish(path,prior)
    require(sha(prior/'manifest.json')==record['receipt'],'backup receipt mismatch')
    atomic(PRIVATE/('prior-'+name),record['receipt'].encode())
    old=verify(prior)
    verify_app(APP,old)
    require(sha(d.AGENT)==old['files']['Agent'] and loaded(BROKER,'system') and
            record['user']==os.getuid() and old['targetSHA256']==d.manifest['targetSHA256'],
            'previous installation or binding changed')
    return prior

def inspect(prior):
    for folder in (APP.parent,STATE,STATE.parent,LOGIN.parent):
        d.safe_dir(folder)
    require(plistlib.loads(d.private_file(LOGIN))==d.login_item(),'previous login item unavailable')
    protected()
    sample=snapshot(d.package)
    initial=json.loads(d.private_file(PRIVATE/'initial.json'))
    require(sample['console']==os.getuid()!=0 and target(sample)['uid']==target(initial)['uid'] and
            sample['microphone']==initial['microphone'] and sample['legacyFiles']==initial['legacyFiles'] and
            sample['brokerLoaded'] and not sample['agentLoaded'],'device or legacy inputs changed')
    device(sample,VUID)
    job=capture('/bin/launchctl','print',GUI,timeout=5)
    session=re.search(r'^\s*asid = (\d+)\s*$',job,re.M)
    require(session and capture(d.package/'Identity','--session').strip()==session[1],'inactive GUI')
    require(sha(prior/'manifest.json')==(HELP/'receipt').read_text(),'previous receipt changed')
    return sample

def replace(prior,base):
    environment(base)
    require(not processes(d.EXECUTABLE) and not processes(d.AGENT),'use the menu to return and quit first')
    if (STATE/'lease.json').exists():
        lease=json.loads(d.private_file(STATE/'lease.json'))
        require(lease['build']==prior.name and not any(lease.get(k) for k in
                ('eq','helper','ownsLegacy','reverting')),'handoff not complete')
    d.baseline_record(base)
    if loaded(DAILY):
        job=[line.strip() for line in capture('/bin/launchctl','print',GUI+'/'+DAILY).splitlines()]
        require('program = '+str(d.EXECUTABLE) in job and 'path = '+str(LOGIN) in job,'unknown GUI job')
        run('/bin/launchctl','bootout',GUI+'/'+DAILY,timeout=15)
    require(not loaded(DAILY) and not processes(d.EXECUTABLE),'old menu still running')
    folder=STATE.with_name('DellAudio.history-'+now())
    folder.mkdir(mode=0o700)
    atomic(folder/'before-switch.json',base)
    moved=[]
    try:
        for original in (LOGIN,APP,STATE):
            backup=folder/original.name
            d.publish(original,backup)
            moved.append((original,backup))
        d.begin_install(base,prior)
    except BaseException:
        if len(moved)==3 and STATE.exists():
            require(not (STATE/'lease.json').exists() and not loaded(DAILY) and not processes(d.AGENT)
                    and not processes(d.EXECUTABLE),'new session started, return from the menu first')
            if d.receipt():
                s=d.inventory()
                require(VUID not in (s['dOut'],s['sOut']),'hand back the virtual device before recovery')
                admin.authorize(prior,'replace',d.package)
            require(sha(prior/'manifest.json')==(HELP/'receipt').read_text() and loaded(BROKER,'system'),
                    'previous registration not restored')
            d.publish(STATE,folder/'failed')
        for original,backup in reversed(moved):
            d.publish(backup,original)
        verify_app(APP,verify(prior))
        if len(moved)==3:
            # The user's eqMac level may differ from the previous installation day.
            saved=d.BASE
            try:
                d.BASE=folder/'before-switch.json'
                d.recover_after_restart()
                require(d.original_ok(),'original route not restored')
            finally:
                d.BASE=saved
        print('Previous app, login file and state restored. Output stays on the original route.')
        raise
    print('Verified new menu and B0. Previous private state retained at',folder)

def main(args):
    os.umask(0o077)
    require(len(args) in (1,2) and (len(args)==1 or args[1]=='--confirmed-switch'),
            'usage: upgrade.py PREVIOUS_CHECKOUT [--confirmed-switch]')
    require(os.getuid()!=0 and os.getuid()==os.stat('/dev/console').st_uid,'console owner only')
    d.package=current()
    d.manifest=d.checked_release(d.package)
    d.journal={}
    with (PRIVATE/'switch.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        prior=prior_package(Path(args[0]))
        base=inspect(prior)
        if len(args)==1:
            print('PASS upgrade preparation, previous signed package retained. No system changes.')
            return
        replace(prior,base)

if __name__=='__main__':
    try:
        main(sys.argv[1:])
    except (RuntimeError,OSError,ValueError,KeyError,sp.SubprocessError) as error:
        raise SystemExit('STOP '+str(error))
