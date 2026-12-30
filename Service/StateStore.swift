import Foundation
import Darwin

extension Saved: Codable {
    private enum Key: String, CodingKey {
        case schemaVersion, targetUID, volumeScalar, muted, resumeIntent, strict, previousAlert, lastAlert, pending
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        targetUID = try c.decode(String.self, forKey: .targetUID)
        level = Level(scalar: try c.decode(Float.self, forKey: .volumeScalar),
                      muted: try c.decode(Bool.self, forKey: .muted))
        resumeIntent = try c.decode(Bool.self, forKey: .resumeIntent)
        strict = try c.decode(Bool.self, forKey: .strict)
        previousAlert = try c.decodeIfPresent(Output.self, forKey: .previousAlert)
        lastAlert = try c.decodeIfPresent(Output.self, forKey: .lastAlert)
        pending = try c.decode(Bool.self, forKey: .pending)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(targetUID, forKey: .targetUID)
        try c.encode(level.scalar, forKey: .volumeScalar)
        try c.encode(level.muted, forKey: .muted)
        try c.encode(resumeIntent, forKey: .resumeIntent)
        try c.encode(strict, forKey: .strict)
        try c.encodeIfPresent(previousAlert, forKey: .previousAlert)
        try c.encodeIfPresent(lastAlert, forKey: .lastAlert)
        try c.encode(pending, forKey: .pending)
    }
}

// Caller supplies a private directory. A tests supply only build-local fixtures.
// Use a dirty marker on the first update in a burst. If the process dies
// before the final rename the next reader keeps the last scalar muted.
struct StateStore {
    let directory: URL
    private var staged: Saved?
    private(set) var due: Double?
    private var url: URL { directory.appendingPathComponent("state.json") }

    init(directory: URL) { self.directory = directory }

    // Invalid or unreadable settings are not a first launch.
    var isMissing: Bool {
        var st = stat()
        return lstat(url.path, &st) != 0 && errno == ENOENT
    }

    func load() -> Saved? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == getuid(), st.st_nlink == 1, st.st_mode & 0o777 == 0o600, st.st_size <= 16384,
              let data = try? file.read(upToCount: 16385), data.count == st.st_size,
              var value = try? JSONDecoder().decode(Saved.self, from: data), value.valid else { return nil }
        if value.pending { value.level.muted = true }
        return value
    }

    private func replace(_ value: Saved) throws {
        guard value.valid else { throw POSIXError(.EINVAL) }
        let data = try JSONEncoder().encode(value)
        guard data.count <= 16384 else { throw POSIXError(.EFBIG) }
        let temporary = directory.appendingPathComponent(".state-" + UUID().uuidString)
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd); unlink(temporary.path) }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < data.count {
                let n = write(fd, buffer.baseAddress!.advanced(by: offset), data.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(.EIO) }
                offset += n
            }
        }
        guard fsync(fd) == 0, rename(temporary.path, url.path) == 0 else { throw POSIXError(.EIO) }
    }

    mutating func save(_ value: Saved, at now: Double, offline: Bool = false) throws {
        guard value.valid && now.isFinite else { throw POSIXError(.EINVAL) }
        var next = value
        next.pending = false
        if next.level.quiet || offline {
            try replace(next)
            staged = nil
            due = nil
        } else {
            if staged == nil {
                var marker = next
                marker.pending = true
                try replace(marker)
            }
            staged = next
            due = now + 0.150
        }
    }
    mutating func flush(at now: Double) throws {
        if let value = staged, let due, now >= due {
            try replace(value)
            staged = nil
            self.due = nil
        }
    }
}
