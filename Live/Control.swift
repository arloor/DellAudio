import Foundation
import AppKit
import CoreAudio

enum Problem: Error { case unsafe(String) }
func check(_ ok: Bool, _ reason: String) throws {
    if !ok { throw Problem.unsafe(reason) }
}
func device(_ uid: String) throws -> Endpoint {
    let found = Inventory().devices.filter { $0.uid == uid && $0.alive && $0.streams > 0 }
    try check(found.count == 1 && !uid.isEmpty,"UID unavailable or ambiguous")
    return found[0]
}
func virtual() throws -> Endpoint {
    let v = try device(virtualUID)
    try check(v.channels == 2 && v.streams == 1 && v.inputs == 0 && v.hz == 48000 &&
              v.transport == kAudioDeviceTransportTypeVirtual &&
              v.scalar != nil && v.muted != nil && v.canChangeLevel == true && v.canMute == true, "virtual contract")
    return v
}
func matches(_ id: UInt32, _ uid: String) -> Bool {
    string(id,kAudioDevicePropertyDeviceUID) == uid
}
func writeValue<T>(_ object: UInt32, _ key: UInt32, _ scope: UInt32, _ value: T) throws {
    var address = AudioObjectPropertyAddress(mSelector: key,mScope: scope,mElement: 0)
    var value = value
    let status = withUnsafePointer(to: &value) {
        AudioObjectSetPropertyData(object,&address,0,nil,UInt32(MemoryLayout<T>.size),$0)
    }
    try check(status == 0, "write status \(status)")
}
func waitFor(_ description: String, _ condition: () throws -> Bool) throws {
    for _ in 0..<50 {
        if try condition() { return }
        usleep(20_000)
    }
    throw Problem.unsafe("timeout \(description)")
}
func setControls(_ uid: String, _ scalar: Float, _ muted: Bool, _ legacy: Bool = false) throws {
    let d = try device(uid)
    try check((0...1).contains(scalar) && scalar.isFinite && (uid == virtualUID ||
              (legacy && d.name == "DELL U2725QE (eqMac)" && uid != virtualUID)),
              "protected output")
    try check(matches(d.id,uid), "UID changed before mute")
    try writeValue(d.id,muteKey,output,UInt32(1))
    try waitFor("mute") { try device(uid).muted == true }
    try check(matches(d.id,uid), "UID changed before scalar")
    try writeValue(d.id,volumeKey,output,scalar)
    try waitFor("scalar") {
        let value = try device(uid).scalar ?? -2
        return scalar == 0 ? value == 0 : abs(value-scalar) < 0.002
    }
    if muted, try device(uid).muted != true {
        try check(matches(d.id,uid), "UID changed before mute readback")
        try writeValue(d.id,muteKey,output,UInt32(1))
    }
    if !muted {
        try check(matches(d.id,uid) && Inventory().dOut == uid, "unmute target changed")
        try writeValue(d.id,muteKey,output,UInt32(0))
    }
    try waitFor("mute readback") { try device(uid).muted == muted }
}
func select(_ key: UInt32, _ uid: String, from expected: String) throws {
    let d = try device(uid)
    let before = Inventory()
    let current = key == defaultKey ? before.dOut : before.sOut
    try check(current == expected && matches(d.id,uid),"route was changed externally")
    if expected != uid { try writeValue(systemID,key,global,d.id) }
    try waitFor("route") {
        let after = Inventory()
        return (key == defaultKey ? after.dOut : after.sOut) == uid
    }
}
@main struct Control {
    static func run() throws {
        let args = CommandLine.arguments
        try check(args.count >= 3,"need action and baseline")
        let base = try JSONDecoder().decode(Inventory.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let snap = Inventory()
        let bound = base.devices.filter { $0.eligible }
        try check(bound.count == 1, "binding")
        let uid = bound[0].uid
        let old = base.devices.filter { $0.uid == base.dOut && $0.name == "DELL U2725QE (eqMac)" }
        let fromEQ = base.dOut == "EQMOutputCapture" && old.count == 1 &&
                     old[0].muted != nil && old[0].scalar != nil
        try check(base.sOut == uid && (fromEQ || base.dOut == uid), "unexpected baseline")
        switch args[1] {
        case "quit-stale-eq":
            try check(fromEQ && args.count==4 && snap.dOut==uid && snap.sOut==uid &&
                      snap.microphone==base.microphone && !snap.devices.contains { $0.uid==base.dOut },
                      "must be the recorded physical fallback with eqMac output missing")
            try check(try device(uid).eligible,"display changed")
            guard let pid=Int32(args[3]), let app=NSRunningApplication(processIdentifier:pid),
                  app.bundleIdentifier=="com.bitgapp.eqmac",
                  app.executableURL?.path=="/Applications/eqMac.app/Contents/MacOS/eqMac",
                  !app.isTerminated, app.terminate() else { throw Problem.unsafe("stale eqMac process") }
        case "inspect":
            _ = try virtual()
            try check(snap.dOut == base.dOut && snap.sOut == base.sOut && snap.microphone == base.microphone, "observe changed route")
            try check(try device(uid).eligible, "display offline")
            print("observe contract verified")
        case "zero":
            _ = try virtual()
            try setControls(virtualUID,0,true)
        case "restore":
            try check(fromEQ, "standalone return requires explicit display confirmation")
            if snap.dOut == virtualUID {
                try setControls(virtualUID,0,true)
                try check(try device(uid).eligible, "display unavailable, stay silent")
                let previous = try device(base.dOut)
                try check(previous.name == old[0].name, "unexpected previous route")
                try setControls(base.dOut,old[0].scalar!,true,true)
                try select(defaultKey,base.dOut,from:virtualUID)
            }
            let alerts = Inventory().sOut
            if snap.sOut == virtualUID && (alerts == virtualUID ||
               (snap.dOut == virtualUID && alerts == base.dOut)) {
                // macOS may move a following system output with the default.
                try check(try device(uid).eligible, "original alerts offline")
                try select(systemKey,base.sOut,from:alerts)
            }
            if snap.dOut == virtualUID && Inventory().dOut == base.dOut {
                try setControls(base.dOut,old[0].scalar!,old[0].muted!,true)
            }
            print("owned routes restored")
        default: throw Problem.unsafe("invalid action")
        }
    }
    static func main() {
        do { try run() }
        catch { fputs("control failed: \(error)\n",stderr); exit(1) }
    }
}
