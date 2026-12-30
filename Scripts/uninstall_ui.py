"""Native setup/uninstall wizard bridge and standalone uninstaller flow."""
import os
import queue
import shlex
import threading
import daily as d
import removal
from local_common import *


def ask(message, buttons):
    """Fallback dialog used only if SetupUI binary is unavailable."""
    result = sp.run(['/usr/bin/osascript', '-e', '''on run a
        activate
        return button returned of (display dialog (item 1 of a) with title "DellAudio" buttons (items 2 thru -1 of a) default button 1)
    end run''', message, *buttons], capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else ''


def find_setup_ui(templates=None):
    candidates = []
    if templates is not None:
        candidates.append(Path(templates) / 'SetupUI')
    if getattr(sys, 'frozen', False):
        candidates.append(Path(sys.executable).parents[1] / 'Helpers/SetupUI')
    else:
        here = Path(__file__).resolve().parent
        candidates.append(here.parent / 'Helpers/SetupUI')
        candidates.append(here.parent / 'build/ui-preview/SetupUI')
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path
    return None


def find_icon(templates=None):
    candidates = []
    if templates is not None:
        candidates.append(Path(templates) / 'DellAudio.app/Contents/Resources/DellAudio.icns')
    candidates.append(APP / 'Contents/Resources/DellAudio.icns')
    if getattr(sys, 'frozen', False):
        candidates.append(Path(sys.executable).parents[1] / 'Resources/DellAudio.icns')
    for path in candidates:
        if path.is_file():
            return path
    return None


class WizardSession:
    """Bi-directional NDJSON bridge to the native AppKit SetupUI helper."""

    def __init__(self, ui_path, icon_path=None):
        self.ui_path = Path(ui_path)
        self.icon_path = Path(icon_path) if icon_path else None
        self.proc = None
        self.events = queue.Queue()
        self._closed = False

    def __enter__(self):
        cmd = [str(self.ui_path)]
        if self.icon_path and self.icon_path.is_file():
            cmd += ['--icon', str(self.icon_path)]
        self.proc = sp.Popen(cmd, stdin=sp.PIPE, stdout=sp.PIPE, text=True, bufsize=1)
        t = threading.Thread(target=self._reader, daemon=True)
        t.start()
        return self

    def _reader(self):
        try:
            for line in self.proc.stdout:
                line = line.strip()
                if not line:
                    continue
                try:
                    self.events.put(json.loads(line))
                except ValueError:
                    continue
        finally:
            self.events.put({'event': 'eof'})

    def send(self, state):
        if self._closed or self.proc is None or self.proc.poll() is not None:
            return
        try:
            self.proc.stdin.write(json.dumps(state, ensure_ascii=False) + '\n')
            self.proc.stdin.flush()
        except BrokenPipeError:
            self._closed = True

    def next_event(self, timeout=1.5):
        try:
            return self.events.get(timeout=timeout)
        except queue.Empty:
            return None

    def close(self):
        if self._closed:
            return
        self._closed = True
        if self.proc is None:
            return
        try:
            if self.proc.stdin:
                self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=3)
        except sp.TimeoutExpired:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=2)
            except sp.TimeoutExpired:
                self.proc.kill()

    def __exit__(self, exc_type, exc, tb):
        self.close()


def quit_dellaudio(ui_path, timeout=8.0):
    """Request AppKit quit, then verify both processes actually stopped."""
    deadline = time.monotonic() + timeout
    for proc in processes(d.EXECUTABLE):
        try:
            result = sp.run([ui_path, '--quit-menu', str(proc['pid'])],
                            timeout=max(0, deadline - time.monotonic()), stdin=sp.DEVNULL)
            if result.returncode and any(p['pid'] == proc['pid'] for p in processes(d.EXECUTABLE)):
                return False
        except (OSError, sp.TimeoutExpired):
            return False
    return d.until(lambda: not processes(d.EXECUTABLE) and not processes(d.AGENT),
                   max(0, deadline - time.monotonic()))


def inspect_audio(tools=None):
    """Read-only probe of current audio outputs and attached Dell monitors."""
    candidates = []
    if tools is not None:
        candidates.append(Path(tools) / 'Inspect')
    candidates.append(APP / 'Contents/Helpers/Inspect')
    if os.path.lexists(STATE / 'installation.json'):
        try:
            r = removal.record(STATE)
            candidates.append(BUILD / 'local' / r['build'] / 'Inspect')
        except Exception:
            pass
    for binary in candidates:
        if binary.is_file() and os.access(binary, os.X_OK):
            try:
                return json.loads(capture(binary, timeout=6))
            except Exception:
                continue
    return None


def device_name(snap, uid):
    for item in snap.get('devices', ()):
        if item.get('uid') == uid:
            return item.get('name') or uid
    return uid or '未识别设备'


def check_uninstall_ready(tools=None, legacy_root=None):
    """Evaluate all preflight items for uninstallation without mutating anything."""
    checks = []
    can_proceed = True
    needs_legacy = False
    hints = []

    if os.getuid() == 0 or os.stat('/dev/console').st_uid != os.getuid():
        checks.append(dict(
            id='user', title='前台用户校验未通过',
            detail='请在本机前台登录的普通用户会话下运行卸载器。',
            state='error', actionId=None, actionTitle=None,
        ))
        return checks, False, False, '请切换回安装时的本机前台用户后重试。'

    record_ok = False
    rec = None
    try:
        rec = removal.record(STATE)
        record_ok = True
    except Exception as err:
        can_proceed = False
        hints.append('安装记录不可用')
        checks.append(dict(
            id='record', title='无法读取本机安装记录',
            detail=str(err),
            state='error', actionId=None, actionTitle=None,
        ))

    if record_ok:
        has_manifest = os.path.lexists(STATE / 'manifest.json')
        has_local_pkg = (BUILD / 'local' / rec['build'] / 'manifest.json').is_file()
        legacy_valid = bool(legacy_root and (Path(legacy_root) / 'build/local' / rec['build'] / 'manifest.json').is_file())
        if has_manifest or has_local_pkg or legacy_valid:
            src_desc = '已校验本机独立卸载清单，可完全离线安全移除。'
            if not has_manifest and legacy_valid:
                src_desc = '已定位原源码目录中的匹配清单：' + str(legacy_root)
            checks.append(dict(
                id='record', title='安装记录与卸载清单完整',
                detail=src_desc,
                state='ok', actionId=None, actionTitle=None,
            ))
        else:
            can_proceed = False
            needs_legacy = True
            hints.append('请选择原源码仓库目录')
            checks.append(dict(
                id='record', title='旧版缺少独立卸载清单',
                detail='请选择最初安装时使用的 DellAudio 源码目录（需包含 build/local）。',
                state='warn', actionId='choose_legacy', actionTitle='选择目录…',
            ))

    snap = inspect_audio(tools)
    if snap is None:
        checks.append(dict(
            id='output', title='音频输出待核验',
            detail='卸载开始时将自动核验当前媒体与系统提示音输出。',
            state='ok', actionId='open_sound_settings', actionTitle='声音设置…',
        ))
    else:
        using_media = snap.get('dOut') == VUID
        using_alert = snap.get('sOut') == VUID
        if using_media or using_alert:
            can_proceed = False
            which = '媒体与系统提示音' if (using_media and using_alert) else ('媒体输出' if using_media else '系统提示音')
            hints.append(f'请先将{which}切离 DellAudio')
            checks.append(dict(
                id='output', title=f'{which}仍在使用 DellAudio',
                detail='卸载会重启 Core Audio，请先切到耳机或扬声器，切走后将自动变为就绪。',
                state='warn', actionId='open_sound_settings', actionTitle='打开声音设置…',
            ))
        else:
            media_name = device_name(snap, snap.get('dOut'))
            alert_name = device_name(snap, snap.get('sOut'))
            detail = f'当前媒体：{media_name}' + ('' if alert_name == media_name else f' · 提示音：{alert_name}')
            checks.append(dict(
                id='output', title='音频输出已就绪',
                detail=detail,
                state='ok', actionId=None, actionTitle=None,
            ))

    running = bool(processes(d.EXECUTABLE) or processes(d.AGENT))
    if running:
        checks.append(dict(
            id='running', title='DellAudio 正在运行',
            detail='点击「退出并卸载」时将自动安全停止转发并退出，也可现在手动退出。',
            state='ok', actionId='quit_app', actionTitle='立即退出',
        ))
    else:
        checks.append(dict(
            id='running', title='DellAudio 已退出',
            detail='没有运行中的菜单栏程序或渲染进程。',
            state='ok', actionId=None, actionTitle=None,
        ))

    if removal.system_absent() and os.path.lexists(STATE / 'removal.json'):
        checks.append(dict(
            id='resume', title='检测到上次卸载断点',
            detail='系统驱动已移除，继续将完成剩余本地数据清理，无需再次管理员授权。',
            state='ok', actionId=None, actionTitle=None,
        ))

    hint_text = '；'.join(hints) + '，检测通过后按钮将自动可用。' if hints else None
    return checks, can_proceed, needs_legacy, hint_text


def _uninstall_steps(active_id, active_detail=None, failed_id=None, failed_detail=None):
    order = [
        ('quit', '停止 DellAudio 并核验安装清单'),
        ('admin', '移除虚拟声卡驱动与系统服务'),
        ('recover', '等待 Core Audio 与原有音频设备恢复'),
        ('cleanup', '清理登录项、菜单栏程序与本地数据'),
    ]
    ids = [x[0] for x in order]
    cur = ids.index(active_id) if active_id in ids else len(ids)
    steps = []
    for idx, (sid, title) in enumerate(order):
        if failed_id == sid:
            st, det = 'failed', failed_detail
        elif idx < cur:
            st, det = 'done', None
        elif idx == cur:
            st, det = 'active', active_detail
        else:
            st, det = 'pending', None
        steps.append(dict(id=sid, title=title, detail=det, state=st))
    progress_map = {'quit': 0.12, 'admin': 0.35, 'recover': 0.68, 'cleanup': 0.88, 'done': 1.0}
    return steps, progress_map.get(active_id, 0.5)


def execute_uninstall_with_wizard(wizard, keep, tools=None, legacy_root=None, menu=False):
    """Run uninstall while streaming progress updates to an open WizardSession."""
    def push_progress(step_id, status_text, step_detail=None):
        steps, prog = _uninstall_steps(step_id, active_detail=step_detail or status_text)
        idx = {'quit': 1, 'admin': 2, 'recover': 3, 'cleanup': 4}.get(step_id, 4)
        wizard.send(dict(
            screen='progress',
            windowTitle='卸载 DellAudio',
            title='正在卸载 DellAudio',
            subtitle='移除驱动、系统服务与本地文件，请稍候。',
            badge=f'第 {idx} / 4 步',
            badgeTone='accent',
            steps=steps,
            progress=prog,
            statusText=status_text,
        ))

    push_progress('quit', '正在停止 DellAudio 并准备核验…')
    try:
        require(os.getuid() != 0 and os.stat('/dev/console').st_uid == os.getuid(), '请使用安装时的前台用户')
        if processes(d.EXECUTABLE) or processes(d.AGENT):
            require(quit_dellaudio(wizard.ui_path, 10), '无法自动退出 DellAudio，请先手动退出后重试')
        require(d.until(lambda: not processes(d.EXECUTABLE) and not processes(d.AGENT), 4), '请先退出 DellAudio')

        legacy = None
        if not os.path.lexists(STATE / 'manifest.json'):
            r = removal.record(STATE)
            if not (BUILD / 'local' / r['build'] / 'manifest.json').is_file():
                require(legacy_root is not None, '旧版缺少独立清单，请返回选择原 DellAudio 源码目录')
                legacy = Path(legacy_root) / 'build/local' / r['build']

        def on_progress(stage, detail):
            mapping = {
                'verify': ('quit', detail or '正在核对安装清单与音频状态…'),
                'admin': ('admin', detail or '请在弹出的 macOS 管理员授权窗口中确认…'),
                'recover': ('recover', detail or '正在等待 Core Audio 与原有音频设备恢复…'),
                'cleanup': ('cleanup', detail or '正在清理登录项、应用与本地数据…'),
            }
            if stage in mapping:
                sid, msg = mapping[stage]
                push_progress(sid, msg, step_detail=detail)

        left = removal.uninstall(keep, tools, legacy, progress=on_progress)
    except Exception as error:
        reason = str(error) if isinstance(error, (RuntimeError, OSError)) else '授权已取消或组件校验失败'
        partial = removal.system_absent()
        headline = '系统组件已移除，本地清理待继续' if partial else '卸载未完成'
        details = ['所有未完成的安装记录均已保留，不会误删无关文件。']
        if partial:
            details.append('请核对系统声音设置后点击「重试」（必要时先重启 Mac），下次重试无需再次授权移除驱动。')
        else:
            details.append('系统驱动与原有音频配置未受破坏，核对输出与权限后可点击「重试」。')
        wizard.send(dict(
            screen='result',
            windowTitle='卸载 DellAudio',
            title=headline,
            tone='warning' if partial else 'error',
            message=reason,
            details=details,
            actions=[
                dict(id='open_sound_settings', title='打开声音设置…', style='secondary'),
                dict(id='close', title='关闭', style='secondary'),
                dict(id='retry', title='重试', style='primary'),
            ],
        ))
        while True:
            ev = wizard.next_event(timeout=5.0)
            if ev is None:
                continue
            kind = ev.get('event')
            if kind in ('eof', 'close', 'cancel'):
                if menu:
                    reopen()
                return 'closed'
            if kind == 'result_action':
                aid = ev.get('id')
                if aid == 'retry':
                    return 'retry'
                if menu:
                    reopen()
                return 'closed'

    details = [
        '已核对系统服务、虚拟设备与原有音频输出。',
        '已保留自动接管开关、更新偏好及不超过 5% 的安全音量。' if keep else '已清除个人设置、历史备份、私有安装包与更新缓存。',
    ]
    if left:
        details.append('以下未知或受保护路径未自动删除，请按需手动检查：')
        details.extend(left)
    wizard.send(dict(
        screen='result',
        windowTitle='卸载 DellAudio',
        title='已卸载 DellAudio',
        tone='warning' if left else 'success',
        message='DellAudio 驱动、后台服务及菜单栏应用已安全移除。',
        details=details,
        actions=[dict(id='close', title='完成', style='primary')],
    ))
    while True:
        ev = wizard.next_event(timeout=5.0)
        if ev is None:
            continue
        if ev.get('event') in ('eof', 'close', 'cancel', 'result_action'):
            return 'done'


def reopen():
    try:
        r = removal.record(STATE)
        if d.receipt_matches(HELP / 'receipt', r['receipt']) and loaded(BROKER, 'system'):
            verify_app(APP, removal.load_manifest(r))
            if not processes(d.EXECUTABLE):
                run('/usr/bin/open', APP)
    except Exception:
        pass  # Do not launch a modified app or a partially removed installation.


def remove(keep=False, tools=None, menu=False, confirm_first=False):
    ui = find_setup_ui(tools)
    if ui is None:
        return _remove_fallback(keep, tools, menu)

    icon = find_icon(tools)
    legacy_root = None
    keep_settings = bool(keep)
    skip_confirm = not confirm_first

    with WizardSession(ui, icon) as wizard:
        while True:
            checks, can_proceed, _, hint = check_uninstall_ready(tools, legacy_root)
            if skip_confirm and can_proceed:
                outcome = execute_uninstall_with_wizard(wizard, keep_settings, tools=tools, legacy_root=legacy_root, menu=menu)
                if outcome == 'done':
                    return True
                if outcome == 'closed':
                    return False
                skip_confirm = False
                continue

            current_screen = dict(
                screen='ready',
                windowTitle='卸载 DellAudio',
                title='卸载 DellAudio',
                subtitle='移除虚拟声卡驱动、系统服务、登录项及菜单栏程序。',
                badge='独立卸载器',
                badgeTone='neutral',
                checks=checks,
                notice='卸载将请求一次管理员授权并重启 Core Audio，短暂中断全机音频，请避开会议和录音。',
                checkboxTitle='保留个人设置',
                checkboxDetail='仅保留自动接管开关、更新偏好、静音状态及不超过 5% 的安全音量；其余历史、私有包与缓存仍会清除。',
                checkboxChecked=keep_settings,
                primaryTitle='退出并卸载',
                primaryEnabled=can_proceed,
                primaryDestructive=True,
                primaryHint=hint,
                showRefresh=True,
            )
            wizard.send(current_screen)

            ev = wizard.next_event(timeout=1.5)
            if ev is None:
                continue
            kind = ev.get('event')
            if kind in ('eof', 'close', 'cancel'):
                if menu and not processes(d.EXECUTABLE):
                    reopen()
                return False
            if kind == 'checkbox':
                keep_settings = bool(ev.get('checked'))
            elif kind == 'row_action':
                aid = ev.get('id')
                if aid == 'quit_app':
                    quit_dellaudio(wizard.ui_path)
                elif aid == 'choose_legacy':
                    wizard.send({
                        **current_screen,
                        'chooseFolderPrompt': '旧版缺少独立清单，请选择原 DellAudio 源码目录（含 build/local）',
                    })
            elif kind == 'folder':
                selected = (ev.get('path') or '').strip()
                if selected:
                    legacy_root = selected
            elif kind == 'primary':
                keep_settings = bool(ev.get('checked', keep_settings))
                outcome = execute_uninstall_with_wizard(wizard, keep_settings, tools=tools, legacy_root=legacy_root, menu=menu)
                if outcome == 'done':
                    return True
                if outcome == 'closed':
                    return False


def _remove_fallback(keep, tools=None, menu=False):
    while True:
        try:
            require(os.getuid() != 0 and os.stat('/dev/console').st_uid == os.getuid(), '请使用安装时的前台用户')
            require(d.until(lambda: not processes(d.EXECUTABLE) and not processes(d.AGENT), 12), '请先退出 DellAudio')
            legacy = None
            if not os.path.lexists(STATE / 'manifest.json'):
                r = removal.record(STATE)
                if not (BUILD / 'local' / r['build'] / 'manifest.json').is_file():
                    path = capture('/usr/bin/osascript', '-e',
                        'POSIX path of (choose folder with prompt "旧版缺少独立清单，请选择原 DellAudio 源码目录（含 build/local）")')
                    legacy = Path(path.strip()) / 'build/local' / r['build']
            left = removal.uninstall(keep, tools, legacy)
        except Exception as error:
            reason = str(error) if isinstance(error, (RuntimeError, OSError)) else '授权已取消或组件校验失败'
            state = '系统组件已移除，用户数据清理尚未完成。' if removal.system_absent() else '卸载未完成。'
            if ask(state + '\n' + reason + '\n请保留安装记录，核对声音输出和权限后重试。', ['关闭', '重试']) == '重试':
                continue
            if menu:
                reopen()
            return False
        text = '已卸载 DellAudio，已核对系统服务、虚拟设备和音频输出。'
        text += '\n已保留自动接管、更新偏好和安全音量（不超过 5%）。' if keep else '\n已清除个人设置。'
        if left:
            text += '\n以下路径未清除，请检查：\n' + '\n'.join(left)
        ask(text, ['完成'])
        return True


def main():
    os.umask(0o077)
    os.environ['PATH'] = '/usr/bin:/bin:/usr/sbin:/sbin'
    os.chdir('/')
    args = sys.argv[1:]
    if args == ['--check-helper']:
        print('PASS DellAudio uninstall helper')
        return
    if args == ['--wizard']:
        remove(keep=False, menu=True, confirm_first=True)
        return
    require(args in (['--confirmed-removal'], ['--confirmed-removal', '--keep-settings']), '请从菜单栏确认卸载')
    remove('--keep-settings' in args, menu=True, confirm_first=False)
