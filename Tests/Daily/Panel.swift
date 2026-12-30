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
        let modes: [(Stage, String)] = [(.live,"媒体与提示音 · 48 kHz · 立体声"),(.waiting,"重新接入同一台戴尔后自动恢复"),
                                        (.ready,"已绑定原戴尔，当前静音且增益为零"),(.muted,"媒体与提示音 · 48 kHz · 立体声"),
                                        (.available,"先验证静音连接，再由你开启声音"),(.off,"已恢复 eqMac 和旧登录服务"),
                                        (.held,"转发已停止，保留音量和静音设置"),(.working,"等待 KVM 切换稳定"),
                                        (.inactive,"只在已绑定用户的前台登录会话运行"),(.other,"保留你选择的设备，不自动抢回输出"),
                                        (.error,"检查已过期或设备发生变化，请重新进行静音检查"),
                                        (.zero,"媒体与提示音 · 48 kHz · 立体声")]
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
                m.eqPaused = m.active
                m.bypass = stage == .muted
                m.original = 51
                m.owns = ![.available,.off].contains(stage)
                m.first = stage == .available || stage == .ready
                m.level = m.first ? .safe : Level(scalar: stage == .zero ? 0 : 0.375, muted: stage == .muted)
                m.canResume = ![.inactive,.working].contains(stage)
                m.recover = stage == .error
                panel.model = m
                window.displayIfNeeded()
                let buttons = view.subviews.compactMap { $0 as? NSButton }
                let primary = buttons.first { $0.title == m.primary }!
                let rollback = buttons.first { $0.title == "切回 eqMac" }!
                let slider = view.subviews.compactMap { $0 as? NSSlider }.first!
                let speaker = buttons.first { $0.image != nil }!
                precondition(primary.isEnabled == m.canResume && slider.isEnabled == m.active && speaker.isEnabled == m.active)
                precondition(rollback.isEnabled == (m.owns && stage != .working && stage != .inactive))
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
        let expected = ["pause", "toggleMute", "rollback", "pause", "audition", "pause", "toggleMute", "confirm firstUse",
                        "resume", "resume", "resume", "rollback", "pause", "toggleMute"]
        if inputs != expected { print(inputs); exit(1) }
        var independent = MenuState()
        independent.stage = .live
        independent.active = true
        independent.eqAvailable = false
        independent.independent = true
        independent.owns = true
        panel.model = independent
        let controls = view.subviews.compactMap { $0 as? NSSwitch }
        precondition(controls.count == 2)
        let alerts = controls[1]
        alerts.state = .on
        _ = alerts.sendAction(alerts.action, to: alerts.target)
        precondition(inputs.last == "confirm bypass(true)" && alerts.state == .off)
        let direct = view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "恢复戴尔直出…" }!
        _ = direct.sendAction(direct.action, to: direct.target)
        precondition(inputs.last == "confirm directReturn")
        precondition(!window.isVisible)
        print("PASS 24 native panels • light and dark • control state, button routing and containment • no visible windows")
    }
}
