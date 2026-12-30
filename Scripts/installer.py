"""Frozen macOS installer with native AppKit wizard. No compiler, checkout, network or system Python needed."""
import fcntl
import shlex
import zipfile
import daily as d
import upgrade
from enroll import *
import uninstall_ui
from uninstall_ui import (
    WizardSession,
    ask,
    check_uninstall_ready,
    device_name,
    execute_uninstall_with_wizard,
    find_icon,
    find_setup_ui,
    quit_dellaudio,
)


def restore_menu():
    # Only relaunch the exact, fully restored build, never an unverified path.
    record = json.loads(d.private_file(STATE / 'installation.json'))
    require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z', record['build']), 'unknown build')
    prior = BUILD / 'local' / record['build']
    require(sha(prior / 'manifest.json') == record['receipt'] == (HELP / 'receipt').read_text(), 'receipt mismatch')
    verify_app(APP, verify(prior))
    if not processes(d.EXECUTABLE) and not processes(d.AGENT):
        if not loaded(DAILY) and LOGIN.exists() and plistlib.loads(d.private_file(LOGIN)) == d.login_item():
            run('/bin/launchctl', 'bootstrap', GUI, LOGIN, timeout=12)
        else:
            run('/usr/bin/open', APP)


def _installed_version():
    plist = APP / 'Contents/Info.plist'
    if not plist.is_file():
        return None
    try:
        return plistlib.loads(plist.read_bytes()).get('DellAudioVersion')
    except Exception:
        return None


def _preflight_install_or_upgrade(templates, version, have, updating, checkout_override):
    """Build real-time check rows for fresh installation or upgrade."""
    checks = []
    can_proceed = True
    hints = []
    installed_ver = _installed_version() if have else None

    # 1. Version check (upgrade only)
    if have and installed_ver:
        from version import version_key
        newer = version_key(version) > version_key(installed_ver)
        same_dev = not updating and '+' in installed_ver and version_key(version) == version_key(installed_ver)
        if newer or same_dev:
            checks.append(dict(
                id='version', title='版本兼容校验通过',
                detail=f'将从 {installed_ver} 升级至 {version}。',
                state='ok', actionId=None, actionTitle=None,
            ))
        else:
            can_proceed = False
            hints.append('当前已安装相同或更高版本')
            checks.append(dict(
                id='version', title='当前版本已是最新或更高',
                detail=f'本机版本 {installed_ver}，安装包版本 {version}，不会重复安装或降级。',
                state='error', actionId=None, actionTitle=None,
            ))

    # 2. Hardware & audio output check via read-only Inspect
    snap = None
    try:
        snap = snapshot(templates)
    except Exception as err:
        can_proceed = False
        hints.append('音频设备检测失败')
        checks.append(dict(
            id='display', title='无法读取系统音频设备',
            detail=str(err),
            state='error', actionId=None, actionTitle=None,
        ))

    if snap is not None:
        # Display check
        try:
            disp = target(snap)
            if have:
                record = json.loads(d.private_file(STATE / 'installation.json'))
                if record['user'] == os.getuid() and record['targetUID'] == disp['uid']:
                    checks.append(dict(
                        id='display', title='原绑定戴尔显示器已连接',
                        detail=f"已识别 {disp['name']} · 48 kHz · DisplayPort",
                        state='ok', actionId=None, actionTitle=None,
                    ))
                else:
                    can_proceed = False
                    hints.append('请连接原来绑定的戴尔显示器')
                    checks.append(dict(
                        id='display', title='显示器与原安装绑定不一致',
                        detail='升级需要连接最初绑定的戴尔显示器，或先卸载后重新安装。',
                        state='error', actionId=None, actionTitle=None,
                    ))
            else:
                checks.append(dict(
                    id='display', title='戴尔显示器已就绪',
                    detail=f"已识别 {disp['name']} · 48 kHz · DisplayPort",
                    state='ok', actionId=None, actionTitle=None,
                ))
        except Exception:
            can_proceed = False
            hints.append('请连接受支持的戴尔显示器')
            checks.append(dict(
                id='display', title='未检测到受支持的戴尔显示器',
                detail='请通过 DisplayPort 连接一台 DELL U2723QE 或 U2725QE（48 kHz 双声道）。',
                state='warn', actionId=None, actionTitle=None,
            ))

        # Audio output check
        using_media = snap.get('dOut') == VUID
        using_alert = snap.get('sOut') == VUID
        if using_media or using_alert:
            can_proceed = False
            which = '媒体与系统提示音' if (using_media and using_alert) else ('媒体输出' if using_media else '系统提示音')
            hints.append(f'请将{which}切离 DellAudio')
            checks.append(dict(
                id='output', title=f'{which}仍在使用 DellAudio',
                detail='操作会重载 Core Audio，请先切到耳机或扬声器，切走后将自动变为就绪。',
                state='warn', actionId='open_sound_settings', actionTitle='打开声音设置…',
            ))
        else:
            media_name = device_name(snap, snap.get('dOut'))
            alert_name = device_name(snap, snap.get('sOut'))
            detail = f'当前媒体：{media_name}' + ('' if alert_name == media_name else f' · 提示音：{alert_name}')
            checks.append(dict(
                id='output', title='系统音频输出已就绪',
                detail=detail,
                state='ok', actionId=None, actionTitle=None,
            ))

    # 3. Running app, login item, and prior backup check (upgrade only)
    if have:
        running = bool(processes(d.EXECUTABLE) or processes(d.AGENT))
        if running:
            checks.append(dict(
                id='running', title='DellAudio 正在运行',
                detail='点击「开始升级」时将自动安全退出，也可先手动退出。',
                state='ok', actionId='quit_app', actionTitle='立即退出',
            ))
        else:
            checks.append(dict(
                id='running', title='DellAudio 已退出',
                detail='无运行中的旧版菜单或渲染进程。',
                state='ok', actionId=None, actionTitle=None,
            ))

        login_ok = False
        try:
            login_ok = LOGIN.is_file() and plistlib.loads(d.private_file(LOGIN)) == d.login_item()
        except Exception:
            login_ok = False
        if login_ok:
            checks.append(dict(
                id='login', title='登录项已开启',
                detail='满足升级备份与安全回滚校验条件。',
                state='ok', actionId=None, actionTitle=None,
            ))
        else:
            can_proceed = False
            hints.append('请先开启登录时启动')
            checks.append(dict(
                id='login', title='登录项未开启或已变更',
                detail='请在 DellAudio 菜单栏中开启「登录时启动」后再升级。',
                state='warn', actionId=None, actionTitle=None,
            ))

        try:
            record = json.loads(d.private_file(STATE / 'installation.json'))
            if not (BUILD / 'local' / record['build']).exists():
                selected_ok = bool(checkout_override and (Path(checkout_override) / 'build/local' / record['build'] / 'manifest.json').is_file())
                if selected_ok:
                    checks.append(dict(
                        id='prior', title='已选择原源码安装目录',
                        detail=str(checkout_override),
                        state='ok', actionId='choose_checkout', actionTitle='重新选择…',
                    ))
                else:
                    can_proceed = False
                    hints.append('请选择原源码仓库目录')
                    checks.append(dict(
                        id='prior', title='需要原源码安装目录用于升级校验',
                        detail='当前安装来自源码构建，请选择包含 build/local 的原 DellAudio 仓库目录。',
                        state='warn', actionId='choose_checkout', actionTitle='选择目录…',
                    ))
        except Exception:
            pass

    hint_text = '；'.join(hints) + '，检测通过后按钮将自动可用。' if hints else None
    badge = f'{installed_ver} → {version}' if (have and installed_ver) else f'v{version}'
    return checks, can_proceed, hint_text, badge


def _install_steps(have, active_id, active_detail=None):
    verb = '升级' if have else '安装'
    order = [
        ('prepare', '校验环境与绑定戴尔显示器'),
        ('enroll', '签发本地凭据并签名核心组件'),
        ('admin', f'管理员授权{verb}虚拟声卡驱动与服务'),
        ('observe', '重载 Core Audio 并校验驱动安全握手'),
        ('launch', '安装菜单栏程序并核验启动就绪'),
    ]
    ids = [x[0] for x in order]
    cur = ids.index(active_id) if active_id in ids else len(ids)
    steps = []
    for idx, (sid, title) in enumerate(order):
        if idx < cur:
            st, det = 'done', None
        elif idx == cur:
            st, det = 'active', active_detail
        else:
            st, det = 'pending', None
        steps.append(dict(id=sid, title=title, detail=det, state=st))
    progress_map = {'prepare': 0.12, 'enroll': 0.28, 'admin': 0.48, 'observe': 0.72, 'launch': 0.90, 'done': 1.0}
    step_num = min(len(order), cur + 1)
    return steps, progress_map.get(active_id, 0.5), step_num


def _execute_install_or_upgrade(wizard, templates, version, have, updating, checkout_override):
    verb = '升级' if have else '安装'
    installed_ver = _installed_version() if have else None
    subtitle = f'{installed_ver} → {version}' if (have and installed_ver) else f'DellAudio {version}'

    def push_progress(step_id, status_text, step_detail=None):
        steps, prog, step_num = _install_steps(have, step_id, active_detail=step_detail or status_text)
        wizard.send(dict(
            screen='progress',
            windowTitle='DellAudio 安装器',
            title=f'正在{verb} DellAudio',
            subtitle=subtitle,
            badge=f'第 {step_num} / 5 步',
            badgeTone='accent',
            steps=steps,
            progress=prog,
            statusText=status_text,
        ))

    push_progress('prepare', '正在停止旧进程并校验本机环境…')
    try:
        if processes(d.EXECUTABLE) or processes(d.AGENT):
            require(quit_dellaudio(wizard.ui_path, 10), '无法自动退出 DellAudio，请先在菜单栏退出后重试')
        require(d.until(lambda: not processes(d.EXECUTABLE) and not processes(d.AGENT), 4), '请先退出 DellAudio')

        base = snapshot(templates)
        t = environment(base)
        checkout = Path(checkout_override) if checkout_override else ROOT
        if have:
            record = json.loads(d.private_file(STATE / 'installation.json'))
            require(record['user'] == os.getuid() and record['targetUID'] == t['uid'], '请连接原来绑定的戴尔显示器')
            require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z', record['build']), 'unknown build')
            if installed_ver:
                from version import version_key
                newer = version_key(version) > version_key(installed_ver)
                same_dev = not updating and '+' in installed_ver and version_key(version) == version_key(installed_ver)
                require(newer or same_dev, '当前版本相同或更高，不会重复安装或降级')
            if not (BUILD / 'local' / record['build']).exists():
                require(checkout_override is not None, '请先选择上次源码安装的 DellAudio 仓库（包含 build/local）')

        push_progress('enroll', f"正在为 {t['name']} 生成独立凭据并完成本地签名…")
        atomic(PRIVATE / 'initial.json', base)
        d.package = BUILD / 'local' / now()
        d.manifest = enroll(templates, d.package, t, {}, False)
        require(d.manifest['version'] == version, 'version mismatch')
        d.journal = {}

        def on_progress(stage, detail):
            mapping = {
                'admin': ('admin', detail or '请在弹出的 macOS 管理员授权窗口中确认…'),
                'observe': ('observe', detail or '正在重载 Core Audio 并验证虚拟声卡握手…'),
                'launch': ('launch', detail or '正在安装菜单栏程序并核验启动就绪…'),
                'recover': ('admin', detail or '操作中断，正在自动回滚至原状态…'),
            }
            if stage in mapping:
                sid, msg = mapping[stage]
                push_progress(sid, msg, step_detail=detail)

        if have:
            prior = upgrade.prior_package(checkout)
            upgrade.replace(prior, upgrade.inspect(prior), progress=on_progress)
        else:
            d.install(progress=on_progress)

    except Exception as error:
        reason = str(error) if isinstance(error, (RuntimeError, OSError)) else '操作取消或组件校验失败'
        fix = 'xattr -dr com.apple.quarantine ' + shlex.quote(str(APP))
        wizard.send(dict(
            screen='result',
            windowTitle='DellAudio 安装器',
            title=f'{verb}未完成',
            tone='error',
            message=reason,
            details=[
                '原有安装记录、旧包与历史目录均已保留。',
                '请核对显示器连接、音频输出与系统授权后点击「重试」。',
            ],
            fixCommand=fix,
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
                return 'closed'
            if kind == 'result_action':
                return 'retry' if ev.get('id') == 'retry' else 'closed'

    wizard.send(dict(
        screen='result',
        windowTitle='DellAudio 安装器',
        title=f'{verb}成功',
        tone='success',
        message=f"DellAudio {version} 已就绪，当前系统音频输出未改变。",
        details=[
            f"在「系统设置 → 声音 → 输出」中选择 {t['name']} (DellAudio) 即可开始转发。",
            '首次启用音量不超过 5%，保留的静音设置仍会生效。',
            '开启「自动接管戴尔显示器」时，后续新选中原戴尔也会自动切换到虚拟声卡。',
        ],
        actions=[
            dict(id='open_sound_settings', title='打开声音设置…', style='secondary'),
            dict(id='close', title='完成', style='primary'),
        ],
    ))
    while True:
        ev = wizard.next_event(timeout=5.0)
        if ev is None:
            continue
        if ev.get('event') in ('eof', 'close', 'cancel', 'result_action'):
            return 'done'


def apply(templates, version, updating):
    have = STATE.exists()
    require(not updating or have, '原安装记录不存在')
    ui = find_setup_ui(templates)
    if ui is None:
        return _apply_fallback(templates, version, updating)

    icon = find_icon(templates)
    mode = 'upgrade' if have else 'install'
    keep_settings = False
    checkout_override = None
    legacy_root = None

    with WizardSession(ui, icon) as wizard:
        while True:
            have = STATE.exists()
            if updating and not have:
                raise RuntimeError('原安装记录不存在')
            if not have:
                mode = 'install'
            elif updating:
                mode = 'upgrade'

            modes = ([dict(id='upgrade', title='升级现有安装'), dict(id='uninstall', title='卸载 DellAudio')]
                     if (have and not updating) else None)

            if mode == 'uninstall':
                checks, can_proceed, _, hint = check_uninstall_ready(templates, legacy_root)
                current_screen = dict(
                    screen='ready',
                    windowTitle='DellAudio 安装器',
                    title='卸载 DellAudio',
                    subtitle='移除虚拟声卡驱动、系统服务、登录项及菜单栏程序。',
                    badge='已安装 ' + (_installed_version() or ''),
                    badgeTone='neutral',
                    modes=modes,
                    selectedMode='uninstall',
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
            else:
                checks, can_proceed, hint, badge = _preflight_install_or_upgrade(
                    templates, version, have, updating, checkout_override
                )
                verb = '升级' if have else '安装'
                current_screen = dict(
                    screen='ready',
                    windowTitle='DellAudio 安装器',
                    title=f'{verb} DellAudio',
                    subtitle=('将替换驱动、服务与菜单栏程序，并保留自动接管偏好。' if have
                              else '安装虚拟声卡驱动、后台服务与菜单栏音量控制程序。'),
                    badge=badge,
                    badgeTone='accent',
                    modes=modes,
                    selectedMode=mode if modes else None,
                    checks=checks,
                    notice=f'{verb}将请求一次管理员授权并可能重启 Core Audio，短暂中断全机音频。完成后保持当前输出不变，首次音量不超过 5%。',
                    primaryTitle=f'开始{verb}',
                    primaryEnabled=can_proceed,
                    primaryDestructive=False,
                    primaryHint=hint,
                    showRefresh=True,
                )
            wizard.send(current_screen)

            ev = wizard.next_event(timeout=1.5)
            if ev is None:
                continue
            kind = ev.get('event')
            if kind in ('eof', 'close', 'cancel'):
                return False
            if kind == 'mode':
                next_mode = ev.get('mode')
                if next_mode in ('upgrade', 'uninstall') and have and not updating:
                    mode = next_mode
            elif kind == 'checkbox':
                keep_settings = bool(ev.get('checked'))
            elif kind == 'row_action':
                aid = ev.get('id')
                if aid == 'quit_app':
                    quit_dellaudio(wizard.ui_path)
                elif aid in ('choose_checkout', 'choose_legacy'):
                    prompt = ('请选择上次源码安装的 DellAudio 仓库（包含 build/local）'
                              if aid == 'choose_checkout'
                              else '旧版缺少独立清单，请选择原 DellAudio 源码目录（含 build/local）')
                    wizard.send({**current_screen, 'chooseFolderPrompt': prompt})
            elif kind == 'folder':
                selected = (ev.get('path') or '').strip()
                if selected:
                    if mode == 'uninstall':
                        legacy_root = selected
                    else:
                        checkout_override = selected
            elif kind == 'primary':
                if mode == 'uninstall':
                    keep_settings = bool(ev.get('checked', keep_settings))
                    outcome = execute_uninstall_with_wizard(
                        wizard, keep_settings, tools=templates, legacy_root=legacy_root, menu=False
                    )
                    if outcome == 'done':
                        return True
                    if outcome == 'closed':
                        return False
                else:
                    outcome = _execute_install_or_upgrade(
                        wizard, templates, version, have, updating, checkout_override
                    )
                    if outcome == 'done':
                        return True
                    if outcome == 'closed':
                        return False


def _apply_fallback(templates, version, updating):
    have = STATE.exists()
    require(not updating or have, '原安装记录不存在')
    action = '升级' if have else '安装'
    choices = ['取消', action]
    if have and not updating:
        choices.insert(1, '卸载')
    answer = ask(f'DellAudio {version}\n请先将媒体和提示音切到其他输出，退出 DellAudio。\n'
                 '安装或升级需保持原显示器在线、登录项开启。将请求管理员授权并可能重启 Core Audio，短暂中断音频。', choices)
    if answer not in choices[1:]:
        return False
    require(d.until(lambda: not processes(d.EXECUTABLE) and not processes(d.AGENT), 10), '请先退出 DellAudio')
    if answer == '卸载':
        choice = ask('将移除应用、登录项、驱动、服务、历史、私有安装包和更新缓存，并重启 Core Audio。'
                     '默认清除设置；如选择保留，仅保留自动接管、更新偏好及静音和不超过 5% 的音量。',
                     ['取消', '保留设置卸载', '彻底卸载'])
        return choice in ('保留设置卸载', '彻底卸载') and uninstall_ui.remove(choice == '保留设置卸载', templates)
    base = snapshot(templates)
    t = environment(base)
    checkout = ROOT
    if have:
        record = json.loads(d.private_file(STATE / 'installation.json'))
        require(record['user'] == os.getuid() and record['targetUID'] == t['uid'], '请连接原来绑定的戴尔显示器')
        require(re.fullmatch(r'[0-9]{8}T[0-9]{6}\.[0-9]{6}Z', record['build']), 'unknown build')
        installed = plistlib.loads((APP / 'Contents/Info.plist').read_bytes()).get('DellAudioVersion')
        if installed:
            from version import version_key
            newer = version_key(version) > version_key(installed)
            same_dev = not updating and '+' in installed and version_key(version) == version_key(installed)
            require(newer or same_dev, '当前版本相同或更高，不会重复安装或降级')
        if not (BUILD / 'local' / record['build']).exists():
            checkout = Path(capture('/usr/bin/osascript', '-e',
                'POSIX path of (choose folder with prompt "请选择上次源码安装的 DellAudio 仓库（包含 build/local）")').strip())
    atomic(PRIVATE / 'initial.json', base)
    d.package = BUILD / 'local' / now()
    d.manifest = enroll(templates, d.package, t, {}, False)
    require(d.manifest['version'] == version, 'version mismatch')
    d.journal = {}
    if have:
        prior = upgrade.prior_package(checkout)
        upgrade.replace(prior, upgrade.inspect(prior))
    else:
        d.install()
    ask(action + '成功。当前输出未改变。在声音设置中选择 ' + t['name'] + ' (DellAudio) 即可转发。初始音量不超过 5%，保留的静音设置仍生效。开启自动接管时，新选中原戴尔也会自动切换。', ['完成'])
    return True


def main():
    os.umask(0o077)
    os.environ['PATH'] = '/usr/bin:/bin:/usr/sbin:/sbin'
    require(getattr(sys, 'frozen', False) and os.getuid() != 0, '仅从 DellAudio Installer.app 以普通用户运行')
    if Path(sys.executable).name == 'Uninstall':
        uninstall_ui.main()
        return
    templates = Path(sys._MEIPASS) / 'templates'
    with zipfile.ZipFile(Path(sys._MEIPASS) / 'templates.zip') as archive:
        archive.extractall(templates)
    for name in [*TOOLS, 'SetupUI', 'DellAudio.app/Contents/MacOS/DellAudio']:
        (templates / name).chmod(0o700)
    info = plistlib.loads((templates / 'DellAudio.app/Contents/Info.plist').read_bytes())
    v = info['DellAudioVersion']
    args = sys.argv[1:]
    if args in (['-V'], ['--version']):
        print(v if args == ['-V'] else info['DellAudioBuildDetails'])
        return
    if args == ['--self-test']:
        # This branch only ever creates a non-installable fixture in the private extraction dir.
        for model in TARGETS:
            package = BUILD / 'fixtures' / now()
            m = enroll(templates, package, {'name': model, 'uid': 'fixture.display'}, {}, True)
            require(m['fixture'] and m['version'] == v and (model + ' (DellAudio)').encode() in (package / PLUGIN).read_bytes(), 'model')
            require(capture(package / APP.name / 'Contents/MacOS/DellAudio', '-V').strip() == v, 'menu version')
            import removal
            run('/usr/bin/codesign', '--verify', '--strict', '--deep', package / APP.name)
            removal.tree(package / APP.name, removal.APP_FILES)
            helper = package / APP.name / 'Contents/Helpers/Uninstall.app/Contents/MacOS/Uninstall'
            require(capture(helper, '--check-helper', env=dict(os.environ, PYINSTALLER_RESET_ENVIRONMENT='1')).strip()
                    == 'PASS DellAudio uninstall helper', 'standalone uninstall runtime')
            print('PASS packaged enrollment, signatures, independent uninstall runtime and version:', model, v)
        return
    require(args in ([], ['--update']), 'unknown installer mode')
    require(os.stat('/dev/console').st_uid == os.getuid(), '请在本机前台登录会话中安装')
    d.safe_dir(STATE.parent)
    for folder in (ROOT, BUILD, PRIVATE):
        session_dir(folder)
    with (PRIVATE / 'switch.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        have_install = STATE.exists() and bool(args)
        done = False
        try:
            done = apply(templates, v, bool(args))
        finally:
            if have_install and not done:
                try:
                    restore_menu()
                except Exception:
                    pass  # Never guess when a receipt no longer matches.


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        if sys.argv[1:] in ([], ['--update']):
            reason = str(error) if isinstance(error, (RuntimeError, OSError)) else '操作取消或组件校验失败'
            fix = 'xattr -dr com.apple.quarantine ' + shlex.quote(str(APP))
            if ask('操作未完成：' + reason + '\n请核对设备、授权和安装记录，保留旧包与历史目录。仅在确认来源且系统拦截启动时使用：\n' + fix,
                   ['关闭', '复制命令']) == '复制命令':
                run('/usr/bin/pbcopy', input=fix, text=True)
        raise SystemExit('STOP ' + str(error))
