import Foundation
import CoreAudio

private func requireError(_ f: () throws -> Void) {
    do { try f(); fatalError("unverified operation succeeded") } catch {}
}
private func bind(_ p: inout DailyPolicy, _ s: Scene, _ t: Double) -> UInt64 {
    guard case .wait(.settling, _) = p.observe(s, at: t) else { fatalError("must settle \(s)") }
    guard case .bind(let link, let token) = p.observe(s, at: t + 0.3) else { fatalError("bind") }
    var routed = s
    routed.output = .virtual
    routed.alerts = .virtual
    precondition(p.established(link, token: token, scene: routed, now: t + 0.4))
    return token
}

private func policyCases() {
    var s = Scene(login: 44, targetPresent: true,
                  link: Link(physical: 10, virtual: 23, frames: 512, session: 44),
                  output: .virtual, alerts: .virtual, controls: .safe)
    var p = DailyPolicy(wanted: true)
    var original = s
    var token = bind(&p,s,0)
    var now = 1.0
    for idx in 0..<1000 {
        original = s
        if idx % 2 == 0 {
            s.output = .quietBuiltin
            precondition(p.observe(s, at: now) == .close)
            if case .wait(.route, _) = p.observe(s, at: now + 0.2) {} else { fatalError("order") }
        }
        s.link = nil; s.targetPresent = false
        _ = p.observe(s,at:now+0.7)
        precondition(!p.accepts(original.link!, token: token, scene: original))
        s.output = .quietBuiltin
        s.alerts = .quietBuiltin
        precondition(p.observe(s, at: now+3600) == .wait(.display, nil))
        now += 3601
        s.targetPresent = true
        s.link = Link(physical: UInt32(idx+105), virtual: 23, frames: 512, session: 44)
        token = bind(&p,s,now)
        s.output = .virtual; s.alerts = .virtual
        precondition(p.observe(s, at: now+0.5) == .keep)
        now += 1
    }
    s.output = .display
    precondition(p.observe(s,at:now) == .close)
    precondition(p.observe(s,at:now+3.01) == .relinquish(.manual) && !p.wanted)
    p.request(true)
    s.output = .virtual
    _ = bind(&p,s,now+4)
    s.targetPresent = false; s.link = nil
    precondition(p.observe(s,at:now+5) == .close)
    s.output = .foreign
    precondition(p.observe(s,at:now+6) == .relinquish(.otherDevice))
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
        h.dOut = i == 7 ? phones : eq
        h.sOut = i == 8 ? phones : dell
        precondition(!p.current().available)
    }
    h.sOut = dell
    h.dOut = speaker; h.builtin.muted = false
    precondition(!p.current().available)
    h.dOut = eq
    let before = p.current()
    h.switchAfterWrite = true
    requireError { try p.take(before,link:before.link!) }
    precondition(h.dOut == phones)
    h.dOut = eq; h.builtin = .safe
    let good = p.current()
    try p.take(good,link:good.link!)
    precondition(p.current().routed && h.v == .safe)
    h.dOut = phones
    try p.restoreLegacy()
    precondition(h.dOut == phones && h.old == eqInitial)
    h.dOut = virtualUID
    h.sOut = virtualUID
    h.device = 0
    requireError { try p.restoreLegacy() }
    precondition(h.dOut == virtualUID && h.v == .safe)
    h.device = 97
        try p.prepareLegacy()
        precondition(h.old.muted && h.v == .safe && h.dOut == virtualUID)
    try p.restoreLegacy()
    precondition(h.dOut == eq && h.old == eqInitial && h.sOut == dell)
    print("PASS exact UID, format, protected routes, non-owned alerts, lost-session rejection and rollback")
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
        let q = DispatchQueue(label: "fixtures")
        let h = Hardware()
        let engine = Renderer(h)
        let leg = try Ledger(directory: folder, build: sample.build)
        let user = LoginItem(directory: folder, executable: folder.appendingPathComponent("controller"))
        let box = try SessionLock(directory: folder)
        requireError { _ = try SessionLock(directory: folder) }
        var status = MenuState()
        let existing = Legacy(leg)
        func launch() -> Controller {
            let c = Controller(queue: q, lock: box, plane: ControlPlane(sample,h), renderer: engine,
                               legacy: existing, ledger: leg, loginItem: user)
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
        wait(.available)
        precondition(h.writes.isEmpty && engine.starts == 0)
        c.send(.startup(true))
        q.sync {}
        precondition(status.startup)
        c.send(.firstUse)
        wait(.ready)
        precondition(!engine.isRunning && h.v == .safe && !leg.value.approved)
        q.sync { h.device=89 }
        c.post(.topology)
        wait(.error)
        c.send(.audition)
        q.sync {}
        precondition(!engine.isRunning && engine.starts==0)
        c.send(.firstUse)
        wait(.ready)
        c.send(.audition)
        wait(.live)
        precondition(h.v == Level(scalar: 0.05, muted: false) && engine.checks == 2)
        precondition(!status.bypass && h.sOut == virtualUID)
        let starts = engine.starts
        c.send(.bypass(true))
        q.sync {}
        precondition(status.bypass && h.sOut == dell && h.dOut == virtualUID)
        for _ in 0..<24 {
            c.send(.toggleMute)
            q.sync {}
            precondition(h.v.muted && h.sOut == virtualUID && status.stage == .muted)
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
        q.sync {}
        precondition(!status.bypass && h.sOut == virtualUID && engine.isRunning)
        print("PASS 24 mute, zero, unmute and system control cycles, fast toggles and manual alert override")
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
        wait(.waiting)
        q.sync { h.device = 1234; h.v = Level(scalar: 1, muted: false) }
        c.post(.topology)
        wait(.muted)
        precondition(h.v == Level(scalar: 0.625, muted: true) && engine.checks == 2)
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
        precondition(h.v == Level(scalar: 0.7, muted:false) && engine.checks == 2)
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
        q.sync { h.dOut = virtualUID }
        c.send(.resume)
        wait(.live)
        c.send(.bypass(true))
        q.sync {
            precondition(h.sOut == dell && h.dOut == virtualUID)
            existing.reclaim = h
        }
        c.send(.rollback)
        wait(.off)
        precondition(h.dOut == eq && h.sOut == dell && h.old == eqInitial && !leg.value.ownsLegacy)
        precondition(StateStore(directory: folder).load()?.resumeIntent == false)
        print("PASS eqMac reclaim of both routes during return from active bypass")
        c.send(.bypass(false))
        q.sync {}
        let later = Level(scalar:0.21,muted:true)
        q.sync { h.old=later }
        c.send(.resume)
        wait(.live)
        precondition(status.original==21 && status.originalMuted && h.v.scalar==0.7)
        q.sync { h.old=Level(scalar:0.91,muted:false) }
        c.send(.startup(false))
        wait(.off)
        q.sync {}
        precondition(!status.startup && !engine.isRunning && h.dOut == eq && h.sOut == dell && h.old==later)
        precondition(!FileManager.default.fileExists(atPath:user.url.path))
        c.send(.resume)
        wait(.live)
        q.sync { h.device=0 }
        c.post(.topology)
        wait(.waiting)
        c.send(.rollback)
        wait(.error)
        precondition(leg.value.reverting && status.primary == "重试切回 eqMac" && !engine.isRunning)
        q.sync { h.device=58 }
        c.post(.topology)
        c.send(.rollback)
        wait(.off)
        precondition(!leg.value.reverting && h.old==later && !leg.value.ownsLegacy)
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
        wait(.error)
        precondition(h.sOut == phones && h.v == .safe && !engine.isRunning)
        q.sync { h.sOut = virtualUID }
        c.send(.resume)
        wait(.live)
        c.send(.rollback)
        wait(.off)
        c.send(.resume)
        wait(.live)
        try q.sync { try leg.update { $0.eq = LegacyPID(pid: 111, birth: 1) } }
        c.send(.quitEQ)
        wait(.held)
        precondition(status.independent && leg.value.eq == nil && h.v == .safe && !engine.isRunning)
        c.send(.resume)
        wait(.live)
        precondition(status.independent && status.eqAvailable)
        c.send(.bypass(true))
        q.sync { h.device=0; h.sOut=speaker }
        c.post(.topology)
        wait(.waiting)
        c.send(.bypass(false))
        q.sync {}
        precondition(!status.bypass && h.sOut == speaker)
        q.sync { h.device=95 }
        c.post(.topology)
        wait(.live)
        precondition(!status.bypass && h.sOut == virtualUID)
        c.send(.exit)
        q.sync {}
        precondition(h.dOut == virtualUID && h.v == .safe && !engine.isRunning)
        print("PASS explicit eqMac quit, disable bypass while offline, no automatic relaunch on exit")
        try leg.update { $0.ownsLegacy=false; $0.helper=false; $0.quitEQ=nil }
        let bare = Baseline(build:sample.build,user:getuid(),targetUID:dell,eqUID:eq,builtinUID:speaker,
                            eqLevel:.safe,eqSHA:nil,helperSHA:nil,plistSHA:nil,receipt:hash)
        let plain = Legacy(leg)
        plain.canReturn = false
        q.sync { h.dOut = dell; h.sOut = dell; status = MenuState() }
        c = Controller(queue:q,lock:box,plane:ControlPlane(bare,h),renderer:engine,legacy:plain,
                       ledger:leg,loginItem:user)
        c.display = { status = $0 }
        c.begin()
        wait(.off)
        c.send(.resume)
        wait(.live)
        precondition(!status.eqAvailable && h.dOut == virtualUID && h.sOut == virtualUID)
        c.send(.bypass(true))
        q.sync {}
        precondition(h.sOut == dell)
        c.send(.pause)
        wait(.held)
        precondition(h.sOut == virtualUID && h.dOut == virtualUID && h.v == .safe)
        c.send(.rollback)
        wait(.error)
        precondition(h.sOut == virtualUID && h.dOut == virtualUID)
        c.send(.directReturn)
        wait(.other)
        precondition(h.sOut == dell && h.dOut == dell && h.v == .safe && !engine.isRunning)
        print("PASS standalone pause, no implicit direct fallback, explicitly confirmed return")
        print("PASS rejected notification write, external headphone override and eqMac handoff")
        print("PASS same-UID live ID swap 89 -> 55, stale first-use rejection, sleep/wake, late full scale, login disable, offline rollback retry")
        print("PASS real Swift controller with isolated endpoints: first use, KVM, mute, zero, restart, new login, pause, resume, headphones, rollback")
    }
}
