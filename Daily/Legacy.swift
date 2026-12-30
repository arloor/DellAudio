import Foundation
import AppKit
import Darwin

// Only fixed OS binaries and verified legacy artifacts are used here.
// The old plist and app stay installed. The pause applies to this GUI domain.
final class Legacy {
    private let base: Baseline
    private let ledger: Ledger
    private let eqPin: String
    private let domain = "gui/\(getuid())"
    private var service: String { domain + "/" + Locations.oldLabel }

    init(base: Baseline, ledger: Ledger, eqPin: String) {
        self.base = base
        self.ledger = ledger
        self.eqPin = eqPin
    }

    private func run(_ path: String, _ args: [String], capture: Bool = false) throws -> (Int32, String) {
        let task = Process()
        let channel = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardOutput = capture ? channel.fileHandleForWriting : FileHandle.nullDevice
        let end = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in end.signal() }
        try task.run()
        try? channel.fileHandleForWriting.close()
        guard end.wait(timeout: .now() + 5) == .success else {
            if task.isRunning { task.terminate() }
            throw DailyFailure.reason("旧程序操作超时")
        }
        let text = capture ? String(decoding: channel.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) : ""
        return (task.terminationStatus, text)
    }

    private func helperLoaded() throws -> Bool {
        let (status, text) = try run("/bin/launchctl", ["print", service], capture: true)
        if status != 0 {
            try ensure(da_owned_process(Locations.helper.path) == 0, "旧服务身份未确认")
            return false
        }
        let fields = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        try ensure(fields.contains("path = " + Locations.helperPlist.path) &&
                   fields.contains("program = " + Locations.helper.path), "登录服务身份不符")
        return true
    }

    private func checkHelper() throws {
        try ensure(try digest(Locations.helper) == base.helperSHA &&
                   digest(Locations.helperPlist) == base.plistSHA, "旧登录项内容已变化")
    }

    private func identify(_ pid: Int32) throws -> (LegacyPID, Bool) {
        var birth: UInt64 = 0
        var stopped: Int32 = 0
        try ensure(da_lease_pid(pid, Locations.eq, &birth, &stopped) &&
                   da_local_signature(pid, eqPin), "eqMac 实例或签名已变更")
        return (LegacyPID(pid: pid, birth: birth), stopped != 0)
    }

    var canReturn: Bool {
        base.eqSHA != nil && FileManager.default.fileExists(atPath: Locations.eq)
    }

    private var helperAbsent: Bool {
        !FileManager.default.fileExists(atPath: Locations.helper.path) &&
        !FileManager.default.fileExists(atPath: Locations.helperPlist.path)
    }

    func claim(session: UInt32) throws {
        try ensure(session != 0 && da_login_session(base.user) == session, "当前会话已改变")
        let loaded = try helperLoaded()
        if loaded { try checkHelper() }
        let id = da_owned_process(Locations.eq)
        try ensure(id >= 0, "eqMac 进程有歧义")
        if id > 0 {
            try ensure(canReturn && (try digest(URL(fileURLWithPath: Locations.eq))) == base.eqSHA,
                       "未绑定此 eqMac 版本，请先退出 eqMac")
        }
        let running = id == 0 ? nil : try identify(id)
        if case let (mark, true)? = running {
            try ensure(ledger.value.eq == mark, "eqMac 已被其他程序暂停")
        }
        try ledger.update { record in
            if record.eq != running?.0 { record.eq = nil }
            record.session = session
            record.ownsLegacy = true
        }
        if loaded {
            try ledger.update { $0.helper = true }
            let (status, _) = try run("/bin/launchctl", ["bootout", service])
            try ensure(status == 0, "暂时停止旧登录服务失败")
            for _ in 0..<50 where da_owned_process(Locations.helper.path) > 0 { usleep(40_000) }
            try ensure(try !helperLoaded(), "旧登录服务仍在运行")
        }
        if case let (mark, false)? = running {
            try ledger.update { $0.eq = mark }
            let confirm = try identify(mark.pid)
            try ensure(confirm.0 == mark && !confirm.1 && da_login_session(base.user) == session,
                       "旧程序状态在接管时改变")
            try ensure(kill(mark.pid, SIGSTOP) == 0, "暂时暂停 eqMac 失败")
            for _ in 0..<50 {
                let current = try identify(mark.pid)
                if current.0 == mark && current.1 { return }
                usleep(20_000)
            }
            throw DailyFailure.reason("无法确认 eqMac 已暂停")
        }
    }

    func resumePaused() throws {
        if let mark = ledger.value.eq, da_owned_process(Locations.eq) == mark.pid {
            let (actual, stopped) = try identify(mark.pid)
            try ensure(mark == actual, "原进程号已被复用")
            if stopped {
                try ensure(kill(mark.pid, SIGCONT) == 0, "恢复 eqMac 失败")
                for _ in 0..<50 {
                    let current = try identify(mark.pid)
                    if current.0 == mark && !current.1 { break }
                    usleep(20_000)
                }
                try ensure(try !identify(mark.pid).1, "eqMac 未恢复")
            }
        }
        try ledger.update { $0.eq = nil }
    }

    // Explicit menu request only. Never kill the app or act on a reused PID.
    func quitPaused() throws {
        guard let mark = ledger.value.eq, ledger.value.ownsLegacy,
              da_login_session(base.user) == ledger.value.session,
              da_owned_process(Locations.eq) == mark.pid,
              let app = NSRunningApplication(processIdentifier: mark.pid),
              app.bundleIdentifier == "com.bitgapp.eqmac", app.executableURL?.path == Locations.eq,
              !app.isTerminated else { throw DailyFailure.reason("没有可安全退出的 eqMac 实例") }
        let check = try identify(mark.pid)
        try ensure(check.0 == mark && check.1, "原程序身份或状态变化")
        try resumePaused()
        try ensure(try identify(mark.pid).0 == mark && app.terminate(), "eqMac 拒绝退出，请手动检查")
        for _ in 0..<80 {
            if da_owned_process(Locations.eq) == 0 { return }
            usleep(50_000)
        }
        throw DailyFailure.reason("eqMac 仍在运行，请手动检查")
    }

    func resumeEQ(openIfMissing: Bool) throws {
        try resumePaused()
        let pid = da_owned_process(Locations.eq)
        try ensure(pid >= 0, "发现多个 eqMac 进程")
        if pid != 0 { _ = try identify(pid) }
        if pid == 0 && openIfMissing {
            try ensure(try digest(URL(fileURLWithPath: Locations.eq)) == base.eqSHA, "eqMac 文件已变化")
            let (status, _) = try run("/usr/bin/open", ["-gj", "/Applications/eqMac.app"])
            try ensure(status == 0, "打开 eqMac 失败")
        }
    }

    func resumeHelper() throws {
        if ledger.value.helper {
            if helperAbsent, try !helperLoaded() {
                try ledger.update { $0.helper = false; $0.ownsLegacy = false }
                return
            }
            try checkHelper()
            if try !helperLoaded() {
                let (status, _) = try run("/bin/launchctl", ["bootstrap", domain, Locations.helperPlist.path])
                try ensure(status == 0, "旧登录项未能恢复")
            }
            try ensure(try helperLoaded(), "旧登录项尚未运行")
            try ledger.update { $0.helper = false }
        }
        try ledger.update { $0.ownsLegacy = false }
    }
}
