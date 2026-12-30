import Foundation
import CoreAudio

// A single serial queue owns all writes. No API permits writing a microphone,
// changing format, or setting controls on built-in, headphones or the display.
final class ControlPlane {
    let base: Baseline
    let hal: Hardware
    init(_ baseline: Baseline, _ hardware: Hardware) {
        base = baseline
        hal = hardware
    }

    private(set) var directSession: UInt32?
    func scene(_ snap: Inventory, login: UInt32) -> Scene {
        var s = snap.scene(base, login: login)
        s.direct = directSession == login && s.alerts == .display
        return s
    }
    func current() -> Scene { scene(hal.inventory(), login: hal.login()) }

    // Only change the media default. Binding and unmuting still require the
    // normal stable virtual route, never the result of the setter alone.
    func takeOver(_ link: Link) throws {
        let before = current()
        try ensure(before.canTakeOver && before.link == link, "设备已变化，取消自动接管")
        try hal.write(object: systemID, uid: virtualUID, key: defaultKey, scope: global,
                      bits: link.virtual, takingOver: link)
        try readback {
            let s = self.current()
            return s.link != link || s.output != .display
        }
        let after = current()
        try ensure(after.link == link && after.available, "输出已变化，自动接管未完成")
    }

    // The display may already be gone, so this path must not require a Link.
    // Only a managed route can reclaim a system-selected fallback.
    func parkManagedAlerts(session: UInt32) throws {
        let snap = hal.inventory()
        try ensure(session != 0 && hal.login() == session && snap.dOut == virtualUID,
                   "提示音回收前媒体设备或登录会话已改变")
        guard let v = snap.unique(virtualUID), v.isDriver else {
            throw DailyFailure.reason("提示音未受控，虚拟设备不可用")
        }
        if snap.sOut != virtualUID {
            try hal.write(object: systemID, uid: virtualUID, key: systemKey, scope: global,
                          bits: v.id, recoveringAlerts: session)
            try readback { self.hal.inventory().sOut == virtualUID }
        }
        directSession = nil
    }

    // Only this serial executor writes sOut. Recover through the virtual device
    // before considering direct output; recheck the binding and mute afterwards.
    func notifications(link: Link, level: Level) throws {
        var s = current()
        try ensure(s.link == link && s.routed && s.available, "提示音未受控，设备已改变")
        if level.quiet || s.controls?.quiet != false {
            try parkManagedAlerts(session: link.session)
            return
        }
        if s.alerts == .display {
            // Adopt the already selected physical endpoint without bouncing
            // through the virtual device or interrupting an alert.
            directSession = link.session
            return
        }
        if s.alerts != .virtual {
            try parkManagedAlerts(session: link.session)
            s = current()
            try ensure(s.available && s.link == link, "提示音未受控，设备已改变")
            if s.controls?.quiet != false { return }
        }
        try ensure(s.alerts == .virtual, "提示音回收后路由再次改变")
        try ensure(s.controls == level, "提示音切换前音量已变化")
        directSession = link.session
        do {
            try hal.write(object: systemID, uid: base.targetUID, key: systemKey,
                          scope: global, bits: link.physical)
            try readback {
                let after = self.current()
                return after.direct || after.controls?.quiet != false || after.link != link ||
                       after.output != .virtual || after.alerts != .virtual
            }
            let confirmed = current()
            try ensure(confirmed.link == link && confirmed.direct && confirmed.routed,
                       "提示音未受控，请检查系统声音设置")
            if confirmed.controls?.quiet != false { try retractNotifications() }
        } catch {
            try? retractNotifications()
            throw DailyFailure.reason("提示音未受控，已停止转发。请检查系统声音设置")
        }
    }

    // Outside managed recovery, only retract our own direct route or an
    // explicitly confirmed menu change. Never follow a switch to other media.
    func retractNotifications(manual link: Link? = nil) throws {
        guard let session = directSession ?? link?.session else { return }
        let snap = hal.inventory()
        guard snap.sOut == base.targetUID else {
            directSession = nil
            return
        }
        let login = hal.login()
        if let link {
            let s = scene(snap, login: login)
            try ensure(s.available && s.link == link && s.alerts == .display, "提示音或媒体设备已改变")
        }
        guard session == login, let v = snap.unique(virtualUID), v.isDriver else {
            throw DailyFailure.reason("提示音未受控，虚拟设备或会话不可用")
        }
        do {
            try hal.write(object: systemID, uid: virtualUID, key: systemKey, scope: global, bits: v.id)
            try readback { self.hal.inventory().sOut == virtualUID }
            directSession = nil
        } catch {
            throw DailyFailure.reason("提示音未受控，请检查系统提示音输出")
        }
    }

    // Explicit user choice from the menu: route macOS system alerts to any live
    // output device (DellAudio virtual, bound Dell direct, or another speaker/headset).
    // Never touches the media default output, microphone, or any device's volume.
    func selectAlertDevice(_ uid: String) throws {
        let snap = hal.inventory()
        guard hal.login() != 0, !uid.isEmpty, let dest = snap.unique(uid) else {
            throw DailyFailure.reason("所选提示音设备不可用，请重试")
        }
        if uid == virtualUID {
            try ensure(dest.isDriver, "DellAudio 虚拟设备尚未就绪")
        }
        if snap.sOut == uid {
            if uid != base.targetUID { directSession = nil }
            return
        }
        try hal.write(object: systemID, uid: uid, key: systemKey, scope: global, bits: dest.id, explicitAlert: true)
        try readback { self.hal.inventory().sOut == uid }
        if uid != base.targetUID { directSession = nil }
    }

    // Release managed direct protection while keeping the alert route on the
    // physical Dell display (unmanaged direct, equivalent to macOS Sound Settings).
    func releaseManagedDirect() throws {
        let snap = hal.inventory()
        directSession = nil
        if snap.sOut == virtualUID {
            try selectAlertDevice(base.targetUID)
        }
    }

    private func readback(_ expectation: () -> Bool) throws {
        for _ in 0..<35 {
            if expectation() { return }
            usleep(12_000)
        }
        throw DailyFailure.reason("音频状态回读超时，已保持停止")
    }

    private func set(_ uid: String, id: UInt32, key: UInt32, value: UInt32, active: Link?) throws {
        let snap = hal.inventory()
        let login = hal.login()
        guard login != 0, let d = snap.unique(uid), d.id == id, d.isDriver,
              key == volumeKey || key == muteKey else { throw DailyFailure.reason("不能改动受保护设备") }
        if let active {
            let s = scene(snap, login: login)
            try ensure(active == s.link && s.routed, "设备已切换，取消写入")
        }
        if key == muteKey && value == 0 {
            try ensure(snap.dOut == uid && active != nil, "拒绝对非当前设备解除静音")
        }
        try hal.write(object: id, uid: uid, key: key, scope: output, bits: value)
        try readback {
            let after = hal.inventory().unique(uid)
            guard after?.id == id, let level = after?.level else { return false }
            return key == muteKey ? level.muted == (value != 0) :
                   level.scalar == Float(bitPattern: value)
        }
    }

    func silence() throws {
        guard let v = hal.inventory().unique(virtualUID), v.isDriver else {
            throw DailyFailure.reason("虚拟设备尚未就绪")
        }
        if v.muted != true { try set(virtualUID, id: v.id, key: muteKey, value: 1, active: nil) }
        if v.scalar != 0 { try set(virtualUID, id: v.id, key: volumeKey, value: 0, active: nil) }
        if hal.inventory().unique(virtualUID)?.muted != true {
            try set(virtualUID, id: v.id, key: muteKey, value: 1, active: nil)
        }
        try ensure(hal.inventory().unique(virtualUID)?.level == .safe, "静音保护未确认")
    }

    func prepare(_ expected: Scene, link: Link) throws {
        let s = current()
        try ensure(s.sameMedia(as: expected) && s.link == link && s.available, "当前输出已变化")
        try silence()
        let final = current()
        try ensure(final.routed && final.controls == .safe && final.link == link, "未能确认静音连接")
    }

    func apply(_ value: Level, to link: Link, replacing prior: Level) throws {
        let s = current()
        try ensure(s.routed && s.link == link && s.controls == prior && value.valid, "音量或设备已变化")
        if value.muted && !prior.muted {
            try set(virtualUID, id: link.virtual, key: muteKey, value: 1, active: link)
        }
        if prior.scalar != value.scalar {
            try set(virtualUID, id: link.virtual, key: volumeKey, value: value.scalar.bitPattern, active: link)
        }
        let read = current()
        try ensure(read.link == link && read.routed && read.controls?.scalar == value.scalar,
                   "音量未得到确认")
        if read.controls?.muted != value.muted {
            try set(virtualUID, id: link.virtual, key: muteKey, value: value.muted ? 1 : 0, active: link)
        }
        let end = current()
        try ensure(end.routed && end.link == link && end.controls == value, "控件已改变")
    }

    // Called only after an explicit warning that direct output has no
    // software gain. Never use physical output for error recovery.
    func restoreDisplay() throws {
        try retractNotifications()
        let before = hal.inventory()
        if before.dOut == virtualUID || before.sOut == virtualUID { try silence() }
        for key in [defaultKey, systemKey] {
            let snap = hal.inventory()
            let previous = key == defaultKey ? snap.dOut : snap.sOut
            guard previous == virtualUID else { continue }
            guard hal.login() != 0, let d = snap.unique(base.targetUID), d.eligible(for: Build.targetName),
                  snap.unique(virtualUID)?.level == .safe else {
                throw DailyFailure.reason("原戴尔离线或静音未确认，已取消直出")
            }
            try hal.write(object: systemID, uid: base.targetUID, key: key, scope: global, bits: d.id)
            try readback {
                let after = self.hal.inventory()
                return (key == defaultKey ? after.dOut : after.sOut) == self.base.targetUID
            }
        }
        let final = hal.inventory()
        try ensure(final.dOut != virtualUID && final.sOut != virtualUID, "未能恢复原输出")
    }
}
