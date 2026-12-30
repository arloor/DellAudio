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

    // Only this serial executor writes sOut. Never issue an outstanding
    // delayed "enable" that could run after a new mute or route event.
    func notifications(direct: Bool, link: Link, level: Level) throws {
        let snap = hal.inventory()
        let s = scene(snap, login: hal.login())
        try ensure(s.link == link && s.routed && s.available, "提示音未受控，设备已改变")
        if !direct || level.quiet || s.controls?.quiet != false {
            try retractNotifications()
            return
        }
        if s.direct { return }
        try ensure(s.alerts == .virtual && s.controls == level, "提示音切换前音量已变化")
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

    func retractNotifications() throws {
        guard let session = directSession else { return }
        let snap = hal.inventory()
        guard snap.sOut == base.targetUID else {
            directSession = nil
            return
        }
        guard session == hal.login(), let v = snap.unique(virtualUID), v.isDriver else {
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

    private func readback(_ expectation: () -> Bool) throws {
        for _ in 0..<35 {
            if expectation() { return }
            usleep(12_000)
        }
        throw DailyFailure.reason("音频状态回读超时，已保持停止")
    }

    private func set(_ uid: String, id: UInt32, key: UInt32, value: UInt32, active: Link?,
                     allowLegacy: Bool = false) throws {
        let snap = hal.inventory()
        let login = hal.login()
        guard login != 0, let d = snap.unique(uid), d.id == id, d.level != nil,
              (d.isDriver || (allowLegacy && uid == base.eqUID && d.name == "DELL U2725QE (eqMac)")),
              key == volumeKey || key == muteKey else { throw DailyFailure.reason("不能改动受保护设备") }
        if let active {
            let s = scene(snap, login: login)
            try ensure(active == s.link && s.routed, "设备已切换，取消写入")
        }
        if key == muteKey && value == 0 {
            try ensure(snap.dOut == uid && (active != nil || allowLegacy), "拒绝对非当前设备解除静音")
        }
        try hal.write(object: id, uid: uid, key: key, scope: output, bits: value)
        try readback {
            let after = hal.inventory().unique(uid)
            guard after?.id == id, let level = after?.level else { return false }
            return key == muteKey ? level.muted == (value != 0) :
                   (allowLegacy ? abs(level.scalar - Float(bitPattern: value)) < 0.002 :
                    level.scalar == Float(bitPattern: value))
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

    private func select(_ key: UInt32, _ uid: String, from prior: String, link: Link?) throws {
        let snap = hal.inventory()
        let login = hal.login()
        let now = key == defaultKey ? snap.dOut : snap.sOut
        guard login != 0, now == prior, let d = snap.unique(uid),
              key == defaultKey || key == systemKey else { throw DailyFailure.reason("系统已改变输出") }
        if let link {
            let s = snap.scene(base, login: login)
            try ensure(uid == virtualUID && d.isDriver && s.link == link && s.available && s.controls == .safe,
                       "接管前设备或音量已变化")
        } else {
            try ensure(prior == virtualUID || (key == systemKey && prior == base.eqUID),
                       "保留手动选择的输出")
            try ensure(snap.unique(base.targetUID)?.eligible == true, "请接回原戴尔后重试")
            try ensure((key == defaultKey && uid == base.eqUID && d.name == "DELL U2725QE (eqMac)" &&
                        d.muted == true) || (key == systemKey && uid == base.targetUID && d.eligible),
                       "回滚目标不符")
        }
        if now == uid { return }
        try hal.write(object: systemID, uid: uid, key: key, scope: global, bits: d.id)
        try readback {
            let after = hal.inventory()
            return (key == defaultKey ? after.dOut : after.sOut) == uid
        }
    }

    func take(_ expected: Scene, link: Link) throws {
        let before = hal.inventory()
        let s = scene(before, login: hal.login())
        try ensure(s == expected && s.link == link && s.available, "切换期间设备已变化")
        try silence()
        try select(systemKey, virtualUID, from: before.sOut, link: link)
        directSession = nil
        // macOS may also move the default when the two outputs followed each other.
        let after = hal.inventory()
        try ensure(after.sOut == virtualUID && (after.dOut == before.dOut || after.dOut == virtualUID),
                   "默认输出被其他程序修改")
        try select(defaultKey, virtualUID, from: after.dOut, link: link)
        let final = current()
        try ensure(final.routed && final.controls == .safe && final.link == link, "未能静音接管")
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
        if before.dOut == virtualUID { try silence() }
        for key in [defaultKey, systemKey] {
            let snap = hal.inventory()
            let previous = key == defaultKey ? snap.dOut : snap.sOut
            guard previous == virtualUID else { continue }
            guard hal.login() != 0, let d = snap.unique(base.targetUID), d.eligible,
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

    // A suspended eqMac may reclaim its endpoint immediately on SIGCONT.
    // Mute that endpoint first if the old virtual driver is still visible.
    func prepareLegacy() throws {
        let before = hal.inventory()
        try ensure(before.dOut == virtualUID && before.unique(virtualUID)?.level == .safe &&
                   before.unique(base.targetUID)?.eligible == true, "切回前路由已变化，请检查设备")
        guard let eq = before.unique(base.eqUID) else { return }
        try ensure(eq.name == "DELL U2725QE (eqMac)" && eq.level != nil, "eqMac 设备身份已变化")
        if eq.muted != true {
            try set(base.eqUID, id: eq.id, key: muteKey, value: 1, active: nil, allowLegacy: true)
        }
    }

    func restoreLegacy(level: Level? = nil, ownedMedia: Bool = false, ownedAlerts: Bool = false) throws {
        let goal = level ?? base.eqLevel
        try ensure(goal.valid, "eqMac 的回退音量无效")
        let before = hal.inventory()
        // eqMac may reclaim the default itself when resumed. Never write a
        // foreign output, including one selected in the middle of rollback.
        let media = before.dOut == virtualUID || (ownedMedia && before.dOut == base.eqUID)
        let alerts = before.sOut == virtualUID || (ownedAlerts && before.sOut == base.eqUID)
        guard media || alerts else { return }
        try ensure(before.unique(base.targetUID)?.eligible == true, "原戴尔离线。请接回后再切回 eqMac")
        if media {
            if before.dOut == virtualUID { try silence() }
            guard let eq = hal.inventory().unique(base.eqUID), eq.name == "DELL U2725QE (eqMac)" else {
                throw DailyFailure.reason("等待 eqMac 虚拟输出")
            }
            try set(base.eqUID, id: eq.id, key: muteKey, value: 1, active: nil, allowLegacy: true)
            try set(base.eqUID, id: eq.id, key: volumeKey, value: goal.scalar.bitPattern,
                    active: nil, allowLegacy: true)
            if hal.inventory().unique(base.eqUID)?.muted != true {
                try set(base.eqUID, id: eq.id, key: muteKey, value: 1, active: nil, allowLegacy: true)
            }
            if hal.inventory().dOut == virtualUID {
                try select(defaultKey, base.eqUID, from: virtualUID, link: nil)
            }
        }
        let mid = hal.inventory()
        if alerts && (mid.sOut == virtualUID || (media && mid.sOut == base.eqUID)) {
            try select(systemKey, base.targetUID, from: mid.sOut, link: nil)
        }
        if media && !goal.muted,
           let eq = hal.inventory().unique(base.eqUID), let level = eq.level, level.muted &&
           abs(level.scalar - goal.scalar) < 0.002 {
            try set(base.eqUID, id: eq.id, key: muteKey, value: 0, active: nil, allowLegacy: true)
        }
        let final = hal.inventory()
        try ensure(final.dOut != virtualUID && final.sOut != virtualUID, "回滚不完整，未强制更改其他输出")
        if media {
            try ensure(final.dOut == base.eqUID && final.unique(base.eqUID)?.muted == goal.muted &&
                       abs((final.unique(base.eqUID)?.scalar ?? -1) - goal.scalar) < 0.002,
                       "请检查 eqMac 的输出及音量")
        }
    }
}
