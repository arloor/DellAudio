import AppKit

struct InstallReadiness: Equatable {
    var loginEnabled: Bool
    var outputsClear: Bool
    var serviceReady: Bool
    var ready: Bool { loginEnabled && outputsClear && serviceReady }
}

private final class UpdateCanvas: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

private final class UpdateCard: NSView {
    var cornerRadius: CGFloat = 12
    var isCode = false
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        if isCode {
            (dark ? NSColor(white: 0.0, alpha: 0.30) : NSColor(srgbRed: 0.945, green: 0.953, blue: 0.968, alpha: 1)).setFill()
        } else {
            (dark ? NSColor(white: 1.0, alpha: 0.055) : NSColor(white: 1.0, alpha: 0.84)).setFill()
        }
        path.fill()
        (dark ? NSColor(white: 1.0, alpha: 0.11) : NSColor(white: 0.0, alpha: 0.08)).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class UpdateDivider: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor(white: dark ? 1.0 : 0.0, alpha: dark ? 0.09 : 0.07).setFill()
        bounds.fill()
    }
}

private final class VersionPill: NSView {
    private let label = NSTextField(labelWithString: "")
    var color: NSColor = .controlAccentColor {
        didSet { label.textColor = color; needsDisplay = true }
    }
    var text: String = "" {
        didSet {
            label.stringValue = text
            invalidateIntrinsicContentSize()
            needsLayout = true
            needsDisplay = true
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        label.alignment = .center
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        let sz = label.intrinsicContentSize
        return NSSize(width: ceil(sz.width) + 16, height: 21)
    }
    override func layout() {
        super.layout()
        let sz = label.intrinsicContentSize
        label.frame = NSRect(x: 8, y: floor((bounds.height - sz.height) / 2),
                             width: max(0, bounds.width - 16), height: sz.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        color.withAlphaComponent(dark ? 0.18 : 0.11).setFill()
        path.fill()
        color.withAlphaComponent(dark ? 0.34 : 0.22).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private func updateSymbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
        .applying(.init(hierarchicalColor: color))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
}

private func formatByteCount(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func fallbackUpdateIcon() -> NSImage {
    NSImage(size: NSSize(width: 48, height: 48), flipped: false) { rect in
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 11, yRadius: 11)
        let grad = NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.44, blue: 0.66, alpha: 1),
                              ending: NSColor(srgbRed: 0.08, green: 0.13, blue: 0.33, alpha: 1))!
        grad.draw(in: shape, angle: -45)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        let screen = NSBezierPath(roundedRect: NSRect(x: 11, y: 17, width: 26, height: 18), xRadius: 3, yRadius: 3)
        screen.lineWidth = 2.0
        screen.lineCapStyle = .round
        screen.move(to: NSPoint(x: 24, y: 16)); screen.line(to: NSPoint(x: 24, y: 12))
        screen.move(to: NSPoint(x: 18, y: 12)); screen.line(to: NSPoint(x: 30, y: 12))
        screen.stroke()
        NSColor(srgbRed: 0.33, green: 0.95, blue: 0.87, alpha: 1).setStroke()
        let wave = NSBezierPath(); wave.lineWidth = 1.9; wave.lineCapStyle = .round
        for (i, h) in [3.0, 7.0, 11.0, 7.0, 3.0].enumerated() {
            let x = 17.0 + CGFloat(i) * 3.5
            wave.move(to: NSPoint(x: x, y: 26.0 - h / 2))
            wave.line(to: NSPoint(x: x, y: 26.0 + h / 2))
        }
        wave.stroke()
        return true
    }
}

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
    private var checking = false
    private var downloadFraction: Double?
    private(set) var installing = false
    private var message = "尚未检查更新"
    private(set) var window: NSWindow?

    // UI elements
    private let canvas = UpdateCanvas()
    private let heroCard = UpdateCard()
    private let versionPill = VersionPill()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let action = NSButton()
    private let checkButton = NSButton()
    private let releases = NSButton()
    private let readinessCard = UpdateCard()
    private let readinessIcon = NSImageView()
    private let readinessTitle = NSTextField(labelWithString: "")
    private let readinessDetail = NSTextField(wrappingLabelWithString: "")
    private let soundSettingsButton = NSButton()
    private let prefsCard = UpdateCard()
    private let gatekeeperCaption = NSTextField(wrappingLabelWithString: "")
    private let codeCard = UpdateCard()
    private let copyButton = NSButton()
    private var copyResetWork: DispatchWorkItem?
    private var settings: [NSControl] = []

    var notify: ((String) -> Void)?
    var notifyHighlight: ((Bool) -> Void)?
    var canInstall: (() -> Bool)?
    var readiness: (() -> InstallReadiness)?
    var openSoundSettings: (() -> Void)?

    private let winW: CGFloat = 500
    private let pad: CGFloat = 20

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

    func refreshReadiness() {
        guard window != nil else { return }
        render()
    }

    private func currentReadiness() -> InstallReadiness? {
        if let readiness { return readiness() }
        if let canInstall {
            let ok = canInstall()
            return InstallReadiness(loginEnabled: ok, outputsClear: ok, serviceReady: ok)
        }
        return nil
    }

    private func render() {
        let title = ready ? "● 更新就绪" : (package != nil ? "● 发现更新" : "应用更新…")
        notify?(title)
        notifyHighlight?(ready || package != nil)
        guard window != nil else { return }

        status.stringValue = message
        status.toolTip = message

        let busy = work != nil || installing
        checkButton.isEnabled = !busy
        for control in settings { control.isEnabled = !installing }

        if let pkg = package {
            versionPill.text = ready ? "\(pkg.tag) 已就绪" : "新版本 \(pkg.tag)"
            versionPill.color = ready ? NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemGreen : NSColor(srgbRed: 0.04, green: 0.50, blue: 0.32, alpha: 1)
            } : .controlAccentColor
        } else {
            versionPill.text = "v\(Build.version)"
            versionPill.color = .secondaryLabelColor
        }
        let psz = versionPill.intrinsicContentSize
        let contentW = winW - pad * 2
        versionPill.frame = NSRect(x: contentW - 14 - psz.width, y: 15, width: psz.width, height: psz.height)

        // Progress bar visibility
        let showBar = checking || downloadFraction != nil || installing
        progressBar.isHidden = !showBar
        if let frac = downloadFraction {
            progressBar.isIndeterminate = false
            progressBar.doubleValue = max(0, min(1, frac))
            progressBar.stopAnimation(nil)
        } else if showBar {
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
        } else {
            progressBar.stopAnimation(nil)
        }

        // Action buttons layout inside Hero card
        let hasPkg = package != nil
        action.isHidden = !hasPkg
        action.title = ready ? "退出并安装…" : "下载更新"
        let checkW: CGFloat = 94
        let actW: CGFloat = 114
        let btnY: CGFloat = showBar ? 94 : 74

        if hasPkg {
            let state = currentReadiness()
            let installAllowed = !ready || (state?.ready ?? true)
            action.isEnabled = !busy && installAllowed
            action.bezelColor = action.isEnabled ? .controlAccentColor : nil
            action.frame = NSRect(x: contentW - 14 - actW, y: btnY, width: actW, height: 28)
            checkButton.bezelColor = nil
            checkButton.frame = NSRect(x: contentW - 14 - actW - 8 - checkW, y: btnY, width: checkW, height: 28)
        } else {
            checkButton.bezelColor = !busy ? .controlAccentColor : nil
            checkButton.frame = NSRect(x: contentW - 14 - checkW, y: btnY, width: checkW, height: 28)
        }
        releases.frame = NSRect(x: 14, y: btnY, width: 102, height: 28)

        let heroH: CGFloat = showBar ? 136 : 116
        heroCard.frame = NSRect(x: pad, y: 18, width: contentW, height: heroH)
        progressBar.frame = NSRect(x: 14, y: 74, width: contentW - 28, height: 8)

        // Dynamic readiness card (shown when package is ready to install)
        var y = 18 + heroH + 14
        if ready, let r = currentReadiness() {
            readinessCard.isHidden = false
            var missing: [String] = []
            if !r.outputsClear { missing.append("媒体或系统提示音仍在使用 DellAudio") }
            if !r.loginEnabled { missing.append("登录时启动尚未开启") }
            if !r.serviceReady { missing.append("正在等待系统音频就绪") }

            if r.ready {
                let green = NSColor(name: nil) { a in
                    a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemGreen : NSColor(srgbRed: 0.04, green: 0.50, blue: 0.32, alpha: 1)
                }
                readinessIcon.image = updateSymbol("checkmark.circle.fill", size: 17, color: green)
                readinessTitle.stringValue = "安装前置条件已就绪"
                readinessDetail.stringValue = "点击「退出并安装…」将退出菜单栏并打开原生升级向导。"
                soundSettingsButton.isHidden = true
            } else {
                readinessIcon.image = updateSymbol("exclamationmark.triangle.fill", size: 17, color: .systemOrange)
                readinessTitle.stringValue = "安装前请先完成以下准备"
                readinessDetail.stringValue = missing.joined(separator: "；") + "。完成后按钮将自动可用。"
                soundSettingsButton.isHidden = r.outputsClear
            }
            let cardH: CGFloat = 62
            readinessCard.frame = NSRect(x: pad, y: y, width: contentW, height: cardH)
            readinessIcon.frame = NSRect(x: 14, y: 14, width: 20, height: 20)
            let detailW = contentW - 44 - 14 - (soundSettingsButton.isHidden ? 0 : 108)
            readinessTitle.frame = NSRect(x: 42, y: 12, width: detailW, height: 18)
            readinessDetail.frame = NSRect(x: 42, y: 31, width: detailW, height: 24)
            soundSettingsButton.frame = NSRect(x: contentW - 14 - 100, y: 19, width: 100, height: 24)
            y += cardH + 14
        } else {
            readinessCard.isHidden = true
        }

        // Prefs card
        prefsCard.frame = NSRect(x: pad, y: y, width: contentW, height: 158)
        y += 158 + 14

        // Gatekeeper caption + code box
        gatekeeperCaption.frame = NSRect(x: pad + 2, y: y, width: contentW - 4, height: 32)
        y += 38
        codeCard.frame = NSRect(x: pad, y: y, width: contentW, height: 48)
        y += 48 + 20

        resizeWindow(to: y)
    }

    private func resizeWindow(to height: CGFloat) {
        guard let w = window else { return }
        let targetH = ceil(height)
        canvas.frame = NSRect(x: 0, y: 0, width: winW, height: targetH)
        let current = w.frame
        let newRect = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: winW, height: targetH))
        let target = NSRect(x: current.minX, y: current.maxY - newRect.height, width: newRect.width, height: newRect.height)
        if abs(current.height - target.height) > 0.5 {
            w.setFrame(target, display: true, animate: w.isVisible)
        }
    }

    @objc private func check() {
        guard let current, !installing else { return }
        work?.cancel()
        package = nil
        ready = false
        checking = true
        downloadFraction = nil
        message = "正在检查 GitHub Releases…"
        work = Task {
            do {
                let result = try await feed.latest(after: current, channel: channel)
                try Task.checkCancellation()
                checking = false
                package = result
                if let update = result {
                    message = "发现新版本 \(update.tag)（\(formatByteCount(Int64(update.size)))）"
                    render()
                    if autoDownload { try await download(update) }
                } else {
                    message = "当前已是该通道的最新版本"
                }
            } catch {
                if Task.isCancelled { return }
                checking = false
                downloadFraction = nil
                message = error.localizedDescription
            }
            if !Task.isCancelled { work = nil; render() }
        }
        render()
    }

    private func download(_ update: UpdatePackage) async throws {
        downloadFraction = 0
        try await feed.download(update, via: route, progress: { [weak self] path in
            await self?.downloading(update, path: path)
        }, bytes: { [weak self] path, written, total in
            Task { @MainActor [weak self] in
                self?.downloadProgress(update, path: path, written: written, total: total)
            }
        })
        try Task.checkCancellation()
        downloadFraction = nil
        ready = true
        message = "\(update.tag) 已下载并通过 SHA-256 校验"
    }

    private func downloading(_ update: UpdatePackage, path: DownloadRoute) {
        guard !Task.isCancelled else { return }
        downloadFraction = 0
        message = "正在下载 \(update.tag) · \(path.title)…"
        render()
    }

    private func downloadProgress(_ update: UpdatePackage, path: DownloadRoute, written: Int64, total: Int64) {
        guard !Task.isCancelled, work != nil else { return }
        let ratio = total > 0 ? Double(written) / Double(total) : 0
        downloadFraction = ratio
        let pct = Int((ratio * 100).rounded())
        message = "正在下载 \(update.tag) · \(path.title) · \(formatByteCount(written)) / \(formatByteCount(total)) (\(pct)%)"
        render()
    }

    @objc private func proceed() {
        guard let package, work == nil, !installing else { return }
        if !ready {
            work = Task {
                do { try await download(package) }
                catch {
                    if !Task.isCancelled {
                        downloadFraction = nil
                        message = error.localizedDescription
                    }
                }
                if !Task.isCancelled { work = nil; render() }
            }
            render()
            return
        }
        guard (currentReadiness()?.ready ?? true) else {
            message = "请先完成上方安装准备项后重试。"
            render()
            return
        }
        installing = true
        downloadFraction = nil
        message = "正在二次校验签名并打开安装向导…"
        render()
        work = Task {
            do {
                let app = try await feed.stage(package)
                try Task.checkCancellation()
                guard (currentReadiness()?.ready ?? true) else {
                    throw UpdateError("音频状态已改变，请重新检查输出")
                }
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

    @objc private func openSound() {
        if let openSoundSettings {
            openSoundSettings()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MacUpdate.command(for: Bundle.main.bundleURL), forType: .string)
        copyButton.title = "已复制 ✓"
        copyResetWork?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.copyButton.title = "复制命令" }
        copyResetWork = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: task)
    }

    func show() {
        if window == nil { buildWindow() }
        render()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func buildWindow() {
        let contentW = winW - pad * 2
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: winW, height: 430),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "DellAudio · 应用更新"
        w.isReleasedWhenClosed = false
        w.backgroundColor = .windowBackgroundColor
        w.center()
        window = w
        canvas.frame = NSRect(x: 0, y: 0, width: winW, height: 430)
        w.contentView = canvas

        // --- 1. Hero Card ---
        let iconView = NSImageView(frame: NSRect(x: 14, y: 14, width: 44, height: 44))
        iconView.image = Bundle.main.bundlePath.hasSuffix(".app") ? NSApp.applicationIconImage : fallbackUpdateIcon()
        iconView.imageScaling = .scaleProportionallyUpOrDown
        heroCard.addSubview(iconView)

        let titleLabel = NSTextField(labelWithString: "DellAudio 软件更新")
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.toolTip = Build.details
        titleLabel.frame = NSRect(x: 68, y: 14, width: 220, height: 20)
        heroCard.addSubview(titleLabel)

        heroCard.addSubview(versionPill)

        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byTruncatingTail
        status.frame = NSRect(x: 68, y: 37, width: contentW - 82, height: 32)
        heroCard.addSubview(status)

        progressBar.style = .bar
        progressBar.controlSize = .small
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.isHidden = true
        heroCard.addSubview(progressBar)

        releases.bezelStyle = .rounded
        releases.title = "发布说明 ↗"
        releases.font = .systemFont(ofSize: 12, weight: .medium)
        releases.target = self
        releases.action = #selector(openNotes)
        heroCard.addSubview(releases)

        checkButton.bezelStyle = .rounded
        checkButton.title = "检查更新"
        checkButton.font = .systemFont(ofSize: 12.5, weight: .medium)
        checkButton.target = self
        checkButton.action = #selector(check)
        heroCard.addSubview(checkButton)

        action.bezelStyle = .rounded
        action.title = "下载更新"
        action.font = .systemFont(ofSize: 12.5, weight: .medium)
        action.target = self
        action.action = #selector(proceed)
        heroCard.addSubview(action)

        canvas.addSubview(heroCard)

        // --- 2. Readiness Card ---
        readinessTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)
        readinessTitle.textColor = .labelColor
        readinessDetail.font = .systemFont(ofSize: 11.5)
        readinessDetail.textColor = .secondaryLabelColor
        readinessDetail.maximumNumberOfLines = 2
        soundSettingsButton.bezelStyle = .rounded
        soundSettingsButton.controlSize = .small
        soundSettingsButton.title = "打开声音设置…"
        soundSettingsButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        soundSettingsButton.target = self
        soundSettingsButton.action = #selector(openSound)
        readinessCard.addSubview(readinessIcon)
        readinessCard.addSubview(readinessTitle)
        readinessCard.addSubview(readinessDetail)
        readinessCard.addSubview(soundSettingsButton)
        readinessCard.isHidden = true
        canvas.addSubview(readinessCard)

        // --- 3. Preferences Card ---
        func addMenuRow(_ title: String, _ items: [String], _ selected: String, _ y: CGFloat, _ tag: Int) {
            let lbl = NSTextField(labelWithString: title)
            lbl.font = .systemFont(ofSize: 13, weight: .medium)
            lbl.frame = NSRect(x: 14, y: y + 4, width: 180, height: 19)
            prefsCard.addSubview(lbl)

            let popup = NSPopUpButton()
            popup.addItems(withTitles: items)
            popup.selectItem(withTitle: selected)
            popup.target = self
            popup.action = #selector(preference(_:))
            popup.tag = tag
            popup.frame = NSRect(x: contentW - 14 - 196, y: y, width: 196, height: 26)
            prefsCard.addSubview(popup)
            settings.append(popup)
        }
        addMenuRow("更新通道", UpdateChannel.allCases.map(\.title), channel.title, 12, 1)
        prefsCard.addSubview(UpdateDivider(frame: NSRect(x: 14, y: 48, width: contentW - 28, height: 1)))
        addMenuRow("GitHub 下载线路", DownloadRoute.allCases.map(\.title), route.title, 58, 2)
        prefsCard.addSubview(UpdateDivider(frame: NSRect(x: 14, y: 94, width: contentW - 28, height: 1)))

        for (tag, text, value, x) in [(3, "自动检查更新", automatic, CGFloat(14)), (4, "自动下载更新包", autoDownload, CGFloat(220))] {
            let box = NSButton(checkboxWithTitle: text, target: self, action: #selector(preference(_:)))
            box.font = .systemFont(ofSize: 12.5)
            box.tag = tag
            box.state = value ? .on : .off
            box.frame = NSRect(x: x, y: 105, width: 190, height: 20)
            prefsCard.addSubview(box)
            settings.append(box)
        }
        let policyNote = NSTextField(labelWithString: "仅后台下载并做 SHA-256 校验，绝不静默替换驱动；安装须手动确认并授权。")
        policyNote.font = .systemFont(ofSize: 11)
        policyNote.textColor = .secondaryLabelColor
        policyNote.frame = NSRect(x: 14, y: 132, width: contentW - 28, height: 16)
        prefsCard.addSubview(policyNote)
        canvas.addSubview(prefsCard)

        // --- 4. Gatekeeper Help + Code Box ---
        gatekeeperCaption.stringValue = "未公证应用如被系统拦截，请前往「系统设置 → 隐私与安全性」点击「仍要打开」，或确认来源后运行："
        gatekeeperCaption.font = .systemFont(ofSize: 11.5)
        gatekeeperCaption.textColor = .secondaryLabelColor
        canvas.addSubview(gatekeeperCaption)

        codeCard.isCode = true
        codeCard.cornerRadius = 9
        let cmdText = MacUpdate.command(for: Bundle.main.bundleURL)
        let cmdField = NSTextField(wrappingLabelWithString: cmdText)
        cmdField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        cmdField.textColor = .labelColor
        cmdField.isSelectable = true
        cmdField.toolTip = cmdText
        cmdField.frame = NSRect(x: 12, y: 10, width: contentW - 120, height: 28)
        codeCard.addSubview(cmdField)

        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.title = "复制命令"
        copyButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        copyButton.target = self
        copyButton.action = #selector(copyCommand)
        copyButton.frame = NSRect(x: contentW - 12 - 86, y: 12, width: 86, height: 24)
        codeCard.addSubview(copyButton)
        canvas.addSubview(codeCard)

        render()
    }
}
