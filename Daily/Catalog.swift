import Foundation
import CoreAudio

struct Baseline: Codable {
    let build: String
    let user: UInt32
    let targetUID: String
    let receipt: String

    func matches(target: String, owner: UInt32, release: String) -> Bool {
        build == release && user == owner && owner != 0 && targetUID == target &&
        !targetUID.isEmpty && targetUID != virtualUID &&
        receipt.count == 64 && receipt.allSatisfy { $0.isHexDigit && !$0.isUppercase }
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
            return .foreign
        }
        let present = devices.contains { $0.uid == b.targetUID && $0.alive }
        var key: Link?
        if let display = target, display.eligible(for: Build.targetName), let frames = display.bufferFrames,
           frames > 0 && frames <= 2048, let v, v.isDriver, v.id != display.id, login > 0 {
            key = Link(physical: display.id, virtual: v.id, frames: frames, session: login)
        }
        return Scene(login: login, targetPresent: present, link: key,
                     output: role(dOut), alerts: role(sOut), controls: v?.isDriver == true ? v?.level : nil,
                     alertName: unique(sOut)?.name ?? "")
    }
}
