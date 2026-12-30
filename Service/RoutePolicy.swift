// Pure control logic. There is deliberately no HAL executor in the offline build.
struct Level: Codable, Equatable {
    var scalar: Float
    var muted: Bool

    var valid: Bool { scalar.isFinite && (0...1).contains(scalar) }
    var quiet: Bool { !valid || muted || scalar == 0 }
    static let safe = Level(scalar: 0, muted: true)
}

enum Output: Codable, Equatable {
    case virtual
    case fallback
    case physical(String)
    case other(String)
}

struct Saved: Equatable {
    let schemaVersion: Int
    let targetUID: String
    var level: Level
    var resumeIntent: Bool
    var strict: Bool
    var previousAlert: Output?
    var lastAlert: Output?
    var pending = false

    var valid: Bool {
        schemaVersion == 1 && !targetUID.isEmpty && targetUID != "com.arloor.dellaudio.output"
            && level.valid
    }
}

struct Device: Equatable {
    var uid: String
    var id: UInt32
    var name = "DELL U2725QE"
    var rate = 48_000
    var channels = 2
    var physical = true
    var alive = true
    var stable = true

    func supports(_ target: String) -> Bool {
        uid == target && id != 0 && rate == 48_000 && channels == 2 && physical && alive && stable
    }
}

struct Snapshot: Equatable {
    var device: Device?
    var output: Output
    var alert: Output
    var controls: Level
    var connected = true
    var activeUser = true
    var session: UInt64 = 1
    var openID: UInt32?
    var alertAvailable = true
}

enum Event {
    case observe
    case confirm(String, Level)
    case adjust(Level, sequence: UInt64, session: UInt64)
    case strict(Bool)
    case manualOutput
    case manualAlert
    case sessionLost
    case restart
    case switchUser
    case alertFailed
}

enum Operation: Equatable {
    case stop
    case restore(Level)
    case selectVirtual
    case routeAlert(Output)
    case start(String, UInt32)
}

struct Action: Equatable {
    let generation: UInt64
    let expected: Snapshot
    let operation: Operation
    let reason: String
}

struct RoutePolicy {
    private(set) var saved: Saved?
    private(set) var generation: UInt64 = 0
    private(set) var owned = false
    private(set) var restoring = false
    private(set) var timedOut = false
    private(set) var alertUncontrolled = false
    private(set) var lastSequence: UInt64 = 0
    private(set) var errors = 0
    private var fallbackSince: Double?
    private var deadline: Double?
    private var previousID: UInt32?
    private var session: UInt64?
    private var invalidSession: UInt64?
    private var controlsPending: Level?
    private var alertDeadline: Double?
    private var alertOverride = false
    private var alertPending: Output?
    private var releasing = false
    private var lastTime = -Double.infinity
    private var retry: (op: Operation, next: Double, attempts: Int, limit: Double)?

    private mutating func request(_ op: Operation, snapshot: Snapshot, at now: Double,
                                  reason: String) -> [Action] {
        var attempts = 0
        var limit = now + 12
        if let previous = retry, previous.op == op {
            if now >= previous.limit {
                timedOut = true
                errors += 1
                relinquish()
                retry = nil
                if snapshot.openID != nil {
                    return [Action(generation: generation, expected: snapshot,
                                   operation: .stop, reason: "unconfirmed action")]
                }
                return []
            }
            guard now >= previous.next else { return [] }
            attempts = previous.attempts
            limit = previous.limit
        }
        let delays = [0.25, 0.5, 1, 2, 5]
        retry = (op, now + delays[min(attempts, delays.count - 1)], attempts + 1, limit)
        return [Action(generation: generation, expected: snapshot, operation: op, reason: reason)]
    }

    init(saved: Saved? = nil) {
        if var s = saved, s.valid {
            if s.pending { s.level.muted = true }
            self.saved = s
            restoring = s.resumeIntent
        }
    }

    // One write per fresh observation. A readback is necessary before
    // advancing to the next operation, even for the service's own writes.
    func accepts(_ action: Action, current: Snapshot) -> Bool {
        guard action.generation == generation else { return false }
        if action.operation == .stop {
            return current.session == action.expected.session && current.openID == action.expected.openID
        }
        guard action.expected == current else { return false }
        guard current.activeUser, current.connected, current.session != 0 else { return false }
        if case .start(let uid, let id) = action.operation {
            return saved?.targetUID == uid && current.device?.id == id
                && current.device?.supports(uid) == true && current.output == .virtual
                && current.controls == saved?.level && !current.controls.quiet
        }
        return true
    }

    private mutating func relinquish() {
        saved?.resumeIntent = false
        owned = false
        restoring = false
        deadline = nil
        fallbackSince = nil
        releasing = true
    }

    mutating func reduce(_ s: Snapshot, event: Event, now: Double) -> [Action] {
        guard now.isFinite, now >= lastTime else { return [] }
        lastTime = now
        generation &+= 1
        let token = generation
        func issue(_ op: Operation, _ why: String) -> [Action] {
            [Action(generation: token, expected: s, operation: op, reason: why)]
        }
        func close(_ why: String) -> [Action] {
            s.openID == nil ? [] : issue(.stop, why)
        }
        if case .switchUser = event {
            self = RoutePolicy()
            generation = token
            return close("user changed")
        }
        guard s.activeUser else {
            self = RoutePolicy()
            generation = token
            return close("inactive user")
        }
        if !s.controls.valid { return close("invalid control readback") }
        if !s.connected || s.session == 0 || invalidSession == s.session {
            if let target = saved?.targetUID, saved?.resumeIntent == true,
               s.device?.supports(target) == true {
                if deadline == nil { deadline = now + 12 }
                if now >= deadline! {
                    timedOut = true
                    errors += 1
                    relinquish()
                }
            } else { deadline = nil }
            if session == s.session { invalidSession = s.session }
            owned = false
            restoring = saved?.resumeIntent == true
            session = nil
            alertPending = nil
            return close("link unavailable")
        }
        if session != s.session {
            session = s.session
            retry = nil
            controlsPending = nil
            lastSequence = 0
            owned = false
            restoring = saved?.resumeIntent == true
            alertPending = nil
            if s.openID != nil { return close("new session") }
        }
        if let pending = retry {
            switch pending.op {
            case .restore(let level) where s.controls == level: retry = nil
            case .selectVirtual where s.output == .virtual: retry = nil
            case .start(_, let id) where s.openID == id: retry = nil
            default:
                if !s.connected || s.device?.id != previousID { retry = nil }
            }
        }
        if let requested = alertPending, s.alert == requested {
            saved?.lastAlert = requested
            alertPending = nil
            alertDeadline = nil
        } else if alertPending != nil, let limit = alertDeadline, now >= limit {
            alertOverride = true
            alertPending = nil
            alertUncontrolled = true
            errors += 1
        }
        if s.controls == controlsPending { controlsPending = nil }
        if case .observe = event, owned, !restoring, controlsPending == nil, s.output == .virtual,
           s.device?.id == previousID, s.controls.valid, s.controls != saved?.level {
            // Settled controls can change before the explicit adjustment notification.
            saved?.level = s.controls
        }
        switch event {
        case .confirm(let uid, let level):
            guard level.valid, s.device?.supports(uid) == true else { return close("invalid confirmation") }
            let candidate = Saved(schemaVersion: 1, targetUID: uid, level: level,
                                  resumeIntent: true, strict: false, previousAlert: s.alert)
            guard candidate.valid else { return close("invalid UID") }
            saved = candidate
            retry = nil
            controlsPending = nil
            owned = false
            restoring = true
            timedOut = false
            releasing = false
            alertOverride = false
            alertUncontrolled = false
            alertPending = nil
            fallbackSince = nil
            deadline = now + 12
        case .manualOutput:
            relinquish()
        case .manualAlert:
            alertOverride = true
            alertPending = nil
            saved?.lastAlert = nil
        case .alertFailed:
            alertOverride = true
            alertPending = nil
            alertUncontrolled = true
            errors += 1
        case .adjust(let level, let seq, let origin):
            guard origin == s.session, seq > lastSequence, level.valid,
                  saved?.resumeIntent == true else { break }
            retry = nil
            lastSequence = seq
            controlsPending = s.controls == level ? nil : level
            saved?.level = level
        case .strict(let value):
            saved?.strict = value
            alertOverride = false
            alertUncontrolled = false
        case .restart, .sessionLost:
            invalidSession = s.session
            owned = false
            restoring = saved?.resumeIntent == true
            alertPending = nil
            return close("discard old session")
        case .switchUser, .observe: break
        }
        guard let state = saved else { return close("unbound") }
        let target = state.targetUID
        let matches = s.device?.uid == target
        let available = s.device?.supports(target) == true
        if case .other = s.output { relinquish() }
        if case .physical(let uid) = s.output, uid != target { relinquish() }
        if let device = s.device, device.uid != target { relinquish() }
        if let last = state.lastAlert, s.alert != last && alertPending == nil {
            // A foreign notification wins, including while the target is absent.
            alertOverride = true
            saved?.lastAlert = nil
        }
        if releasing || saved?.resumeIntent != true {
            if s.openID != nil { return close("handoff") }
            if releasing, !alertOverride, s.alert == state.lastAlert,
               let original = state.previousAlert, original != s.alert, s.alertAvailable {
                releasing = false
                saved?.lastAlert = nil
                if original == .virtual || (available && !state.level.quiet && original == .physical(target)) {
                    return issue(.routeAlert(original), "return owned alert")
                }
            }
            releasing = false
            return []
        }
        if owned && s.output != .virtual && available && previousID == s.device?.id {
            fallbackSince = fallbackSince ?? now
            if now - fallbackSince! >= 3 { relinquish() }
            return close("uncertain change of default")
        }
        if s.output == .virtual { fallbackSince = nil }
        if !matches || s.device?.alive == false {
            if let since = fallbackSince, now - since >= 3 { relinquish() }
            previousID = nil
            fallbackSince = nil
            deadline = nil
            restoring = saved?.resumeIntent == true
            owned = false
            if s.openID != nil { return close("target lost") }
            if !alertOverride && s.alert == state.lastAlert && s.alert == .physical(target) {
                if alertPending == .virtual { return [] }
                alertDeadline = now + 1
                alertPending = .virtual
                return issue(.routeAlert(.virtual), "target lost")
            }
            return []
        }
        if previousID != s.device?.id {
            previousID = s.device?.id
            owned = false
            restoring = true
            deadline = now + 12
            if s.openID != nil { return close("device identity changed") }
        }
        if !available || restoring {
            if deadline == nil { deadline = now + 12 }
            if now >= deadline! {
                timedOut = true
                errors += 1
                relinquish()
                return close("restore timeout")
            }
            if !available {
                owned = false
                restoring = true
                return close("unsupported format or unstable device")
            }
        }
        if s.openID != nil && (state.level.quiet || restoring || s.output != .virtual
                              || s.openID != s.device?.id) {
            return close("close gate before reconfiguration")
        }
        if s.controls != state.level {
            controlsPending = state.level
            return request(.restore(state.level), snapshot: s, at: now, reason: "restore virtual controls")
        }
        if s.output != .virtual {
            return request(.selectVirtual, snapshot: s, at: now, reason: "controls confirmed")
        }
        owned = true
        restoring = false
        deadline = nil
        let desired: Output = state.strict || state.level.quiet ? .virtual : .physical(target)
        if alertPending != nil && alertPending != desired {
            alertPending = nil
            alertDeadline = nil
        }
        if !alertOverride && s.alert != desired {
            guard s.alertAvailable else {
                alertUncontrolled = true
                return close("alert route unavailable")
            }
            if saved?.previousAlert == nil { saved?.previousAlert = s.alert }
            if alertPending == desired { return [] }
            alertPending = desired
            alertDeadline = now + 1
            return issue(.routeAlert(desired), "alert policy")
        }
        if !state.level.quiet && s.openID == nil, let id = s.device?.id {
            return request(.start(target, id), snapshot: s, at: now, reason: "route and controls confirmed")
        }
        return []
    }
}

struct Playback {
    private(set) var clients = 0
    private(set) var pendingFrames = 0
    private(set) var running = false
    private(set) var stopAt: Double?

    mutating func start() {
        clients += 1
        running = true
        stopAt = nil
    }
    mutating func submit(_ frames: Int) {
        if clients > 0 && frames > 0 { pendingFrames += frames }
    }
    mutating func stop(at time: Double) {
        guard clients > 0 else { return }
        clients -= 1
        if clients == 0 && pendingFrames == 0 { stopAt = time + 3 }
    }
    mutating func drain(_ frames: Int, at time: Double) {
        pendingFrames -= min(max(0, frames), pendingFrames)
        if clients == 0 && pendingFrames == 0 && running && stopAt == nil { stopAt = time + 3 }
    }
    mutating func tick(_ time: Double) {
        if let limit = stopAt, time >= limit && clients == 0 && pendingFrames == 0 {
            running = false
            stopAt = nil
        }
    }
    mutating func revoke() { self = Playback() }
}
