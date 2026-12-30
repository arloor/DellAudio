// Statically substituted endpoints. No real device setter, process-control
// function, daemon registry or playback server is present in this executable.
import Foundation
import CoreAudio

enum AudioEvent { case topology, controls, restart, wake, sleep, session }
let dell = "fixture.bound"
let speaker = "fixture.builtin"
let phones = "fixture.phones"
let mic = "fixture.input"
let hash = String(repeating: "a", count: 64)
let sample = Baseline(build: "fixture", user: getuid(), targetUID: dell, receipt: hash)

final class Hardware {
    var changed: ((AudioEvent) -> Void)?
    var device: UInt32 = 77
    var deviceUID = dell
    var channels = 2
    var rate = 48000
    var driver: UInt32 = 105
    var displayName = Build.targetName
    var dOut = phones
    var sOut = speaker
    var v = Level(scalar: 1, muted: false)
    var builtin = Level(scalar: 1, muted: false)
    var user: UInt32 = 123
    var writes: [String] = []
    var listening = false
    var reject: UInt32?
    var switchAfterWrite = false
    var takeoverAttempts = 0
    var ignoreTakeover = false
    var delayTakeover = false
    private var pendingReads = 0
    var badDriver = false
    var duplicate = false
    func inventory() -> Inventory {
        if pendingReads > 0 {
            pendingReads -= 1
            if pendingReads == 0 { dOut = virtualUID }
        }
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
            outputDevice(19, speaker, "Speaker", kAudioDeviceTransportTypeBuiltIn, builtin),
            outputDevice(20, phones, "Headphones", kAudioDeviceTransportTypeBuiltIn, .safe)]
        if driver != 0 { all.append(outputDevice(driver, virtualUID, "virtual", kAudioDeviceTransportTypeVirtual, v)) }
        if device != 0 {
            all.append(outputDevice(device, deviceUID, displayName, kAudioDeviceTransportTypeDisplayPort))
            if duplicate { all.append(outputDevice(device+1, deviceUID, displayName, kAudioDeviceTransportTypeDisplayPort)) }
        }
        let raw = try! JSONSerialization.data(withJSONObject: ["devices": all, "time":1, "dOut":dOut,
                                                               "sOut":sOut, "microphone":mic])
        return try! JSONDecoder().decode(Inventory.self, from: raw)
    }
    func write(object: UInt32, uid: String, key: UInt32, scope: UInt32, bits: UInt32,
               takingOver link: Link? = nil, explicitAlert: Bool = false,
               recoveringAlerts session: UInt32? = nil) throws {
        if let link {
            precondition(key == defaultKey && uid == virtualUID && dOut == dell &&
                         inventory().scene(sample, login: user).link == link)
            takeoverAttempts += 1
            if ignoreTakeover { return }
        }
        guard reject != key else { throw DailyFailure.reason("simulated failure") }
        if let session {
            precondition(session != 0 && session == user && !explicitAlert && object == systemID &&
                         key == systemKey && uid == virtualUID && bits == driver && dOut == virtualUID)
        }
        if explicitAlert {
            precondition(user != 0 && object == systemID && scope == global && key == systemKey && uid != mic)
            precondition(inventory().unique(uid)?.id == bits)
            writes.append("\(uid).\(key)")
            sOut = uid
            return
        }
        precondition(user != 0 && uid != speaker && uid != phones && uid != mic)
        writes.append("\(uid).\(key)")
        if object == systemID {
            precondition(scope == global && inventory().unique(uid)?.id == bits)
            precondition([virtualUID, dell].contains(uid))
            if key == defaultKey && link == nil { precondition(uid == dell && dOut == virtualUID && v == .safe) }
            if key == defaultKey && link != nil && delayTakeover { pendingReads = 3 }
            else if key == defaultKey { dOut = uid }
            else if key == systemKey { sOut = uid }
            else { preconditionFailure("unexpected system write") }
        } else {
            precondition(scope == output && uid == virtualUID)
            precondition(inventory().unique(uid)?.id == object)
            var value = v
            if key == volumeKey { value.scalar = Float(bitPattern: bits) }
            else if key == muteKey { value.muted = bits != 0 }
            else { preconditionFailure("unexpected control write") }
            precondition(value.valid)
            v = value
        }
        if switchAfterWrite { dOut = phones; switchAfterWrite = false }
    }
    func login() -> UInt32 { user }
    func reset() { listening = false }
    func updateListeners(_ snap: Inventory, targetUID: String) throws { precondition(targetUID == dell); listening = true }
}
final class Renderer {
    var stats = RenderStats()
    var interrupted: ((Int32) -> Void)?
    var isRunning = false
    var starts = 0
    var forbid = false
    var changeOnArm: Level?
    var gated = false
    let h: Hardware
    init(_ h: Hardware) { self.h = h }
    func openSilent() throws {
        precondition(h.v == .safe && h.dOut == virtualUID &&
                     h.device != 0 && h.rate == 48000 && h.deviceUID == dell && !isRunning)
        if forbid { throw DailyFailure.reason("rejected agent") }
        gated = true
        isRunning = true
    }
    func authorize(_ value: Level) throws {
        precondition(gated && value.valid && value == h.v && h.dOut == virtualUID)
        isRunning = true
        if let changeOnArm { h.v = changeOnArm; self.changeOnArm = nil }
        gated = false
        starts += 1
    }
    func stop() { isRunning = false; gated = false }
}

