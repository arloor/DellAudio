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
        case .ready,.muted:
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
    private let bypass = NSSwitch()
    private let closeEQ = NSButton()
    private let quit = NSButton()

    override func loadView() {
        let canvas = PanelCanvas(frame: NSRect(x: 0, y: 0, width: 342, height: 406))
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
        let target = NSTextField(labelWithString: "DELL U2725QE")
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
        action(revert, "切回 eqMac", #selector(rollback))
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
        let notification = NSTextField(labelWithString: "系统提示音直通戴尔")
        label(notification, 13, .medium)
        put(notification, 18, 307, 246, 20)
        bypass.target = self
        bypass.action = #selector(alertMode)
        bypass.toolTip = "媒体静音或音量为零时，系统提示音也静音"
        bypass.setAccessibilityLabel("系统提示音直通戴尔")
        put(bypass, 281, 305, 43, 24)
        separator(345)
        let more = NSButton()
        action(more, "连接详情…", #selector(info))
        action(quit, "退出", #selector(quitApp))
        action(closeEQ, "退出 eqMac…", #selector(quitLegacy))
        for b in [more, closeEQ, quit] {
            b.isBordered = false
            b.font = .systemFont(ofSize: 12, weight: .medium)
            b.contentTintColor = .secondaryLabelColor
        }
        more.alignment = .left
        quit.alignment = .right
        put(more, 18, 359, 77, 30)
        put(closeEQ, 97, 359, 91, 30)
        put(quit, 188, 359, 136, 30)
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
        case .muted, .ready, .zero: color = .systemTeal
        case .waiting, .inactive, .held: color = .systemOrange
        case .error: color = .systemRed
        case .other, .off: color = .secondaryLabelColor
        default: color = .controlAccentColor
        }
        badge.color = color
        status.stringValue = m.stage == .off && (!m.eqAvailable || m.independent) ? "未接管" : m.stage.rawValue
        status.textColor = color
        hint.stringValue = m.detail
        hint.toolTip = m.detail
        caption.stringValue = m.active ? (m.level.muted ? "音量 · 已静音" : "音量") :
                              (m.first ? "音量" : "上次音量" + (m.level.muted ? " · 静音" : ""))
        if !volume.tracking || !m.active {
            volume.floatValue = m.level.scalar
            percent.stringValue = m.first && m.stage != .ready ? "—" : m.percentage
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
        revert.title = m.eqAvailable ? "切回 eqMac" : "恢复戴尔直出…"
        bypass.state = m.bypass ? .on : .off
        bypass.isEnabled = m.active || (m.bypass && !m.first && ![.working, .inactive].contains(m.stage))
        closeEQ.isHidden = !m.eqPaused || !m.active
        revert.isEnabled = (m.owns || m.recover) && ![.working, .inactive].contains(m.stage)
        if m.stage == .ready {
            note.stringValue = "请保持媒体暂停，启用后再播放"
        } else if m.unavailable {
            note.stringValue = "未进行接管，请查看连接详情"
        } else if !m.eqAvailable && (m.owns || m.recover) {
            note.stringValue = "直出不受软件音量控制，请先关闭音箱"
        } else if m.owns || m.recover {
            note.stringValue = m.originalMuted ? "切回前请暂停播放 · eqMac 将保持静音" :
                               "切回前请暂停播放 · eqMac 将恢复至 \(m.original)%"
        } else {
            note.stringValue = m.first ? "首次检查不会播放声音" : "恢复前请先暂停播放"
        }
        startup.state = m.startup ? .on : .off
        startup.isEnabled = !m.unavailable && ![.working, .inactive].contains(m.stage)
        quit.title = m.owns || m.recover ? (m.eqAvailable && !m.independent ? "切回 eqMac 并退出" : "停止并退出") : "退出 DellAudio"
        quit.isEnabled = m.stage != .working && m.stage != .inactive
    }

    @objc private func toggle() { dispatch?(.toggleMute) }
    @objc private func change(_ sender: NSSlider) {
        percent.stringValue = "\(Int((sender.doubleValue * 100).rounded()))%"
        dispatch?(.level(sender.floatValue))
    }
    @objc private func mainAction() {
        guard model.canResume else { return }
        if model.recover { rollback() }
        else if model.active || model.stage == .waiting { dispatch?(.pause) }
        else if model.stage == .ready { dispatch?(.audition) }
        else if model.first {
            confirm?("开始静音检查？", "请暂停媒体并将外接音箱调低。检查会绑定原戴尔，将媒体和提示音切到 DellAudio，并暂停已验证的旧音频程序。检查后音量保持为零。", "开始检查", .firstUse)
        } else { dispatch?(.resume) }
    }
    @objc private func alertMode() {
        let enabled = bypass.state == .on
        bypass.state = model.bypass ? .on : .off
        if enabled {
            confirm?("让系统提示音直达戴尔？", "提示音会跳过媒体音量，可能很响。请先调低音箱和系统提示音量。静音或音量为零时会切回虚拟设备，已经开始的声音可能仍会播放。", "开启直通", .bypass(true))
        } else { dispatch?(.bypass(false)) }
    }
    @objc private func quitLegacy() {
        confirm?("退出已暂停的 eqMac？", "请先暂停媒体并关闭音箱。将停止转发并请求 eqMac 正常退出。确认设备状态后可点恢复 DellAudio，仍保留切回 eqMac 的能力。", "退出 eqMac", .quitEQ)
    }
    @objc private func rollback() {
        if model.eqAvailable { dispatch?(.rollback) }
        else {
            confirm?("恢复戴尔物理直出？", "请先暂停全部播放并关闭音箱。媒体和提示音直达显示器，可能以满音量播放。仅在确认外部音量安全后继续。", "已关闭音箱，恢复直出", .directReturn)
        }
    }
    @objc private func autoStart() {
        let on = startup.state == .on
        startup.state = model.startup ? .on : .off
        if !on && model.independent && (model.owns || model.recover || model.active) {
            confirm?("关闭登录时启动？", "转发会暂停，虚拟输出保持静音。若希望恢复戴尔直出，请另行确认。", "暂停并关闭", .startup(false))
        } else if !on && (model.owns || model.recover || model.active) {
            confirm?("关闭登录时启动？", "为避免下次登录后没有声音，将先切回 eqMac。请先暂停媒体并调低外接音箱。", "切回并关闭", .startup(false))
        } else { dispatch?(.startup(on)) }
    }
    @objc private func info() { diagnostics?() }
    @objc private func quitApp() {
        if model.independent && (model.owns || model.recover) {
            confirm?("停止并退出？", "将保持虚拟输出静音。若要卸载，请先回到菜单交还输出。", "保持静音并退出", .exit)
        } else { dispatch?(.exit) }
    }
}
