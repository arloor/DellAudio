import AppKit

// SIGTERM and in-app updates can call terminate() inside a main-queue block.
// AppKit pumps a modal run loop while waiting for .terminateLater, but GCD
// cannot drain another main-queue block until that original block returns.
func replyToAppKitTermination() {
    RunLoop.main.perform(inModes: [.modalPanel, .default]) {
        MainActor.assumeIsolated {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }
}
