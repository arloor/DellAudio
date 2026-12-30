import Foundation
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
@main struct Control {
    static func run() throws {
        let args = CommandLine.arguments
        try check(args.count == 3 && args[1] == "inspect", "expected inspect and baseline")
        let base = try JSONDecoder().decode(Inventory.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let snap = Inventory()
        for uid in Set([base.dOut, base.sOut]) {
            try check(uid != virtualUID, "unexpected virtual output")
            _ = try device(uid)
        }
        let displays = base.devices.filter { ["DELL U2723QE", "DELL U2725QE"].contains($0.name) && $0.eligible(for: $0.name) }
        try check(displays.count == 1, "ambiguous baseline")
        try check(try device(displays[0].uid).eligible(for: displays[0].name), "display offline or changed")
        _ = try virtual()
        try check(snap.dOut == base.dOut && snap.sOut == base.sOut && snap.microphone == base.microphone,
                  "observe changed route")
        print("observe contract verified")
    }
    static func main() {
        do { try run() }
        catch { fputs("control failed: \(error)\n",stderr); exit(1) }
    }
}
