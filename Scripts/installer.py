"""Frozen macOS installer. No compiler, checkout, network or system Python needed."""
import fcntl
import shlex
import zipfile
import daily as d
import upgrade
from enroll import *
import uninstall_ui
from uninstall_ui import ask


def restore_menu():
    # Only relaunch the exact, fully restored build, never an unverified path.
    record=json.loads(d.private_file(STATE/'installation.json'))
    require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z',record['build']),'unknown build')
    prior=BUILD/'local'/record['build']
    require(sha(prior/'manifest.json')==record['receipt']==(HELP/'receipt').read_text(),'receipt mismatch')
    verify_app(APP,verify(prior))
    if not processes(d.EXECUTABLE) and not processes(d.AGENT):
        if not loaded(DAILY) and LOGIN.exists() and plistlib.loads(d.private_file(LOGIN))==d.login_item():
            run('/bin/launchctl','bootstrap',GUI,LOGIN,timeout=12)
        else:
            run('/usr/bin/open',APP)


def apply(templates,version,updating):
    have=STATE.exists()
    require(not updating or have,'原安装记录不存在')
    action='升级' if have else '安装'
    choices=['取消',action]
    if have and not updating:
        choices.insert(1,'卸载')
    answer=ask(f'DellAudio {version}\n请先将媒体和提示音切到其他输出，退出 DellAudio。\n'
               '安装或升级需保持原显示器在线、登录项开启。将请求管理员授权并可能重启 Core Audio，短暂中断音频。',choices)
    if answer not in choices[1:]:
        return False
    require(d.until(lambda:not processes(d.EXECUTABLE) and not processes(d.AGENT),10),'请先退出 DellAudio')
    if answer=='卸载':
        choice=ask('将移除应用、登录项、驱动、服务、历史、私有安装包和更新缓存，并重启 Core Audio。'
                   '默认清除设置；如选择保留，仅保留自动接管、更新偏好及静音和不超过 5% 的音量。',
                   ['取消','保留设置卸载','彻底卸载'])
        return choice in ('保留设置卸载','彻底卸载') and uninstall_ui.remove(choice=='保留设置卸载',templates)
    base=snapshot(templates)
    t=environment(base)
    checkout=ROOT
    if have:
        record=json.loads(d.private_file(STATE/'installation.json'))
        require(record['user']==os.getuid() and record['targetUID']==t['uid'],'请连接原来绑定的戴尔显示器')
        require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z',record['build']),'unknown build')
        installed=plistlib.loads((APP/'Contents/Info.plist').read_bytes()).get('DellAudioVersion')
        if installed:
            from version import version_key
            newer=version_key(version)>version_key(installed)
            same_dev=not updating and '+' in installed and version_key(version)==version_key(installed)
            require(newer or same_dev,'当前版本相同或更高，不会重复安装或降级')
        if not (BUILD/'local'/record['build']).exists():
            checkout=Path(capture('/usr/bin/osascript','-e',
                'POSIX path of (choose folder with prompt "请选择上次源码安装的 DellAudio 仓库（包含 build/local）")').strip())
    atomic(PRIVATE/'initial.json',base)
    d.package=BUILD/'local'/now()
    d.manifest=enroll(templates,d.package,t,{},False)
    require(d.manifest['version']==version,'version mismatch')
    d.journal={}
    if have:
        prior=upgrade.prior_package(checkout)
        upgrade.replace(prior,upgrade.inspect(prior))
    else:
        d.install()
    ask(action+'成功。当前输出未改变。在声音设置中选择 '+t['name']+' (DellAudio) 即可转发。初始音量不超过 5%，保留的静音设置仍生效。开启自动接管时，新选中原戴尔也会自动切换。',['完成'])
    return True


def main():
    os.umask(0o077)
    os.environ['PATH']='/usr/bin:/bin:/usr/sbin:/sbin'
    require(getattr(sys,'frozen',False) and os.getuid()!=0,'仅从 DellAudio Installer.app 以普通用户运行')
    if Path(sys.executable).name=='Uninstall':
        uninstall_ui.main()
        return
    templates=Path(sys._MEIPASS)/'templates'
    with zipfile.ZipFile(Path(sys._MEIPASS)/'templates.zip') as archive:
        archive.extractall(templates)
    for name in [*TOOLS,'DellAudio.app/Contents/MacOS/DellAudio']:
        (templates/name).chmod(0o700)
    info=plistlib.loads((templates/'DellAudio.app/Contents/Info.plist').read_bytes())
    v=info['DellAudioVersion']
    args=sys.argv[1:]
    if args in (['-V'],['--version']):
        print(v if args==['-V'] else info['DellAudioBuildDetails'])
        return
    if args==['--self-test']:
        # This branch only ever creates a non-installable fixture in the private extraction dir.
        for model in TARGETS:
            package=BUILD/'fixtures'/now()
            m=enroll(templates,package,{'name':model,'uid':'fixture.display'},{},True)
            require(m['fixture'] and m['version']==v and (model+' (DellAudio)').encode() in (package/PLUGIN).read_bytes(),'model')
            require(capture(package/APP.name/'Contents/MacOS/DellAudio','-V').strip()==v,'menu version')
            import removal
            run('/usr/bin/codesign','--verify','--strict','--deep',package/APP.name)
            removal.tree(package/APP.name,removal.APP_FILES)
            helper=package/APP.name/'Contents/Helpers/Uninstall.app/Contents/MacOS/Uninstall'
            require(capture(helper,'--check-helper',env=dict(os.environ,PYINSTALLER_RESET_ENVIRONMENT='1')).strip()
                    =='PASS DellAudio uninstall helper','standalone uninstall runtime')
            print('PASS packaged enrollment, signatures, independent uninstall runtime and version:',model,v)
        return
    require(args in ([],['--update']),'unknown installer mode')
    require(os.stat('/dev/console').st_uid==os.getuid(),'请在本机前台登录会话中安装')
    d.safe_dir(STATE.parent)
    for folder in (ROOT,BUILD,PRIVATE):
        session_dir(folder)
    with (PRIVATE/'switch.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        have_install=STATE.exists() and bool(args)
        done=False
        try:
            done=apply(templates,v,bool(args))
        finally:
            if have_install and not done:
                try: restore_menu()
                except Exception: pass  # Never guess when a receipt no longer matches.

if __name__=='__main__':
    try:
        main()
    except Exception as error:
        if sys.argv[1:] in ([],['--update']):
            reason=str(error) if isinstance(error,(RuntimeError,OSError)) else '操作取消或组件校验失败'
            fix='xattr -dr com.apple.quarantine '+shlex.quote(str(APP))
            if ask('操作未完成：'+reason+'\n请核对设备、授权和安装记录，保留旧包与历史目录。仅在确认来源且系统拦截启动时使用：\n'+fix,
                   ['关闭','复制命令'])=='复制命令':
                run('/usr/bin/pbcopy',input=fix,text=True)
        raise SystemExit('STOP '+str(error))
