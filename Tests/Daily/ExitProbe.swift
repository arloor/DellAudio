import AppKit

// Real AppKit modal termination, without the menu, HAL, login item or updater.
@MainActor private final class ExitProbe: NSObject, NSApplicationDelegate {
    private var source: DispatchSourceSignal?
    private var closing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let signalSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signalSource.setEventHandler { NSApp.terminate(nil) }
        source = signalSource
        signalSource.resume()
        print("ready")
        fflush(stdout)
        if CommandLine.arguments.contains("update") {
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        precondition(!closing)
        closing = true
        let legacy = CommandLine.arguments.contains("legacy")
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(40)) {
            print("cleanup")
            fflush(stdout)
            if legacy {
                DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
            } else {
                replyToAppKitTermination()
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        print("terminated")
        fflush(stdout)
    }
}

@main struct TerminationTest {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = ExitProbe()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
