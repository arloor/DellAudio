"""Shared dialogs for the standalone menu helper and the portable installer."""
import daily as d
import removal
from local_common import *


def ask(message,buttons):
    result=sp.run(['/usr/bin/osascript','-e','''on run a
        activate
        return button returned of (display dialog (item 1 of a) with title "DellAudio" buttons (items 2 thru -1 of a) default button 1)
    end run''',message,*buttons],capture_output=True,text=True)
    return result.stdout.strip() if result.returncode==0 else ''


def reopen():
    try:
        r=removal.record(STATE)
        if d.receipt_matches(HELP/'receipt',r['receipt']) and loaded(BROKER,'system'):
            verify_app(APP,removal.load_manifest(r))
            if not processes(d.EXECUTABLE): run('/usr/bin/open',APP)
    except Exception:
        pass  # Do not launch a modified app or a partially removed installation.


def remove(keep,tools=None,menu=False):
    while True:
        try:
            require(os.getuid()!=0 and os.stat('/dev/console').st_uid==os.getuid(),'请使用安装时的前台用户')
            require(d.until(lambda:not processes(d.EXECUTABLE) and not processes(d.AGENT),12),'请先退出 DellAudio')
            legacy=None
            if not os.path.lexists(STATE/'manifest.json'):
                r=removal.record(STATE)
                if not (BUILD/'local'/r['build']/'manifest.json').is_file():
                    path=capture('/usr/bin/osascript','-e',
                        'POSIX path of (choose folder with prompt "旧版缺少独立清单，请选择原 DellAudio 源码目录（含 build/local）")')
                    legacy=Path(path.strip())/'build/local'/r['build']
            left=removal.uninstall(keep,tools,legacy)
        except Exception as error:
            reason=str(error) if isinstance(error,(RuntimeError,OSError)) else '授权已取消或组件校验失败'
            state='系统组件已移除，用户数据清理尚未完成。' if removal.system_absent() else '卸载未完成。'
            if ask(state+'\n'+reason+'\n请保留安装记录，核对声音输出和权限后重试。',['关闭','重试'])=='重试':
                continue
            if menu: reopen()
            return False
        text='已卸载 DellAudio，已核对系统服务、虚拟设备和音频输出。'
        text+='\n已保留自动接管、更新偏好和安全音量（不超过 5%）。' if keep else '\n已清除个人设置。'
        if left: text+='\n以下路径未清除，请检查：\n'+'\n'.join(left)
        ask(text,['完成'])
        return True


def main():
    os.umask(0o077)
    os.environ['PATH']='/usr/bin:/bin:/usr/sbin:/sbin'
    os.chdir('/')
    args=sys.argv[1:]
    if args==['--check-helper']:
        print('PASS DellAudio uninstall helper')
        return
    require(args in (['--confirmed-removal'],['--confirmed-removal','--keep-settings']),'请从菜单栏确认卸载')
    remove('--keep-settings' in args,menu=True)
