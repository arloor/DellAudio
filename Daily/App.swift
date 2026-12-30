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
                      legacy: Legacy(base: base, ledger: ledger, eqPin: Build.eqPin),
                      ledger: ledger, loginItem: login)
}

@MainActor private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: Controller?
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
            (NSWorkspace.sessionDidBecomeActiveNotification, .session),
            (NSWorkspace.didLaunchApplicationNotification, .legacy)
        ]
        let center = NSWorkspace.shared.notificationCenter
        for (name, event) in events {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if event == .legacy {
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.executableURL?.path == Locations.eq else { return }
                }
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
    private func details() {
        let m = panel.model
        let x = m.stats
        let live = m.active ? (x.idle ? "空闲，已释放物理输出" : "转发已连接") : "转发已停止"
        let size = m.physicalFrames > 0 ? "，每次 \(m.physicalFrames) 帧" : ""
        let error = m.lastIssue.isEmpty ? "" : "\n\n最近一次提示\n\(m.lastIssue)"
        let text = """
        仅绑定 DELL U2725QE，48 kHz 双声道
        \(live)\(size)
        \(m.detail)

        最近一次连接的累计计数
        已渲染 \(x.frames) 帧，欠载 \(x.underruns) 次
        时钟重置 \(x.resets) 次，丢弃 \(x.discarded) 帧
        异常 \(x.invalid) 次，削波 \(x.clipped) 次
        运行中每 10 秒采样，重连后重新计数

        日常试听版  \(Build.id)\(error)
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
        signalSource?.cancel()
        if let item { NSStatusBar.system.removeStatusItem(item) }
    }
}

@main struct DellAudio {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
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
