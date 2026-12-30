import AppKit

@MainActor final class Updates: NSObject {
    private let feed = UpdateFeed(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.arloor.dellaudio.daily/Updates"))
    private let defaults = UserDefaults.standard
    private let current = ReleaseVersion(Build.version)
    private var channel: UpdateChannel = .stable
    private var route: DownloadRoute = .auto
    private var automatic = true
    private var autoDownload = true
    private var timer: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var package: UpdatePackage?
    private var ready = false
    private(set) var installing = false
    private var message = "尚未检查更新"
    private(set) var window: NSWindow?
    private let status = NSTextField(wrappingLabelWithString: "")
    private let action = NSButton()
    private let checkButton = NSButton()
    private let releases = NSButton()
    private var settings: [NSControl] = []
    var notify: ((String) -> Void)?
    var canInstall: (() -> Bool)?

    func start() {
        channel = defaults.string(forKey: "update.channel").flatMap(UpdateChannel.init) ?? (current?.alpha == nil ? .stable : .alpha)
        defaults.set(channel.rawValue, forKey: "update.channel")
        route = defaults.string(forKey: "update.route").flatMap(DownloadRoute.init) ?? .auto
        automatic = defaults.object(forKey: "update.check") as? Bool ?? true
        autoDownload = defaults.object(forKey: "update.download") as? Bool ?? true
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                if let self, self.automatic, self.work == nil, !self.installing { self.check() }
                try? await Task.sleep(for: .seconds(4 * 60 * 60))
            }
        }
    }
    func stop() { timer?.cancel(); work?.cancel() }
    private func render() {
        notify?(ready ? "更新已就绪" : package != nil ? "发现更新" : "应用更新…")
        guard window != nil else { return }
        status.stringValue = message
        status.toolTip = message
        checkButton.isEnabled = work == nil && !installing
        action.isHidden = package == nil
        action.isEnabled = work == nil && !installing
        action.title = ready ? "退出并安装…" : "下载更新"
        for control in settings { control.isEnabled = !installing }
    }
    @objc private func check() {
        guard let current, !installing else { return }
        work?.cancel()
        package = nil
        ready = false
        message = "正在检查 GitHub Releases…"
        work = Task {
            do {
                let result = try await feed.latest(after: current, channel: channel)
                try Task.checkCancellation()
                package = result
                if let update = result {
                    message = "发现新版本 \(update.tag)"
                    if autoDownload { try await download(update) }
                } else { message = "当前通道没有更高的可用版本" }
            } catch {
                if Task.isCancelled { return }
                message = error.localizedDescription
            }
            if !Task.isCancelled { work = nil; render() }
        }
        render()
    }
    private func download(_ update: UpdatePackage) async throws {
        try await feed.download(update, via: route) { [weak self] path in
            await self?.downloading(update, path: path)
        }
        try Task.checkCancellation()
        ready = true
        message = "\(update.tag) 已下载并通过 SHA-256 校验"
    }
    private func downloading(_ update: UpdatePackage, path: DownloadRoute) {
        guard !Task.isCancelled else { return }
        message = "正在下载 \(update.tag) · \(path.title)"
        render()
    }
    @objc private func proceed() {
        guard let package, work == nil, !installing else { return }
        if !ready {
            work = Task {
                do { try await download(package) }
                catch { if !Task.isCancelled { message = error.localizedDescription } }
                if !Task.isCancelled { work = nil; render() }
            }
            render()
            return
        }
        guard canInstall?() == true else {
            message = "请保持显示器在线、开启登录项，并把媒体和提示音都切到其他设备后重试。"
            render()
            return
        }
        installing = true
        message = "正在重新校验并打开安装器…"
        render()
        work = Task {
            do {
                let app = try await feed.stage(package)
                try Task.checkCancellation()
                guard canInstall?() == true else { throw UpdateError("音频状态已改变，请重新检查输出") }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.arguments = ["--update"]
                cfg.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: app, configuration: cfg)
                NSApp.terminate(nil)
            } catch {
                message = error.localizedDescription
                ready = false
                installing = false
                work = nil
                render()
            }
        }
    }
    @objc private func preference(_ control: NSControl) {
        switch control.tag {
        case 1:
            channel = UpdateChannel.allCases[(control as! NSPopUpButton).indexOfSelectedItem]
            defaults.set(channel.rawValue, forKey: "update.channel")
        case 2:
            route = DownloadRoute.allCases[(control as! NSPopUpButton).indexOfSelectedItem]
            defaults.set(route.rawValue, forKey: "update.route")
        case 3:
            automatic = (control as! NSButton).state == .on
            defaults.set(automatic, forKey: "update.check")
            if !automatic { return }
        default:
            autoDownload = (control as! NSButton).state == .on
            defaults.set(autoDownload, forKey: "update.download")
        }
        check()
    }
    @objc private func openNotes() {
        NSWorkspace.shared.open(package?.page ?? URL(string: UpdatePackage.repo + "/releases")!)
    }
    @objc private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MacUpdate.command(for: Bundle.main.bundleURL), forType: .string)
    }
    func show() {
        if window == nil { buildWindow() }
        render()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
    func buildWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 464, height: 390),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "DellAudio · 应用更新"
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        func put(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            view.frame = NSRect(x: x, y: 390-y-height, width: width, height: height)
            w.contentView?.addSubview(view)
        }
        func label(_ value: String, _ y: CGFloat, _ height: CGFloat = 20) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: value)
            field.font = .systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
            put(field, 22, y, 420, height)
            return field
        }
        func button(_ view: NSButton, _ title: String, _ selector: Selector, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
            view.bezelStyle = .rounded
            view.title = title; view.action = selector; view.target = self
            put(view, x, y, width, 30)
        }
        func menu(_ title: String, _ names: [String], _ selection: String, _ y: CGFloat, _ tag: Int) {
            put(NSTextField(labelWithString: title), 22, y+4, 210, 22)
            let list = NSPopUpButton()
            list.addItems(withTitles: names)
            list.selectItem(withTitle: selection)
            list.target = self; list.action = #selector(preference(_:)); list.tag = tag
            put(list, 230, y, 214, 28)
            settings.append(list)
        }
        let title = label("当前版本  \(Build.version)", 18, 23)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .labelColor
        title.toolTip = Build.details
        menu("更新通道", UpdateChannel.allCases.map(\.title), channel.title, 52, 1)
        menu("GitHub 下载线路", DownloadRoute.allCases.map(\.title), route.title, 87, 2)
        for (tag, text, value, x) in [(3,"自动检查更新",automatic,22),(4,"自动下载更新包",autoDownload,232)] {
            let box = NSButton(checkboxWithTitle: text, target: self, action: #selector(preference(_:)))
            box.tag = tag; box.state = value ? .on : .off
            put(box, CGFloat(x), 124, 202, 22)
            settings.append(box)
        }
        _ = label("Alpha 也接收稳定版，不降级。自动加速依次尝试两个镜像和直连。\n只在后台下载校验。安装须确认并授权，可能短暂中断音频。", 155, 40)
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byTruncatingTail
        put(status, 22, 201, 420, 36)
        button(releases,"发布说明",#selector(openNotes),16,240,106)
        button(checkButton,"检查更新",#selector(check),198,240,108)
        button(action,"下载更新",#selector(proceed),306,240,140)
        _ = label("未公证应用如被拦截，请在「系统设置 → 隐私与安全性」点「仍要打开」。确认来源后也可复制以下修复命令：", 282, 38)
        let cmd = label(MacUpdate.command(for: Bundle.main.bundleURL), 326, 56)
        cmd.frame.size.width = 312
        cmd.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        cmd.isSelectable = true
        cmd.toolTip = cmd.stringValue
        button(NSButton(),"复制命令",#selector(copyCommand),338,331,108)
        render()
    }
}
