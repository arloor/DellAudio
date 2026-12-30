import AppKit

/// A template display distinguishes DellAudio from the system speaker icon.
/// AppKit supplies the tint for the menu bar, including selected states.
func displayIcon(_ state: Stage) -> NSImage {
    let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
        NSColor.black.setStroke()
        let path = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 4.5, width: 19, height: 12),
                                xRadius: 2.5, yRadius: 2.5)
        path.lineWidth = 1.45
        path.lineCapStyle = .round
        func stroke(_ x: CGFloat, _ y: CGFloat, _ X: CGFloat, _ Y: CGFloat) {
            path.move(to: NSPoint(x:x,y:y))
            path.line(to: NSPoint(x:X,y:Y))
        }
        stroke(11,4,11,1.5)
        stroke(7.5,1.5,14.5,1.5)
        switch state {
        case .live:
            for (i,h) in [1.0,3,6,3,1].enumerated() {
                let x = 5.5 + CGFloat(i)*2.75
                stroke(x,10.5-h/2,x,10.5+h/2)
            }
        case .muted:
            stroke(8.5,8,13.5,13)
            stroke(8.5,13,13.5,8)
        case .zero: stroke(8,10.5,14,10.5)
        case .error:
            stroke(11,10,11,13.5)
            stroke(11,7.5,11,7.7)
        case .held:
            stroke(9,8,9,13)
            stroke(13,8,13,13)
        case .working,.waiting,.inactive:
            for x in [7,11,15] { stroke(CGFloat(x),10.4,CGFloat(x),10.6) }
        default: break
        }
        path.stroke()
        return true
    }
    image.isTemplate = true
    return image
}

private final class PanelCanvas: NSView {
    override var isFlipped: Bool { true }
}
private final class VolumeSlider: NSSlider {
    private(set) var tracking = false
    override func mouseDown(with event: NSEvent) {
        tracking = true
        defer { tracking = false }
        super.mouseDown(with: event)
    }
}

private final class StatusEmblem: NSView {
    var color = NSColor.systemTeal { didSet { needsDisplay = true } }
    override func draw(_ rect: NSRect) {
        color.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        color.setStroke()
        let display = NSBezierPath(roundedRect: NSRect(x: 9.5, y: 13.5, width: 23, height: 17),
                                   xRadius: 3, yRadius: 3)
        display.lineCapStyle = .round
        display.lineWidth = 1.75
        display.move(to: NSPoint(x: 21, y: 13))
        display.line(to: NSPoint(x: 21, y: 10))
        display.move(to: NSPoint(x: 16, y: 10))
        display.line(to: NSPoint(x: 26, y: 10))
        for (i, height) in [2.0, 6, 10, 5, 2].enumerated() {
            let x = 14.5 + CGFloat(i) * 3.25
            display.move(to: NSPoint(x: x, y: 22 - height/2))
            display.line(to: NSPoint(x: x, y: 22 + height/2))
        }
        display.stroke()
    }
}

final class AudioPanel: NSViewController {
    var dispatch: ((UserAction) -> Void)?
    var confirm: ((String, String, String, UserAction) -> Void)?
    var updates: (() -> Void)?
    var soundSettings: (() -> Void)?
    var uninstall: (() -> Void)?
    let updateButton = NSButton()
    var diagnostics: (() -> Void)?
    var model = MenuState() { didSet { if isViewLoaded { render() } } }
    private let badge = StatusEmblem()
    private let status = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let percent = NSTextField(labelWithString: "")
    private let caption = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private let volume = VolumeSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let mute = NSButton()
    private let primary = NSButton()
    private let revert = NSButton()
    private let startup = NSSwitch()
    private let automatic = NSSwitch()
    private let notification = NSTextField(labelWithString: "")
    private let alertRoute = NSTextField(labelWithString: "")
    private let soundButton = NSButton()
    private let bypass = NSSwitch()
    private let quit = NSButton()

    override func loadView() {
        let canvas = PanelCanvas(frame: NSRect(x: 0, y: 0, width: 342, height: 462))
        view = canvas
        func put(_ item: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            item.frame = NSRect(x: x, y: y, width: w, height: h)
            canvas.addSubview(item)
        }
        func label(_ t: NSTextField, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                   _ color: NSColor = .labelColor) {
            t.font = .systemFont(ofSize: size, weight: weight)
            t.textColor = color
        }
        func separator(_ y: CGFloat) {
            let bar = NSBox()
            bar.boxType = .separator
            put(bar, 18, y, 306, 1)
        }
        func action(_ b: NSButton, _ title: String, _ selector: Selector) {
            b.bezelStyle = .rounded
            b.title = title
            b.target = self
            b.action = selector
            b.font = .systemFont(ofSize: 13, weight: .medium)
        }
        let title = NSTextField(labelWithString: "DellAudio")
        label(title, 16, .semibold)
        label(status, 12, .medium)
        status.alignment = .right
        put(badge, 18, 17, 42, 42)
        put(title, 70, 15, 132, 22)
        put(status, 199, 17, 126, 19)
        let target = NSTextField(labelWithString: Build.targetName)
        label(target, 12, .medium, .secondaryLabelColor)
        put(target, 70, 39, 250, 18)
        label(hint, 12, .regular, .secondaryLabelColor)
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byTruncatingTail
        put(hint, 18, 70, 307, 35)
        separator(109)
        label(caption, 13, .medium)
        put(caption, 18, 122, 216, 20)
        percent.alignment = .right
        percent.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        put(percent, 238, 122, 87, 20)
        mute.isBordered = false
        mute.imagePosition = .imageOnly
        mute.target = self
        mute.action = #selector(toggle)
        put(mute, 13, 146, 33, 27)
        volume.target = self
        volume.action = #selector(change(_:))
        volume.isContinuous = true
        volume.altIncrementValue = 0.01
        volume.setAccessibilityLabel("DellAudio 音量")
        put(volume, 52, 147, 273, 25)
        action(primary, "", #selector(mainAction))
        action(revert, "恢复戴尔直出…", #selector(restoreDisplay))
        put(primary, 18, 185, 163, 32)
        put(revert, 190, 185, 134, 32)
        label(note, 11, .regular, .secondaryLabelColor)
        note.alignment = .center
        put(note, 10, 223, 322, 18)
        separator(250)
        let login = NSTextField(labelWithString: "登录时启动")
        label(login, 13, .medium)
        put(login, 18, 267, 246, 20)
        startup.target = self
        startup.action = #selector(autoStart)
        startup.setAccessibilityLabel("登录时启动 DellAudio")
        put(startup, 281, 265, 43, 24)
        let takeover = NSTextField(labelWithString: "自动接管戴尔显示器")
        label(takeover, 13, .medium)
        put(takeover, 18, 307, 246, 20)
        automatic.target = self
        automatic.action = #selector(autoRoute)
        automatic.toolTip = "选中绑定的戴尔时切到 DellAudio。切换前可能短暂直出，暂停转发时不接管。"
        automatic.setAccessibilityLabel(takeover.stringValue)
        put(automatic, 281, 305, 43, 24)
        label(notification, 13, .medium)
        put(notification, 18, 343, 216, 20)
        label(alertRoute, 11, .regular, .secondaryLabelColor)
        alertRoute.lineBreakMode = .byTruncatingTail
        put(alertRoute, 18, 364, 218, 18)
        action(soundButton, "声音设置…", #selector(openSoundSettings))
        soundButton.isBordered = false
        soundButton.alignment = .right
        soundButton.contentTintColor = .controlAccentColor
        put(soundButton, 241, 347, 83, 28)
        bypass.target = self
        bypass.action = #selector(alertMode)
        bypass.setAccessibilityLabel("系统提示音直通戴尔")
        put(bypass, 281, 349, 43, 24)
        separator(401)
        let more = NSButton()
        let remove = NSButton()
        action(more, "连接详情…", #selector(info))
        action(quit, "退出", #selector(quitApp))
        action(updateButton, "应用更新…", #selector(updateSettings))
        action(remove, "卸载…", #selector(removeApp))
        remove.setAccessibilityLabel("卸载 DellAudio")
        for b in [more, updateButton, remove, quit] {
            b.isBordered = false
            b.font = .systemFont(ofSize: 12, weight: .medium)
            b.contentTintColor = .secondaryLabelColor
        }
        more.alignment = .left
        quit.alignment = .right
        put(more, 18, 415, 72, 30)
        put(updateButton, 93, 415, 82, 30)
        put(remove, 178, 415, 49, 30)
        put(quit, 229, 415, 95, 30)
        render()
    }

    private func render() {
        let m = model
        let color: NSColor
        switch m.stage {
        case .live: color = NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemGreen :
                NSColor(srgbRed: 0.02, green: 0.49, blue: 0.33, alpha: 1)
        }
        case .muted, .zero: color = .systemTeal
        case .waiting, .inactive, .held: color = .systemOrange
        case .error: color = .systemRed
        case .other, .off: color = .secondaryLabelColor
        default: color = .controlAccentColor
        }
        badge.color = color
        status.stringValue = m.stage.rawValue
        status.textColor = color
        hint.stringValue = m.detail
        hint.toolTip = m.detail
        caption.stringValue = m.active ? (m.level.muted ? "音量 · 已静音" : "音量") :
                              (m.first ? "音量" : "上次音量" + (m.level.muted ? " · 静音" : ""))
        if !volume.tracking || !m.active {
            volume.floatValue = m.level.scalar
            percent.stringValue = m.first ? "—" : m.percentage
        }
        let muteLabel = m.level.muted ? "解除静音" : "静音"
        mute.image = NSImage(systemSymbolName: m.level.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                             accessibilityDescription: muteLabel)
        mute.setAccessibilityLabel(muteLabel)
        mute.toolTip = muteLabel
        mute.isEnabled = m.active
        volume.isEnabled = m.active
        primary.title = m.primary
        primary.isEnabled = m.canResume
        primary.bezelColor = m.active || !m.canResume ? nil : .controlAccentColor
        notification.stringValue = m.canChangeAlerts ? "系统提示音直通戴尔" : "系统提示音"
        alertRoute.stringValue = m.alertDescription
        alertRoute.toolTip = m.alertDescription
        alertRoute.frame.size.width = m.canChangeAlerts ? 252 : 218
        soundButton.isHidden = m.canChangeAlerts
        soundButton.isEnabled = !m.canChangeAlerts && m.stage != .inactive
        bypass.isHidden = !m.canChangeAlerts
        bypass.isEnabled = m.canChangeAlerts
        bypass.state = m.directOn ? .on : .off
        bypass.toolTip = m.directOn ? "关闭后系统提示音将通过 DellAudio 播放" : "开启后提示音将绕过媒体音量"
        revert.isEnabled = m.usesVirtual && ![.working, .inactive].contains(m.stage)
        if m.unavailable {
            note.stringValue = "未进行接管，请查看连接详情"
        } else if m.first {
            note.stringValue = m.level.muted ? "首次选中后保持静音" : "首次选中后以 \(m.percentage) 音量开始转发"
        } else if m.usesVirtual {
            note.stringValue = "戴尔直出不受软件音量控制"
        } else {
            note.stringValue = "当前输出由 macOS 管理"
        }
        startup.state = m.startup ? .on : .off
        startup.isEnabled = !m.unavailable && ![.working, .inactive].contains(m.stage)
        automatic.state = m.automatic ? .on : .off
        automatic.isEnabled = startup.isEnabled
        quit.title = m.usesVirtual ? "停止并退出" : "退出 DellAudio"
        quit.isEnabled = m.stage != .working && m.stage != .inactive
    }

    @objc private func toggle() { dispatch?(.toggleMute) }
    @objc private func change(_ sender: NSSlider) {
        percent.stringValue = "\(Int((sender.doubleValue * 100).rounded()))%"
        dispatch?(.level(sender.floatValue))
    }
    @objc private func mainAction() {
        guard model.canResume else { return }
        if model.active || model.stage == .waiting || model.stage == .other { dispatch?(.pause) }
        else { dispatch?(.resume) }
    }
    @objc private func alertMode() {
        guard model.canChangeAlerts else { return }
        let enabled = bypass.state == .on
        bypass.state = model.directOn ? .on : .off
        if enabled {
            confirm?("让系统提示音直达戴尔？", "提示音会跳过媒体音量，可能很响。请先调低音箱和系统提示音量。静音或音量为零时会切回虚拟设备，已经开始的声音可能仍会播放。", "开启直通", .bypass(true))
        } else { dispatch?(.bypass(false)) }
    }
    @objc private func openSoundSettings() { soundSettings?() }
    @objc private func restoreDisplay() {
        confirm?("恢复戴尔物理直出？", "请先暂停全部播放并关闭音箱。此操作会关闭自动接管，当前选用 DellAudio 的输出将直达显示器，可能以满音量播放。", "已关闭音箱，恢复直出", .directReturn)
    }
    @objc private func autoRoute() {
        let enabled = automatic.state == .on
        automatic.state = model.automatic ? .on : .off
        dispatch?(.automatic(enabled))
    }
    @objc private func autoStart() {
        let on = startup.state == .on
        startup.state = model.startup ? .on : .off
        if !on && (model.usesVirtual || model.active) {
            confirm?("关闭登录时启动？", "转发会暂停，虚拟输出保持静音。若希望恢复戴尔直出，请另行确认。", "暂停并关闭", .startup(false))
        } else { dispatch?(.startup(on)) }
    }
    @objc private func updateSettings() { updates?() }
    @objc private func removeApp() { uninstall?() }
    @objc private func info() { diagnostics?() }
    @objc private func quitApp() {
        if model.usesVirtual {
            confirm?("停止并退出？", "将保持虚拟输出静音。卸载前请在系统声音设置中切到其他输出。", "保持静音并退出", .exit)
        } else { dispatch?(.exit) }
    }
}
