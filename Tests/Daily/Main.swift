import Foundation
import CoreAudio

private func requireError(_ f: () throws -> Void) {
    do { try f(); fatalError("unverified operation succeeded") } catch {}
}
private func bind(_ p: inout DailyPolicy, _ s: Scene, _ t: Double) -> UInt64 {
    guard case .wait(.settling, _) = p.observe(s, at: t) else { fatalError("must settle \(s)") }
    guard case .bind(let link, let token) = p.observe(s, at: t + 0.3) else { fatalError("bind") }
    precondition(p.established(link, token: token, scene: s, now: t + 0.4))
    return token
}

private func policyCases() {
    var s = Scene(login: 44, targetPresent: true,
                  link: Link(physical: 10, virtual: 23, frames: 512, session: 44),
                  output: .virtual, alerts: .virtual, controls: .safe)
    var selection = DisplaySelection()
    var physical = s
    physical.output = .display
    for i in 0..<11 {
        let t = Double(i) / 10
        _ = selection.observe(s, explicit: false, at: t)
        let link = selection.observe(physical, explicit: false, at: t)
        precondition(link == (i < 10 ? s.link : nil) && selection.limited == (i == 10))
    }
    precondition(selection.observe(physical, explicit: false, at: 2.99) == nil && selection.limited)
    _ = selection.observe(s, explicit: false, at: 3)
    precondition(selection.observe(physical, explicit: false, at: 3) == s.link && !selection.limited)
    var p = DailyPolicy(wanted: true)
    var original = s
    var token = bind(&p,s,0)
    var now = 1.0
    for idx in 0..<1000 {
        original = s
        if idx % 2 == 0 {
            s.output = .foreign
            precondition(p.observe(s, at: now) == .close)
            precondition(p.observe(s, at: now + 0.2) == .wait(.otherDevice,nil))
        }
        s.link = nil; s.targetPresent = false
        _ = p.observe(s,at:now+0.7)
        precondition(!p.accepts(original.link!, token: token, scene: original))
        s.alerts = .foreign
        precondition(p.observe(s, at: now+3600) == .wait(s.routed ? .display : .otherDevice, nil))
        now += 3601
        s.targetPresent = true
        s.link = Link(physical: UInt32(idx+105), virtual: 23, frames: 512, session: 44)
        if !s.routed { precondition(p.observe(s, at: now) == .wait(.otherDevice,nil)) }
        s.output = .virtual
        token = bind(&p,s,now)
        s.alerts = .virtual
        precondition(p.observe(s, at: now+0.5) == .keep)
        now += 1
    }
    s.output = .display
    precondition(p.observe(s,at:now) == .close)
    precondition(p.observe(s,at:now+3.01) == .wait(.otherDevice, nil) && p.wanted)
    s.output = .virtual
    _ = bind(&p,s,now+4)
    s.targetPresent = false; s.link = nil
    precondition(p.observe(s,at:now+5) == .close)
    s.output = .foreign
    precondition(p.observe(s,at:now+6) == .wait(.otherDevice, nil) && p.wanted)
    p.request(false)
    precondition(p.observe(original, at: now + 7) == .wait(.paused, nil))
    p.request(true)
    s = original
    let attempt = bind(&p,s,0)
    p.failed(at: 0.5)
    precondition(!p.accepts(s.link!, token: attempt, scene: s))
    precondition(p.observe(s, at: 0.7) == .wait(.retry, 0.75))
    precondition(p.observe(s, at: 12.51) == .wait(.failed,nil))
    p.detached()
    _ = bind(&p,s,13)
    s.login = 0
    precondition(p.observe(s, at: 14) == .close)
    precondition(p.observe(s, at: 15) == .wait(.user,nil))
    print("PASS 1000 KVM cycles, both event orders, hour-long detach, new IDs, stale events, user override, deadline")
}

private func safetyCases() throws {
    let h = Hardware()
    let p = ControlPlane(sample, h)
    precondition(sample.matches(target: dell, owner: getuid(), release: "fixture"))
    for i in 0..<9 {
        h.deviceUID = i == 0 ? "same-name" : dell
        h.device = i == 1 ? 0 : 91
        h.rate = i == 2 ? 44100 : 48000
        h.channels = i == 3 ? 1 : 2
        h.duplicate = i == 4
        h.badDriver = i == 5
        h.user = i == 6 ? 0 : 123
        h.dOut = i == 7 ? phones : i == 8 ? dell : virtualUID
        h.sOut = phones
        precondition(!p.current().available)
    }
    h.dOut = virtualUID
    h.displayName = "DELL Other"
    precondition(!p.current().available)
    h.displayName = Build.targetName
    h.dOut = speaker; h.builtin.muted = false
    precondition(!p.current().available)
    h.dOut = virtualUID
    let before = p.current()
    h.switchAfterWrite = true
    requireError { try p.prepare(before,link:before.link!) }
    precondition(h.dOut == phones)
    h.dOut = virtualUID
    let good = p.current()
    try p.prepare(good,link:good.link!)
    precondition(p.current().routed && h.v == .safe && h.sOut == phones)
    requireError { try p.parkManagedAlerts(session: h.user + 1) }
    h.dOut = phones
    requireError { try p.parkManagedAlerts(session: h.user) }
    precondition(h.sOut == phones)
    h.sOut = virtualUID
    h.v = Level(scalar: 0.25, muted: false)
    try p.restoreDisplay()
    precondition(h.dOut == phones && h.sOut == dell && h.v == .safe)
    h.dOut = virtualUID
    h.sOut = virtualUID
    h.device = 0
    requireError { try p.restoreDisplay() }
    precondition(h.dOut == virtualUID && h.v == .safe)
    h.device = 97
    try p.restoreDisplay()
    precondition(h.dOut == dell && h.v == .safe && h.sOut == dell)
    print("PASS exact UID, format, protected routes, non-owned alerts, lost-session rejection and rollback")
}

private func takeoverCases(_ dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let q = DispatchQueue(label: "takeover")
    let h = Hardware()
    let engine = Renderer(h)
    let lock = try SessionLock(directory: dir)
    let user = LoginItem(directory: dir, executable: dir.appendingPathComponent("controller"))
    var status = MenuState()
    func launch() throws -> Controller {
        let controller = Controller(queue: q, lock: lock, plane: ControlPlane(sample,h), renderer: engine,
                                    ledger: try Ledger(directory: dir, build: sample.build), loginItem: user)
        controller.display = { status = $0 }
        controller.begin()
        q.sync {}
        return controller
    }
    let file = dir.appendingPathComponent("transaction.json")
    func install(_ step: String) throws {
        try writePrivate(JSONEncoder().encode(["step":step, "build":sample.build]), to: file)
    }
    try install("B0-passed")
    h.dOut = dell
    var c = try launch()
    func change(_ update: () -> Void) {
        q.sync { update(); h.changed?(.topology) }
    }
    func connected(_ expected: Level) {
        for _ in 0..<100 {
            if q.sync(execute: { status.active && h.v == expected && h.dOut == virtualUID }) { return }
            usleep(20_000)
        }
        fatalError("takeover did not resume: \(status.detail)")
    }
    precondition(status.automatic && h.dOut == dell && h.writes.isEmpty)
    change { h.dOut = phones }
    change { h.dOut = dell }
    try install("menu-ready")
    c.send(.refresh)
    c.post(.controls)
    change { h.sOut = phones }
    precondition(h.dOut == dell && h.takeoverAttempts == 0 && !engine.isRunning)
    c.send(.automatic(false))
    c.send(.exit)
    q.sync {}
    c = try launch()
    precondition(!status.automatic && status.first && StateStore(directory: dir).isMissing)
    precondition(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("lease.json").path))
    change { h.dOut = phones }
    change { h.dOut = dell }
    precondition(h.writes.isEmpty)
    c.send(.automatic(true))
    connected(Level(scalar: 0.05, muted: false))
    precondition(h.sOut == phones && h.takeoverAttempts == 1 && engine.starts == 1)
    c.send(.level(0.42))
    c.send(.toggleMute)
    let remembered = Level(scalar: 0.42, muted: true)
    change { h.v = .safe; h.dOut = dell }
    precondition(h.dOut == virtualUID && !engine.isRunning)
    connected(remembered)
    precondition(engine.starts == 2 && h.takeoverAttempts == 2)
    // The first attempt was an explicit switch-on, followed by one automatic selection.
    for i in 2...10 {
        change { h.dOut = dell }
        precondition(h.dOut == virtualUID && h.takeoverAttempts == i + 1)
    }
    change { h.dOut = dell }
    for _ in 0..<10 { change {} }
    precondition(h.takeoverAttempts == 11 && h.dOut == dell && !engine.isRunning)
    precondition(status.stage == .error && status.detail.contains("切换过快") && status.canResume)
    c.send(.resume)
    connected(remembered)
    let beforePause = h.takeoverAttempts
    precondition(beforePause == 12)
    c.send(.pause)
    change { h.dOut = phones }
    change { h.dOut = dell }
    precondition(status.stage == .held && status.canResume && h.takeoverAttempts == beforePause)
    c.send(.resume)
    connected(remembered)
    c.send(.automatic(false))
    q.sync { precondition(status.active && !status.automatic && h.dOut == virtualUID) }
    c.send(.automatic(true))
    c.send(.directReturn)
    change {}
    precondition(!status.automatic && h.dOut == dell && h.sOut == phones)
    let reopened = try Ledger(directory: dir, build: sample.build)
    precondition(!reopened.automatic && reopened.value.approved)
    change { h.dOut = phones }
    change { h.dOut = dell }
    precondition(h.dOut == dell && h.takeoverAttempts == beforePause + 1)
    c.send(.automatic(true))
    connected(remembered)
    let done = DispatchSemaphore(value: 0)
    c.systemExit { done.signal() }
    precondition(done.wait(timeout: .now()+2) == .success)
    precondition(h.takeoverAttempts == beforePause + 2)
    h.takeoverAttempts = 0
    h.dOut = dell
    c = try launch()
    c.send(.refresh)
    change { h.sOut = speaker }
    precondition(status.automatic && h.dOut == dell && h.takeoverAttempts == 0)
    change { h.dOut = phones; h.device = 0 }
    change { h.device = 181 }
    precondition(h.dOut == phones && h.takeoverAttempts == 0)
    change { h.deviceUID = "same-name"; h.dOut = h.deviceUID }
    change { h.deviceUID = dell; h.dOut = dell; h.duplicate = true }
    change { h.duplicate = false; h.badDriver = true }
    change { h.badDriver = false; h.rate = 44100 }
    precondition(h.takeoverAttempts == 0)
    change { h.rate = 48000; h.delayTakeover = true }
    q.sync { precondition(h.dOut == virtualUID && !status.active); h.delayTakeover = false }
    connected(remembered)
    precondition(h.takeoverAttempts == 1 && h.sOut == speaker)
    change { h.dOut = phones; h.device = 0 }
    change { h.dOut = dell }
    change { h.device = 182; h.switchAfterWrite = true }
    precondition(h.dOut == phones && h.takeoverAttempts == 2 && !engine.isRunning)
    change { h.user = 0; h.dOut = dell }
    precondition(status.stage == .inactive && h.takeoverAttempts == 2)
    change { h.user = 123; h.dOut = phones }
    change { h.reject = defaultKey; h.dOut = dell }
    change { h.reject = nil }
    c.send(.refresh)
    for _ in 0..<10 { change {} }
    precondition(h.dOut == dell && h.takeoverAttempts == 3 && !engine.isRunning)
    change { h.dOut = speaker }
    change { h.ignoreTakeover = true; h.dOut = dell }
    change { h.ignoreTakeover = false }
    precondition(h.dOut == dell && h.takeoverAttempts == 4 && !engine.isRunning)
    let plane = ControlPlane(sample,h)
    let stale = plane.current().link!
    h.user += 1
    requireError { try plane.takeOver(stale) }
    h.user -= 1; h.device += 1
    requireError { try plane.takeOver(stale) }
    h.device -= 1; h.dOut = phones
    requireError { try plane.takeOver(stale) }
    precondition(h.takeoverAttempts == 4 && h.writes.allSatisfy { !$0.hasSuffix(".\(systemKey)") })
    c.send(.exit)
    q.sync {}
    print("PASS display takeover: install guard, first-use preference, 5%, rebind, pause, direct return, KVM, independent alerts, conflicts and rejected/unconfirmed writes")
}

private func stateCases(_ dir: URL) throws {
    var store = StateStore(directory: dir)
    var memory = Saved(schemaVersion: 1, targetUID: dell, level: Level(scalar: 0.67, muted: false),
                       resumeIntent: true, strict: true)
    try store.save(memory, at: 1)
    precondition(store.load()?.level == Level(scalar: 0.67, muted: true))
    try store.flush(at: 1.2)
    precondition(store.load() == memory)
    for i in 0..<1000 {
        memory.level = Level(scalar: Float(i%10)/10, muted: i%2 == 0)
        try store.save(memory, at: Double(i+2))
        if memory.level.quiet { precondition(store.load() == memory) }
    }
    memory.level = Level(scalar: 0, muted: false)
    try store.save(memory,at: 2000)
    precondition(store.load() == memory && store.load()?.level.quiet == true)
    precondition(memory.level.permit() == Data([68,65,1,0,0,0,0,0]))
    let state = dir.appendingPathComponent("state.json")
    try Data("bad state".utf8).write(to: state)
    precondition(store.load() == nil && Level(scalar: .nan, muted: false).permit() == nil)
    try FileManager.default.removeItem(at: state)
    let item = LoginItem(directory: dir, executable: dir.appendingPathComponent("fake/DellAudio"))
    try item.set(true)
    let enabled = try item.enabled()
    precondition(enabled)
    try item.set(false)
    try writePrivate(Data("intruder".utf8), to: item.url)
    requireError { try item.set(true) }
    try FileManager.default.removeItem(at: item.url)
    try FileManager.default.createSymbolicLink(at: item.url, withDestinationURL: dir.appendingPathComponent("elsewhere"))
    requireError { try item.set(false) }
    try FileManager.default.removeItem(at: item.url)
    print("PASS 1000 controls, dirty shutdown mute, zero unmuted, invalid state, login item enable/disable, tampered file and symlink refusal")
}

private func managedAlertCases(_ root: URL) throws {
    for initial in [dell, virtualUID] {
        let dir = root.appendingPathComponent(initial)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        try writePrivate(JSONEncoder().encode(["step":"menu-ready", "build":sample.build]),
                         to: dir.appendingPathComponent("transaction.json"))
        let q = DispatchQueue(label: "managed-alerts")
        let h = Hardware()
        h.sOut = initial
        let engine = Renderer(h)
        let c = Controller(queue: q, lock: try SessionLock(directory: dir), plane: ControlPlane(sample, h),
                           renderer: engine, ledger: try Ledger(directory: dir, build: sample.build),
                           loginItem: LoginItem(directory: dir, executable: dir.appendingPathComponent("controller")))
        var state = MenuState()
        c.display = { state = $0 }
        func change(_ update: () -> Void) {
            q.sync { update(); h.changed?(.topology) }
        }
        func wait(_ stage: Stage) {
            for _ in 0..<150 {
                if q.sync(execute: { state.stage == stage }) { return }
                usleep(20_000)
            }
            fatalError("managed alerts expected \(stage), got \(state.stage): \(state.detail)")
        }
        c.begin()
        q.sync { precondition(h.writes.isEmpty) }
        change { h.dOut = initial }
        wait(.live)
        q.sync {
            precondition(state.bypass && h.sOut == dell && h.dOut == virtualUID)
            precondition(h.takeoverAttempts == (initial == dell ? 1 : 0))
            let alertWrites = h.writes.filter { $0.hasSuffix(".\(systemKey)") }
            precondition(alertWrites.count == (initial == dell ? 0 : 1))
        }
        // sOut changes before the display is gone, then again after detach.
        change { h.sOut = speaker }
        q.sync { precondition(state.bypass && h.sOut == dell && engine.starts == 1) }
        change { h.device = 0; h.sOut = "" }
        wait(.waiting)
        q.sync { precondition(h.sOut == virtualUID && h.v == .safe && !engine.isRunning) }
        change { h.sOut = phones }
        q.sync { precondition(h.sOut == virtualUID && state.bypass && state.alertsVirtual) }
        change { h.device = 123; h.rate = 44100 }
        q.sync { precondition(h.sOut == virtualUID && !engine.isRunning) }
        change { h.rate = 48000; h.dOut = dell }
        wait(.live)
        q.sync { precondition(h.sOut == dell && h.dOut == virtualUID && state.bypass) }
        c.send(.toggleMute)
        change { h.device = 0; h.sOut = speaker }
        wait(.waiting)
        q.sync { precondition(h.sOut == virtualUID && h.v == .safe) }
        change { h.device = 124 }
        wait(.muted)
        change { h.sOut = speaker }
        q.sync { precondition(h.sOut == virtualUID && state.bypass && h.v.muted) }
        c.send(.toggleMute)
        q.sync { precondition(h.sOut == dell && state.bypass) }
        change { h.device = 0; h.sOut = speaker; h.reject = systemKey }
        q.sync { precondition(h.sOut == speaker && !engine.isRunning); h.reject = nil }
        wait(.waiting)
        q.sync { precondition(h.sOut == virtualUID && state.bypass) }
        change { h.device = 125 }
        wait(.live)
        q.sync { precondition(h.sOut == dell && state.bypass) }
        change { h.dOut = phones; h.sOut = phones }
        wait(.other)
        q.sync { precondition(h.sOut == phones && h.dOut == phones && !engine.isRunning) }
        c.send(.exit)
        q.sync {}
    }
    print("PASS managed defaults, early/late fallback, offline retry, muted reconnect, display takeover and media handoff")
}

@main struct OfflineSession {
    static func main() throws {
        umask(0o077)
        policyCases()
        try safetyCases()
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/tests/model-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try stateCases(folder)
        try takeoverCases(folder.appendingPathComponent("takeover"))
        try managedAlertCases(folder)
        let initial = folder.appendingPathComponent("initial-level.json")
        for value in [Level(scalar: 0.025, muted: true), Level(scalar: 0.9, muted: false)] {
            try writePrivate(JSONEncoder().encode(value), to: initial)
            let restored = try Ledger(directory: folder, build: sample.build)
            precondition(!restored.value.approved && restored.initialLevel == (value.scalar <= 0.05 ? value : .safe))
        }
        try FileManager.default.removeItem(at: initial)
        let q = DispatchQueue(label: "fixtures")
        let h = Hardware()
        let engine = Renderer(h)
        let leg = try Ledger(directory: folder, build: sample.build)
        try writePrivate(JSONEncoder().encode(["step":"menu-ready","build":sample.build]),
                         to: folder.appendingPathComponent("transaction.json"))
        let user = LoginItem(directory: folder, executable: folder.appendingPathComponent("controller"))
        let box = try SessionLock(directory: folder)
        requireError { _ = try SessionLock(directory: folder) }
        var status = MenuState()
        func launch() -> Controller {
            let c = Controller(queue: q, lock: box, plane: ControlPlane(sample,h), renderer: engine,
                               ledger: leg, loginItem: user)
            c.display = { status = $0 }
            c.begin()
            return c
        }
        func wait(_ expected: Stage) {
            for _ in 0..<120 {
                if q.sync(execute: { status.stage == expected }) { return }
                usleep(20_000)
            }
            fatalError("expected \(expected) got \(status.stage): \(status.detail)")
        }
        var c = launch()
        wait(.off)
        precondition(h.listening && !status.canResume && !status.usesVirtual)
        precondition(status.first && engine.starts == 0 && h.writes.isEmpty)
        c.send(.startup(true))
        q.sync { precondition(status.startup); h.dOut = virtualUID }
        c.post(.topology)
        wait(.working)
        q.sync { h.dOut = phones }
        c.post(.topology)
        wait(.off)
        precondition(!leg.value.approved && engine.starts == 0 && h.writes.isEmpty)
        q.sync { h.dOut = virtualUID; h.device = 0 }
        c.post(.topology)
        q.sync { precondition(!status.active && !status.canResume); h.device = 89 }
        c.post(.topology)
        wait(.live)
        precondition(h.v == Level(scalar: 0.05, muted: false) && engine.starts == 1)
        precondition(!status.first && leg.value.approved && StateStore(directory: folder).load()?.level == h.v)
        print("PASS automatic first selection at 5%, canceled selection and missing display never start playback")
        precondition(!status.bypass && !status.alertsVirtual && h.sOut == speaker)
        precondition(status.alerts == .foreign && status.alertDescription.contains("Speaker"))
        c.send(.bypass(true))
        q.sync { precondition(!status.bypass && h.sOut == speaker && engine.isRunning) }
        q.sync { h.sOut = dell }
        c.post(.topology)
        q.sync { precondition(status.directOn && !status.bypass && status.canChangeAlerts) }
        c.send(.toggleMute)
        q.sync { precondition(h.sOut == dell && h.v.muted && status.alertDescription.contains("不跟随静音")) }
        c.send(.toggleMute)
        q.sync { h.sOut = phones }
        c.send(.bypass(false))
        q.sync {
            precondition(h.sOut == phones && status.alertDescription.contains("Headphones"))
            h.sOut = dell
            h.reject = systemKey
        }
        c.post(.topology)
        c.send(.bypass(false))
        q.sync {
            precondition(h.sOut == dell && status.directOn && status.active && engine.isRunning)
            h.reject = nil
        }
        c.send(.bypass(false))
        q.sync {
            precondition(status.alertsVirtual && !status.directOn && h.sOut == virtualUID)
            precondition(h.dOut == virtualUID && h.v.scalar == 0.05 && !h.v.muted && engine.starts == 1)
        }
        print("PASS external display alerts: actual switch, independent mute, stale click, failed write, manual return without media restart")
        c.post(.topology)
        q.sync { precondition(status.alertsVirtual) }
        let starts = engine.starts
        c.send(.bypass(true))
        q.sync {}
        precondition(status.bypass && status.alerts == .display && h.sOut == dell && h.dOut == virtualUID)
        for _ in 0..<24 {
            c.send(.toggleMute)
            q.sync {}
            precondition(h.v.muted && h.sOut == virtualUID && status.stage == .muted)
            precondition(status.alertsVirtual && status.directOn && status.alertDescription.contains("恢复音量"))
            c.send(.toggleMute)
            q.sync {}
            precondition(h.sOut == dell && !h.v.muted && status.stage == .live)
            q.sync { h.v.scalar = 0 }
            c.post(.controls)
            q.sync {}
            precondition(h.sOut == virtualUID && status.stage == .zero)
            q.sync { h.v.scalar = 0.03 }
            c.post(.controls)
            q.sync {}
            precondition(h.sOut == dell && engine.starts == starts)
        }
        for _ in 0..<20 { c.send(.toggleMute); c.send(.toggleMute) }
        q.sync {}
        precondition(!h.v.muted && h.sOut == dell && h.dOut == virtualUID && engine.isRunning)
        q.sync { h.sOut = virtualUID }
        c.post(.topology)
        q.sync { precondition(status.bypass && h.sOut == dell && engine.isRunning) }
        c.send(.selectAlertDevice(virtualUID))
        q.sync {}
        precondition(!status.bypass && h.sOut == virtualUID && engine.isRunning)
        print("PASS 24 mute, zero, unmute and system control cycles, fast toggles and explicit menu override")
        c.send(.level(0.625))
        q.sync { h.device = 55; h.v = Level(scalar:1, muted:false) }
        c.post(.topology)
        q.sync {}
        wait(.live)
        precondition(h.v == Level(scalar:0.625,muted:false) && engine.starts==2)
        c.post(.sleep)
        wait(.inactive)
        precondition(h.v == .safe && !engine.isRunning)
        c.post(.wake)
        wait(.live)
        precondition(h.v == Level(scalar:0.625,muted:false))
        c.send(.level(0.625))
        c.send(.toggleMute)
        wait(.muted)
        precondition(h.v == Level(scalar: 0.625, muted: true))
        q.sync { h.device = 0; h.dOut = speaker; h.sOut = speaker }
        c.post(.topology)
        wait(.other)
        q.sync { h.device = 1234; h.v = Level(scalar: 1, muted: false) }
        c.post(.topology)
        q.sync {
            precondition(!engine.isRunning && h.dOut == speaker && h.sOut == speaker)
            h.dOut = virtualUID; h.sOut = virtualUID
        }
        c.post(.topology)
        wait(.muted)
        precondition(h.v == Level(scalar: 0.625, muted: true))
        c.send(.toggleMute)
        wait(.live)
        q.sync { h.v = Level(scalar: 0, muted: false) }
        c.post(.controls)
        wait(.zero)
        c.post(.restart)
        q.sync {}
        wait(.zero)
        precondition(h.v == Level(scalar: 0, muted: false))
        q.sync { h.v = Level(scalar: 0.7, muted: false) }
        c.post(.controls)
        wait(.live)
        c.send(.bypass(true))
        q.sync {}
        precondition(h.sOut == dell && status.bypass)
        let shutdown = DispatchSemaphore(value: 0)
        c.systemExit { shutdown.signal() }
        precondition(shutdown.wait(timeout: .now()+3) == .success)
        precondition(h.sOut == virtualUID)
        q.sync { h.user = 4242; h.v = Level(scalar: 1, muted: false); h.driver = 227; status = MenuState() }
        c = launch()
        wait(.live)
        precondition(h.v == Level(scalar: 0.7, muted:false))
        precondition(status.bypass && h.sOut == dell)
        c.send(.bypass(false))
        q.sync {}
        precondition(!status.bypass && h.sOut == virtualUID)
        print("PASS bypass saved across login, safe closed route on exit and strict mode restored")
        q.sync { engine.changeOnArm = Level(scalar: 1, muted: false) }
        c.post(.restart)
        wait(.error)
        precondition(h.v == .safe && !engine.isRunning && status.level.scalar==0.7)
        c.send(.resume)
        wait(.live)
        precondition(h.v.scalar==0.7)
        // Observed MVP exit 31. By the time the child termination reaches
        // the control queue, the original UID, object IDs and route can all
        // be identical again. A new renderer must still be created.
        let sameStart = engine.starts
        for attempt in 0..<4 {
            q.sync {
                engine.isRunning = false
                engine.interrupted?(31)
            }
            if attempt < 3 {
                wait(.live)
                precondition(engine.starts == sameStart+attempt+1 && h.v == Level(scalar:0.7,muted:false))
            } else {
                wait(.error)
                precondition(!engine.isRunning && h.v == .safe && !status.active)
            }
        }
        c.send(.resume)
        wait(.live)
        print("PASS same UID + same object ID exit 31 recovery, fourth exit stops automatic retries, explicit resume")
        c.send(.pause)
        wait(.held)
        precondition(!engine.isRunning && h.v == .safe)
        c.send(.resume)
        wait(.live)
        q.sync { h.dOut = phones }
        c.post(.topology)
        wait(.other)
        let count = h.writes.count
        q.sync { h.device = 0 }
        c.post(.topology)
        q.sync { h.device = 1240 }
        c.post(.topology)
        q.sync {}
        precondition(h.dOut == phones && h.writes.count == count && !engine.isRunning)
        precondition(StateStore(directory: folder).load()?.resumeIntent == true)
        q.sync { h.dOut = virtualUID }
        c.post(.topology)
        wait(.live)
        c.send(.bypass(true))
        q.sync {
            precondition(h.sOut == dell && h.dOut == virtualUID)
        }
        c.send(.directReturn)
        wait(.other)
        precondition(h.dOut == dell && h.sOut == dell && h.v == .safe && !status.usesVirtual)
        precondition(StateStore(directory: folder).load()?.resumeIntent == true && h.listening)
        q.sync { h.dOut = virtualUID; h.sOut = virtualUID }
        c.post(.topology)
        wait(.live)
        precondition(h.v.scalar == 0.7 && h.sOut == virtualUID && !status.bypass)
        c.send(.startup(false))
        wait(.held)
        precondition(!status.startup && !engine.isRunning && h.dOut == virtualUID && h.v == .safe)
        precondition(!FileManager.default.fileExists(atPath:user.url.path))
        c.send(.resume)
        wait(.live)
        q.sync { h.device=0 }
        c.post(.topology)
        wait(.waiting)
        c.send(.directReturn)
        wait(.error)
        precondition(status.usesVirtual && h.v == .safe && !engine.isRunning)
        q.sync { h.device=58 }
        c.post(.topology)
        c.send(.directReturn)
        wait(.off)
        precondition(!status.usesVirtual && h.dOut == dell && h.sOut == dell)
        q.sync { h.dOut = virtualUID; h.sOut = virtualUID }
        c.post(.topology)
        wait(.held)
        precondition(!engine.isRunning)
        c.send(.resume)
        wait(.live)
        q.sync { h.reject = systemKey }
        c.send(.bypass(true))
        wait(.error)
        precondition(h.v == .safe && !engine.isRunning && !status.bypass && status.detail.contains("提示音未受控"))
        q.sync { h.reject = nil }
        c.send(.resume)
        wait(.live)
        c.send(.bypass(true))
        q.sync { h.sOut = phones }
        c.post(.topology)
        q.sync { precondition(h.sOut == dell && status.bypass && engine.isRunning) }
        c.send(.selectAlertDevice(phones))
        q.sync {
            precondition(h.sOut == phones && !status.bypass && !status.alertsVirtual && engine.isRunning)
            precondition(status.alertDescription.contains("Headphones") && status.canChangeAlerts)
            precondition(status.alertDevices.map(\.uid).contains(phones) && status.alertDevices.map(\.uid).contains(speaker))
        }
        // Explicit user switch from UI picker: non-Dell speaker -> DellAudio takeover -> Dell direct -> non-Dell headphones
        let mediaStarts = engine.starts
        c.send(.selectAlertDevice(speaker))
        q.sync {
            precondition(h.sOut == speaker && status.alerts == .foreign && !status.bypass && engine.isRunning && engine.starts == mediaStarts)
        }
        c.send(.selectAlertDevice(virtualUID))
        q.sync {
            precondition(h.sOut == virtualUID && status.alertsVirtual && !status.bypass && engine.isRunning && engine.starts == mediaStarts)
        }
        c.send(.selectAlertDevice(dell))
        q.sync {
            precondition(h.sOut == dell && status.bypass && status.alerts == .display && engine.isRunning && engine.starts == mediaStarts)
        }
        // Toggle managed direct off -> stays on physical Dell (unmanaged); toggle back on -> adopts under mute guard
        c.send(.managedDirect(false))
        q.sync {
            precondition(h.sOut == dell && !status.bypass && status.alerts == .display && status.alertDescription.contains("未受管直通"))
        }
        c.send(.managedDirect(true))
        q.sync {
            precondition(h.sOut == dell && status.bypass && status.alerts == .display && status.alertDescription.contains("受管直通"))
        }
        c.send(.selectAlertDevice(phones))
        q.sync {
            precondition(h.sOut == phones && status.alerts == .foreign && !status.bypass && engine.isRunning && engine.starts == mediaStarts)
            h.sOut = virtualUID
        }
        c.post(.topology)
        c.send(.bypass(true))
        q.sync { h.device=0; h.sOut=speaker }
        c.post(.topology)
        wait(.waiting)
        q.sync { precondition(h.sOut == virtualUID && status.bypass && h.v == .safe) }
        c.send(.selectAlertDevice(speaker))
        q.sync {}
        precondition(!status.bypass && h.sOut == speaker)
        q.sync { h.device=95 }
        c.post(.topology)
        wait(.live)
        precondition(!status.bypass && h.sOut == speaker)
        c.send(.exit)
        q.sync {}
        precondition(h.dOut == virtualUID && h.v == .safe && !engine.isRunning)
        let reopened = try Ledger(directory: folder, build: sample.build)
        precondition(reopened.value.approved && status.usesVirtual)
        requireError { _ = try Ledger(directory: folder, build: "wrong") }
        q.sync { status = MenuState() }
        c = launch()
        wait(.held)
        precondition(!engine.isRunning && h.v == .safe)
        c.send(.resume)
        wait(.live)
        precondition(h.dOut == virtualUID && h.sOut == speaker)
        q.sync { h.sOut = virtualUID }
        c.post(.topology)
        c.send(.bypass(true))
        q.sync {}
        precondition(h.sOut == dell)
        c.send(.pause)
        wait(.held)
        precondition(h.sOut == virtualUID && h.dOut == virtualUID && h.v == .safe)
        c.send(.directReturn)
        wait(.off)
        precondition(h.sOut == dell && h.dOut == dell && h.v == .safe && !engine.isRunning)
        c.send(.exit)
        q.sync { h.dOut = virtualUID; status = MenuState() }
        let stateFile = folder.appendingPathComponent("state.json")
        try Data("corrupt".utf8).write(to: stateFile)
        let countBeforeDamage = engine.starts
        c = launch()
        wait(.held)
        precondition(!engine.isRunning && engine.starts == countBeforeDamage && status.level == .safe)
        c.send(.exit)
        q.sync { status = MenuState() }
        try FileManager.default.removeItem(at: stateFile)
        c = launch()
        wait(.held)
        precondition(!engine.isRunning && engine.starts == countBeforeDamage)
        c.send(.exit)
        q.sync {}
        print("PASS lost or corrupt saved levels do not trigger first-use unmute")
        print("PASS standalone pause, no implicit direct fallback, explicitly confirmed return")
        print("PASS rejected notification write, external headphone override and approval reload")
        print("PASS same-UID live ID swap 89 -> 55, first selection, sleep/wake, late full scale, login disable, offline rollback retry")
        print("PASS real Swift controller with isolated endpoints: first use, KVM, mute, zero, restart, new login, pause, resume, headphones, rollback")
    }
}
