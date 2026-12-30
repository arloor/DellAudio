import Foundation
import Darwin

private final class Child {
    let process = Process()
    let input = Pipe()
    let log = Pipe()
    let ended = DispatchSemaphore(value: 0)
    var reader: DispatchSourceRead?
    var pending = Data()
    private(set) var eof = false
    private var closing = false
    var fd: Int32 { log.fileHandleForReading.fileDescriptor }
    var finished: (() -> Void)?

    init(_ argument: String, queue: DispatchQueue) throws {
        let location = Locations.agent
        var info = stat()
        try ensure(lstat(location.path, &info) == 0 && info.st_uid == 0 && info.st_mode & S_IFMT == S_IFREG &&
                   info.st_mode & 0o777 == 0o755, "未找到受保护的播放组件")
        process.executableURL = location
        process.arguments = [argument]
        process.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "LANG":"C"]
        process.standardInput = input.fileHandleForReading
        process.standardOutput = log.fileHandleForWriting
        process.standardError = log.fileHandleForWriting
        process.terminationHandler = { [weak self] _ in
            self?.ended.signal()
            queue.async { [weak self] in self?.finished?() }
        }
        let old = fcntl(fd, F_GETFL)
        try ensure(old >= 0 && fcntl(fd, F_SETFL, old | O_NONBLOCK) == 0, "无法建立通信管道")
        try process.run()
        try? input.fileHandleForReading.close()
        try? log.fileHandleForWriting.close()
    }

    func readLines() throws -> [String] {
        if eof { return [] }
        var bytes = [UInt8](repeating: 0, count: 4096)
        var lines: [String] = []
        while true {
            let count = Darwin.read(fd, &bytes, 4096)
            if count < 0 && errno == EINTR { continue }
            if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { break }
            if count < 0 { throw DailyFailure.reason("读取播放组件失败") }
            if count == 0 { eof = true; break }
            pending.append(contentsOf: bytes.prefix(count))
            while let index = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<index], as: UTF8.self)
                lines.append(line)
                pending.removeSubrange(...index)
            }
            try ensure(pending.count < 4096 && lines.count <= 128, "播放组件响应异常")
        }
        return lines
    }

    func until(_ marker: String, timeout: Double) throws -> [String] {
        let end = ProcessInfo.processInfo.systemUptime + timeout
        var lines: [String] = []
        while ProcessInfo.processInfo.systemUptime < end {
            lines += try readLines()
            if lines.contains(where: { $0.hasPrefix(marker) }) { return lines }
            if !process.isRunning {
                lines += try readLines()
                if lines.contains(where: { $0.hasPrefix(marker) }) { return lines }
                throw DailyFailure.reason("播放组件未就绪（\(process.terminationStatus)）")
            }
            usleep(12_000)
        }
        throw DailyFailure.reason("播放组件握手超时")
    }

    func close() {
        guard !closing else { return }
        closing = true
        reader?.cancel()
        reader = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning && ended.wait(timeout: .now() + 0.65) == .timedOut && process.isRunning {
            process.terminate()
            if ended.wait(timeout: .now() + 1.0) == .timedOut && process.isRunning {
                var birth: UInt64 = 0
                var state: Int32 = 0
                if da_lease_pid(process.processIdentifier, Locations.agent.path, &birth, &state) &&
                    process.isRunning { kill(process.processIdentifier, SIGKILL) }
                _ = ended.wait(timeout: .now() + 1.0)
            }
        }
    }
}

final class Renderer {
    private let queue: DispatchQueue
    private var child: Child?
    private(set) var stats = RenderStats()
    private(set) var latestFailure = ""
    var interrupted: ((Int32) -> Void)?
    var isRunning: Bool { child?.process.isRunning == true }
    init(queue: DispatchQueue) { self.queue = queue }

    func stop() {
        let running = child
        child = nil
        running?.close()
        if let lines = try? running?.readLines() {
            for line in lines { stats.accept(line) }
        }
    }

    private func probe(_ flag: String, proof: String, timeout: Double) throws -> [String] {
        try ensure(child == nil, "播放会话尚未关闭")
        let tool = try Child(flag, queue: queue)
        defer { tool.close() }
        let result = try tool.until("exit=0 reason=" + proof, timeout: timeout)
        try ensure(result.last?.contains("frames=0") == true, "无声验证失败")
        tool.close()
        try ensure(!tool.process.isRunning && tool.process.terminationStatus == 0, "验证组件未正常退出")
        return result
    }

    // The synthetic virtual check requires an explicit first-use menu click.
    // Reboots and automatic reconnects do not execute this code.
    func initialCheck() throws {
        let silent = try probe("--preview", proof: "preview-silent", timeout: 9)
        try ensure(silent.contains { $0.hasPrefix("ready mode=2 ") && $0.contains("verified=1") },
                   "未能确认静音设备绑定")
        let unity = try probe("--calibrate-virtual", proof: "unity-confirmed", timeout: 14)
        try ensure(unity.filter { $0.hasPrefix("virtual-only scalar=") }.count == 2 &&
                   unity.last?.contains("callbacks=0 frames=0") == true, "混音增益校验失败")
    }

    func openSilent() throws {
        try ensure(child == nil, "上个播放会话仍在运行")
        let running = try Child("--managed", queue: queue)
        child = running
        stats = RenderStats()
        let lines = try running.until("ready mode=3 ", timeout: 9)
        try ensure(running.process.isRunning && lines.contains {
            $0.hasPrefix("ready mode=3 ") && $0.hasSuffix("verified=1")
        }, "未获得有效音频会话")
    }

    func authorize(_ level: Level) throws {
        guard let running = child, running.process.isRunning, let permit = level.permit() else {
            throw DailyFailure.reason("音量或会话无效")
        }
        try running.input.fileHandleForWriting.write(contentsOf: permit)
        _ = try running.until("armed controls=verified", timeout: 2)
        try ensure(running.process.isRunning, "设备在启动时已离线")
        let reader = DispatchSource.makeReadSource(fileDescriptor: running.fd, queue: queue)
        let handle = running.log.fileHandleForReading
        // EOF and Process termination can be delivered in either order. Hold
        // the pipe until both the source and the final log drain are done.
        // The owning Pipe closes the handle when its last reference goes away.
        reader.setCancelHandler { withExtendedLifetime(handle) {} }
        reader.setEventHandler { [weak self, weak running] in
            guard let self, let running, self.child === running else { return }
            if let lines = try? running.readLines() {
                for line in lines { self.stats.accept(line) }
            }
            if !running.process.isRunning || running.eof {
                running.reader?.cancel()
            }
        }
        running.reader = reader
        reader.resume()
        running.finished = { [weak self, weak running] in
            guard let self, let running, self.child === running else { return }
            let status = running.process.terminationStatus
            self.stop()
            self.latestFailure = "Agent \(status)"
            self.interrupted?(status)
        }
    }
}
