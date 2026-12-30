import AppKit
import CryptoKit

enum Locations {
    static let app = URL(fileURLWithPath: "/Users/test/Applications/DellAudio.app")
    static let executable = app.appendingPathComponent("Contents/MacOS/DellAudio")
}

private func sha256(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private let zip = Data("fixture".utf8)
private func row(_ tag: String, draft: Bool = false, pre: Bool? = nil, asset: String = UpdatePackage.asset,
                 origin: String = UpdatePackage.repo, digest: String? = "sha256:" + sha256(zip)) -> GitHubRelease {
    GitHubRelease(tag_name: tag, draft: draft, prerelease: pre ?? tag.contains("-alpha."), assets: [
        .init(name: asset, state: "uploaded", size: zip.count, digest: digest,
              browser_download_url: origin + "/releases/download/" + tag + "/" + asset)
    ])
}

private final class Mock: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let bytes: Data
        switch url.host {
        case "api.github.com":
            let first = url.query!.hasSuffix("page=1")
            let tag = first ? "v1.0.0" : "v1.2.3"
            let asset: [String: Any] = [
                "state":"uploaded","name":UpdatePackage.asset,"size":zip.count,"digest":"sha256:"+sha256(zip),
                "browser_download_url":UpdatePackage.repo+"/releases/download/"+tag+"/"+UpdatePackage.asset
            ]
            let entry: [String: Any] = ["tag_name":tag,"draft":false,"prerelease":false,"assets":[asset]]
            bytes = try! JSONSerialization.data(withJSONObject: Array(repeating: entry, count: first ? 100 : 1))
        case "gh-proxy.org": bytes = Data("invalid".utf8)
        case "ghfast.top": bytes = Data("partial".utf8)
        case "github.com": bytes = zip
        default: fatalError("unexpected host")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: url.host == "ghfast.top" ? 503 : 200,
            httpVersion: nil, headerFields: ["Content-Length": String(bytes.count)])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
private actor Attempts {
    var routes: [DownloadRoute] = []
    func add(_ value: DownloadRoute) { routes.append(value) }
}

@main struct UpdateTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let ui = Updates()
        ui.buildWindow()
        let window = ui.window!
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        func descendants(of root: NSView) -> [NSView] {
            var out: [NSView] = []
            for sub in root.subviews where !sub.isHidden {
                out.append(sub)
                if !(sub is NSControl) {
                    out.append(contentsOf: descendants(of: sub))
                }
            }
            return out
        }
        let all = descendants(of: view)
        for v in all {
            guard let p = v.superview else { continue }
            if !p.bounds.insetBy(dx: -1, dy: -1).contains(v.frame) {
                print("OUT_OF_BOUNDS", type(of: v), v.frame, "in", type(of: p), p.bounds)
                exit(2)
            }
        }
        precondition(!window.isVisible)
        let lists = all.compactMap { $0 as? NSPopUpButton }
        precondition(lists.map(\.numberOfItems) == [2,4])
        precondition(lists[1].itemTitles == ["自动加速","gh-proxy.org","ghfast.top","GitHub 直连"])
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.displayIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            let name = dark ? "build/update-panel-dark.png" : "build/update-panel.png"
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
        }
        let v = ReleaseVersion.init
        for bad in ["", "01.2.3", "0.0", "1.2.3-alpha.0", "1.2.3-alpha.01", "1.2.3-rc.1", "1.2.3+", "1.2.3+../a", "1.2.3+a+b"] {
            precondition(v(bad) == nil)
        }
        precondition(v("0.1.0-alpha.9")! < v("0.1.0-alpha.10")!)
        precondition(v("0.1.0-alpha.10")! < v("0.1.0")!)
        precondition(v("0.1.0+dev.9.gab.dirty") == v("0.1.0+macos"))
        let rows = [row("v2.0.0-alpha.1"), row("v1.2.0"), row("v1.11.0+macos"), row("v9.0.0",draft:true),
                    row("v8.0.0",pre:true),row("v8.0.0-alpha.1",pre:false),row("v3.0.0",digest:nil),
                    row("v7.0.0+windows"),row("v6.0.0",asset:"other.zip"),row("v5.0.0",origin:"https://example.org"),
                    row("v4.0.0",digest:"sha256:not-a-hash"),row("v3.0.0-beta.1")]
        let current = v("0.0.1")!
        let stable = UpdatePackage.latest(rows, after: current, channel: .stable)!
        precondition(stable.tag == "v1.11.0+macos" && stable.url(.fast).absoluteString.contains("v1.11.0%2Bmacos"))
        precondition(UpdatePackage.latest(rows, after: current, channel: .alpha)?.tag == "v2.0.0-alpha.1")
        precondition(UpdatePackage.latest(rows, after: v("2.0.0-alpha.1")!, channel: .stable) == nil)
        precondition(UpdatePackage.latest(rows + [row("v2.0.0")], after: current, channel: .alpha)?.tag == "v2.0.0")
        precondition(MacUpdate.command(for: URL(fileURLWithPath:"/tmp/AppTranslocation/A.app")).contains(Locations.app.path))
        precondition(MacUpdate.command(for: URL(fileURLWithPath:"/tmp/it's ok.app")).contains("it'\\''s ok"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Mock.self]
        let feed = UpdateFeed(directory: dir, configuration: config)
        let found = try await feed.latest(after: current, channel: .stable)!
        precondition(found.tag == "v1.2.3")
        let attempts = Attempts()
        do {
            try await feed.download(found, via: .proxy) { await attempts.add($0) }
            fatalError("accepted tampered mirror or silently fell back")
        } catch { precondition(error.localizedDescription.contains("SHA-256")) }
        try await feed.download(found, via: .auto) { await attempts.add($0) }
        try await feed.download(found, via: .auto) { _ in fatalError("verified cache ignored") }
        let routes = await attempts.routes
        precondition(routes == [.proxy, .proxy, .fast, .direct])
        let file = dir.appendingPathComponent("update.zip")
        try Data("invalid".utf8).write(to:file)
        do { _ = try await feed.stage(found); fatalError("installed modified cache") }
        catch { precondition(error.localizedDescription.contains("SHA-256")) }
        print("PASS update selection, pagination, strict route, auto fallback, cache and tamper rejection")
        if CommandLine.arguments.count == 3 {
            let bundle = URL(fileURLWithPath: CommandLine.arguments[1])
            let bytes = try Data(contentsOf: bundle)
            try bytes.write(to:file)
            let version = CommandLine.arguments[2]
            let package = UpdatePackage(tag:"v"+version,version:v(version)!,digest:sha256(bytes),size:bytes.count)
            let app = try await feed.stage(package)
            try MacUpdate.run(app.appendingPathComponent("Contents/MacOS/Installer").path,["--self-test"])
            print("PASS real archive through installer staging (no installation)")
        }
    }
}
