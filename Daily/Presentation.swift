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
struct AlertDevice: Equatable {
    let uid: String
    let name: String
    let kind: Destination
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
    var alertUID = ""
    var alertName = ""
    var alertDevices: [AlertDevice] = []
    var alertsVirtual: Bool { alerts == .virtual }
    // Physical direct output can be either managed or independent.
    var directOn: Bool { alerts == .display || (alertsVirtual && bypass) }
    var isDellDirectMode: Bool { directOn }
    var managedDirectOn: Bool { bypass }
    var canToggleManagedDirect: Bool {
        !unavailable && active && isDellDirectMode && ![.working, .inactive].contains(stage)
    }
    var canChangeAlerts: Bool {
        !unavailable && stage != .working && stage != .inactive && !alertDevices.isEmpty
    }
    var alertDescription: String {
        switch alerts {
        case .display:
            return bypass ? "受管直通 · 跟随媒体静音" : "未受管直通（系统设置）· 不跟随静音"
        case .virtual:
            if bypass && !active { return "受管直通 · 转发恢复后生效" }
            if bypass && level.quiet { return "受管直通 · 已随媒体静音，恢复音量后直通" }
            return active ? "已由 DellAudio 接管 · 跟随媒体音量与静音" : "已由 DellAudio 接管 · 当前未转发"
        case .foreign:
            return "独立直通 · " + (alertName.isEmpty ? "其他设备" : alertName) + " · 播放完整"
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
enum UserAction: Equatable {
    case resume
    case pause
    case toggleMute
    case level(Float)
    case startup(Bool)
    case automatic(Bool)
    case bypass(Bool)
    case managedDirect(Bool)
    case selectAlertDevice(String)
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

