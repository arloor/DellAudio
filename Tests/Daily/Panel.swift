import AppKit
import Darwin

private final class Backdrop: NSView {
    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

@MainActor
private func visibleDescendants(of root: NSView) -> [NSView] {
    var result: [NSView] = []
    func walk(_ v: NSView) {
        for sub in v.subviews where !sub.isHidden {
            result.append(sub)
            if !(sub is NSControl) { walk(sub) }
        }
    }
    walk(root)
    return result
}

@MainActor
private func allDescendants(of root: NSView) -> [NSView] {
    var result: [NSView] = []
    func walk(_ v: NSView) {
        for sub in v.subviews {
            result.append(sub)
            if !(sub is NSControl) { walk(sub) }
        }
    }
    walk(root)
    return result
}

@main struct PanelCheck {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let panel = AudioPanel()
        panel.versionText = "0.1.0-alpha.1 · 20261230T084250.87676ab"
        var lastReportedSize = NSSize.zero
        panel.onSizeChange = { size in lastReportedSize = size }
        let view = panel.view
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let surface = Backdrop(frame: view.frame)
        surface.addSubview(view)
        window.contentView = surface
        var inputs: [String] = []
        panel.dispatch = { action in inputs.append(String(describing: action)) }
        panel.confirm = { _, _, _, action in inputs.append("confirm \(action)") }
        panel.uninstall = { inputs.append("uninstall") }
        panel.soundSettings = { inputs.append("soundSettings") }

        let sampleDevices: [AlertDevice] = [
            AlertDevice(uid: "com.arloor.dellaudio.output", name: "\(Build.targetName) (DellAudio)", kind: .virtual),
            AlertDevice(uid: "fixture.dell", name: Build.targetName, kind: .display),
            AlertDevice(uid: "fixture.builtin", name: "MacBook Pro 扬声器", kind: .foreign),
            AlertDevice(uid: "fixture.phones", name: "外置耳机", kind: .foreign),
        ]

        let modes: [(Stage, String)] = [
            (.live, "媒体 · 48 kHz · 立体声"),
            (.waiting, "保持选中 DellAudio，原戴尔重连后自动恢复"),
            (.muted, "媒体 · 48 kHz · 立体声"),
            (.off, "请在系统声音设置中选择 \(Build.targetName) (DellAudio) 作为输出"),
            (.held, "转发已停止，保留音量和静音设置"),
            (.working, "正在核对设备与路由"),
            (.inactive, "只在已绑定用户的前台登录会话运行"),
            (.other, "已停止转发，重新选择 DellAudio 后自动恢复"),
            (.error, "输出切换过快，本次未接管。戴尔正在直出，请手动重试。"),
            (.zero, "媒体 · 48 kHz · 立体声")
        ]
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.backgroundColor = .windowBackgroundColor
            for (i, pair) in modes.enumerated() {
                let (stage, description) = pair
                let icon = displayIcon(stage)
                precondition(icon.isTemplate && icon.size == NSSize(width: 22, height: 18) && icon.tiffRepresentation != nil)
                var m = MenuState()
                m.stage = stage
                m.detail = description
                m.active = stage == .live || stage == .muted || stage == .zero
                m.startup = true
                m.bypass = false
                m.usesVirtual = ![.other, .off].contains(stage)
                m.alerts = stage == .muted ? .display : (m.active ? .virtual : .foreign)
                m.alertUID = m.alerts == .virtual ? "com.arloor.dellaudio.output" : (m.alerts == .display ? "fixture.dell" : "fixture.builtin")
                m.alertName = m.alerts == .display ? Build.targetName : (m.alerts == .virtual ? "DellAudio" : "MacBook Pro 扬声器")
                m.alertDevices = sampleDevices
                m.first = stage == .off
                m.level = m.first ? Level(scalar: 0.05, muted: false) : Level(scalar: stage == .zero ? 0 : 0.375, muted: stage == .muted)
                m.canResume = ![.inactive, .working, .off].contains(stage)
                panel.model = m
                surface.frame = view.bounds
                window.setContentSize(view.bounds.size)
                window.displayIfNeeded()
                let visible = visibleDescendants(of: view)
                let fields = visible.compactMap { $0 as? NSTextField }
                precondition(fields.contains { $0.stringValue.hasPrefix(Build.targetName) })
                if m.isDellDirectMode {
                    precondition(fields.contains { $0.stringValue == "受管直通" })
                } else {
                    precondition(fields.contains {
                        $0.stringValue == m.alertDescription && $0.intrinsicContentSize.width <= $0.frame.width + 2
                    })
                }
                let buttons = visible.compactMap { $0 as? NSButton }
                let expectRecovery = stage == .error || stage == .held
                let recoveryTitle = stage == .error ? "重试连接" : "恢复连接"
                let recovery = buttons.first { $0.title == recoveryTitle }
                precondition((recovery != nil) == expectRecovery)
                precondition(!buttons.contains { $0.title.contains("暂停") || $0.title.contains("恢复戴尔直出") })
                let slider = visible.compactMap { $0 as? NSSlider }.first!
                let speaker = buttons.first { $0.accessibilityLabel() == "静音" || $0.accessibilityLabel() == "解除静音" }!
                precondition(slider.isEnabled == m.active && speaker.isEnabled == m.active)
                let allSwitches = allDescendants(of: view).compactMap { $0 as? NSSwitch }
                precondition(allSwitches.count == 3 && allSwitches[1].isEnabled == ![.working, .inactive].contains(stage))
                let picker = visible.compactMap { $0 as? NSPopUpButton }.first!
                precondition(picker.isEnabled == ![.working, .inactive].contains(stage))
                for b in buttons where !b.title.isEmpty && !(b is NSPopUpButton) {
                    if b.intrinsicContentSize.width > b.frame.width + 2 {
                        print("OVERFLOW", b.title, b.intrinsicContentSize.width, b.frame.width)
                        exit(2)
                    }
                }
                for v in visible {
                    if let parent = v.superview {
                        precondition(parent.bounds.insetBy(dx: -1, dy: -1).contains(v.frame),
                                     "child \(v.frame) outside parent \(parent.bounds)")
                    }
                }
                if !dark {
                    if let recovery, recovery.isEnabled { _ = recovery.sendAction(recovery.action, to: recovery.target) }
                    if m.active { _ = speaker.sendAction(speaker.action, to: speaker.target) }
                }
                guard let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { exit(3) }
                surface.cacheDisplay(in: surface.bounds, to: rep)
                let file = "build/tests/panel-\(i)-\(dark ? "dark" : "light").png"
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
            }

            // Render inline details subview screenshot with realistic counters
            var detailModel = MenuState()
            detailModel.stage = .live
            detailModel.detail = "系统提示音直达戴尔 · 独立音量"
            detailModel.active = true
            detailModel.startup = true
            detailModel.usesVirtual = true
            detailModel.alerts = .display
            detailModel.alertUID = "fixture.dell"
            detailModel.alertName = Build.targetName
            detailModel.bypass = true
            detailModel.alertDevices = sampleDevices
            detailModel.level = Level(scalar: 0.75, muted: false)
            detailModel.physicalFrames = 512
            detailModel.stats = RenderStats(frames: 72_014_874, underruns: 11, resets: 0, discarded: 3439, clipped: 0, invalid: 0, idle: false)
            panel.model = detailModel
            panel.showDetails()
            precondition(lastReportedSize == view.bounds.size)
            surface.frame = view.bounds
            window.setContentSize(view.bounds.size)
            window.displayIfNeeded()
            let detailVisible = visibleDescendants(of: view)
            let detailFields = detailVisible.compactMap { $0 as? NSTextField }
            precondition(detailFields.contains { $0.stringValue == "72.0M" })
            precondition(detailFields.contains { $0.stringValue == "3,439" })
            precondition(detailFields.contains { $0.stringValue == "v0.1.0-alpha.1 (87676ab)" })
            for v in detailVisible {
                if let p = v.superview {
                    precondition(p.bounds.insetBy(dx: -1, dy: -1).contains(v.frame),
                                 "details child \(v.frame) outside parent \(p.bounds)")
                }
            }
            let detailsRep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: detailsRep)
            try detailsRep.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: "build/tests/panel-details-\(dark ? "dark" : "light").png")
            )
            panel.showMain()
            precondition(lastReportedSize == view.bounds.size)
        }

        let expected = ["toggleMute", "toggleMute", "resume", "resume", "toggleMute"]
        if inputs != expected { print(inputs); exit(1) }

        // Test switches and alert device picker interactions + screenshots of expanded cards
        var state = MenuState()
        state.stage = .live
        state.detail = "媒体 · 48 kHz · 立体声"
        state.active = true
        state.startup = true
        state.usesVirtual = true
        state.level = Level(scalar: 0.38, muted: false)
        state.alerts = .foreign
        state.alertUID = "fixture.builtin"
        state.alertName = "MacBook Pro 扬声器"
        state.alertDevices = sampleDevices
        panel.model = state

        let controls = allDescendants(of: view).compactMap { $0 as? NSSwitch }
        let automatic = controls[1]
        precondition(automatic.state == .on && automatic.isEnabled)
        automatic.state = .off
        _ = automatic.sendAction(automatic.action, to: automatic.target)
        precondition(inputs.last == "automatic(false)" && automatic.state == .on)
        state.automatic = false
        panel.model = state
        precondition(automatic.state == .off)
        automatic.state = .on
        _ = automatic.sendAction(automatic.action, to: automatic.target)
        precondition(inputs.last == "automatic(true)" && automatic.state == .off)

        let picker = allDescendants(of: view).compactMap { $0 as? NSPopUpButton }.first!
        // 1. Switch to non-Dell headphones directly (no confirm modal)
        picker.selectItem(withTitle: "外置耳机")
        precondition(picker.titleOfSelectedItem == "外置耳机")
        _ = picker.sendAction(picker.action, to: picker.target)
        precondition(inputs.last == "selectAlertDevice(\"fixture.phones\")")

        // 2. Switch to Dell direct (must ask confirmation for loud volume risk)
        let directTitle = "\(Build.targetName)（直通）"
        picker.selectItem(withTitle: directTitle)
        precondition(picker.titleOfSelectedItem == directTitle)
        _ = picker.sendAction(picker.action, to: picker.target)
        precondition(inputs.last == "confirm selectAlertDevice(\"fixture.dell\")")

        // 3. Switch to DellAudio (immediate takeover + auto-displays takeover notice card)
        picker.selectItem(withTitle: "DellAudio（接管）")
        precondition(picker.titleOfSelectedItem == "DellAudio（接管）")
        _ = picker.sendAction(picker.action, to: picker.target)
        precondition(inputs.last == "selectAlertDevice(\"com.arloor.dellaudio.output\")")
        state.alerts = .virtual
        state.alertUID = "com.arloor.dellaudio.output"
        state.alertName = "DellAudio"
        panel.model = state
        window.appearance = NSAppearance(named: .aqua)
        surface.frame = view.bounds
        window.setContentSize(view.bounds.size)
        window.displayIfNeeded()
        precondition(visibleDescendants(of: view).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue.contains("已由 DellAudio 接管系统提示音")
        })
        let takeoverRep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
        surface.cacheDisplay(in: surface.bounds, to: takeoverRep)
        try takeoverRep.representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "build/tests/panel-alert-takeover-light.png")
        )

        // 4. Toggle info button to expand mode comparison card and capture light + dark screenshots
        let infoBtn = allDescendants(of: view).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "系统提示音模式说明"
        }!
        _ = infoBtn.sendAction(infoBtn.action, to: infoBtn.target)
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            surface.frame = view.bounds
            window.setContentSize(view.bounds.size)
            window.displayIfNeeded()
            let visible = visibleDescendants(of: view)
            precondition(visible.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "接管与直通的区别" })
            for v in visible {
                if let p = v.superview {
                    precondition(p.bounds.insetBy(dx: -1, dy: -1).contains(v.frame),
                                 "help child \(v.frame) outside parent \(p.bounds)")
                }
            }
            let helpRep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: helpRep)
            try helpRep.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: "build/tests/panel-alert-help-\(dark ? "dark" : "light").png")
            )
        }

        // Close help box before capturing compact managed-direct state
        _ = infoBtn.sendAction(infoBtn.action, to: infoBtn.target)

        // 5. Managed direct sub-row: unmanaged (system settings) vs managed (DellAudio)
        let managedSwitch = controls[2]
        state.alerts = .display
        state.alertUID = "fixture.dell"
        state.alertName = Build.targetName
        state.bypass = false
        state.level = Level(scalar: 0.75, muted: false)
        panel.model = state
        surface.frame = view.bounds
        window.setContentSize(view.bounds.size)
        window.displayIfNeeded()
        precondition(visibleDescendants(of: view).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "受管直通"
        })
        precondition(visibleDescendants(of: view).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "系统直通 · 不跟随媒体静音"
        })
        precondition(managedSwitch.state == .off && managedSwitch.isEnabled)
        managedSwitch.state = .on
        _ = managedSwitch.sendAction(managedSwitch.action, to: managedSwitch.target)
        precondition(inputs.last == "managedDirect(true)" && managedSwitch.state == .off)

        state.bypass = true
        panel.model = state
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            surface.frame = view.bounds
            window.setContentSize(view.bounds.size)
            window.displayIfNeeded()
            precondition(visibleDescendants(of: view).compactMap { $0 as? NSTextField }.contains {
                $0.stringValue == "跟随媒体静音，掉线自动收回"
            })
            precondition(managedSwitch.state == .on && managedSwitch.isEnabled)
            let sw0 = controls[0].convert(controls[0].bounds, to: view).maxX
            let sw1 = controls[1].convert(controls[1].bounds, to: view).maxX
            let sw2 = controls[2].convert(controls[2].bounds, to: view).maxX
            precondition(abs(sw0 - sw1) < 0.5 && abs(sw1 - sw2) < 0.5, "switches misaligned: \(sw0), \(sw1), \(sw2)")
            let managedRep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: managedRep)
            try managedRep.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: "build/tests/panel-managed-direct-\(dark ? "dark" : "light").png")
            )
        }
        managedSwitch.state = .off
        _ = managedSwitch.sendAction(managedSwitch.action, to: managedSwitch.target)
        precondition(inputs.last == "managedDirect(false)" && managedSwitch.state == .on)

        // 6. Open system sound settings via menu item
        picker.selectItem(withTitle: "系统声音设置…")
        precondition(picker.titleOfSelectedItem == "系统声音设置…")
        _ = picker.sendAction(picker.action, to: picker.target)
        precondition(inputs.last == "soundSettings")

        // 7. Uninstall button now lives in Details subview
        panel.showDetails()
        let remove = visibleDescendants(of: view).compactMap { $0 as? NSButton }.first { $0.title == "卸载…" }!
        _ = remove.sendAction(remove.action, to: remove.target)
        precondition(inputs.last == "uninstall")
        precondition(!window.isVisible)
        print("PASS 26 native panels (incl. alert picker, takeover notice, mode comparison, details) • light and dark • no visible windows")
    }
}
