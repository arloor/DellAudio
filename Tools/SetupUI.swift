import AppKit
import Foundation

// MARK: - Protocol Models

struct CheckItem: Decodable, Equatable {
    let id: String
    let title: String
    let detail: String
    let state: String // "ok", "warn", "error", "checking"
    let actionId: String?
    let actionTitle: String?
}

struct StepItem: Decodable, Equatable {
    let id: String
    let title: String
    let detail: String?
    let state: String // "pending", "active", "done", "failed"
}

struct ModeOption: Decodable, Equatable {
    let id: String
    let title: String
}

struct ResultAction: Decodable, Equatable {
    let id: String
    let title: String
    let style: String? // "primary", "secondary", "destructive"
}

struct ScreenState: Decodable {
    let screen: String // "ready", "progress", "result"
    let windowTitle: String?
    let title: String
    let subtitle: String?
    let badge: String?
    let badgeTone: String? // "accent", "success", "warning", "error", "neutral"

    // Ready screen
    let modes: [ModeOption]?
    let selectedMode: String?
    let checks: [CheckItem]?
    let notice: String?
    let checkboxTitle: String?
    let checkboxDetail: String?
    let checkboxChecked: Bool?
    let primaryTitle: String?
    let primaryEnabled: Bool?
    let primaryDestructive: Bool?
    let primaryHint: String?
    let showRefresh: Bool?

    // Progress screen
    let steps: [StepItem]?
    let progress: Double? // 0.0...1.0, nil = indeterminate
    let statusText: String?

    // Result screen
    let tone: String? // "success", "warning", "error"
    let message: String?
    let details: [String]?
    let fixCommand: String?
    let actions: [ResultAction]?

    // Dialog request
    let chooseFolderPrompt: String?
}

// MARK: - Styling Helpers

private enum Palette {
    static func cardFill(_ dark: Bool) -> NSColor {
        dark ? NSColor(white: 1.0, alpha: 0.055) : NSColor(white: 1.0, alpha: 0.84)
    }
    static func cardBorder(_ dark: Bool) -> NSColor {
        dark ? NSColor(white: 1.0, alpha: 0.11) : NSColor(white: 0.0, alpha: 0.08)
    }
    static func subtleFill(_ dark: Bool) -> NSColor {
        dark ? NSColor(white: 1.0, alpha: 0.04) : NSColor(white: 0.0, alpha: 0.035)
    }
    static func codeFill(_ dark: Bool) -> NSColor {
        dark ? NSColor(white: 0.0, alpha: 0.30) : NSColor(srgbRed: 0.945, green: 0.953, blue: 0.968, alpha: 1)
    }
    static func toneColor(_ tone: String?) -> NSColor {
        switch tone {
        case "success":
            return NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? .systemGreen
                    : NSColor(srgbRed: 0.07, green: 0.53, blue: 0.33, alpha: 1)
            }
        case "warning":
            return NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? .systemOrange
                    : NSColor(srgbRed: 0.78, green: 0.45, blue: 0.02, alpha: 1)
            }
        case "error": return .systemRed
        case "accent": return .controlAccentColor
        default: return .secondaryLabelColor
        }
    }
}

private final class FlippedView: NSView {
    var fillsWindowBackground = false
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if fillsWindowBackground {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
        }
    }
}

private final class SurfaceCard: NSView {
    var cornerRadius: CGFloat = 12
    var useCodeFill = false
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        (useCodeFill ? Palette.codeFill(dark) : Palette.cardFill(dark)).setFill()
        path.fill()
        Palette.cardBorder(dark).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class Hairline: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor(white: dark ? 1.0 : 0.0, alpha: dark ? 0.09 : 0.07).setFill()
        bounds.fill()
    }
}

private final class PillBadge: NSView {
    private let label = NSTextField(labelWithString: "")
    var tone: String = "neutral" { didSet { updateStyle() } }
    var text: String = "" {
        didSet {
            label.stringValue = text
            invalidateIntrinsicContentSize()
            needsLayout = true
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.alignment = .center
        addSubview(label)
        updateStyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func updateStyle() {
        label.textColor = Palette.toneColor(tone)
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let sz = label.intrinsicContentSize
        return NSSize(width: ceil(sz.width) + 16, height: 22)
    }

    override func layout() {
        super.layout()
        let sz = label.intrinsicContentSize
        label.frame = NSRect(x: 8, y: floor((bounds.height - sz.height) / 2),
                             width: bounds.width - 16, height: sz.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = Palette.toneColor(tone)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        color.withAlphaComponent(dark ? 0.18 : 0.11).setFill()
        path.fill()
        color.withAlphaComponent(dark ? 0.34 : 0.22).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private func fallbackAppIcon() -> NSImage {
    NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 4), xRadius: 14, yRadius: 14)
        let grad = NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.44, blue: 0.66, alpha: 1),
                              ending: NSColor(srgbRed: 0.08, green: 0.13, blue: 0.33, alpha: 1))!
        grad.draw(in: shape, angle: -45)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        let screen = NSBezierPath(roundedRect: NSRect(x: 15, y: 23, width: 34, height: 23), xRadius: 4, yRadius: 4)
        screen.lineWidth = 2.6
        screen.lineCapStyle = .round
        screen.move(to: NSPoint(x: 32, y: 22))
        screen.line(to: NSPoint(x: 32, y: 16))
        screen.move(to: NSPoint(x: 24, y: 16))
        screen.line(to: NSPoint(x: 40, y: 16))
        screen.stroke()
        NSColor(srgbRed: 0.33, green: 0.95, blue: 0.87, alpha: 1).setStroke()
        let wave = NSBezierPath()
        wave.lineWidth = 2.4
        wave.lineCapStyle = .round
        for (i, h) in [4.0, 9.0, 14.0, 9.0, 4.0].enumerated() {
            let x = 23.0 + CGFloat(i) * 4.5
            wave.move(to: NSPoint(x: x, y: 34.5 - h / 2))
            wave.line(to: NSPoint(x: x, y: 34.5 + h / 2))
        }
        wave.stroke()
        return true
    }
}

private func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .medium, color: NSColor) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        .applying(.init(hierarchicalColor: color))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
}

// MARK: - Event Emitter

private func emit(_ payload: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
          let line = String(data: data, encoding: .utf8) else { return }
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
    fflush(stdout)
}

// MARK: - Main Wizard Window Controller

@MainActor
final class WizardController: NSObject, NSWindowDelegate {
    private let width: CGFloat = 532
    let window: NSWindow
    private let root = FlippedView(frame: .zero)
    private let appIcon: NSImage

    // Persistent dynamic bindings
    private var currentState: ScreenState?
    private var checkboxControl: NSButton?
    private var modeSegment: NSSegmentedControl?
    private var modeIds: [String] = []
    private var rowActions: [Int: String] = [:]
    private var resultActionIds: [Int: String] = [:]
    private var copyButton: NSButton?
    private var copyResetWork: DispatchWorkItem?
    private var allowClose = true
    private var interactive = true

    init(icon: NSImage, interactive: Bool = true) {
        self.appIcon = icon
        self.interactive = interactive
        let frame = NSRect(x: 0, y: 0, width: width, height: 480)
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "DellAudio"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .windowBackgroundColor
        super.init()
        window.delegate = self
        root.frame = frame
        root.fillsWindowBackground = true
        window.contentView = root
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard allowClose else { return false }
        if interactive {
            emit(["event": "close"])
        }
        return true
    }

    func apply(_ state: ScreenState) {
        currentState = state
        if let wt = state.windowTitle { window.title = wt }
        allowClose = state.screen != "progress"
        window.standardWindowButton(.closeButton)?.isEnabled = allowClose

        if let prompt = state.chooseFolderPrompt, interactive {
            presentFolderPicker(prompt: prompt)
        }

        rebuild(state)
    }

    private func rebuild(_ state: ScreenState) {
        copyResetWork?.cancel()
        copyResetWork = nil
        copyButton = nil
        checkboxControl = nil
        modeSegment = nil
        modeIds = []
        rowActions = [:]
        resultActionIds = [:]
        for sub in root.subviews { sub.removeFromSuperview() }

        let pad: CGFloat = 24
        let contentW = width - pad * 2
        var y: CGFloat = 34

        if state.screen == "result" {
            y = buildResultView(state, pad: pad, contentW: contentW, startY: y)
        } else {
            y = buildHeader(state, pad: pad, contentW: contentW, startY: y)
            if state.screen == "ready" {
                y = buildReadyBody(state, pad: pad, contentW: contentW, startY: y)
            } else {
                y = buildProgressBody(state, pad: pad, contentW: contentW, startY: y)
            }
        }

        let targetHeight = max(320, min(680, ceil(y)))
        resizeWindow(to: targetHeight)
    }

    private func resizeWindow(to height: CGFloat) {
        let current = window.frame
        let newRect = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: height))
        let top = current.maxY
        let target = NSRect(x: current.minX, y: top - newRect.height, width: newRect.width, height: newRect.height)
        root.frame = NSRect(x: 0, y: 0, width: width, height: height)
        if window.isVisible {
            window.setFrame(target, display: true, animate: true)
        } else {
            window.setFrame(target, display: false)
        }
    }

    private func buildHeader(_ state: ScreenState, pad: CGFloat, contentW: CGFloat, startY: CGFloat) -> CGFloat {
        var y = startY
        let iconView = NSImageView(frame: NSRect(x: pad, y: y, width: 52, height: 52))
        iconView.image = appIcon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        root.addSubview(iconView)

        let textX = pad + 66
        let badgeWidth: CGFloat
        if let badgeText = state.badge, !badgeText.isEmpty {
            let pill = PillBadge()
            pill.tone = state.badgeTone ?? "accent"
            pill.text = badgeText
            let sz = pill.intrinsicContentSize
            badgeWidth = sz.width + 10
            pill.frame = NSRect(x: width - pad - sz.width, y: y + 4, width: sz.width, height: sz.height)
            root.addSubview(pill)
        } else {
            badgeWidth = 0
        }

        let titleLabel = NSTextField(labelWithString: state.title)
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: textX, y: y + 3, width: contentW - 66 - badgeWidth, height: 24)
        root.addSubview(titleLabel)

        if let sub = state.subtitle, !sub.isEmpty {
            let subLabel = NSTextField(wrappingLabelWithString: sub)
            subLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
            subLabel.textColor = .secondaryLabelColor
            subLabel.maximumNumberOfLines = 2
            let h = measuredHeight(subLabel, width: contentW - 66)
            subLabel.frame = NSRect(x: textX, y: y + 30, width: contentW - 66, height: h)
            root.addSubview(subLabel)
            y = max(y + 52, y + 30 + h)
        } else {
            y += 52
        }

        return y + 18
    }

    private func buildReadyBody(_ state: ScreenState, pad: CGFloat, contentW: CGFloat, startY: CGFloat) -> CGFloat {
        var y = startY

        if let modes = state.modes, modes.count > 1 {
            let seg = NSSegmentedControl(labels: modes.map(\.title), trackingMode: .selectOne,
                                         target: self, action: #selector(modeChanged(_:)))
            seg.segmentStyle = .rounded
            seg.controlSize = .regular
            let idx = modes.firstIndex(where: { $0.id == state.selectedMode }) ?? 0
            seg.selectedSegment = idx
            for i in 0..<modes.count { seg.setWidth(contentW / CGFloat(modes.count) - 2, forSegment: i) }
            seg.frame = NSRect(x: pad, y: y, width: contentW, height: 28)
            root.addSubview(seg)
            modeSegment = seg
            modeIds = modes.map(\.id)
            y += 42
        }

        if let checks = state.checks, !checks.isEmpty {
            let card = SurfaceCard(frame: NSRect(x: pad, y: y, width: contentW, height: 10))
            var cy: CGFloat = 0
            for (index, item) in checks.enumerated() {
                if index > 0 {
                    let div = Hairline(frame: NSRect(x: 46, y: cy, width: contentW - 62, height: 1))
                    card.addSubview(div)
                    cy += 1
                }
                cy = addCheckRow(item, index: index, to: card, width: contentW, y: cy)
            }
            card.frame.size.height = cy
            root.addSubview(card)
            y += cy + 14
        }

        if let cbTitle = state.checkboxTitle, !cbTitle.isEmpty {
            let optCard = SurfaceCard(frame: NSRect(x: pad, y: y, width: contentW, height: 10))
            let box = NSButton(checkboxWithTitle: cbTitle, target: self, action: #selector(checkboxChanged(_:)))
            box.font = .systemFont(ofSize: 13, weight: .medium)
            box.state = (state.checkboxChecked ?? false) ? .on : .off
            box.frame = NSRect(x: 14, y: 12, width: contentW - 28, height: 20)
            optCard.addSubview(box)
            checkboxControl = box
            var oy: CGFloat = 36
            if let cbDetail = state.checkboxDetail, !cbDetail.isEmpty {
                let detail = NSTextField(wrappingLabelWithString: cbDetail)
                detail.font = .systemFont(ofSize: 11.5)
                detail.textColor = .secondaryLabelColor
                let dh = measuredHeight(detail, width: contentW - 48)
                detail.frame = NSRect(x: 34, y: 36, width: contentW - 48, height: dh)
                optCard.addSubview(detail)
                oy = 36 + dh + 12
            } else {
                oy = 44
            }
            optCard.frame.size.height = oy
            root.addSubview(optCard)
            y += oy + 12
        }

        if let notice = state.notice, !notice.isEmpty {
            let note = NSTextField(wrappingLabelWithString: notice)
            note.font = .systemFont(ofSize: 11.5)
            note.textColor = .secondaryLabelColor
            let nh = measuredHeight(note, width: contentW - 8)
            note.frame = NSRect(x: pad + 4, y: y, width: contentW - 8, height: nh)
            root.addSubview(note)
            y += nh + 14
        }

        if let hint = state.primaryHint, !hint.isEmpty {
            let warn = NSTextField(wrappingLabelWithString: hint)
            warn.font = .systemFont(ofSize: 11.5, weight: .medium)
            warn.textColor = Palette.toneColor("warning")
            let wh = measuredHeight(warn, width: contentW - 8)
            warn.frame = NSRect(x: pad + 4, y: y, width: contentW - 8, height: wh)
            root.addSubview(warn)
            y += wh + 12
        }

        let sep = Hairline(frame: NSRect(x: 0, y: y, width: width, height: 1))
        root.addSubview(sep)
        y += 15

        // Footer buttons
        if state.showRefresh ?? true {
            let refresh = makeButton(title: "重新检测", target: self, action: #selector(refreshClicked))
            refresh.controlSize = .regular
            let rw = max(86, ceil(refresh.intrinsicContentSize.width) + 12)
            refresh.frame = NSRect(x: pad, y: y, width: rw, height: 30)
            root.addSubview(refresh)
        }

        let primary = makeButton(title: state.primaryTitle ?? "继续", target: self, action: #selector(primaryClicked))
        let enabled = state.primaryEnabled ?? true
        primary.isEnabled = enabled
        if state.primaryDestructive == true {
            primary.hasDestructiveAction = true
            if enabled { primary.bezelColor = .systemRed }
        } else {
            primary.keyEquivalent = enabled ? "\r" : ""
            if enabled { primary.bezelColor = .controlAccentColor }
        }
        let pw = max(108, ceil(primary.intrinsicContentSize.width) + 18)
        primary.frame = NSRect(x: width - pad - pw, y: y, width: pw, height: 30)
        root.addSubview(primary)

        let cancel = makeButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let cw = max(76, ceil(cancel.intrinsicContentSize.width) + 14)
        cancel.frame = NSRect(x: width - pad - pw - 10 - cw, y: y, width: cw, height: 30)
        root.addSubview(cancel)

        return y + 48
    }

    private func addCheckRow(_ item: CheckItem, index: Int, to card: NSView, width: CGFloat, y: CGFloat) -> CGFloat {
        let topPad: CGFloat = 11
        let leftPad: CGFloat = 14
        let iconSize: CGFloat = 20

        if item.state == "checking" {
            let spinner = NSProgressIndicator(frame: NSRect(x: leftPad + 2, y: y + topPad + 2, width: 16, height: 16))
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            card.addSubview(spinner)
        } else {
            let symbolName: String
            let color: NSColor
            switch item.state {
            case "ok":
                symbolName = "checkmark.circle.fill"
                color = Palette.toneColor("success")
            case "warn":
                symbolName = "exclamationmark.triangle.fill"
                color = Palette.toneColor("warning")
            case "error":
                symbolName = "xmark.circle.fill"
                color = Palette.toneColor("error")
            default:
                symbolName = "circle.dashed"
                color = .secondaryLabelColor
            }
            let iv = NSImageView(frame: NSRect(x: leftPad, y: y + topPad, width: iconSize, height: iconSize))
            iv.image = symbolImage(symbolName, pointSize: 16, weight: .medium, color: color)
            card.addSubview(iv)
        }

        var actionW: CGFloat = 0
        var btnRef: NSButton?
        if let actionId = item.actionId, let actionTitle = item.actionTitle, !actionTitle.isEmpty {
            let btn = makeButton(title: actionTitle, target: self, action: #selector(rowActionClicked(_:)))
            btn.controlSize = .small
            btn.font = .systemFont(ofSize: 12, weight: .medium)
            btn.tag = index + 100
            rowActions[btn.tag] = actionId
            actionW = max(92, ceil(btn.intrinsicContentSize.width) + 20)
            btnRef = btn
            card.addSubview(btn)
        }

        let textX = leftPad + iconSize + 12
        let textW = width - textX - 14 - (actionW > 0 ? actionW + 10 : 0)

        let title = NSTextField(labelWithString: item.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: textX, y: y + topPad - 1, width: textW, height: 18)
        card.addSubview(title)

        let detail = NSTextField(wrappingLabelWithString: item.detail)
        detail.font = .systemFont(ofSize: 11.5)
        detail.textColor = item.state == "error" ? Palette.toneColor("error") : .secondaryLabelColor
        detail.maximumNumberOfLines = 2
        let dh = measuredHeight(detail, width: textW)
        detail.frame = NSRect(x: textX, y: y + topPad + 19, width: textW, height: dh)
        card.addSubview(detail)

        let rowH = max(54, topPad + 19 + dh + 11)
        if let btn = btnRef {
            btn.frame = NSRect(x: width - 14 - actionW, y: y + floor((rowH - 24) / 2), width: actionW, height: 24)
        }
        return y + rowH
    }

    private func buildProgressBody(_ state: ScreenState, pad: CGFloat, contentW: CGFloat, startY: CGFloat) -> CGFloat {
        var y = startY

        let bar = NSProgressIndicator(frame: NSRect(x: pad, y: y, width: contentW, height: 8))
        bar.style = .bar
        bar.controlSize = .small
        if let value = state.progress {
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 1
            bar.doubleValue = max(0, min(1, value))
        } else {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }
        root.addSubview(bar)
        y += 18

        if let statusText = state.statusText, !statusText.isEmpty {
            let status = NSTextField(wrappingLabelWithString: statusText)
            status.font = .systemFont(ofSize: 12.5, weight: .medium)
            status.textColor = .labelColor
            let sh = measuredHeight(status, width: contentW)
            status.frame = NSRect(x: pad, y: y, width: contentW, height: sh)
            root.addSubview(status)
            y += sh + 14
        }

        if let steps = state.steps, !steps.isEmpty {
            let card = SurfaceCard(frame: NSRect(x: pad, y: y, width: contentW, height: 10))
            var cy: CGFloat = 0
            for (index, step) in steps.enumerated() {
                if index > 0 {
                    card.addSubview(Hairline(frame: NSRect(x: 46, y: cy, width: contentW - 60, height: 1)))
                    cy += 1
                }
                let topPad: CGFloat = 11
                if step.state == "active" {
                    let spin = NSProgressIndicator(frame: NSRect(x: 16, y: cy + topPad + 1, width: 16, height: 16))
                    spin.style = .spinning
                    spin.controlSize = .small
                    spin.startAnimation(nil)
                    card.addSubview(spin)
                } else {
                    let (sym, color): (String, NSColor) = switch step.state {
                    case "done": ("checkmark.circle.fill", Palette.toneColor("success"))
                    case "failed": ("xmark.circle.fill", Palette.toneColor("error"))
                    default: ("circle", .tertiaryLabelColor)
                    }
                    let iv = NSImageView(frame: NSRect(x: 14, y: cy + topPad - 1, width: 20, height: 20))
                    iv.image = symbolImage(sym, pointSize: 15, weight: .medium, color: color)
                    card.addSubview(iv)
                }

                let textW = contentW - 60
                let title = NSTextField(labelWithString: step.title)
                title.font = .systemFont(ofSize: 13, weight: step.state == "active" ? .semibold : .regular)
                title.textColor = step.state == "pending" ? .secondaryLabelColor : .labelColor
                title.frame = NSRect(x: 46, y: cy + topPad - 1, width: textW, height: 18)
                card.addSubview(title)

                var rowBottom = cy + topPad + 18 + 11
                if let d = step.detail, !d.isEmpty {
                    let dl = NSTextField(wrappingLabelWithString: d)
                    dl.font = .systemFont(ofSize: 11.5)
                    dl.textColor = step.state == "failed" ? Palette.toneColor("error") : .secondaryLabelColor
                    let dh = measuredHeight(dl, width: textW)
                    dl.frame = NSRect(x: 46, y: cy + topPad + 19, width: textW, height: dh)
                    card.addSubview(dl)
                    rowBottom = cy + topPad + 19 + dh + 11
                }
                cy = max(cy + 42, rowBottom)
            }
            card.frame.size.height = cy
            root.addSubview(card)
            y += cy + 16
        }

        let footerNote = NSTextField(labelWithString: "操作进行中，请勿强制关闭窗口。")
        footerNote.font = .systemFont(ofSize: 11.5)
        footerNote.textColor = .secondaryLabelColor
        footerNote.alignment = .center
        footerNote.frame = NSRect(x: pad, y: y, width: contentW, height: 16)
        root.addSubview(footerNote)
        return y + 34
    }

    private func buildResultView(_ state: ScreenState, pad: CGFloat, contentW: CGFloat, startY: CGFloat) -> CGFloat {
        var y = startY + 6
        let tone = state.tone ?? "success"
        let (sym, color): (String, NSColor) = switch tone {
        case "error": ("xmark.circle.fill", Palette.toneColor("error"))
        case "warning": ("exclamationmark.triangle.fill", Palette.toneColor("warning"))
        default: ("checkmark.circle.fill", Palette.toneColor("success"))
        }

        let hero = NSImageView(frame: NSRect(x: floor((width - 54) / 2), y: y, width: 54, height: 54))
        hero.image = symbolImage(sym, pointSize: 44, weight: .regular, color: color)
        root.addSubview(hero)
        y += 66

        let title = NSTextField(wrappingLabelWithString: state.title)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = .labelColor
        title.alignment = .center
        let th = measuredHeight(title, width: contentW)
        title.frame = NSRect(x: pad, y: y, width: contentW, height: th)
        root.addSubview(title)
        y += th + 8

        if let msg = state.message, !msg.isEmpty {
            let msgLabel = NSTextField(wrappingLabelWithString: msg)
            msgLabel.font = .systemFont(ofSize: 13)
            msgLabel.textColor = .secondaryLabelColor
            msgLabel.alignment = .center
            let mh = measuredHeight(msgLabel, width: contentW - 12)
            msgLabel.frame = NSRect(x: pad + 6, y: y, width: contentW - 12, height: mh)
            root.addSubview(msgLabel)
            y += mh + 16
        } else {
            y += 10
        }

        if let details = state.details, !details.isEmpty {
            let card = SurfaceCard(frame: NSRect(x: pad, y: y, width: contentW, height: 10))
            var cy: CGFloat = 12
            for (idx, line) in details.enumerated() {
                if idx > 0 { cy += 6 }
                let row = NSTextField(wrappingLabelWithString: "•  " + line)
                row.font = .systemFont(ofSize: 12)
                row.textColor = .labelColor
                row.isSelectable = true
                let rh = measuredHeight(row, width: contentW - 28)
                row.frame = NSRect(x: 14, y: cy, width: contentW - 28, height: rh)
                card.addSubview(row)
                cy += rh
            }
            card.frame.size.height = cy + 12
            root.addSubview(card)
            y += card.frame.height + 14
        }

        if let cmd = state.fixCommand, !cmd.isEmpty {
            let caption = NSTextField(labelWithString: "如系统提示无法验证未公证应用，确认来源后可复制以下命令修复：")
            caption.font = .systemFont(ofSize: 11.5)
            caption.textColor = .secondaryLabelColor
            caption.frame = NSRect(x: pad + 2, y: y, width: contentW - 4, height: 16)
            root.addSubview(caption)
            y += 22

            let codeCard = SurfaceCard(frame: NSRect(x: pad, y: y, width: contentW, height: 10))
            codeCard.useCodeFill = true
            codeCard.cornerRadius = 9
            let copyBtn = makeButton(title: "复制命令", target: self, action: #selector(copyFixClicked))
            copyBtn.controlSize = .small
            copyBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
            let bw: CGFloat = 86
            let codeW = contentW - 24 - bw - 10
            let codeField = NSTextField(wrappingLabelWithString: cmd)
            codeField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            codeField.textColor = .labelColor
            codeField.isSelectable = true
            let ch = max(18, measuredHeight(codeField, width: codeW))
            let cardH = max(40, ch + 20)
            codeField.frame = NSRect(x: 12, y: floor((cardH - ch) / 2), width: codeW, height: ch)
            copyBtn.frame = NSRect(x: contentW - 12 - bw, y: floor((cardH - 24) / 2), width: bw, height: 24)
            codeCard.addSubview(codeField)
            codeCard.addSubview(copyBtn)
            codeCard.frame.size.height = cardH
            root.addSubview(codeCard)
            copyButton = copyBtn
            y += cardH + 16
        }

        let sep = Hairline(frame: NSRect(x: 0, y: y, width: width, height: 1))
        root.addSubview(sep)
        y += 15

        let actions = state.actions ?? [ResultAction(id: "close", title: "完成", style: "primary")]
        var rightX = width - pad
        for (idx, act) in actions.reversed().enumerated() {
            let btn = makeButton(title: act.title, target: self, action: #selector(resultActionClicked(_:)))
            let tag = 500 + idx
            btn.tag = tag
            resultActionIds[tag] = act.id
            if act.style == "primary" {
                btn.bezelColor = .controlAccentColor
                btn.keyEquivalent = "\r"
            } else if act.style == "destructive" {
                btn.hasDestructiveAction = true
            } else if act.id == "close" {
                btn.keyEquivalent = "\u{1b}"
            }
            let bw = max(92, ceil(btn.intrinsicContentSize.width) + 18)
            rightX -= bw
            btn.frame = NSRect(x: rightX, y: y, width: bw, height: 30)
            root.addSubview(btn)
            rightX -= 10
        }

        return y + 48
    }

    private func makeButton(title: String, target: AnyObject, action: Selector) -> NSButton {
        let b = NSButton(title: title, target: target, action: action)
        b.bezelStyle = .rounded
        b.font = .systemFont(ofSize: 13, weight: .medium)
        return b
    }

    private func measuredHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
        guard let cell = field.cell else { return 18 }
        let rect = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000))
        return max(16, ceil(rect.height))
    }

    // MARK: - Actions

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard idx >= 0 && idx < modeIds.count else { return }
        emit(["event": "mode", "mode": modeIds[idx]])
    }

    @objc private func checkboxChanged(_ sender: NSButton) {
        emit(["event": "checkbox", "checked": sender.state == .on])
    }

    @objc private func refreshClicked() {
        emit(["event": "refresh"])
    }

    @objc private func primaryClicked() {
        var payload: [String: Any] = ["event": "primary"]
        if let seg = modeSegment, seg.selectedSegment >= 0, seg.selectedSegment < modeIds.count {
            payload["mode"] = modeIds[seg.selectedSegment]
        }
        if let box = checkboxControl {
            payload["checked"] = box.state == .on
        }
        emit(payload)
    }

    @objc private func cancelClicked() {
        emit(["event": "cancel"])
    }

    @objc private func rowActionClicked(_ sender: NSButton) {
        guard let id = rowActions[sender.tag] else { return }
        if id == "open_sound_settings" {
            openSoundSettings()
        }
        emit(["event": "row_action", "id": id])
    }

    @objc private func resultActionClicked(_ sender: NSButton) {
        guard let id = resultActionIds[sender.tag] else { return }
        if id == "open_sound_settings" {
            openSoundSettings()
            return
        }
        emit(["event": "result_action", "id": id])
    }

    @objc private func copyFixClicked() {
        guard let cmd = currentState?.fixCommand, !cmd.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        copyButton?.title = "已复制 ✓"
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copyButton?.title = "复制命令"
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func presentFolderPicker(prompt: String) {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.prompt = "选择目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url {
                emit(["event": "folder", "path": url.path])
            } else {
                emit(["event": "folder", "path": ""])
            }
        }
    }
}

// MARK: - App Delegate & Preview Renderer

@MainActor
private final class SetupAppDelegate: NSObject, NSApplicationDelegate {
    let controller: WizardController

    init(icon: NSImage) {
        controller = WizardController(icon: icon, interactive: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.show()
        startReadingStdin()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func startReadingStdin() {
        let ctrl = controller
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine(strippingNewline: true) {
                if line.isEmpty { continue }
                guard let data = line.data(using: .utf8),
                      let state = try? JSONDecoder().decode(ScreenState.self, from: data) else { continue }
                DispatchQueue.main.async {
                    ctrl.apply(state)
                }
            }
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
}

@MainActor
private func renderPreviews(to dir: URL, icon: NSImage) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let samples: [(String, ScreenState)] = [
        ("ready-upgrade", ScreenState(
            screen: "ready", windowTitle: "DellAudio 安装器", title: "升级 DellAudio",
            subtitle: "将替换驱动、服务与菜单栏程序，并保留自动接管偏好。",
            badge: "0.1.0 → 0.2.0", badgeTone: "accent",
            modes: [ModeOption(id: "upgrade", title: "升级现有安装"), ModeOption(id: "uninstall", title: "卸载 DellAudio")],
            selectedMode: "upgrade",
            checks: [
                CheckItem(id: "display", title: "戴尔显示器已连接", detail: "已识别原绑定设备 DELL U2723QE · 48 kHz DisplayPort", state: "ok", actionId: nil, actionTitle: nil),
                CheckItem(id: "output", title: "媒体输出仍在使用 DellAudio", detail: "升级会重启 Core Audio，请先切到耳机或扬声器。", state: "warn", actionId: "open_sound_settings", actionTitle: "打开声音设置…"),
                CheckItem(id: "running", title: "DellAudio 正在运行", detail: "点右侧按钮立即安全退出，或在点击「开始升级」时自动退出。", state: "warn", actionId: "quit_app", actionTitle: "退出 DellAudio"),
                CheckItem(id: "login", title: "登录项已开启", detail: "满足升级回滚校验条件。", state: "ok", actionId: nil, actionTitle: nil),
            ],
            notice: "升级将请求一次管理员授权并重载 Core Audio，可能短暂中断全机音频。完成后保持当前输出不变，初始音量不超过 5%。",
            checkboxTitle: nil, checkboxDetail: nil, checkboxChecked: nil,
            primaryTitle: "开始升级", primaryEnabled: false, primaryDestructive: false,
            primaryHint: "请先将系统声音输出切离 DellAudio，检测通过后按钮将自动可用。",
            showRefresh: true,
            steps: nil, progress: nil, statusText: nil,
            tone: nil, message: nil, details: nil, fixCommand: nil, actions: nil, chooseFolderPrompt: nil
        )),
        ("progress-install", ScreenState(
            screen: "progress", windowTitle: "DellAudio 安装器", title: "正在升级 DellAudio",
            subtitle: "0.1.0 → 0.2.0 · DELL U2723QE",
            badge: "第 3 / 5 步", badgeTone: "accent",
            modes: nil, selectedMode: nil, checks: nil, notice: nil,
            checkboxTitle: nil, checkboxDetail: nil, checkboxChecked: nil,
            primaryTitle: nil, primaryEnabled: nil, primaryDestructive: nil, primaryHint: nil, showRefresh: nil,
            steps: [
                StepItem(id: "1", title: "校验环境与原安装回执", detail: nil, state: "done"),
                StepItem(id: "2", title: "签发本地凭据与组件签名", detail: nil, state: "done"),
                StepItem(id: "3", title: "安装驱动与系统服务", detail: "请在弹出的 macOS 管理员授权窗口中确认…", state: "active"),
                StepItem(id: "4", title: "重载 Core Audio 并校验驱动握手", detail: nil, state: "pending"),
                StepItem(id: "5", title: "启动菜单栏程序并核验就绪", detail: nil, state: "pending"),
            ],
            progress: 0.45, statusText: "正在等待管理员授权并替换系统组件…",
            tone: nil, message: nil, details: nil, fixCommand: nil, actions: nil, chooseFolderPrompt: nil
        )),
        ("ready-uninstall", ScreenState(
            screen: "ready", windowTitle: "卸载 DellAudio", title: "卸载 DellAudio",
            subtitle: "移除虚拟声卡驱动、系统服务、登录项及菜单栏程序。",
            badge: "独立卸载器", badgeTone: "neutral",
            modes: nil, selectedMode: nil,
            checks: [
                CheckItem(id: "record", title: "安装记录与清单完整", detail: "已校验本机系统回执，可离线安全移除。", state: "ok", actionId: nil, actionTitle: nil),
                CheckItem(id: "output", title: "音频输出已就绪", detail: "媒体与系统提示音均未使用 DellAudio。", state: "ok", actionId: nil, actionTitle: nil),
                CheckItem(id: "running", title: "DellAudio 将在卸载前自动退出", detail: "无需手动操作，卸载开始时自动停止转发并退出。", state: "ok", actionId: nil, actionTitle: nil),
            ],
            notice: "卸载将请求一次管理员授权并重启 Core Audio，短暂中断全机音频，请避开会议和录音。",
            checkboxTitle: "保留个人设置",
            checkboxDetail: "仅保留自动接管开关、更新偏好、静音状态及不超过 5% 的安全音量；其余历史与缓存仍会清除。",
            checkboxChecked: false,
            primaryTitle: "退出并卸载", primaryEnabled: true, primaryDestructive: true,
            primaryHint: nil, showRefresh: true,
            steps: nil, progress: nil, statusText: nil,
            tone: nil, message: nil, details: nil, fixCommand: nil, actions: nil, chooseFolderPrompt: nil
        )),
        ("result-error", ScreenState(
            screen: "result", windowTitle: "DellAudio 安装器", title: "操作未完成",
            subtitle: nil, badge: nil, badgeTone: nil,
            modes: nil, selectedMode: nil, checks: nil, notice: nil,
            checkboxTitle: nil, checkboxDetail: nil, checkboxChecked: nil,
            primaryTitle: nil, primaryEnabled: nil, primaryDestructive: nil, primaryHint: nil, showRefresh: nil,
            steps: nil, progress: nil, statusText: nil,
            tone: "error",
            message: "管理员授权已取消，系统组件与原有音频路由保持未变更。",
            details: ["原有安装记录与历史目录均已保留。", "如需重新尝试，请核对声音输出后点击「重试」。"],
            fixCommand: "xattr -dr com.apple.quarantine '/Users/test/Applications/DellAudio.app'",
            actions: [
                ResultAction(id: "close", title: "关闭", style: "secondary"),
                ResultAction(id: "retry", title: "重试", style: "primary"),
            ],
            chooseFolderPrompt: nil
        )),
    ]
    let ctrl = WizardController(icon: icon, interactive: false)
    for dark in [false, true] {
        ctrl.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for (name, state) in samples {
            ctrl.apply(state)
            let content = ctrl.window.contentView!
            content.layoutSubtreeIfNeeded()
            ctrl.window.displayIfNeeded()
            let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: rep)
            let out = dir.appendingPathComponent("setup-\(name)-\(dark ? "dark" : "light").png")
            try rep.representation(using: .png, properties: [:])!.write(to: out)
        }
    }
}

@MainActor
private func runSetupUI() {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--quit-menu" {
        // Older menus deadlock on SIGTERM. An application quit arrives via
        // AppKit instead of their main-queue dispatch signal handler.
        let expected = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/DellAudio.app/Contents/MacOS/DellAudio")
        guard args.count == 2, let pid = pid_t(args[1]), pid > 1,
              let menu = NSRunningApplication(processIdentifier: pid),
              menu.bundleIdentifier == "com.arloor.dellaudio.daily",
              menu.executableURL?.path == expected.path,
              expected.resolvingSymlinksInPath().path == expected.path,
              menu.terminate() else { exit(1) }
        return
    }
    var iconPath: String?
    var previewDir: String?
    var i = 0
    while i < args.count {
        if args[i] == "--icon", i + 1 < args.count {
            iconPath = args[i + 1]; i += 2
        } else if args[i] == "--render-preview", i + 1 < args.count {
            previewDir = args[i + 1]; i += 2
        } else {
            i += 1
        }
    }

    let app = NSApplication.shared
    let icon = iconPath.flatMap { NSImage(contentsOfFile: $0) } ?? fallbackAppIcon()
    app.applicationIconImage = icon

    if let previewDir {
        app.setActivationPolicy(.prohibited)
        do {
            try renderPreviews(to: URL(fileURLWithPath: previewDir, isDirectory: true), icon: icon)
            print("PASS rendered SetupUI previews")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        return
    }

    app.setActivationPolicy(.regular)
    let delegate = SetupAppDelegate(icon: icon)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

MainActor.assumeIsolated { runSetupUI() }
