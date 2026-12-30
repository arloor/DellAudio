import Foundation
import CryptoKit

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Only the two published channels are valid. Build metadata never orders versions.
struct ReleaseVersion: Comparable {
    let major: Int, minor: Int, patch: Int, alpha: Int?
    init?(_ text: String) {
        func number(_ s: Substring) -> Int? {
            guard s == "0" || s.first != "0", s.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(s)
        }
        let parts = text.components(separatedBy: "+")
        guard parts.count <= 2 else { return nil }
        if parts.count == 2 {
            guard parts[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }) else { return nil }
        }
        let v = parts[0].components(separatedBy: "-alpha.")
        let fields = v[0].split(separator: ".", omittingEmptySubsequences: false)
        guard v.count <= 2, fields.count == 3, let a = number(fields[0]), let b = number(fields[1]),
              let c = number(fields[2]) else { return nil }
        major = a; minor = b; patch = c
        if v.count == 2 {
            guard let n = number(v[1][...]), n > 0 else { return nil }
            alpha = n
        } else { alpha = nil }
    }
    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch, lhs.alpha == nil ? 1 : 0, lhs.alpha ?? 0) <
        (rhs.major, rhs.minor, rhs.patch, rhs.alpha == nil ? 1 : 0, rhs.alpha ?? 0)
    }
}

enum UpdateChannel: String, CaseIterable {
    case stable, alpha
    var title: String { self == .stable ? "稳定版" : "Alpha 尝鲜版" }
}

enum DownloadRoute: String, CaseIterable {
    case auto, proxy, fast, direct
    var title: String {
        switch self {
        case .auto: return "自动加速"
        case .proxy: return "gh-proxy.org"
        case .fast: return "ghfast.top"
        case .direct: return "GitHub 直连"
        }
    }
    var attempts: [Self] { self == .auto ? [.proxy, .fast, .direct] : [self] }
}

struct GitHubRelease: Decodable {
    let tag_name: String, draft: Bool, prerelease: Bool, assets: [Asset]
    struct Asset: Decodable {
        let name: String, state: String, size: Int, digest: String?, browser_download_url: String
    }
}

struct UpdatePackage {
    static let asset = "DellAudio-macos-arm64.zip"
    static let repo = "https://github.com/arloor/DellAudio"
    let tag: String, version: ReleaseVersion, digest: String, size: Int
    var page: URL { URL(string: Self.repo + "/releases/tag/" + tag)! }

    static func latest(_ items: [GitHubRelease], after current: ReleaseVersion, channel: UpdateChannel) -> Self? {
        var result: Self?
        for item in items where !item.draft {
            let tag = item.tag_name
            guard tag.first == "v", let v = ReleaseVersion(String(tag.dropFirst())),
                  v > (result?.version ?? current), item.prerelease == (v.alpha != nil),
                  v.alpha == nil || channel == .alpha else { continue }
            let metadata = tag.components(separatedBy: "+").dropFirst().first
            guard metadata == nil || metadata == "macos" else { continue }
            let url = repo + "/releases/download/" + tag + "/" + asset
            guard let file = item.assets.first(where: { $0.name == asset && $0.state == "uploaded" }),
                  (1...64*1024*1024).contains(file.size),
                  file.browser_download_url == url || file.browser_download_url == url.replacingOccurrences(of: "+", with: "%2B"),
                  let hash = file.digest, hash.hasPrefix("sha256:"), hash.utf8.count == 71,
                  hash.dropFirst(7).allSatisfy({ $0.isASCII && $0.isHexDigit }) else { continue }
            result = Self(tag: tag, version: v, digest: String(hash.dropFirst(7)).lowercased(), size: file.size)
        }
        return result
    }

    // Construct from the validated tag; no API headers, query strings or signed URLs go to mirrors.
    func url(_ route: DownloadRoute) -> URL {
        let prefix = route == .proxy || route == .fast ? "https://\(route.title)/" : ""
        return URL(string: prefix + Self.repo + "/releases/download/" + tag.replacingOccurrences(of: "+", with: "%2B") + "/" + Self.asset)!
    }
    func verify(_ file: URL) throws {
        let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true, properties.fileSize == size else {
            throw UpdateError("安装包大小或类型不符")
        }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw UpdateError("SHA-256 校验失败")
        }
    }
}

private final class DownloadLimit: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let size: Int
    let onBytes: (@Sendable (Int64, Int64) -> Void)?
    private var lastReport: Double = 0
    init(_ size: Int, onBytes: (@Sendable (Int64, Int64) -> Void)? = nil) {
        self.size = size
        self.onBytes = onBytes
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData n: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        if written > size || expected > size {
            downloadTask.cancel()
            return
        }
        guard let onBytes else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let total = expected > 0 ? expected : Int64(size)
        if now - lastReport >= 0.08 || written >= total {
            lastReport = now
            onBytes(written, total)
        }
    }
}

actor UpdateFeed {
    private let session: URLSession
    private let directory: URL
    init(directory: URL, configuration: URLSessionConfiguration = .ephemeral) {
        self.directory = directory
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 600
        session = URLSession(configuration: configuration)
    }
    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https" else {
            throw UpdateError("请求失败 · HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
    }
    func latest(after version: ReleaseVersion, channel: UpdateChannel) async throws -> UpdatePackage? {
        var latest: UpdatePackage?
        var page = 1
        while true {
            try Task.checkCancellation()
            let url = URL(string: "https://api.github.com/repos/arloor/DellAudio/releases?per_page=100&page=\(page)")!
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("DellAudio-macOS", forHTTPHeaderField: "User-Agent")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.data(for: request)
            try check(response)
            let rows = try JSONDecoder().decode([GitHubRelease].self, from: bytes)
            latest = UpdatePackage.latest(rows, after: latest?.version ?? version, channel: channel) ?? latest
            if rows.count < 100 { return latest }
            page += 1
        }
    }
    private func cache() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(directory.path, &st) == 0, st.st_uid == getuid(), st.st_mode & S_IFMT == S_IFDIR,
              st.st_mode & 0o077 == 0 else { throw UpdateError("更新缓存目录权限异常") }
        return directory.appendingPathComponent("update.zip")
    }
    func download(_ package: UpdatePackage, via route: DownloadRoute,
                  progress: @Sendable (DownloadRoute) async -> Void,
                  bytes: (@Sendable (DownloadRoute, Int64, Int64) -> Void)? = nil) async throws {
        let file = try cache()
        if (try? package.verify(file)) != nil { return }
        var failure = ""
        for attempt in route.attempts {
            try Task.checkCancellation()
            await progress(attempt)
            do {
                let delegate = DownloadLimit(package.size) { written, total in
                    bytes?(attempt, written, total)
                }
                let (tmp, response) = try await session.download(for: URLRequest(url: package.url(attempt)),
                                                                delegate: delegate)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try check(response)
                try package.verify(tmp)
                try Task.checkCancellation()
                try Data(contentsOf: tmp, options: .mappedIfSafe).write(to: file, options: .atomic)
                return
            } catch { failure = attempt.title + "：" + error.localizedDescription }
        }
        throw UpdateError(failure)
    }
    func stage(_ package: UpdatePackage) throws -> URL {
        let file = try cache()
        try package.verify(file)
        let fm = FileManager.default
        let staging = directory.appendingPathComponent("install-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let app = staging.appendingPathComponent("DellAudio Installer.app")
        do {
            try MacUpdate.run("/usr/bin/ditto", ["-x", "-k", file.path, staging.path])
            let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any]
            guard info?["CFBundleIdentifier"] as? String == "com.arloor.dellaudio.installer",
                  info?["CFBundleExecutable"] as? String == "Installer",
                  let v = info?["DellAudioVersion"] as? String, ReleaseVersion(v) == package.version else {
                throw UpdateError("安装器标识或版本不匹配")
            }
            try MacUpdate.run("/usr/bin/codesign", ["--verify", "--strict", app.path])
            try MacUpdate.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
            return app
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}
