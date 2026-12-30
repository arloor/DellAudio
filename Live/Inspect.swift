import Foundation
import CoreAudio
import Darwin

let systemID = AudioObjectID(kAudioObjectSystemObject)
let global = kAudioObjectPropertyScopeGlobal
let output = kAudioObjectPropertyScopeOutput
let input = kAudioObjectPropertyScopeInput
let virtualUID = "com.arloor.dellaudio.output"
let volumeKey = kAudioDevicePropertyVolumeScalar
let muteKey = kAudioDevicePropertyMute
let defaultKey = kAudioHardwarePropertyDefaultOutputDevice
let systemKey = kAudioHardwarePropertyDefaultSystemOutputDevice
let inputKey = kAudioHardwarePropertyDefaultInputDevice

func read<T>(_ id: AudioObjectID, _ key: UInt32, _ initial: T,
             _ scope: AudioObjectPropertyScope = global) -> T? {
    var a = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
    var bytes = UInt32(MemoryLayout<T>.size)
    var data = initial
    let result = withUnsafeMutablePointer(to: &data) {
        AudioObjectGetPropertyData(id, &a, 0, nil, &bytes, $0)
    }
    guard result == noErr, bytes == MemoryLayout<T>.size else { return nil }
    return data
}
func string(_ id: AudioObjectID, _ key: UInt32) -> String? {
    guard let result = read(id, key, Optional<Unmanaged<CFString>>.none) ?? nil else { return nil }
    return result.takeRetainedValue() as String
}
func objects(_ id: AudioObjectID, _ key: UInt32, _ scope: UInt32 = global) -> [AudioObjectID] {
    var a = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
    var bytes: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id,&a,0,nil,&bytes) == noErr,
          bytes > 0, bytes <= 16384, bytes % 4 == 0 else { return [] }
    var values = [UInt32](repeating: 0, count: Int(bytes/4))
    guard AudioObjectGetPropertyData(id,&a,0,nil,&bytes,&values) == noErr else { return [] }
    return Array(values.prefix(Int(bytes/4)))
}

struct Endpoint: Codable {
    let id: UInt32
    let name: String
    let uid: String
    let model: String?
    let transport: UInt32?
    let alive: Bool
    let hz: Double?
    let streams: Int
    let inputs: Int
    let channels: UInt32?
    let physicalBits: UInt32?
    let bufferFrames: UInt32?
    let latencyFrames: UInt32?
    let scalar: Float?
    let muted: Bool?
    let canChangeLevel: Bool?
    let canMute: Bool?
    init(_ object: UInt32) {
        id = object
        func writable(_ key: UInt32) -> Bool {
            var a = AudioObjectPropertyAddress(mSelector:key, mScope:output, mElement:0)
            var value = DarwinBoolean(false)
            return AudioObjectIsPropertySettable(object,&a,&value)==0 && value.boolValue
        }
        canChangeLevel = writable(volumeKey)
        canMute = writable(muteKey)
        name = string(object, kAudioObjectPropertyName) ?? ""
        uid = string(object, kAudioDevicePropertyDeviceUID) ?? ""
        model = string(object, kAudioDevicePropertyModelUID)
        transport = read(object,kAudioDevicePropertyTransportType,UInt32(0))
        alive = read(object,kAudioDevicePropertyDeviceIsAlive,UInt32(0)) == 1
        hz = read(object,kAudioDevicePropertyNominalSampleRate,Double(0))
        let ids = objects(object,kAudioDevicePropertyStreams,output)
        streams = ids.count
        inputs = objects(object,kAudioDevicePropertyStreams,input).count
        let fmt = ids.first.flatMap { read($0,kAudioStreamPropertyPhysicalFormat,AudioStreamBasicDescription()) }
        channels = fmt?.mChannelsPerFrame
        physicalBits = fmt?.mBitsPerChannel
        bufferFrames = read(object,kAudioDevicePropertyBufferFrameSize,UInt32(0))
        latencyFrames = read(object,kAudioDevicePropertyLatency,UInt32(0),output)
        scalar = read(object,volumeKey,Float(0),output)
        muted = read(object,muteKey,UInt32(0),output).map { $0 != 0 }
    }
    func eligible(for targetName: String) -> Bool {
        alive && transport == kAudioDeviceTransportTypeDisplayPort && streams == 1 && inputs == 0 && channels == 2 &&
        hz == 48000 && !uid.isEmpty && uid != virtualUID && name == targetName
    }
}
struct Inventory: Codable {
    var time = Int(Date().timeIntervalSince1970)
    let devices: [Endpoint]
    let dOut: String
    let sOut: String
    let microphone: String
    init() {
        devices = objects(systemID,kAudioHardwarePropertyDevices).map(Endpoint.init)
        func route(_ key: UInt32) -> String {
            guard let id = read(systemID,key,UInt32(0)) else { return "" }
            return string(id,kAudioDevicePropertyDeviceUID) ?? ""
        }
        dOut = route(defaultKey)
        sOut = route(systemKey)
        microphone = route(inputKey)
    }
    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
