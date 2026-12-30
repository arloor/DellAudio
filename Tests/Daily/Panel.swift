import AppKit
import Darwin

private final class Backdrop: NSView {
    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

@main struct PanelCheck {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let panel = AudioPanel()
        let view = panel.view
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let surface = Backdrop(frame: view.frame)
        surface.addSubview(view)
        window.contentView = surface
        var inputs: [String] = []
        panel.dispatch = { action in inputs.append(String(describing: action)) }
        panel.confirm = { _,_,_, action in inputs.append("confirm \(action)") }
        panel.uninstall = { inputs.append("uninstall") }
        panel.soundSettings = { inputs.append("soundSettings") }
        let modes: [(Stage, String)] = [(.live,"媒体 · 48 kHz · 立体声"),(.waiting,"保持选中 DellAudio，原戴尔重连后自动恢复"),
                                        (.muted,"媒体 · 48 kHz · 立体声"),
                                        (.off,"请在系统声音设置中选择 \(Build.targetName) (DellAudio) 作为输出"),
                                        (.held,"转发已停止，保留音量和静音设置"),(.working,"正在核对设备与路由"),
                                        (.inactive,"只在已绑定用户的前台登录会话运行"),(.other,"已停止转发，重新选择 DellAudio 后自动恢复"),
                                        (.error,"输出切换过快，本次未接管。戴尔正在直出，请手动重试。"),
                                        (.zero,"媒体 · 48 kHz · 立体声")]
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.backgroundColor = .windowBackgroundColor
            for (i,pair) in modes.enumerated() {
                let (stage, description) = pair
                let icon = displayIcon(stage)
                precondition(icon.isTemplate && icon.size == NSSize(width:22,height:18) && icon.tiffRepresentation != nil)
                var m = MenuState()
                m.stage = stage
                m.detail = description
                m.active = stage == .live || stage == .muted || stage == .zero
                m.startup = true
                m.bypass = false
                m.usesVirtual = ![.other,.off].contains(stage)
                m.alerts = stage == .muted ? .display : (m.active ? .virtual : .foreign)
                m.alertName = m.alerts == .display ? Build.targetName : "MacBook Pro 扬声器"
                m.first = stage == .off
                m.level = m.first ? Level(scalar: 0.05, muted: false) : Level(scalar: stage == .zero ? 0 : 0.375, muted: stage == .muted)
                m.canResume = ![.inactive,.working,.off].contains(stage)
                panel.model = m
                window.displayIfNeeded()
                precondition(view.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == Build.targetName })
                precondition(view.subviews.compactMap { $0 as? NSTextField }.contains {
                    $0.stringValue == m.alertDescription && $0.intrinsicContentSize.width <= $0.frame.width + 1
                })
                let buttons = view.subviews.compactMap { $0 as? NSButton }
                let primary = buttons.first { $0.title == m.primary }!
                let rollback = buttons.first { $0.title == "恢复戴尔直出…" }!
                let slider = view.subviews.compactMap { $0 as? NSSlider }.first!
                let speaker = buttons.first { $0.image != nil }!
                precondition(primary.isEnabled == m.canResume && slider.isEnabled == m.active && speaker.isEnabled == m.active)
                precondition(rollback.isEnabled == (m.usesVirtual && stage != .working && stage != .inactive))
                let switches = view.subviews.compactMap { $0 as? NSSwitch }
                precondition(switches.count == 3 && switches[1].isEnabled == ![.working, .inactive].contains(stage))
                for b in buttons where !b.title.isEmpty {
                    if b.intrinsicContentSize.width > b.frame.width + 1 {
                        print("OVERFLOW", b.title, b.intrinsicContentSize.width, b.frame.width)
                        exit(2)
                    }
                }
                for v in view.subviews { precondition(view.bounds.contains(v.frame)) }
                if !dark {
                    if primary.isEnabled { _ = primary.sendAction(primary.action, to: primary.target) }
                    if m.active { _ = speaker.sendAction(speaker.action, to: speaker.target) }
                    if i == 0 { _ = rollback.sendAction(rollback.action, to: rollback.target) }
                }
                guard let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { exit(3) }
                surface.cacheDisplay(in: surface.bounds, to: rep)
                let file = "build/tests/panel-\(i)-\(dark ? "dark" : "light").png"
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath:file))
            }
        }
        let expected = ["pause", "toggleMute", "confirm directReturn", "pause", "pause", "toggleMute",
                        "resume", "pause", "resume", "pause", "toggleMute"]
        if inputs != expected { print(inputs); exit(1) }
        var independent = MenuState()
        independent.stage = .live
        independent.active = true
        independent.alerts = .virtual
        independent.usesVirtual = true
        panel.model = independent
        let controls = view.subviews.compactMap { $0 as? NSSwitch }
        let automatic = controls[1]
        precondition(automatic.state == .on && automatic.isEnabled)
        automatic.state = .off
        _ = automatic.sendAction(automatic.action, to: automatic.target)
        precondition(inputs.last == "automatic(false)" && automatic.state == .on)
        independent.automatic = false
        panel.model = independent
        precondition(automatic.state == .off)
        automatic.state = .on
        _ = automatic.sendAction(automatic.action, to: automatic.target)
        precondition(inputs.last == "automatic(true)" && automatic.state == .off)
        independent.unavailable = true
        panel.model = independent
        precondition(!automatic.isEnabled)
        independent.unavailable = false
        panel.model = independent
        let alerts = controls[2]
        let settings = view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "声音设置…" }!
        precondition(alerts.isEnabled && alerts.state == .off && settings.isHidden)
        independent.alerts = .foreign
        independent.alertName = "Wireless Headphones " + String(repeating: "A", count: 60)
        panel.model = independent
        precondition(!alerts.isEnabled && alerts.isHidden && !settings.isHidden && settings.isEnabled)
        precondition(view.subviews.contains { $0.toolTip?.contains(independent.alertName) == true })
        _ = settings.sendAction(settings.action, to: settings.target)
        precondition(inputs.last == "soundSettings")
        independent.alerts = .display
        independent.alertName = Build.targetName
        panel.model = independent
        precondition(alerts.isEnabled && alerts.state == .on && settings.isHidden)
        alerts.state = .off
        _ = alerts.sendAction(alerts.action, to: alerts.target)
        precondition(inputs.last == "bypass(false)" && alerts.state == .on)
        independent.alerts = .virtual
        panel.model = independent
        alerts.state = .on
        _ = alerts.sendAction(alerts.action, to: alerts.target)
        precondition(inputs.last == "confirm bypass(true)" && alerts.state == .off)
        let direct = view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "恢复戴尔直出…" }!
        _ = direct.sendAction(direct.action, to: direct.target)
        precondition(inputs.last == "confirm directReturn")
        let remove = view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "卸载…" }!
        _ = remove.sendAction(remove.action, to: remove.target)
        precondition(inputs.last == "uninstall")
        precondition(!window.isVisible)
        print("PASS 20 native panels • light and dark • control state, button routing and containment • no visible windows")
    }
}
