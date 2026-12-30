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
            target(sample)['name']==d.manifest['targetName'] and
            sample['brokerLoaded'] and not sample['agentLoaded'],'display or services changed')
    device(sample,VUID)
    job=capture('/bin/launchctl','print',GUI,timeout=5)
    session=re.search(r'^\s*asid = (\d+)\s*$',job,re.M)
    require(session and capture(d.package/'Identity','--session').strip()==session[1],'inactive GUI')
    require(sha(prior/'manifest.json')==(HELP/'receipt').read_text(),'previous receipt changed')
    return sample

def replace(prior,base,progress=None):
    from removal import locked
    with locked(STATE):
        require(not os.path.lexists(STATE/'removal.json'),'卸载尚未完成，请先重试卸载')
        _replace(prior,base,progress=progress)

def _replace(prior,base,progress=None):
    environment(base)
    require(not processes(d.EXECUTABLE) and not processes(d.AGENT),'quit DellAudio first')
    if (STATE/'lease.json').exists():
        lease=json.loads(d.private_file(STATE/'lease.json'))
        # A previous release may still have suspended other processes.
        require(lease['build']==prior.name,'previous build mismatch')
        if any(k in lease for k in ('ownsLegacy','helper','reverting','eq')):
            require(all(lease.get(k) is False for k in ('ownsLegacy','helper','reverting'))
                    and not lease.get('eq'),'handoff not complete')
    d.baseline_record(base)
    preference=STATE/'takeover.json'
    automatic=json.loads(d.private_file(preference)) if os.path.lexists(preference) else True
    require(type(automatic) is bool,'invalid automatic takeover preference')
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
        d.begin_install(base,prior,automatic=automatic,progress=progress)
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
