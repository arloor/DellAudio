// Statically substituted endpoints. No real device setter, process-control
// function, daemon registry or playback server is present in this executable.
import Foundation
import CoreAudio

enum AudioEvent { case topology, controls, restart, wake, sleep, session, legacy }
let eq = "EQMOutputCapture"
let dell = "fixture.bound"
let speaker = "fixture.builtin"
let phones = "fixture.phones"
let mic = "fixture.input"
let eqInitial = Level(scalar: 0.50883555, muted: false)
let hash = String(repeating: "a", count: 64)
let sample = Baseline(build: "fixture", user: getuid(), targetUID: dell, eqUID: eq, builtinUID: speaker,
                      eqLevel: eqInitial, eqSHA: hash, helperSHA: hash, plistSHA: hash, receipt: hash)

final class Hardware {
    var changed: ((AudioEvent) -> Void)?
    var device: UInt32 = 77
    var deviceUID = dell
    var channels = 2
    var rate = 48000
    var driver: UInt32 = 105
    var dOut = eq
    var sOut = dell
    var v = Level(scalar: 1, muted: false)
    var old = eqInitial
    var builtin = Level.safe
    var user: UInt32 = 123
    var writes: [String] = []
    var reject: UInt32?
    var switchAfterWrite = false
    var badDriver = false
    var duplicate = false
    func inventory() -> Inventory {
        func outputDevice(_ id: UInt32, _ uid: String, _ name: String, _ kind: UInt32, _ level: Level? = nil) -> [String: Any] {
            var entry: [String: Any] = [
                "id": id, "name": name, "uid": uid, "transport": kind, "alive": true, "streams": 1,
                "inputs": 0, "hz": uid == deviceUID ? rate : 48000, "channels": uid == deviceUID ? channels : 2,
                "physicalBits": uid == deviceUID ? 24 : 32, "bufferFrames": 512,
                "canChangeLevel": level != nil, "canMute": level != nil]
            if let level {
                entry["muted"] = level.muted
                entry["scalar"] = level.scalar
            }
            if uid == virtualUID { entry["model"] = badDriver ? "other" : "com.arloor.dellaudio.stereo48" }
            return entry
        }
        var all = [
            outputDevice(18, eq, "DELL U2725QE (eqMac)", kAudioDeviceTransportTypeVirtual, old),
            outputDevice(19, speaker, "Speaker", kAudioDeviceTransportTypeBuiltIn, builtin),
            outputDevice(20, phones, "Headphones", kAudioDeviceTransportTypeBluetooth, .safe)]
        if driver != 0 { all.append(outputDevice(driver, virtualUID, "virtual", kAudioDeviceTransportTypeVirtual, v)) }
        if device != 0 {
            all.append(outputDevice(device, deviceUID, "DELL U2725QE", kAudioDeviceTransportTypeDisplayPort))
            if duplicate { all.append(outputDevice(device+1, deviceUID, "DELL U2725QE", kAudioDeviceTransportTypeDisplayPort)) }
        }
        let raw = try! JSONSerialization.data(withJSONObject: ["devices": all, "time":1, "dOut":dOut,
                                                               "sOut":sOut, "microphone":mic])
        return try! JSONDecoder().decode(Inventory.self, from: raw)
    }
    func write(object: UInt32, uid: String, key: UInt32, scope: UInt32, bits: UInt32) throws {
        guard reject != key else { throw DailyFailure.reason("simulated failure") }
        precondition(user != 0 && uid != speaker && uid != phones && uid != mic)
        writes.append("\(uid).\(key)")
        if object == systemID {
            precondition(scope == global && inventory().unique(uid)?.id == bits)
            precondition([eq, virtualUID, dell].contains(uid))
            if uid == virtualUID && key == defaultKey { precondition(v == .safe) }
            if key == defaultKey { dOut = uid }
            else if key == systemKey { sOut = uid }
            else { preconditionFailure("unexpected system write") }
        } else {
            precondition(scope == output && (uid == virtualUID || uid == eq))
            precondition(inventory().unique(uid)?.id == object)
            var value = uid == virtualUID ? v : old
            if key == volumeKey { value.scalar = Float(bitPattern: bits) }
            else if key == muteKey { value.muted = bits != 0 }
            else { preconditionFailure("unexpected control write") }
            precondition(value.valid)
            if uid == virtualUID { v = value } else { old = value }
        }
        if switchAfterWrite { dOut = phones; switchAfterWrite = false }
    }
    func login() -> UInt32 { user }
    func reset() {}
    func updateListeners(_ snap: Inventory, targetUID: String) throws { precondition(targetUID == dell) }
}
final class Legacy {
    var canReturn = true
    var ledger: Ledger
    func quitPaused() throws { try ledger.update { $0.eq = nil } }
    init(_ ledger: Ledger) { self.ledger = ledger }
    func claim(session: UInt32) throws {
        try ledger.update { $0.ownsLegacy = true; $0.session = session; $0.helper = true }
    }
    var reclaim: Hardware?
    func resumeEQ(openIfMissing: Bool) throws {
        if openIfMissing, let h = reclaim {
            h.dOut = eq
            h.sOut = eq
            reclaim = nil
        }
    }
    func resumeHelper() throws { try ledger.update { $0.ownsLegacy = false; $0.helper = false } }
    func resumePaused() throws {}
}
final class Renderer {
    var stats = RenderStats()
    var interrupted: ((Int32) -> Void)?
    var isRunning = false
    var checks = 0
    var starts = 0
    var forbid = false
    var changeOnArm: Level?
    var gated = false
    let h: Hardware
    init(_ h: Hardware) { self.h = h }
    func initialCheck() throws {
        precondition(!isRunning && h.v == .safe)
        checks += 1
    }
    func openSilent() throws {
        precondition(h.v == .safe && h.dOut == virtualUID && h.sOut == virtualUID &&
                     h.device != 0 && h.rate == 48000 && h.deviceUID == dell && !isRunning)
        if forbid { throw DailyFailure.reason("rejected agent") }
        gated = true
        isRunning = true
    }
    func authorize(_ value: Level) throws {
        precondition(gated && value.valid && value == h.v && h.dOut == virtualUID && h.sOut == virtualUID)
        isRunning = true
        if let changeOnArm { h.v = changeOnArm; self.changeOnArm = nil }
        gated = false
        starts += 1
    }
    func stop() { isRunning = false; gated = false }
}

