import Foundation
import Darwin

enum Locations {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let app = home.appendingPathComponent("Applications/DellAudio.app")
    static let executable = app.appendingPathComponent("Contents/MacOS/DellAudio")
    static let root = home.appendingPathComponent("Library/Application Support/DellAudio")
    static let agents = home.appendingPathComponent("Library/LaunchAgents")
    static let agent = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.arloor.dellaudio/Agent")
    static let label = "com.arloor.dellaudio.daily"
}

func privateRead(_ file: URL) throws -> Data {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw DailyFailure.reason("配置文件不存在或不可读") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
          st.st_uid == getuid(), st.st_nlink == 1, st.st_mode & 0o777 == 0o600,
          st.st_size > 0 && st.st_size <= 65536,
          let data = try handle.read(upToCount: 65537), data.count == st.st_size else {
        throw DailyFailure.reason("配置文件权限、大小或类型异常")
    }
    return data
}

func writePrivate(_ bytes: Data, to file: URL, exclusive: Bool = false) throws {
    try ensure(!bytes.isEmpty && bytes.count <= 65536, "配置数据异常")
    let parent = file.deletingLastPathComponent()
    var st = stat()
    try ensure(lstat(parent.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR &&
               st.st_uid == getuid() && st.st_mode & 0o022 == 0, "配置目录不安全")
    let tmp = parent.appendingPathComponent(".dellaudio-" + UUID().uuidString)
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw DailyFailure.reason("无法创建配置文件") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close(); unlink(tmp.path) }
    try handle.write(contentsOf: bytes)
    try handle.synchronize()
    let rc = exclusive ? renamex_np(tmp.path, file.path, UInt32(RENAME_EXCL)) : rename(tmp.path, file.path)
    try ensure(rc == 0, "保存失败，原文件保留")
}

final class SessionLock {
    private let fd: Int32
    init(directory: URL) throws {
        var st = stat()
        try ensure(lstat(directory.path, &st) == 0 && st.st_uid == getuid() &&
                   st.st_mode & S_IFMT == S_IFDIR && st.st_mode & 0o777 == 0o700,
                   "请检查日常版状态目录")
        let opened = open(directory.appendingPathComponent("controller.lock").path,
                          O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard opened >= 0, fstat(opened, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == getuid(), st.st_nlink == 1, flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            if opened >= 0 { close(opened) }
            throw DailyFailure.reason("已有 DellAudio 控制进程")
        }
        fd = opened
    }
    deinit { close(fd) }
}

struct LoginItem {
    let directory: URL
    let executable: URL
    var url: URL { directory.appendingPathComponent(Locations.label + ".plist") }
    var contents: [String: Any] {
        ["Label": Locations.label, "ProgramArguments": [executable.path, "--login"],
         "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false], "ThrottleInterval": 15,
         "LimitLoadToSessionType": "Aqua", "ProcessType": "Interactive", "Umask": 0o077]
    }

    func enabled() throws -> Bool {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            if errno == ENOENT { return false }
            throw DailyFailure.reason("无法读取登录项")
        }
        let obj = try PropertyListSerialization.propertyList(from: privateRead(url), format: nil)
        try ensure((obj as? NSDictionary)?.isEqual(to: contents) == true, "登录项已改变，不会覆盖")
        return true
    }

    func set(_ on: Bool) throws {
        let old = try enabled()
        guard old != on else { return }
        if on {
            let data = try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
            try writePrivate(data, to: url, exclusive: true)
        } else {
            try ensure(unlink(url.path) == 0, "无法关闭登录项")
        }
        try ensure(try enabled() == on, "登录设置回读失败")
    }
}

struct Lease: Codable, Equatable {
    let build: String
    var approved = false
}

final class Ledger {
    let directory: URL
    private(set) var value: Lease
    private(set) var automatic = true
    private(set) var initialLevel = Level(scalar: 0.05, muted: false)
    private var automaticFile: URL { directory.appendingPathComponent("takeover.json") }
    private var leaseFile: URL { directory.appendingPathComponent("lease.json") }
    init(directory: URL, build: String) throws {
        self.directory = directory
        self.value = Lease(build: build)
        let initial = directory.appendingPathComponent("initial-level.json")
        var st = stat()
        if lstat(initial.path, &st) == 0 {
            let level = try? JSONDecoder().decode(Level.self, from: privateRead(initial))
            if let level, level.valid, level.scalar <= 0.05 { initialLevel = level }
            else { initialLevel = .safe }
        } else if errno != ENOENT { initialLevel = .safe }
        if lstat(leaseFile.path, &st) == 0 {
            let data = try privateRead(leaseFile)
            let lease = try JSONDecoder().decode(Lease.self, from: data)
            try ensure(lease.build == build, "安装记录与当前版本不一致")
            self.value = lease
        } else if errno != ENOENT { throw DailyFailure.reason("无法读取启用记录") }
        if lstat(automaticFile.path, &st) == 0 {
            automatic = (try? JSONDecoder().decode(Bool.self, from: privateRead(automaticFile))) ?? false
        } else if errno != ENOENT { automatic = false }
    }

    // The installer verifies the original output after launching the app.
    var installationComplete: Bool {
        struct Transaction: Decodable { let build: String; let step: String }
        let file = directory.appendingPathComponent("transaction.json")
        guard let t = try? JSONDecoder().decode(Transaction.self, from: privateRead(file)) else { return false }
        return t.build == value.build && t.step == "menu-ready"
    }

    // This preference can be changed before any level has been initialized.
    func setAutomatic(_ enabled: Bool) throws {
        try writePrivate(JSONEncoder().encode(enabled), to: automaticFile)
        automatic = enabled
    }
    func update(_ modify: (inout Lease) -> Void) throws {
        var next = value
        modify(&next)
        if next == value { return }
        let bytes = try JSONEncoder().encode(next)
        try writePrivate(bytes, to: leaseFile)
        value = next
    }
}
