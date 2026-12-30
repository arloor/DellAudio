import Foundation
import Darwin

enum MacUpdate {
    static let translocated = Bundle.main.bundleURL.pathComponents.contains("AppTranslocation")
    static func command(for bundle: URL) -> String {
        let path = bundle.pathExtension == "app" && !bundle.pathComponents.contains("AppTranslocation")
            ? bundle.path : Locations.app.path
        return "xattr -dr com.apple.quarantine '" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    static func run(_ executable: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError("\(p.executableURL!.lastPathComponent) 失败") }
    }
    static func clearIfNeeded() {
        let app = Bundle.main.bundleURL
        guard !translocated, app.path == Locations.app.path,
              app.resolvingSymlinksInPath().path == app.path,
              [app, Locations.executable].contains(where: {
                  getxattr($0.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) >= 0
              }) else { return }
        do { try run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path]) }
        catch { return }
        DispatchQueue.global(qos: .utility).async {
            try? run("/usr/bin/touch", [app.path])
            try? run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", app.path])
        }
    }
}
