"""User-owned cleanup. Never expand a path supplied by an installation record."""
import fcntl
from contextlib import contextmanager, ExitStack
import daily as d
from local_common import *

STAMP=r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z'
STATE_FILES={'baseline.json','transaction.json','installation.json','manifest.json','menu-ready.json',
             'controller.lock','lease.json','state.json','takeover.json','initial-level.json',
             'actions.log','removal.json'}
TOOLS={'Inspect','Control','Identity','Untrusted','Measure'}
LICENSES={'Python-LICENSE.txt','PyInstaller-COPYING.txt','Apple-LICENSE.txt'}
SCRIPTS={'daily.py','admin.py','local_common.py','removal.py','uninstall_ui.py'}
HELPER='Contents/Helpers/Uninstall.app/Contents/'
APP_FILES={'Contents/Info.plist','Contents/MacOS/DellAudio','Contents/Resources/DellAudio.icns',
           'Contents/_CodeSignature/CodeResources','Contents/Helpers/Inspect',
           HELPER+'Info.plist',HELPER+'MacOS/Uninstall',HELPER+'Helpers/SetupUI',HELPER+'_CodeSignature/CodeResources',
           *(HELPER+'Resources/'+n for n in LICENSES|SCRIPTS)}
INSTALLER_FILES={'Contents/Info.plist','Contents/MacOS/Installer','Contents/_CodeSignature/CodeResources',
                 'Contents/Resources/DellAudio.icns',*('Contents/Resources/'+n for n in LICENSES)}
exists=os.path.lexists

@contextmanager
def locked(directory,*,controller=False):
    d.safe_dir(directory)
    with ExitStack() as stack:
        def acquire(path,flags):
            fd=os.open(path,flags|os.O_NOFOLLOW|os.O_NONBLOCK)
            stack.callback(os.close,fd)
            try: fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError: raise RuntimeError('另一项 DellAudio 操作正在进行，请稍后重试') from None
        acquire(directory,os.O_RDONLY|os.O_DIRECTORY)
        lock=directory/'controller.lock'
        if controller and exists(lock):
            d.private_file(lock)
            acquire(lock,os.O_RDWR)
        yield


def record(folder):
    r=json.loads(d.private_file(folder/'installation.json'))
    require(r['user']==os.getuid() and re.fullmatch(STAMP,r['build']) and
            re.fullmatch('[0-9a-f]{64}',r['receipt']),'安装记录不属于当前用户：'+str(folder))
    return r


def tree(folder,allowed):
    """Enumerate a bounded, fixed layout. Unknown directories are not traversed."""
    d.safe_dir(folder)
    paths=[]
    for p in folder.iterdir():
        tail={n.partition('/')[2] for n in allowed if n.startswith(p.name+'/')}
        if tail:
            paths+=tree(p,tail)
        else:
            st=p.lstat()
            require(p.name in allowed and stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid()
                    and st.st_nlink==1 and not st.st_mode&0o022,'无法确认文件归属：'+str(p))
            paths.append((p,st))
    paths.append((folder,folder.lstat()))
    return paths


def state_files(folder):
    d.safe_dir(folder)
    record(folder)
    return STATE_FILES|{p.name for p in folder.iterdir() if re.fullmatch(
        rf'(?:observe-{STAMP}\.log|(?:observe-before|observe-after|before-uninstall)-{STAMP}\.json)',p.name)}


def history(folder):
    d.safe_dir(folder)
    if exists(folder/'installation.json'):
        return tree(folder,state_files(folder))
    allowed={'before-switch.json',d.LOGIN.name,*('DellAudio.app/'+n for n in APP_FILES)}
    require(exists(folder/'before-switch.json'),'未知备份')
    before=json.loads(d.private_file(folder/'before-switch.json'))
    require(before['user']==os.getuid() and 'dOut' in before and 'sOut' in before,'未知备份')
    for name in ('DellAudio','failed'):
        if exists(folder/name):
            allowed.update(name+'/'+n for n in state_files(folder/name))
    paths=tree(folder,allowed)
    if exists(folder/d.LOGIN.name):
        require(plistlib.loads(d.private_file(folder/d.LOGIN.name))==d.login_item(),'备份登录项不匹配')
    if exists(folder/'DellAudio.app'):
        info=plistlib.loads((folder/'DellAudio.app/Contents/Info.plist').read_bytes())
        require(info['CFBundleIdentifier']==DAILY and info['DellAudioOwner']==os.getuid() and
                info['DellAudioLocalBuild']==record(folder/'DellAudio')['build'],'备份应用不匹配')
    return paths


def packages(folder):
    # Only the portable installer's private tree, never a source checkout's build/.
    allowed={'build/private/switch.lock','build/private/initial.json'}
    builds=[]
    for part in ('','build','build/private','build/local'):
        p=folder/part
        if exists(p): d.safe_dir(p)
    private=folder/'build/private'
    if exists(private):
        allowed.update('build/private/'+p.name for p in private.iterdir() if re.fullmatch('prior-'+STAMP,p.name))
    local=folder/'build/local'
    files=set(FILES)|TOOLS|{'manifest.json',*('DellAudio.app/'+n for n in APP_FILES)}
    if exists(local):
        for pkg in local.iterdir():
            require(re.fullmatch(STAMP,pkg.name),'未知私有包：'+str(pkg))
            builds.append(pkg)
            allowed.update('build/local/'+pkg.name+'/'+n for n in files)
        # Also accept an empty local/ left after a cancelled installation.
        if not builds: allowed.add('build/local/')
    paths=tree(folder,allowed)
    for pkg in builds:
        m=json.loads(d.private_file(pkg/'manifest.json'))
        require(m['build']==pkg.name and set(m['files'])==set(FILES)|TOOLS and
                not m.get('fixture') and set(m['appFiles'])<=APP_FILES,'私有包清单异常：'+str(pkg))
        require(all(sha(pkg/name)==digest for name,digest in m['files'].items()) and
                app_files(pkg/'DellAudio.app')==m['appFiles'],'私有包文件已改变：'+str(pkg))
    return paths


def cache(folder):
    d.safe_dir(folder)
    updates=folder/'Updates'
    allowed={'Updates/update.zip'}
    if exists(updates):
        d.safe_dir(updates)
        for p in updates.iterdir():
            if re.fullmatch(r'install-[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}',p.name):
                allowed.update('Updates/'+p.name+'/DellAudio Installer.app/'+n for n in INSTALLER_FILES)
    return tree(folder,allowed)


def erase(paths):
    # No recursive rm: a newly added file prevents rmdir rather than being swept up.
    for p,expected in paths:
        fd=os.open(p.parent,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
        try:
            st=os.stat(p.name,dir_fd=fd,follow_symlinks=False)
            require(os.path.samestat(st,expected),'清理期间路径已改变：'+str(p))
            if stat.S_ISDIR(st.st_mode): os.rmdir(p.name,dir_fd=fd)
            else: os.unlink(p.name,dir_fd=fd)
        finally:
            os.close(fd)


def optional_data():
    support=d.STATE.parent
    yield support/'DellAudio Packages',packages
    yield support.parent/'Caches'/DAILY,cache
    yield support.parent/'Saved Application State'/(DAILY+'.savedState'),lambda folder:tree(
        folder,{'windows.plist','data.data','restorecount.plist'})
    yield support.parent/'HTTPStorages'/DAILY,lambda folder:tree(
        folder,{'httpstorages.sqlite'+suffix for suffix in ('','-shm','-wal')})
    for p in support.iterdir():
        if re.fullmatch(r'DellAudio\.history-'+STAMP,p.name): yield p,history


def preferences(keep):
    path=d.STATE.parent.parent/'Preferences'/(DAILY+'.plist')
    if not exists(path): return
    d.safe_dir(path.parent)
    st=path.lstat()
    require(stat.S_ISREG(st.st_mode) and st.st_nlink==1 and st.st_uid==os.getuid(),'偏好文件异常：'+str(path))
    # Ask cfprefsd to update its cache; just unlinking the plist can resurrect it.
    command='/usr/bin/defaults'
    settings={}
    if keep:
        old=plistlib.loads(d.run(command,'export',DAILY,'-',stdout=sp.PIPE).stdout)
        for k,choices in {'update.route':('auto','proxy','fast','direct'),'update.channel':('stable','alpha')}.items():
            if old.get(k) in choices: settings[k]=old[k]
        for k in ('update.check','update.download'):
            if type(old.get(k)) is bool: settings[k]=old[k]
    if settings:
        d.run(command,'import',DAILY,'-',input=plistlib.dumps(settings))
        require(plistlib.loads(d.run(command,'export',DAILY,'-',stdout=sp.PIPE).stdout)==settings,'更新偏好回读失败')
    else:
        d.run(command,'delete',DAILY)
        require(d.until(lambda:not exists(path),3),'偏好文件未清除：'+str(path))


def settings_path():
    return d.STATE.with_name('DellAudio.settings.json')


def read_settings():
    p=settings_path()
    if not exists(p): return None
    data=json.loads(d.private_file(p))
    require(set(data)=={'app','automatic','scalar','muted'} and data['app']==DAILY and
            type(data['automatic']) is bool and type(data['muted']) is bool and
            type(data['scalar']) in (int,float) and 0<=data['scalar']<=0.05,'无法识别保留的设置：'+str(p))
    return data


def safe_settings():
    data=dict(app=DAILY,automatic=True,scalar=0.05,muted=False)
    takeover=d.STATE/'takeover.json'
    if exists(takeover): data['automatic']=json.loads(d.private_file(takeover)) is True
    state=d.STATE/'state.json'
    if exists(state):
        saved=json.loads(d.private_file(state))
        level=saved.get('volumeScalar')
        require(type(level) in (float,int) and 0<=level<=1,'音量设置异常，请选择清除设置')
        data.update(scalar=min(0.05,level),muted=saved.get('muted') is not False or saved.get('pending') is not False)
    elif exists(d.STATE/'initial-level.json'):
        old=json.loads(d.private_file(d.STATE/'initial-level.json'))
        data.update(scalar=min(0.05,max(0,old['scalar'])),muted=old['muted'] is not False)
    return data


def load_manifest(r,legacy=None):
    path=d.STATE/'manifest.json'
    if not exists(path):
        # Old installations have no independent copy. Import only the receipted
        # manifest, never run code from a user-selected previous checkout.
        prior=(legacy or d.BUILD/'local'/r['build'])/'manifest.json'
        require(prior.is_file() and not prior.is_symlink(),'旧版缺少卸载清单，请提供原 build/local 目录')
        raw=prior.read_bytes()
        require(hashlib.sha256(raw).hexdigest()==r['receipt']==(d.HELP/'receipt').read_text(),'旧包回执不匹配')
        atomic(path,raw)
    raw=d.private_file(path)
    m=json.loads(raw)
    require(hashlib.sha256(raw).hexdigest()==r['receipt'] and m['build']==r['build'] and
            set(m['files'])==set(FILES)|TOOLS and set(m['appFiles'])<=APP_FILES,'卸载清单与安装记录不匹配')
    return m


def system_absent():
    return not any(exists(p) for p in (d.DRV,d.HELP,d.PLIST)) and not d.loaded(BROKER,'system')


def audio_ready(before):
    try:
        return not d.virtual_present() and d.original_ok(before)
    except (OSError,sp.SubprocessError,ValueError,KeyError):
        return False


def check_menu(m):
    if exists(d.APP):
        d.safe_dir(d.APP.parent)
        tree(d.APP,APP_FILES)
        d.verify_app(d.APP,m)
    if exists(d.LOGIN):
        d.safe_dir(d.LOGIN.parent)
        require(plistlib.loads(d.private_file(d.LOGIN))==d.login_item(),'登录项不匹配：'+str(d.LOGIN))
    if d.loaded(DAILY):
        job=d.capture('/bin/launchctl','print',GUI+'/'+DAILY)
        lines=[line.strip() for line in job.splitlines()]
        require('program = '+str(d.EXECUTABLE) in lines and 'path = '+str(d.LOGIN) in lines,'登录服务不匹配')
    require(not d.processes(d.EXECUTABLE) and not d.processes(d.AGENT) and not d.loaded(LA),'请先退出 DellAudio 并停止转发')


def uninstall(keep=False,tools=None,legacy=None,progress=None):
    def emit(step,detail=None):
        if progress: progress(step,detail)
    d.safe_dir(d.STATE.parent)
    with locked(d.STATE,controller=True):
        emit('verify','正在核对安装清单、系统回执与音频状态…')
        r=record(d.STATE)
        transaction=json.loads(d.private_file(d.JOURNAL))
        require(transaction['build']==r['build'] and transaction['step']=='menu-ready','安装或升级尚未完成')
        m=load_manifest(r,legacy)
        check_menu(m)
        if tools is None:
            tools=d.APP/'Contents/Helpers'
            if not exists(tools/'Inspect'): tools=d.BUILD/'local'/r['build']
            inspect=tools/'Inspect'
            require(inspect.is_file() and not inspect.is_symlink() and sha(inspect)==m['files']['Inspect'],
                    '无法验证音频检查工具，请从新版安装器重试')
        d.package=tools
        tree(d.STATE,state_files(d.STATE))
        if exists(d.STATE/'lease.json'):
            lease=json.loads(d.private_file(d.STATE/'lease.json'))
            require(lease['build']==r['build'] and not any(lease.get(k) for k in ('ownsLegacy','helper','reverting','eq')),
                    '旧版交还尚未完成')
        read_settings()
        settings=safe_settings() if keep else None
        before=d.inventory()
        check_outputs(before)
        pending=d.STATE/'removal.json'
        if not system_absent():
            receipt=d.HELP/'receipt'
            require(d.receipt_matches(receipt,r['receipt']),'系统回执不匹配，未移除任何组件')
            atomic(pending,dict(receipt=r['receipt']))
            emit('admin','请在弹出的 macOS 管理员授权窗口中确认移除驱动与系统服务…')
            try:
                d.admin.authorize(d.STATE,'retire')
            except BaseException:
                if d.receipt_matches(receipt,r['receipt']) and d.loaded(BROKER,'system'):
                    pending.unlink()
                raise
        else:
            require(exists(pending) and json.loads(d.private_file(pending))['receipt']==r['receipt'],
                    '找不到匹配的系统组件或卸载断点')
        # Never repeat elevation once removal committed. Keep the original app,
        # login item and records in place until the audio service has recovered.
        emit('recover','正在等待 Core Audio 与原有音频设备恢复…')
        require(system_absent(),'系统组件仍有残留，未清除用户记录')
        stage_prefix='.'+LABEL+'-'+r['receipt'][:20]+'.'
        for item in d.HELP.parent.iterdir():
            require(not item.name.startswith(stage_prefix),'系统暂存尚未清除，请检查：'+str(item))
        require(d.until(lambda: audio_ready(before),28),
                '系统组件已移除，但虚拟设备、原输出或音量未恢复。请核对声音设置，必要时重启后重试。')
        emit('cleanup','正在清理登录项、应用与本地数据…')
        check_menu(m)
        if d.loaded(DAILY): d.run('/bin/launchctl','bootout',GUI+'/'+DAILY,timeout=15)
        require(d.until(lambda:not d.loaded(DAILY) and not d.processes(d.EXECUTABLE),6),'菜单仍在运行')
        # Preserve the recovery path on I/O failures. Never sweep unrelated
        # content in old backups or a shared Caches parent.
        if settings: atomic(settings_path(),settings)
        elif exists(settings_path()): settings_path().unlink()
        preferences(keep)
        leftovers=[]
        for folder,collect in optional_data():
            if not exists(folder): continue
            try:
                paths=collect(folder)
            except (RuntimeError,ValueError,KeyError,TypeError,OSError,plistlib.InvalidFileException):
                leftovers.append(str(folder))
                continue
            erase(paths)
        check_menu(m)
        require(system_absent() and not d.loaded(DAILY) and not d.virtual_present(),'卸载核验未通过，请重试')
        # Commit the three user destinations together. A failed rename restores
        # everything already staged, including the independent uninstall entry.
        tree(d.STATE,state_files(d.STATE))
        stage=d.STATE.with_name('DellAudio.history-'+now())
        stage.mkdir(mode=0o700)
        moved=[]
        try:
            atomic(stage/'before-switch.json',dict(user=os.getuid(),dOut=before['dOut'],sOut=before['sOut']))
            for p in (d.LOGIN,d.APP,d.STATE):
                if exists(p):
                    dest=stage/p.name
                    d.publish(p,dest)
                    moved.append((p,dest))
        except BaseException:
            for p,dest in reversed(moved): d.publish(dest,p)
            (stage/'before-switch.json').unlink(missing_ok=True)
            stage.rmdir()
            raise
        try:
            erase(history(stage))
        except (RuntimeError,OSError,ValueError,KeyError,TypeError):
            leftovers.append(str(stage))
        for p in [d.APP,d.LOGIN,d.STATE,d.DRV,d.PLIST,d.HELP,*(path for path,_ in optional_data())]:
            if exists(p) and str(p) not in leftovers: leftovers.append(str(p))
        require(not d.loaded(DAILY) and not d.loaded(LA) and not d.loaded(BROKER,'system') and
                not d.processes(d.EXECUTABLE) and not d.processes(d.AGENT),'仍有 DellAudio 服务或进程')
        return leftovers
