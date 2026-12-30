import Foundation
import Darwin

enum Locations {
    static let agent = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("build/tests/FixtureChild")
}
func da_lease_pid(_ pid: Int32,_ path: String,_ birth: inout UInt64,_ status: inout Int32) -> Bool { false }
@main struct PipeCheck {
    static func main() {
        signal(SIGPIPE,SIG_IGN)
        let q=DispatchQueue(label:"handshake")
        let r=Renderer(queue:q)
        var disconnects=0
        r.interrupted = { status in
            guard status == 31 && !r.isRunning else { exit(21) }
            disconnects += 1
            if disconnects < 48 {
                do {
                    try r.openSilent()
                    try r.authorize(Level(scalar:0.875,muted:false))
                } catch { exit(22) }
                return
            }
            print("PASS signed Swift parent and private C child, split replies, mute/zero/level permits, rejected handshake, clean EOF, 48 surprise disconnects")
            exit(0)
        }
        q.async {
            do {
                try r.initialCheck()
                try r.openSilent()
                r.stop()
                for v in [Level.safe, Level(scalar:0.625,muted:true), Level(scalar:0.625,muted:false)] {
                    try r.openSilent()
                    try r.authorize(v)
                    guard r.isRunning else { exit(4) }
                    r.stop()
                    guard !r.isRunning && r.stats.frames==256 && r.stats.discarded==91 else { exit(5) }
                }
                try r.openSilent()
                do { try r.authorize(Level(scalar:0.75,muted:false)); exit(6) }
                catch { r.stop() }
                try r.openSilent()
                try r.authorize(Level(scalar:0.875,muted:false))
            } catch {
                print("pipe failure",error.localizedDescription)
                r.stop()
                exit(7)
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+15) { exit(20) }
        dispatchMain()
    }
}
