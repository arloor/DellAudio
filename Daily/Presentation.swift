import Foundation

enum Stage: String, Equatable {
    case available = "首次启用"
    case ready = "静音检查通过"
    case working = "正在连接"
    case live = "已连接"
    case muted = "已静音"
    case zero = "音量为零"
    case waiting = "等待显示器"
    case inactive = "等待登录"
    case other = "已让出输出"
    case held = "已暂停"
    case off = "使用 eqMac"
    case error = "需要检查"
}
struct MenuState: Equatable {
    var stage: Stage = .working
    var detail = "正在检查当前输出设备"
    var level = Level.safe
    var startup = false
    var first = true
    var owns = false
    var recover = false
    var active = false
    var canResume = false
    var unavailable = false
    var bypass = false
    var eqAvailable = true
    var eqPaused = false
    var independent = false
    var original = 0
    var originalMuted = false
    var stats = RenderStats()
    var lastIssue = ""
    var physicalFrames: UInt32 = 0
    var percentage: String {
        let n = Double(level.scalar) * 100
        if n == 0 { return "0%" }
        if n < 1 { return "<1%" }
        return String(format: "%.0f%%", n)
    }
    var primary: String {
        if unavailable { return "组件未就绪" }
        if recover && stage != .working { return eqAvailable ? "重试切回 eqMac" : "重试恢复直出…" }
        switch stage {
        case .working: return "正在安全连接…"
        case .ready: return "以 5% 音量启用"
        case .live, .muted, .zero: return "暂停转发"
        case .waiting: return "暂停自动恢复"
        case .inactive: return "等待当前用户登录"
        default:
            if first { return "开始静音检查…" }
            return "恢复 DellAudio"
        }
    }
    var tooltip: String {
        "DellAudio · " + (stage == .off && (!eqAvailable || independent) ? "未接管" : stage.rawValue) + (active ? " · \(percentage)" : "")
    }
}
enum UserAction {
    case firstUse
    case audition
    case resume
    case pause
    case toggleMute
    case level(Float)
    case rollback
    case startup(Bool)
    case bypass(Bool)
    case quitEQ
    case directReturn
    case refresh
    case exit
}

struct RenderStats: Equatable {
    var frames: UInt64 = 0
    var underruns: UInt64 = 0
    var resets: UInt64 = 0
    var discarded: UInt64 = 0
    var clipped: UInt64 = 0
    var invalid: UInt64 = 0
    var idle = false

    mutating func accept(_ text: String) {
        if text.hasPrefix("idle ") { idle = true }
        if text.hasPrefix("resumed ") { idle = false }
        guard text.hasPrefix("health ") || text.hasPrefix("exit=") else { return }
        for part in text.split(separator: " ") {
            let field = part.split(separator: "=", maxSplits: 1)
            guard field.count == 2, let value = UInt64(field[1]) else { continue }
            switch field[0] {
            case "rendered", "frames": frames = value
            case "underruns": underruns = value
            case "resets", "clockResets": resets = value
            case "gapDiscarded": discarded = value
            case "invalid": invalid = value
            case "clipped": clipped = value
            default: break
            }
        }
    }
}

