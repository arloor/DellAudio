import Foundation
import CoreAudio

struct Baseline: Codable {
    let build: String
    let user: UInt32
    let targetUID: String
    let eqUID: String
    let builtinUID: String
    let eqLevel: Level
    let eqSHA: String?
    let helperSHA: String?
    let plistSHA: String?
    let receipt: String
    var directBaseline: Bool?

    func matches(target: String, owner: UInt32, release: String) -> Bool {
        build == release && user == owner && owner != 0 && targetUID == target &&
        eqUID == "EQMOutputCapture" && !builtinUID.isEmpty && eqLevel.valid &&
        Set([targetUID, builtinUID, virtualUID, eqUID]).count == 4 &&
        (helperSHA == nil) == (plistSHA == nil) &&
        [eqSHA, helperSHA, plistSHA, receipt].compactMap { $0 }.allSatisfy {
            $0.count == 64 && $0.allSatisfy { $0.isHexDigit && !$0.isUppercase }
        }
    }
}

extension Endpoint {
    var level: Level? {
        guard let scalar, let muted, canMute == true, canChangeLevel == true else { return nil }
        let value = Level(scalar: scalar, muted: muted)
        return value.valid ? value : nil
    }
    var isDriver: Bool {
        uid == virtualUID && model == "com.arloor.dellaudio.stereo48" && alive && streams == 1 &&
        inputs == 0 && transport == kAudioDeviceTransportTypeVirtual && channels == 2 &&
        hz == 48000 && physicalBits == 32 && level != nil
    }
}

extension Inventory {
    func unique(_ uid: String) -> Endpoint? {
        let matches = devices.filter { $0.uid == uid }
        guard !uid.isEmpty, matches.count == 1, let d = matches.first, d.id != 0,
              d.alive, d.streams > 0 else { return nil }
        return d
    }
    func scene(_ b: Baseline, login: UInt32) -> Scene {
        let target = unique(b.targetUID)
        let v = unique(virtualUID)
        func role(_ uid: String) -> Destination {
            if uid.isEmpty { return .unknown }
            guard let d = unique(uid) else { return .unknown }
            if uid == virtualUID { return d.isDriver ? .virtual : .unknown }
            if uid == b.targetUID { return .display }
            if b.eqSHA != nil, uid == b.eqUID, d.name == "DELL U2725QE (eqMac)" { return .eqMac }
            if uid == b.builtinUID && d.transport == kAudioDeviceTransportTypeBuiltIn &&
               d.scalar == 0 && d.muted == true { return .quietBuiltin }
            return .foreign
        }
        let present = devices.contains { $0.uid == b.targetUID && $0.alive }
        var key: Link?
        if let display = target, display.eligible, let frames = display.bufferFrames,
           frames > 0 && frames <= 2048, let v, v.isDriver, v.id != display.id, login > 0 {
            key = Link(physical: display.id, virtual: v.id, frames: frames, session: login)
        }
        return Scene(login: login, targetPresent: present, link: key,
                     output: role(dOut), alerts: role(sOut), controls: v?.isDriver == true ? v?.level : nil)
    }
}
