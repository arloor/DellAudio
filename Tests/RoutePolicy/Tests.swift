import Foundation
import Darwin

let target = "fixture:bound"
let original = Device(uid: target, id: 88)
let active = Level(scalar: 0.686, muted: false)
let quiet = Level(scalar: 0.686, muted: true)
let zeroLevel = Level(scalar: 0, muted: false)
let base = Snapshot(device: original, output: .virtual, alert: .virtual, controls: .safe)

func require(_ test: @autoclosure () -> Bool, _ line: Int = #line) {
    if !test() {
        print("FAIL RoutePolicy line \(line)")
        exit(1)
    }
}

struct Model {
    var policy = RoutePolicy()
    var snapshot = base
    var log: [Operation] = []
    var protectedWrites = 0

    @discardableResult
    mutating func apply(_ action: Action) -> Bool {
        guard policy.accepts(action, current: snapshot) else { return false }
        log.append(action.operation)
        switch action.operation {
        case .stop: snapshot.openID = nil
        case .restore(let value):
            if snapshot.device?.uid != target || !value.valid { protectedWrites += 1 }
            snapshot.controls = value
        case .routeAlert(let output):
            if output != .virtual && output != .physical(target) { protectedWrites += 1 }
            snapshot.alert = output
        case .start(let uid, let id):
            if snapshot.device?.uid != uid || uid != target || id != snapshot.device?.id
                || snapshot.output != .virtual || snapshot.controls.quiet { protectedWrites += 1 }
            snapshot.openID = id
        }
        require(protectedWrites == 0)
        return true
    }

    mutating func settle(_ event: Event, _ time: Double) {
        var e = event
        for _ in 0..<10 {
            let actions = policy.reduce(snapshot, event: e, now: time)
            if actions.isEmpty { return }
            require(actions.count == 1)
            let applied = apply(actions[0])
            require(applied)
            e = .observe
        }
        require(false) // non-convergent self-notification loop
    }
    mutating func take(_ level: Level = active, _ now: Double = 0) {
        settle(.confirm(target, level), now)
        require(snapshot.alert == .virtual)
        settle(.strict(false), now)  // explicitly opt in for direct-alert tests
        require(policy.owned && snapshot.controls == level && snapshot.output == .virtual)
        require(snapshot.alert == (level.quiet ? .virtual : .physical(target)))
        require((snapshot.openID == nil) == level.quiet)
    }
}

enum Input {
    case normal, off, headphones, dp, zero, mute, adjusted
    var device: Device? {
        switch self {
        case .off, .headphones: return nil
        case .normal: return original
        default: return Device(uid: target, id: 148)
        }
    }
    var level: Level? {
        switch self {
        case .normal: return Level(scalar: 0.7, muted: false)
        case .adjusted: return Level(scalar: 0.35, muted: false)
        case .zero: return zeroLevel
        case .mute: return .safe
        default: return nil
        }
    }
}

// Replay the original reconnect traces in event order, preserving timing.
// A user-provided zero is never a trigger to restore a nonzero value.
func reconnectTraces() {
    let cases: [[(Double, Input)]] = [
        [(0,.normal),(2,.off),(14,.dp),(15,.zero),(16,.zero),(16.6,.zero),(18,.zero)],
        [(0,.zero),(2,.zero)],
        [(0,.normal),(2,.off),(14,.zero),(16,.mute)],
        [(0,.normal),(2,.off),(14,.zero),(16,.adjusted),(17,.zero)],
        [(0,.normal),(2,.off),(5,.headphones),(14,.zero),(16,.zero)],
        [(0,.normal),(2,.off),(14,.dp),(27,.zero),(29,.zero)],
        [(0,.adjusted),(1,.zero),(2,.off),(14,.zero),(16,.zero)],
        [(0,.adjusted),(1,.mute),(2,.off),(14,.zero),(16,.zero)],
        [(0,.adjusted),(2,.off),(14,.zero),(16,.zero)],
        [(0,.normal),(2,.zero),(4,.zero)],
        [(0,.normal),(2,.off),(3,.adjusted),(5,.adjusted),(6,.off),(8,.zero),(10,.zero)],
        [(0,.adjusted),(2,.zero),(3,.zero),(5,.zero)]
    ]
    for (index,trace) in cases.enumerated() {
        var m = Model()
        for (i, pair) in trace.enumerated() {
            let (t, input) = pair
            m.snapshot.device = input.device
            let prior = m.log.count
            if let value = input.level {
                m.snapshot.output = .virtual
                m.snapshot.controls = value
                if i == 0 { m.take(value, t) }
                else { m.settle(.adjust(value, sequence: UInt64(i), session: 1), t) }
                require(m.snapshot.controls == value)
                if value.scalar == 0 {
                    require(!m.log[prior...].contains { if case .restore = $0 { return true }; return false })
                }
            } else {
                m.snapshot.output = input == .headphones ? .other("earbuds") : .fallback
                m.settle(.observe, t)
                require(!m.policy.owned && m.snapshot.openID == nil && m.policy.saved?.resumeIntent == true)
            }
        }
        require(m.policy.saved?.level == (index == 2 ? .safe : zeroLevel))
        require(m.snapshot.openID == nil && m.snapshot.alert == .virtual)
        print("trace \(index + 1) events=\(trace.count) zeroRepairs=0 protected=\(m.protectedWrites)")
    }
}

func topology() {
    var m = Model()
    m.snapshot.device = nil
    m.settle(.observe, 0)
    m.snapshot.device = original
    m.settle(.observe, 1)
    require(m.log.isEmpty)
    m.take(active, 2)
    require(m.log == [.restore(active), .start(target, 88), .routeAlert(.physical(target))])
    m.snapshot.output = .fallback
    m.settle(.observe, 3)
    require(m.snapshot.openID == nil && m.snapshot.output == .fallback)
    m.snapshot.device = nil
    m.settle(.observe, 4)
    require(m.snapshot.alert == .virtual && m.policy.saved?.resumeIntent == true)
    m.snapshot.controls = .safe
    m.snapshot.device = Device(uid: target, id: 911)
    m.settle(.observe, 3603)
    require(m.snapshot.output == .fallback && m.snapshot.openID == nil)
    m.snapshot.output = .virtual
    m.settle(.observe, 3604)
    require(m.snapshot.openID == 911 && m.snapshot.controls == active)
    m.snapshot.device = Device(uid: "fixture:other", id: 911)
    m.settle(.observe, 3605)
    require(!m.policy.owned && m.snapshot.openID == nil)
    m.snapshot.device = original
    m.settle(.observe, 3606)
    require(!m.policy.owned)
    m.take(active, 3607)
    m.snapshot.output = .physical(target)
    m.settle(.manualOutput, 3608)
    require(!m.policy.owned && m.snapshot.output == .physical(target))

    var independent = Model()
    independent.snapshot.alert = .other("headphones")
    independent.settle(.confirm(target, active), 0)
    require(independent.snapshot.alert == .other("headphones") && independent.snapshot.openID == 88)
    independent.snapshot.output = .other("headphones")
    independent.settle(.manualOutput, 1)
    require(independent.snapshot.openID == nil && independent.policy.saved?.resumeIntent == true)
    independent.snapshot.output = .virtual
    independent.settle(.observe, 2)
    require(independent.snapshot.alert == .other("headphones") && independent.snapshot.openID == 88)

    var other = Model()
    other.take()
    other.snapshot.output = .fallback
    other.settle(.observe, 1)
    other.settle(.observe, 4.01)
    other.snapshot.device = nil
    other.settle(.observe, 5)
    other.snapshot.device = original
    other.settle(.observe, 6)
    require(!other.policy.owned && other.snapshot.output == .fallback)
    for bad in [Device(uid: target, id: 1, rate: 44100), Device(uid: target, id: 0),
                Device(uid: target, id: 1, channels: 1), Device(uid: target, id: 1, physical: false)] {
        var f = Model()
        f.take()
        f.snapshot.device = bad
        f.settle(.observe, 1)
        require(f.snapshot.openID == nil)
        f.settle(.observe, 13)
        f.settle(.observe, 14)
        require(f.policy.timedOut && f.policy.errors == 1)
        f.snapshot.device = original
        f.settle(.observe, 15)
        require(!f.policy.owned)
    }
    var retry = Model()
    retry.take()
    retry.snapshot.connected = false
    retry.settle(.observe, 2)
    retry.settle(.observe, 14)
    require(retry.policy.timedOut && retry.snapshot.openID == nil)
    var reboot = Model()
    reboot.take()
    reboot.settle(.sessionLost, 1)
    require(reboot.snapshot.openID == nil)
    reboot.snapshot.controls = .safe
    reboot.snapshot.session = 2
    reboot.settle(.observe, 2)
    require(reboot.snapshot.openID == 88 && reboot.snapshot.controls == active)
    reboot.settle(.restart, 3)
    reboot.snapshot.session = 3
    reboot.settle(.observe, 4)
    require(reboot.snapshot.openID == 88)
    reboot.settle(.switchUser, 5)
    require(reboot.snapshot.openID == nil && reboot.policy.saved == nil)
}

func controls() {
    var m = Model()
    m.take()
    m.snapshot.controls = zeroLevel
    m.settle(.observe, 1)
    require(m.policy.saved?.level == zeroLevel && m.snapshot.alert == .virtual)
    m.settle(.adjust(quiet, sequence: 1, session: 1), 2)
    require(m.policy.saved?.level == quiet && m.snapshot.openID == nil)
    m.settle(.adjust(active, sequence: 2, session: 1), 3)
    require(m.snapshot.openID == 88 && m.snapshot.alert == .physical(target))
    m.settle(.strict(true), 4)
    require(m.snapshot.alert == .virtual && m.snapshot.openID == 88)
    m.settle(.strict(false), 5)
    m.snapshot.alert = .other("chosen")
    m.settle(.manualAlert, 6)
    m.settle(.adjust(quiet, sequence: 3, session: 1), 7)
    require(m.snapshot.alert == .other("chosen") && m.snapshot.openID == nil)
    m.settle(.manualOutput, 8)
    require(m.snapshot.alert == .other("chosen"))

    var rapid = Model()
    rapid.take(quiet)
    let old = rapid.policy.reduce(rapid.snapshot, event: .adjust(active, sequence: 1, session: 1), now: 1)[0]
    rapid.settle(.adjust(zeroLevel, sequence: 2, session: 1), 1.001)
    let stale = rapid.apply(old)
    require(!stale)
    rapid.settle(.adjust(active, sequence: 1, session: 1), 1.002)
    require(rapid.snapshot.controls == zeroLevel && rapid.snapshot.alert == .virtual)
    let delayed = rapid.policy.reduce(rapid.snapshot, event: .adjust(active, sequence: 3, session: 1), now: 2)[0]
    rapid.snapshot.device?.id = 123
    let changed = rapid.apply(delayed)
    require(!changed)
    rapid.settle(.observe, 2.1)
    require(rapid.snapshot.openID == 123 && rapid.snapshot.controls == active)
    rapid.settle(.alertFailed, 3)
    require(rapid.policy.alertUncontrolled)
    var blocked = Model()
    blocked.take(quiet)
    blocked.snapshot.controls = active
    let pending = blocked.policy.reduce(blocked.snapshot, event: .adjust(active, sequence: 10, session: 1), now: 1)
    require(pending.first?.operation == .routeAlert(.physical(target)))
    blocked.settle(.adjust(quiet, sequence: 11, session: 1), 1.1)
    let late = blocked.apply(pending[0])
    require(!late && blocked.snapshot.alert == .virtual && blocked.snapshot.openID == nil)
}

func ordering() {
    var a = Model()
    a.take()
    a.settle(.sessionLost, 1)
    a.snapshot.session = 2
    a.settle(.observe, 2)
    a.settle(.adjust(zeroLevel, sequence: 999, session: 1), 3)
    require(a.snapshot.controls == active && a.snapshot.openID == 88)
    a.settle(.adjust(quiet, sequence: 1, session: 2), 4)
    a.settle(.adjust(active, sequence: 2, session: 2), 3.99)
    require(a.snapshot.controls == quiet && a.snapshot.openID == nil)
    var retry = Model()
    var issued = 0
    for i in 0...1300 {
        let e: Event = i == 0 ? .confirm(target, active) : .observe
        issued += retry.policy.reduce(retry.snapshot, event: e, now: Double(i) * 0.01).count
    }
    require(issued == 6 && retry.policy.timedOut && retry.policy.errors == 1)
    var corrupt = Model()
    corrupt.take()
    corrupt.snapshot.controls.scalar = .nan
    corrupt.settle(.observe, 0.01)
    require(corrupt.snapshot.openID == nil && corrupt.policy.saved?.level == active)
    var denied = Model()
    denied.take(quiet)
    denied.snapshot.controls = active
    let request = denied.policy.reduce(denied.snapshot, event: .observe, now: 1)
    require(request.count == 1 && request[0].operation == .routeAlert(.physical(target)))
    let duplicate = denied.policy.reduce(denied.snapshot, event: .observe, now: 1.2)
    require(duplicate.isEmpty)
    denied.settle(.observe, 2.1)
    require(denied.policy.alertUncontrolled && denied.policy.errors == 1)
    var delayed = Model()
    let restore = delayed.policy.reduce(delayed.snapshot, event: .confirm(target, active), now: 0)[0]
    delayed.settle(.adjust(zeroLevel, sequence: 1, session: 1), 0.001)
    let stale = delayed.apply(restore)
    require(!stale && delayed.snapshot.controls == zeroLevel)
    delayed.snapshot.output = .other("earbuds")
    delayed.settle(.adjust(active, sequence: 1, session: 1), 0.01)
    require(!delayed.policy.owned && delayed.snapshot.openID == nil)
    print("PASS ordering stale_session=1 stale_restore=1 alert_timeout=1 retries=\(issued)")
}

func cycles() {
    var m = Model()
    m.take()
    for i in 1...100 {
        let at = Double(i * 10)
        m.snapshot.device = nil
        m.snapshot.output = .fallback
        m.settle(.observe, at)
        require(m.snapshot.openID == nil && m.policy.saved?.resumeIntent == true)
        m.snapshot.device = Device(uid: target, id: UInt32(i + 100))
        m.snapshot.controls = .safe
        m.settle(.observe, at + 1)
        require(m.snapshot.openID == nil && m.snapshot.output == .fallback)
        m.snapshot.output = .virtual
        m.settle(.observe, at + 2)
        require(m.snapshot.openID == UInt32(i + 100) && m.snapshot.controls == active)
    }
    for i in 1...1000 {
        let v = Level(scalar: Float(i % 101) / 100, muted: i % 2 == 0)
        m.settle(.adjust(v, sequence: UInt64(i), session: 1), 2000 + Double(i) * 0.001)
        require(m.snapshot.controls == v && m.policy.saved?.level == v)
        require(m.snapshot.alert == (v.quiet ? .virtual : .physical(target)))
        require((m.snapshot.openID == nil) == v.quiet)
    }
    var p = Playback()
    for i in 0..<1000 {
        let t = Double(i * 10)
        p.start()
        p.submit(2400)
        p.stop(at: t)
        p.tick(t + 3.01)
        require(p.running && p.pendingFrames == 2400)
        p.drain(2400, at: t + 3.1)
        p.tick(t + 6)
        require(p.running)
        p.start()
        p.tick(t + 6.2)
        require(p.running && p.stopAt == nil)
        p.stop(at: t + 6.3)
        p.tick(t + 9.31)
        require(!p.running)
    }
    p.start()
    p.submit(800)
    p.revoke()
    require(p.pendingFrames == 0 && !p.running)
    print("PASS route reconnect=100 level=1000 mute=1000 playback=1000 protected=\(m.protectedWrites)")
}

func persistence() throws {
    let directory = URL(fileURLWithPath: "build/state-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    var store = StateStore(directory: directory)
    require(store.load() == nil)
    var state = Saved(schemaVersion: 1, targetUID: target, level: active, resumeIntent: true, strict: false)
    try store.save(state, at: 0)
    require(store.load()?.level == quiet && store.load()?.pending == true)
    state.level.scalar = 0.25
    try store.save(state, at: 0.1)
    try store.flush(at: 0.2)
    require(store.load()?.pending == true)
    try store.flush(at: 0.251)
    require(store.load() == state)
    for level in [quiet, zeroLevel, .safe, active] {
        state.level = level
        try store.save(state, at: 1, offline: !level.quiet)
        require(store.load() == state)
        var restored = Model(policy: RoutePolicy(saved: store.load()))
        restored.snapshot.controls = Level(scalar: 1, muted: false)
        restored.settle(.observe, 2)
        require(restored.snapshot.controls == level)
        require((restored.snapshot.openID == nil) == level.quiet)
    }
    let url = directory.appendingPathComponent("state.json")
    var st = stat()
    require(lstat(url.path, &st) == 0 && st.st_mode & 0o777 == 0o600)
    let fields = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    require(fields["volumeScalar"] != nil && fields["muted"] != nil && fields["schemaVersion"] != nil)
    require(chmod(url.path, 0o644) == 0 && store.load() == nil)
    require(chmod(url.path, 0o600) == 0)
    let backup = directory.appendingPathComponent("backup.json")
    try FileManager.default.moveItem(at: url, to: backup)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: backup)
    require(store.load() == nil)
    try FileManager.default.removeItem(at: url)
    try FileManager.default.moveItem(at: backup, to: url)
    let future = Saved(schemaVersion: 8, targetUID: target, level: active, resumeIntent: true, strict: true)
    try JSONEncoder().encode(future).write(to: url)
    require(store.load() == nil)
    try Data("bad JSON".utf8).write(to: url)
    require(store.load() == nil)
    for scalar in [Float.nan, .infinity, -0.1, 1.01] {
        state.level.scalar = scalar
        do { try store.save(state, at: 10); require(false) } catch {}
    }
    print("PASS store mode=0600 coalescing_ms=150 crash_muted=1")
}

@main struct Tests {
    static func main() throws {
        reconnectTraces()
        topology()
        controls()
        ordering()
        cycles()
        try persistence()
        print("PASS no-target/hotplug, UID, alert, restart, timeout, stale operations")
    }
}
