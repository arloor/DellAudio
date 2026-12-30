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
        panel.versionText = "\(Build.version) · \(Build.id)"
        panel.showTranslocationBanner = MacUpdate.translocated
        panel.openApplications = { [weak self] in
            self?.popover.performClose(nil)
            NSWorkspace.shared.open(Locations.app.deletingLastPathComponent())
        }
        popover.contentViewController = panel
        popover.behavior = .transient
        popover.animates = true
        panel.onSizeChange = { [weak self] size in
            guard let self else { return }
            if self.popover.contentSize != size {
                self.popover.contentSize = size
            }
        }
        refresh(MenuState())
        panel.diagnostics = { [weak self] in self?.panel.showDetails() }
        panel.soundSettings = { [weak self] in self?.openSoundSettings() }
        // Keep recovery accessible even if a previous removal already retired
        // the broker and installedController() cannot start a session.
        panel.uninstall = { [weak self] in self?.uninstall() }
        panel.updateButton.isEnabled = false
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
        updates.notify = { [weak self] title in
            self?.panel.setUpdateTitle(title)
        }
        updates.notifyHighlight = { [weak self] in self?.panel.updateHighlight = $0 }
        updates.openSoundSettings = { [weak self] in self?.openSoundSettings() }
        updates.readiness = { [weak self] in
            guard let self, !self.terminating else {
                return InstallReadiness(loginEnabled: false, outputsClear: false, serviceReady: false)
            }
            let m = self.panel.model
            return InstallReadiness(
                loginEnabled: m.startup,
                outputsClear: !m.usesVirtual && !m.alertsVirtual && !m.active,
                serviceReady: ![.working, .inactive].contains(m.stage)
            )
        }
        updates.canInstall = { [weak self] in
            self?.updates.readiness?().ready ?? false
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

    private func openSoundSettings() {
        popover.performClose(nil)
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
           !NSWorkspace.shared.open(url) {
            dialog("无法打开声音设置", "请在系统设置 → 声音中更改音频输出设备。", ok: "返回", input: nil)
        }
    }

    private func refresh(_ m: MenuState) {
        if panel.model.stage != m.stage || item?.button?.image == nil {
            item?.button?.image = displayIcon(m.stage)
        }
        panel.model = m
        item?.button?.toolTip = m.tooltip
        item?.button?.setAccessibilityLabel(m.tooltip)
        updates.refreshReadiness()
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else { show() }
    }
    private func show() {
        guard !terminating, !showingAlert, let button = item?.button else { return }
        panel.showMain()
        popover.contentSize = panel.preferredContentSize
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
    }
    private func uninstall() {
        guard !terminating, !showingAlert else { return }
        guard !updates.installing else {
            dialog("正在安装更新", "请等待当前更新操作完成后再卸载。", ok: "返回", input: nil)
            return
        }
        let helper = Locations.app.appendingPathComponent("Contents/Helpers/Uninstall.app")
        guard Bundle.main.bundleURL.path == Locations.app.path, !MacUpdate.translocated,
              helper.resolvingSymlinksInPath().path == helper.path, Build.owner == getuid() else {
            dialog("无法启动卸载器", "请从当前用户的应用程序目录启动 DellAudio，或使用安装器卸载。", ok: "返回", input: nil)
            return
        }
        popover.performClose(nil)
        // Open the native Uninstall wizard directly: it inspects live audio outputs,
        // offers a one-click jump to Sound Settings, lets the user pick "Keep settings",
        // and gracefully quits DellAudio only after explicit confirmation.
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = ["--wizard"]
        cfg.createsNewApplicationInstance = true
        Task {
            do {
                try MacUpdate.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", Locations.app.path])
                _ = try await NSWorkspace.shared.openApplication(at: helper, configuration: cfg)
            } catch {
                dialog("无法启动卸载器", error.localizedDescription + "。也可以通过安装器卸载。", ok: "返回", input: nil)
            }
        }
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
            c.systemExit(completion: replyToAppKitTermination)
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
