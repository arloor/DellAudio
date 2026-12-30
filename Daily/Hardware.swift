import Foundation
import CoreAudio

enum AudioEvent: Equatable {
    case topology, controls, restart, wake, sleep, session
}

final class Hardware {
    let owner: UInt32
    let queue: DispatchQueue
    private struct Listener {
        var object: UInt32
        var address: AudioObjectPropertyAddress
        var block: AudioObjectPropertyListenerBlock
    }
    private var system: [Listener] = []
    private var devices: [Listener] = []
    private var watched: [UInt32] = []
    var changed: ((AudioEvent) -> Void)?

    init(owner: UInt32, queue: DispatchQueue) {
        self.owner = owner
        self.queue = queue
    }
    func inventory() -> Inventory { Inventory() }
    func login() -> UInt32 { da_login_session(owner) }

    func write(object: UInt32, uid: String, key: UInt32, scope: UInt32, bits: UInt32,
               takingOver link: Link? = nil, explicitAlert: Bool = false,
               recoveringAlerts session: UInt32? = nil) throws {
        let id = object == systemID ? bits : object
        try ensure(login() != 0 && string(id, kAudioDevicePropertyDeviceUID) == uid,
                   "写入前设备或登录会话已变更")
        if let link {
            try ensure(object == systemID && scope == global && key == defaultKey &&
                       uid == virtualUID && bits == link.virtual && login() == link.session &&
                       string(link.physical, kAudioDevicePropertyDeviceUID) == Build.targetUID &&
                       read(systemID, defaultKey, UInt32(0)) == link.physical,
                       "媒体输出已变化，取消自动接管")
        }
        let changeAlertExplicit = explicitAlert && object == systemID && scope == global && key == systemKey &&
            !uid.isEmpty && !objects(id, kAudioDevicePropertyStreams, output).isEmpty &&
            read(id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1
        let changeDefault = object == systemID && scope == global &&
            ((key == systemKey && (uid == virtualUID || uid == Build.targetUID)) ||
             (key == defaultKey && (uid == Build.targetUID || link != nil)))
        let changeControl = object != systemID && uid == virtualUID && scope == output && (key == muteKey || key == volumeKey)
        try ensure(changeAlertExplicit || changeDefault || changeControl, "无效音频操作")
        if let session {
            // A managed fallback may originate on any device, but it may only
            // go to the current virtual media output, never straight to Dell.
            try ensure(object == systemID && key == systemKey && scope == global &&
                       uid == virtualUID && session != 0 && login() == session &&
                       read(systemID, defaultKey, UInt32(0)) == bits,
                       "提示音回收前媒体设备或登录会话已改变")
        } else if key == systemKey && !explicitAlert {
            let source = uid == virtualUID ? Build.targetUID : virtualUID
            guard let current = read(systemID, systemKey, UInt32(0)),
                  string(current, kAudioDevicePropertyDeviceUID) == source else {
                throw DailyFailure.reason("系统提示音已改选其他设备")
            }
        }
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
        var data = bits
        let rc = AudioObjectSetPropertyData(object, &address, 0, nil, 4, &data)
        try ensure(rc == noErr, "系统拒绝音频变更（\(rc)）")
    }

    private func listen(_ object: UInt32, _ key: UInt32, _ scope: UInt32,
                        _ event: AudioEvent) throws -> Listener {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.changed?(event) }
        let rc = AudioObjectAddPropertyListenerBlock(object, &address, queue, block)
        try ensure(rc == noErr, "监听系统音频失败（\(rc)）")
        return Listener(object: object, address: address, block: block)
    }
    private func remove(_ list: [Listener]) {
        for var item in list {
            AudioObjectRemovePropertyListenerBlock(item.object, &item.address, queue, item.block)
        }
    }
    func reset() {
        remove(system)
        system.removeAll()
        remove(devices)
        devices.removeAll()
        watched.removeAll()
    }
    func updateListeners(_ snap: Inventory, targetUID: String) throws {
        if system.isEmpty {
            do {
                for key in [kAudioHardwarePropertyDevices, defaultKey, systemKey] {
                    system.append(try listen(systemID, key, global, .topology))
                }
                system.append(try listen(systemID, kAudioHardwarePropertyServiceRestarted, global, .restart))
            } catch {
                reset()
                throw error
            }
        }
        let target = snap.devices.first(where: { $0.uid == targetUID })?.id ?? 0
        let virtual = snap.devices.first(where: { $0.uid == virtualUID })?.id ?? 0
        if [target, virtual] == watched { return }
        remove(devices)
        devices.removeAll()
        watched.removeAll()
        do {
            for id in [target, virtual] where id != 0 {
                for key in [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyNominalSampleRate,
                            kAudioDevicePropertyBufferFrameSize] {
                    devices.append(try listen(id, key, global, .topology))
                }
                devices.append(try listen(id, kAudioDevicePropertyStreams, output, .topology))
            }
            if virtual != 0 {
                devices.append(try listen(virtual, volumeKey, output, .controls))
                devices.append(try listen(virtual, muteKey, output, .controls))
            }
            watched = [target, virtual]
        } catch {
            remove(devices)
            devices.removeAll()
            throw error
        }
    }
}
