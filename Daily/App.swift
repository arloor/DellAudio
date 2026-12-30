import AppKit
import Darwin

private func installedController() throws -> Controller {
    try ensure(getuid() == Build.owner && geteuid() == Build.owner && Build.owner != 0 &&
               Bundle.main.bundleURL.path == Locations.app.path &&
               Bundle.main.executableURL?.path == Locations.executable.path &&
               Locations.executable.resolvingSymlinksInPath().path == Locations.executable.path,
               "请从当前用户的应用程序目录打开 DellAudio")
    let lock = try SessionLock(directory: Locations.root)
    let file = Locations.root.appendingPathComponent("installation.json")
    let base = try JSONDecoder().decode(Baseline.self, from: privateRead(file))
    try ensure(base.matches(target: Build.targetUID, owner: Build.owner, release: Build.id),
               "安装记录与设备或版本不匹配")
    let receipt = Locations.agent.deletingLastPathComponent().appendingPathComponent("receipt")
    var st = stat()
    try ensure(lstat(receipt.path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG &&
               st.st_uid == 0 && st.st_nlink == 1 && st.st_size == 64 && st.st_mode & 0o022 == 0 &&
               (try String(contentsOf: receipt, encoding: .ascii)) == base.receipt,
               "系统组件与此版本不匹配，未改变任何音频设置")
    MacUpdate.clearIfNeeded()
    let ledger = try Ledger(directory: Locations.root, build: Build.id)
    let login = LoginItem(directory: Locations.agents, executable: Locations.executable)
    if CommandLine.arguments.dropFirst().first == "--login" {
        try ensure(try login.enabled(), "登录项已关闭或被修改")
    }
    let ack = ["build": Build.id, "pid": String(getpid()), "receipt": base.receipt]
    try writePrivate(JSONEncoder().encode(ack), to: Locations.root.appendingPathComponent("menu-ready.json"))
    let queue = DispatchQueue(label: "com.arloor.dellaudio.control", qos: .userInitiated)
    return Controller(queue: queue, lock: lock,
                      plane: ControlPlane(base, Hardware(owner: base.user, queue: queue)),
                      renderer: Renderer(queue: queue),
                      ledger: ledger, loginItem: login)
}

@MainActor private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: Controller?
    private let updates = Updates()
    private let panel = AudioPanel()
    private let popover = NSPopover()
    private var item: NSStatusItem?
    private var observers: [NSObjectProtocol] = []
    private var signalSource: DispatchSourceSignal?
    private var terminating = false
    private var showingAlert = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = icon
        icon.button?.target = self
        icon.button?.action = #selector(toggle)
        icon.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.contentViewController = panel
        popover.behavior = .transient
        popover.animates = true
        refresh(MenuState())
        panel.diagnostics = { [weak self] in self?.details() }
        panel.soundSettings = { [weak self] in
            self?.popover.performClose(nil)
            if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
               !NSWorkspace.shared.open(url) {
                self?.dialog("无法打开声音设置", "请在系统设置 → 声音中更改“播放声效的设备”。",
                             ok: "返回", input: nil)
            }
        }
        // Keep recovery accessible even if a previous removal already retired
        // the broker and installedController() cannot start a session.
        panel.uninstall = { [weak self] in self?.uninstall() }
        panel.updateButton.isEnabled = false
        if MacUpdate.translocated {
            let alert = NSAlert()
            alert.messageText = "当前位于 macOS 临时隔离目录"
            alert.informativeText = "请通过 DellAudio Installer 安装，然后从个人应用程序目录打开。若被拦截，请在系统设置 → 隐私与安全性点击「仍要打开」。"
            alert.addButton(withTitle: "打开应用程序目录")
            alert.addButton(withTitle: "暂时关闭")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(Locations.app.deletingLastPathComponent()) }
        }
        let c: Controller
        do { c = try installedController() }
        catch {
            var m = MenuState()
            m.stage = .error
            m.unavailable = true
            m.detail = error.localizedDescription
            refresh(m)
            panel.dispatch = { action in
                if case .exit = action { NSApp.terminate(nil) }
            }
            return
        }
        controller = c
        panel.updateButton.isEnabled = true
        panel.updates = { [weak self] in
            self?.popover.performClose(nil)
            self?.updates.show()
        }
        updates.notify = { [weak self] in self?.panel.updateButton.title = $0 }
        updates.canInstall = { [weak self] in
            guard let self, !self.terminating else { return false }
            let m = self.panel.model
            return m.startup && !m.usesVirtual && !m.active && ![.working, .inactive].contains(m.stage)
        }
        updates.start()
        panel.dispatch = { [weak c] action in c?.send(action) }
        panel.confirm = { [weak self] title, detail, ok, input in
            self?.dialog(title, detail, ok: ok, input: input)
        }
        c.display = { [weak self] state in DispatchQueue.main.async { self?.refresh(state) } }
        c.finished = { [weak self] in DispatchQueue.main.async {
            self?.controller = nil
            NSApp.terminate(nil)
        } }
        let events: [(Notification.Name, AudioEvent)] = [
            (NSWorkspace.willSleepNotification, .sleep),
            (NSWorkspace.didWakeNotification, .wake),
            (NSWorkspace.sessionDidResignActiveNotification, .session),
            (NSWorkspace.sessionDidBecomeActiveNotification, .session)
        ]
        let center = NSWorkspace.shared.notificationCenter
        for (name, event) in events {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.controller?.post(event) }
            })
        }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        signalSource = source
        source.resume()
        c.begin()
    }

    private func refresh(_ m: MenuState) {
        if panel.model.stage != m.stage || item?.button?.image == nil {
            item?.button?.image = displayIcon(m.stage)
        }
        panel.model = m
        item?.button?.toolTip = m.tooltip
        item?.button?.setAccessibilityLabel(m.tooltip)
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else { show() }
    }
    private func show() {
        guard !terminating, !showingAlert, let button = item?.button else { return }
        controller?.send(.refresh)
        NSApp.activate()
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        popover.contentViewController?.view.window?.makeKey()
    }
    private func dialog(_ title: String, _ text: String, ok: String, input: UserAction?) {
        guard !showingAlert && !terminating else { return }
        showingAlert = true
        popover.performClose(nil)
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        box.addButton(withTitle: ok)
        if input != nil {
            box.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        }
        NSApp.activate()
        let result = box.runModal()
        showingAlert = false
        if result == .alertFirstButtonReturn, let input { controller?.send(input) }
        show()
    }
    private func uninstall() {
        guard !terminating, !showingAlert else { return }
        let m = panel.model
        guard !m.usesVirtual, !m.alertsVirtual, !m.active, !updates.installing,
              ![.working, .inactive].contains(m.stage) else {
            dialog("暂时无法卸载", "请等待当前操作完成，在系统声音设置中将媒体和提示音都切到其他设备。无需恢复戴尔直出。",
                   ok: "返回", input: nil)
            return
        }
        let helper = Locations.app.appendingPathComponent("Contents/Helpers/Uninstall.app")
        guard Bundle.main.bundleURL.path == Locations.app.path, !MacUpdate.translocated,
              helper.resolvingSymlinksInPath().path == helper.path, Build.owner == getuid() else {
            dialog("无法启动卸载器", "请从当前用户的应用程序目录启动 DellAudio，或使用安装器卸载。", ok: "返回", input: nil)
            return
        }
        popover.performClose(nil)
        showingAlert = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "卸载 DellAudio？"
        alert.informativeText = """
        将退出应用并请求管理员授权，移除驱动、服务和登录项。重启 Core Audio 会短暂中断所有音频。

        默认清除个人设置、历史、私有安装包和更新缓存。保留设置时仅保留自动接管、更新偏好、静音及不超过 5% 的音量。
        """
        let keep = NSButton(checkboxWithTitle: "保留个人设置", target: nil, action: nil)
        keep.sizeToFit()
        alert.accessoryView = keep
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "退出并卸载").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { showingAlert = false; return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = ["--confirmed-removal"] + (keep.state == .on ? ["--keep-settings"] : [])
        cfg.createsNewApplicationInstance = true
        Task {
            do {
                try MacUpdate.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", Locations.app.path])
                _ = try await NSWorkspace.shared.openApplication(at: helper, configuration: cfg)
                NSApp.terminate(nil)
            } catch {
                showingAlert = false
                dialog("无法启动卸载器", error.localizedDescription + "。也可以通过安装器卸载。", ok: "返回", input: nil)
            }
        }
    }
    private func details() {
        let m = panel.model
        let x = m.stats
        let live = m.active ? (x.idle ? "空闲，已释放物理输出" : "转发已连接") : "转发已停止"
        let size = m.physicalFrames > 0 ? "，每次 \(m.physicalFrames) 帧" : ""
        let error = m.lastIssue.isEmpty ? "" : "\n\n最近一次提示\n\(m.lastIssue)"
        let text = """
        仅绑定 \(Build.targetName)，48 kHz 双声道
        \(live)\(size)
        \(m.detail)

        最近一次连接的累计计数
        已渲染 \(x.frames) 帧，欠载 \(x.underruns) 次
        时钟重置 \(x.resets) 次，丢弃 \(x.discarded) 帧
        异常 \(x.invalid) 次，削波 \(x.clipped) 次
        运行中每 10 秒采样，重连后重新计数

        DellAudio \(Build.version) · \(Build.id)\(error)
        """
        dialog("DellAudio · " + m.stage.rawValue, text, ok: "返回", input: nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let c = controller else { return .terminateNow }
        if !terminating {
            terminating = true
            popover.performClose(nil)
            c.systemExit {
                DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        updates.stop()
        signalSource?.cancel()
        if let item { NSStatusBar.system.removeStatusItem(item) }
    }
}

@main struct DellAudio {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["-V"] { print(Build.version); return }
        if args == ["--version"] { print(Build.details); return }
        guard args.isEmpty || args == ["--login"] else { exit(64) }
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
