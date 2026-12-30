import Foundation

// Object IDs are valid only until the next detach. The catalog issues a Link
// solely for the bound hardware UID, the driver's UID and their exact formats.
struct Link: Equatable {
    let physical: UInt32
    let virtual: UInt32
    let frames: UInt32
    let session: UInt32
}

enum Destination: Equatable {
    case virtual, display, eqMac, quietBuiltin, foreign, unknown
    var permitted: Bool { self != .foreign && self != .unknown }
}

struct Scene: Equatable {
    var login: UInt32
    var targetPresent: Bool
    var link: Link?
    var output: Destination
    var alerts: Destination
    var controls: Level?

    // A physical alert route is accepted only for this controller's own,
    // verified handoff. Initial binding and calibration remain virtual-only.
    var direct = false
    var routed: Bool { output == .virtual && (alerts == .virtual || (direct && alerts == .display)) }
    var available: Bool {
        guard let link, login != 0, login == link.session, targetPresent, link.frames > 0,
              link.physical != 0, link.virtual != 0, link.physical != link.virtual else { return false }
        return controls?.valid == true && output.permitted && alerts.permitted
    }
}

enum WaitReason: Equatable {
    case user, display, settling, format, service, route, retry, failed, otherDevice, manual, paused
}

enum Directive: Equatable {
    case keep
    case close
    case bind(Link, UInt64)
    case wait(WaitReason, Double?)
    case relinquish(WaitReason)
}

// Decisions run serially with the executor. The executor checks the token,
// endpoints and controls again immediately before making a change.
struct DailyPolicy {
    private(set) var wanted: Bool
    private(set) var generation: UInt64 = 1
    private(set) var bound: Link?
    private(set) var inFlight: Link?
    private(set) var blocked = false
    private var candidate: Scene?
    private var steadyAt: Double?
    private var expires: Double?
    private var uncertainUntil: Double?
    private var prior: Link?
    private var retryAt: Double?
    private var attempts = 0
    private var last = -Double.infinity

    init(wanted: Bool) { self.wanted = wanted }

    private mutating func invalidate() {
        generation &+= 1
        bound = nil
        inFlight = nil
        candidate = nil
        steadyAt = nil
    }

    mutating func request(_ enable: Bool) {
        self = DailyPolicy(wanted: enable, generation: generation &+ 1)
    }

    private init(wanted: Bool, generation: UInt64) {
        self.wanted = wanted
        self.generation = generation
    }

    mutating func detached() {
        invalidate()
        prior = nil
        uncertainUntil = nil
        retryAt = nil
        expires = nil
        blocked = false
        attempts = 0
    }

    mutating func failed(at now: Double) {
        invalidate()
        if expires == nil { expires = now + 12 }
        let delay: [Double] = [0.25, 0.5, 1, 2, 5]
        retryAt = min(expires!, now + delay[min(attempts, delay.count - 1)])
        attempts += 1
    }

    func accepts(_ link: Link, token: UInt64, scene: Scene) -> Bool {
        wanted && !blocked && generation == token && inFlight == link && scene.available &&
        scene.link == link && scene.routed && scene.alerts == .virtual
    }

    mutating func established(_ link: Link, token: UInt64, scene: Scene, now: Double) -> Bool {
        guard accepts(link, token: token, scene: scene), now <= (expires ?? now) else { return false }
        bound = link
        prior = link
        inFlight = nil
        candidate = nil
        steadyAt = nil
        expires = nil
        retryAt = nil
        uncertainUntil = nil
        attempts = 0
        return true
    }

    private mutating func yield(_ reason: WaitReason) -> Directive {
        request(false)
        return .relinquish(reason)
    }

    mutating func observe(_ s: Scene, at now: Double) -> Directive {
        guard now.isFinite, now >= last else { return .keep }
        last = now
        guard wanted else { return .wait(.paused, nil) }
        let active = bound ?? inFlight
        if s.login == 0 {
            detached()
            return active != nil ? .close : .wait(.user, nil)
        }
        if s.output == .foreign || s.alerts == .foreign {
            return yield(.otherDevice)
        }
        // A route may disappear before or after the hardware. Never pull an
        // output back while the same display is still present and another
        // default has been chosen. A real detach clears the short grace time.
        if s.targetPresent && (prior == s.link || inFlight == s.link) &&
            s.link != nil && !s.routed {
            prior = s.link
            if uncertainUntil == nil { uncertainUntil = now + 3 }
            if now >= uncertainUntil! { return yield(.manual) }
            if active != nil { invalidate(); return .close }
            return .wait(.route, uncertainUntil)
        }
        if !s.targetPresent {
            if let until = uncertainUntil, now >= until { return yield(.manual) }
            detached()
            return active != nil ? .close : .wait(.display, nil)
        }
        if s.routed { uncertainUntil = nil }
        if let active {
            if s.link == active, s.available, s.routed { return .keep }
            invalidate()
            return .close
        }
        if blocked { return .wait(.failed, nil) }
        if expires == nil { expires = now + 12 }
        if let end = expires, now >= end {
            blocked = true
            invalidate()
            return .wait(.failed, nil)
        }
        if let retry = retryAt, now < retry { return .wait(.retry, retry) }
        if !s.available || s.link == nil {
            candidate = nil
            steadyAt = nil
            let reason: WaitReason = s.controls == nil || s.output == .unknown ||
                                     s.alerts == .unknown ? .service : .format
            return .wait(reason, min(expires!, now + 0.5))
        }
        if s != candidate {
            candidate = s
            steadyAt = now + 0.24
        }
        if let ready = steadyAt, now < ready { return .wait(.settling, min(ready, expires!)) }
        guard let link = s.link else { return .wait(.service, expires) }
        inFlight = link
        generation &+= 1
        return .bind(link, generation)
    }
}

extension Level {
    // The eight bytes are accepted exactly once by an Agent born with its
    // audio gate closed. Stored zero and independent mute remain distinct.
    func permit() -> Data? {
        guard valid else { return nil }
        var bits = scalar.bitPattern.littleEndian
        var data = Data([68, 65, 1, muted ? 1 : 0])
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        return data
    }
}

enum DailyFailure: LocalizedError {
    case reason(String)
    var errorDescription: String? {
        switch self { case .reason(let message): return message }
    }
}

func ensure(_ ok: Bool, _ message: String) throws {
    if !ok { throw DailyFailure.reason(message) }
}
