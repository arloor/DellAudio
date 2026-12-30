import Foundation

enum Stage: String, Equatable {
    case working = "正在连接"
    case live = "已连接"
    case muted = "已静音"
    case zero = "音量为零"
    case waiting = "等待显示器"
    case inactive = "等待登录"
    case other = "等待选择"
    case held = "已暂停"
    case off = "未连接"
    case error = "需要检查"
}
struct MenuState: Equatable {
    var stage: Stage = .working
    var detail = "正在检查当前输出设备"
    var level = Level.safe
    var startup = false
    var automatic = true
    var first = true
    var usesVirtual = false
    var mediaReady = false
    var alerts: Destination = .unknown
    var alertName = ""
    var alertsVirtual: Bool { alerts == .virtual }
    // A display selected in macOS is direct, but is not ours to retract on mute.
    var directOn: Bool { alerts == .display || (alertsVirtual && bypass) }
    var canChangeAlerts: Bool {
        !unavailable && stage != .working && stage != .inactive &&
        ((active && (alertsVirtual || alerts == .display)) || (bypass && alertsVirtual && !first))
    }
    var alertDescription: String {
        switch alerts {
        case .display:
            return (alertName.isEmpty ? "戴尔显示器" : alertName) +
                (bypass ? " · 直通，跟随静音" : " · 直出，不跟随静音")
        case .virtual:
            if bypass && !active { return "DellAudio · 转发恢复后按音量直通" }
            if bypass && level.quiet { return "DellAudio · 恢复音量后直通" }
            return active ? "DellAudio · 跟随媒体音量" : "DellAudio · 未转发"
        case .foreign:
            return "独立输出 · " + (alertName.isEmpty ? "其他设备" : alertName)
        case .unknown:
            return "暂时无法识别提示音输出"
        }
    }
    var active = false
    var canResume = false
    var unavailable = false
    var bypass = false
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
        switch stage {
        case .working: return "正在安全连接…"
        case .live, .muted, .zero: return "暂停转发"
        case .waiting, .other: return "暂停自动恢复"
        case .off: return "等待连接"
        case .inactive: return "等待当前用户登录"
        case .error: return "重试连接"
        case .held: return "恢复 DellAudio"
        }
    }
    var tooltip: String {
        "DellAudio · " + stage.rawValue + (active ? " · \(percentage)" : "")
    }
}
enum UserAction {
    case resume
    case pause
    case toggleMute
    case level(Float)
    case startup(Bool)
    case automatic(Bool)
    case bypass(Bool)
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

