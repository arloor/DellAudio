import AppKit

/// A template display distinguishes DellAudio from the system speaker icon.
/// AppKit supplies the tint for the menu bar, including selected states.
func displayIcon(_ state: Stage) -> NSImage {
    let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
        NSColor.black.setStroke()
        let path = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 4.5, width: 19, height: 12),
                                xRadius: 2.5, yRadius: 2.5)
        path.lineWidth = 1.45
        path.lineCapStyle = .round
        func stroke(_ x: CGFloat, _ y: CGFloat, _ X: CGFloat, _ Y: CGFloat) {
            path.move(to: NSPoint(x: x, y: y))
            path.line(to: NSPoint(x: X, y: Y))
        }
        stroke(11, 4, 11, 1.5)
        stroke(7.5, 1.5, 14.5, 1.5)
        switch state {
        case .live:
            for (i, h) in [1.0, 3, 6, 3, 1].enumerated() {
                let x = 5.5 + CGFloat(i) * 2.75
                stroke(x, 10.5 - h / 2, x, 10.5 + h / 2)
            }
        case .muted:
            stroke(8.5, 8, 13.5, 13)
            stroke(8.5, 13, 13.5, 8)
        case .zero: stroke(8, 10.5, 14, 10.5)
        case .error:
            stroke(11, 10, 11, 13.5)
            stroke(11, 7.5, 11, 7.7)
        case .held:
            stroke(9, 8, 9, 13)
            stroke(13, 8, 13, 13)
        case .working, .waiting, .inactive:
            for x in [7, 11, 15] { stroke(CGFloat(x), 10.4, CGFloat(x), 10.6) }
        default: break
        }
        path.stroke()
        return true
    }
    image.isTemplate = true
    return image
}

// MARK: - Styled Primitives

private final class PanelCanvas: NSView {
    override var isFlipped: Bool { true }
}

private final class PanelCard: NSView {
    var cornerRadius: CGFloat = 12
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        (dark ? NSColor(white: 1.0, alpha: 0.065) : NSColor(white: 1.0, alpha: 0.60)).setFill()
        path.fill()
        (dark ? NSColor(white: 1.0, alpha: 0.10) : NSColor(white: 0.0, alpha: 0.065)).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class MetricTile: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        (dark ? NSColor(white: 1.0, alpha: 0.045) : NSColor(white: 0.0, alpha: 0.028)).setFill()
        path.fill()
    }
}

private final class InlineNoteBox: NSView {
    var tint: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    var subtle = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if subtle {
            (dark ? NSColor(white: 1.0, alpha: 0.045) : NSColor(white: 0.0, alpha: 0.032)).setFill()
            path.fill()
            (dark ? NSColor(white: 1.0, alpha: 0.085) : NSColor(white: 0.0, alpha: 0.06)).setStroke()
        } else {
            tint.withAlphaComponent(dark ? 0.16 : 0.09).setFill()
            path.fill()
            tint.withAlphaComponent(dark ? 0.34 : 0.24).setStroke()
        }
        path.lineWidth = 1
        path.stroke()
    }
}

private final class CardDivider: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor(white: dark ? 1.0 : 0.0, alpha: dark ? 0.085 : 0.065).setFill()
        bounds.fill()
    }
}

private final class BannerView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSColor.systemOrange.withAlphaComponent(dark ? 0.18 : 0.11).setFill()
        path.fill()
        NSColor.systemOrange.withAlphaComponent(dark ? 0.36 : 0.28).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class StatusPill: NSView {
    private let label = NSTextField(labelWithString: "")
    var color: NSColor = .secondaryLabelColor {
        didSet {
            label.textColor = color
            needsDisplay = true
        }
    }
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
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.alignment = .center
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let sz = label.intrinsicContentSize
        return NSSize(width: ceil(sz.width) + 26, height: 22)
    }

    override func layout() {
        super.layout()
        let sz = label.intrinsicContentSize
        label.frame = NSRect(x: 17, y: floor((bounds.height - sz.height) / 2),
                             width: max(0, bounds.width - 25), height: sz.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        color.withAlphaComponent(dark ? 0.16 : 0.11).setFill()
        path.fill()
        color.withAlphaComponent(dark ? 0.30 : 0.22).setStroke()
        path.lineWidth = 1
        path.stroke()

        let dotRect = NSRect(x: 8, y: floor((bounds.height - 6) / 2), width: 6, height: 6)
        color.setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }
}

private final class ModernSliderCell: NSSliderCell {
    var fillColor: NSColor = .controlAccentColor
    var mutedAppearance = false

    override func barRect(flipped: Bool) -> NSRect {
        let rect = super.barRect(flipped: flipped)
        let h: CGFloat = 7
        return NSRect(x: rect.minX, y: floor(rect.midY - h / 2), width: rect.width, height: h)
    }

    override func knobRect(flipped: Bool) -> NSRect {
        let bar = barRect(flipped: flipped)
        let d: CGFloat = 18
        let fraction = CGFloat((doubleValue - minValue) / max(0.0001, maxValue - minValue))
        let clamped = max(0, min(1, fraction))
        let x = bar.minX + clamped * max(0, bar.width - d)
        return NSRect(x: x, y: floor(bar.midY - d / 2), width: d, height: d)
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let dark = controlView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let r = rect.height / 2
        let track = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        (dark ? NSColor(white: 1.0, alpha: 0.15) : NSColor(white: 0.0, alpha: 0.10)).setFill()
        track.fill()

        let fraction = CGFloat((doubleValue - minValue) / max(0.0001, maxValue - minValue))
        let clamped = max(0, min(1, fraction))
        if clamped > 0.001 {
            let knob = knobRect(flipped: flipped)
            let fillW = min(rect.width, max(rect.height, knob.midX - rect.minX))
            let activeRect = NSRect(x: rect.minX, y: rect.minY, width: fillW, height: rect.height)
            let activePath = NSBezierPath(roundedRect: activeRect, xRadius: r, yRadius: r)
            let tint: NSColor
            if !isEnabled {
                tint = NSColor.secondaryLabelColor.withAlphaComponent(0.30)
            } else if mutedAppearance {
                tint = NSColor.secondaryLabelColor.withAlphaComponent(0.42)
            } else {
                tint = fillColor
            }
            tint.setFill()
            activePath.fill()
        }
    }

    override func drawKnob(_ knobRect: NSRect) {
        let inset = knobRect.insetBy(dx: 0.5, dy: 0.5)
        let circle = NSBezierPath(ovalIn: inset)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: isEnabled ? 0.24 : 0.10)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        let fill = isEnabled ? NSColor.white : NSColor(white: 0.94, alpha: 0.82)
        fill.setFill()
        circle.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor(white: 0, alpha: isEnabled ? 0.12 : 0.08).setStroke()
        circle.lineWidth = 0.75
        circle.stroke()
    }
}

private final class VolumeSlider: NSSlider {
    private(set) var tracking = false
    override class var cellClass: AnyClass? {
        get { ModernSliderCell.self }
        set {}
    }
    var modernCell: ModernSliderCell? { cell as? ModernSliderCell }

    override func mouseDown(with event: NSEvent) {
        tracking = true
        defer { tracking = false }
        super.mouseDown(with: event)
    }
}

private final class SoftPopUpCell: NSPopUpButtonCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.draw(withFrame: cellFrame.insetBy(dx: 5, dy: 0), in: controlView)
    }
}

private final class SoftPopUpButton: NSPopUpButton {
    override class var cellClass: AnyClass? {
        get { SoftPopUpCell.self }
        set {}
    }
    private var hovered = false
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingAreaRef { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        let fillAlpha: CGFloat = isEnabled ? (hovered ? (dark ? 0.14 : 0.08) : (dark ? 0.09 : 0.048)) : (dark ? 0.04 : 0.025)
        let strokeAlpha: CGFloat = isEnabled ? (dark ? 0.11 : 0.075) : (dark ? 0.06 : 0.04)
        NSColor(white: dark ? 1.0 : 0.0, alpha: fillAlpha).setFill()
        path.fill()
        NSColor(white: dark ? 1.0 : 0.0, alpha: strokeAlpha).setStroke()
        path.lineWidth = 1
        path.stroke()
        super.draw(dirtyRect)
    }
}

private final class HoverButton: NSButton {
    var cornerRadius: CGFloat = 6
    var hoverTintColor: NSColor?
    private var baseTintColor: NSColor?
    private var hovered = false
    private var trackingAreaRef: NSTrackingArea?

    override var contentTintColor: NSColor? {
        didSet {
            if !hovered { baseTintColor = contentTintColor }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingAreaRef { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        if let hoverTintColor, isEnabled {
            super.contentTintColor = hoverTintColor
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if hoverTintColor != nil {
            super.contentTintColor = baseTintColor
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered && isEnabled {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor(white: dark ? 1.0 : 0.0, alpha: dark ? 0.10 : 0.06).setFill()
            path.fill()
        }
        super.draw(dirtyRect)
    }
}

private final class TintedPillButton: NSButton {
    var pillColor: NSColor = .controlAccentColor {
        didSet {
            contentTintColor = pillColor
            needsDisplay = true
        }
    }
    private var hovered = false
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingAreaRef { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        let alpha: CGFloat = hovered ? (dark ? 0.24 : 0.16) : (dark ? 0.16 : 0.095)
        pillColor.withAlphaComponent(alpha).setFill()
        path.fill()
        super.draw(dirtyRect)
    }
}

private final class StatusEmblem: NSView {
    var color = NSColor.systemTeal { didSet { needsDisplay = true } }
    override func draw(_ rect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        color.withAlphaComponent(dark ? 0.16 : 0.11).setFill()
        bg.fill()
        color.withAlphaComponent(dark ? 0.30 : 0.22).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        color.setStroke()
        let cx = bounds.midX
        let cy = bounds.midY
        let display = NSBezierPath(roundedRect: NSRect(x: cx - 10, y: cy - 5.5, width: 20, height: 14.5),
                                   xRadius: 2.8, yRadius: 2.8)
        display.lineCapStyle = .round
        display.lineWidth = 1.6
        display.move(to: NSPoint(x: cx, y: cy - 5.8))
        display.line(to: NSPoint(x: cx, y: cy - 8.8))
        display.move(to: NSPoint(x: cx - 4.2, y: cy - 8.8))
        display.line(to: NSPoint(x: cx + 4.2, y: cy - 8.8))
        for (i, height) in [2.0, 5.2, 8.6, 4.6, 2.0].enumerated() {
            let x = (cx - 5.6) + CGFloat(i) * 2.8
            display.move(to: NSPoint(x: x, y: cy + 1.75 - height / 2))
            display.line(to: NSPoint(x: x, y: cy + 1.75 + height / 2))
        }
        display.stroke()
    }
}

private func tintedSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium, color: NSColor? = nil) -> NSImage? {
    var cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    if let color { cfg = cfg.applying(.init(hierarchicalColor: color)) }
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
}

private func groupedNumber(_ value: UInt64) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.groupingSeparator = ","
    return f.string(from: NSNumber(value: value)) ?? "\(value)"
}

private func compactCount(_ value: UInt64, threshold: UInt64 = 10_000) -> String {
    if value < threshold { return groupedNumber(value) }
    if value >= 1_000_000_000 { return String(format: "%.1fB", Double(value) / 1_000_000_000.0) }
    if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000.0) }
    return String(format: "%.1fK", Double(value) / 1_000.0)
}

private func durationHint(frames: UInt64) -> String {
    guard frames >= 48_000 else { return "" }
    let secs = Int(frames / 48_000)
    if secs < 60 { return "（约 \(secs) 秒）" }
    let mins = secs / 60
    if mins < 60 { return "（约 \(mins) 分钟）" }
    let hours = mins / 60
    let remMins = mins % 60
    return remMins == 0 ? "（约 \(hours) 小时）" : "（约 \(hours) 小时 \(remMins) 分）"
}

private func shortVersionDisplay(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "DellAudio" }
    let parts = trimmed.components(separatedBy: " · ")
    guard parts.count >= 2 else { return trimmed }
    let ver = parts[0].hasPrefix("v") ? parts[0] : "v\(parts[0])"
    let build = parts[1]
    if let dot = build.lastIndex(of: ".") {
        let suffix = String(build[build.index(after: dot)...])
        if !suffix.isEmpty {
            return "\(ver) (\(suffix.prefix(7)))"
        }
    }
    return build.count <= 12 ? "\(ver) · \(build)" : "\(ver) (\(build.prefix(8)))"
}

private func amberTextColor() -> NSColor {
    NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0.72, green: 0.40, blue: 0.0, alpha: 1)
    }
}

// MARK: - AudioPanel

final class AudioPanel: NSViewController {
    var dispatch: ((UserAction) -> Void)?
    var confirm: ((String, String, String, UserAction) -> Void)?
    var updates: (() -> Void)?
    var soundSettings: (() -> Void)?
    var uninstall: (() -> Void)?
    var diagnostics: (() -> Void)?
    var openApplications: (() -> Void)?
    var onSizeChange: ((NSSize) -> Void)?
    var versionText = ""
    var showTranslocationBanner = false {
        didSet { if isViewLoaded { updateLayout() } }
    }
    var updateHighlight = false {
        didSet { if isViewLoaded { renderUpdateButton() } }
    }

    let updateButton: NSButton = HoverButton()
    var model = MenuState() { didSet { if isViewLoaded { render() } } }

    private let panelWidth: CGFloat = 356
    private let pad: CGFloat = 16
    private let bannerHeight: CGFloat = 54

    private let mainContainer = PanelCanvas()
    private let detailsContainer = PanelCanvas()
    private var showingDetails = false

    // Optional translocation warning banner
    private let banner = BannerView()
    private var bannerDismissed = false

    // Header
    private let badge = StatusEmblem()
    private let titleLabel = NSTextField(labelWithString: "DellAudio")
    private let targetLabel = NSTextField(labelWithString: Build.targetName)
    private let statusPill = StatusPill()
    private let hint = NSTextField(wrappingLabelWithString: "")

    // Volume card
    private let volumeCard = PanelCard()
    private let caption = NSTextField(labelWithString: "")
    private let percent = NSTextField(labelWithString: "")
    private let mute = HoverButton()
    private let volume = VolumeSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let recoveryButton = NSButton()

    // Settings card
    private let settingsCard = PanelCard()
    private let startup = NSSwitch()
    private let automatic = NSSwitch()
    private let notification = NSTextField(labelWithString: "系统提示音")
    private let alertInfoButton = HoverButton()
    private let alertPicker = SoftPopUpButton()
    private let alertRoute = NSTextField(labelWithString: "")
    private let managedDirectDivider = CardDivider()
    private let managedDirectRow = PanelCanvas()
    private let managedDirectTitle = NSTextField(labelWithString: "受管直通")
    private let managedDirectSubtitle = NSTextField(labelWithString: "")
    private let managedDirectSwitch = NSSwitch()
    private let takeoverNoticeBox = InlineNoteBox()
    private let alertHelpBox = InlineNoteBox()
    private var showingAlertTakeoverNotice = false
    private var showingAlertHelp = false
    private var alertMenuMap: [Int: String] = [:] // menu item tag -> uid
    private let soundSettingsTag = -999

    // Main Footer
    private let footerDivider = CardDivider()
    private let moreButton = HoverButton()
    private let quit = HoverButton()

    // Inline Details subview
    private let detailsStagePill = StatusPill()
    private let detailsCopyButton = TintedPillButton()
    private let detailsFormatValue = NSTextField(labelWithString: "")
    private let detailsChannelValue = NSTextField(labelWithString: "")
    private let detailsAlertValue = NSTextField(labelWithString: "")
    private let detailsMetricTiles: [MetricTile] = (0..<6).map { _ in MetricTile() }
    private let detailsMetrics: [NSTextField] = (0..<6).map { _ in NSTextField(labelWithString: "0") }
    private let detailsIssueCard = PanelCard()
    private let detailsIssueLabel = NSTextField(wrappingLabelWithString: "")
    private let detailsFooterDivider = CardDivider()
    private let detailsVersion = NSTextField(labelWithString: "")
    private let removeButton = HoverButton()
    private var copyResetWork: DispatchWorkItem?

    override func loadView() {
        let canvas = PanelCanvas(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 372))
        view = canvas

        mainContainer.frame = canvas.bounds
        detailsContainer.frame = canvas.bounds
        detailsContainer.isHidden = true
        canvas.addSubview(mainContainer)
        canvas.addSubview(detailsContainer)

        buildBanner()
        buildMainView()
        buildDetailsView()
        render()
    }

    func setUpdateTitle(_ title: String) {
        updateButton.title = title
        if isViewLoaded { updateLayout() }
    }

    func showMain() {
        showingDetails = false
        mainContainer.isHidden = false
        detailsContainer.isHidden = true
        updateLayout()
    }

    func showDetails() {
        showingDetails = true
        renderDetails()
        mainContainer.isHidden = true
        detailsContainer.isHidden = false
        updateLayout()
    }

    private func buildBanner() {
        banner.frame = NSRect(x: pad, y: 12, width: panelWidth - pad * 2, height: 44)
        let text = NSTextField(wrappingLabelWithString: "当前位于临时隔离目录，请拖入个人应用程序目录打开。")
        text.font = .systemFont(ofSize: 11, weight: .medium)
        text.textColor = .labelColor
        text.frame = NSRect(x: 10, y: 6, width: 204, height: 32)
        banner.addSubview(text)

        let openBtn = NSButton(title: "应用程序", target: self, action: #selector(openAppsFolder))
        openBtn.bezelStyle = .rounded
        openBtn.controlSize = .small
        openBtn.font = .systemFont(ofSize: 11, weight: .medium)
        openBtn.frame = NSRect(x: 218, y: 11, width: 72, height: 22)
        banner.addSubview(openBtn)

        let dismissBtn = HoverButton()
        dismissBtn.title = ""
        dismissBtn.isBordered = false
        dismissBtn.image = tintedSymbol("xmark", size: 10, weight: .semibold, color: .secondaryLabelColor)
        dismissBtn.target = self
        dismissBtn.action = #selector(dismissBanner)
        dismissBtn.frame = NSRect(x: 294, y: 11, width: 22, height: 22)
        banner.addSubview(dismissBtn)

        banner.isHidden = true
        mainContainer.addSubview(banner)
    }

    private func showsRecoveryButton(_ m: MenuState) -> Bool {
        !m.unavailable && m.canResume && (m.stage == .error || m.stage == .held)
    }

    private func showsHeaderHint(_ m: MenuState) -> Bool {
        if m.unavailable { return !m.detail.isEmpty }
        return m.stage != .live && !m.detail.isEmpty
    }

    private func updateLayout() {
        let contentW = panelWidth - pad * 2
        let showBanner = showTranslocationBanner && !bannerDismissed
        banner.isHidden = !showBanner
        let topOffset: CGFloat = showBanner ? bannerHeight : 0

        // Header
        badge.frame = NSRect(x: pad, y: topOffset + 14, width: 38, height: 38)
        let pillSize = statusPill.intrinsicContentSize
        statusPill.frame = NSRect(
            x: panelWidth - pad - pillSize.width,
            y: topOffset + 14 + floor((38 - pillSize.height) / 2),
            width: pillSize.width,
            height: pillSize.height
        )
        let headerTextW = max(110, statusPill.frame.minX - (pad + 48) - 8)
        titleLabel.frame = NSRect(x: pad + 48, y: topOffset + 14, width: headerTextW, height: 19)
        targetLabel.frame = NSRect(x: pad + 48, y: topOffset + 34, width: headerTextW, height: 16)

        // Optional compact status hint (only when non-live or unavailable)
        let hasHint = showsHeaderHint(model)
        hint.isHidden = !hasHint
        let volY: CGFloat
        if hasHint {
            let hintW = contentW - 4
            let measured = hint.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: hintW, height: 36)).height ?? 16
            let hintH = min(34, max(16, ceil(measured)))
            hint.frame = NSRect(x: pad + 2, y: topOffset + 59, width: hintW, height: hintH)
            volY = hint.frame.maxY + 10
        } else {
            volY = topOffset + 64
        }

        // Volume card (compact by default; expands only when error/held needs recovery)
        let hasRecovery = showsRecoveryButton(model)
        recoveryButton.isHidden = !hasRecovery
        let volH: CGFloat = hasRecovery ? 106 : 68
        volumeCard.frame = NSRect(x: pad, y: volY, width: contentW, height: volH)
        recoveryButton.frame = NSRect(x: 14, y: 68, width: contentW - 28, height: 28)

        // Settings card (clean indented sub-row for managed direct, no card-inside-card)
        let settingsY = volumeCard.frame.maxY + 10
        let showManaged = model.isDellDirectMode
        managedDirectDivider.isHidden = !showManaged
        managedDirectRow.isHidden = !showManaged
        alertRoute.isHidden = showManaged

        var sy: CGFloat
        if showManaged {
            managedDirectDivider.frame = NSRect(x: 38, y: 121, width: contentW - 52, height: 1)
            managedDirectRow.frame = NSRect(x: 0, y: 122, width: contentW, height: 48)
            sy = 172
        } else {
            alertRoute.frame = NSRect(x: 38, y: 118, width: contentW - 52, height: 16)
            sy = 144
        }

        let showTakeover = showingAlertTakeoverNotice && model.alerts == .virtual && !model.bypass && !showingAlertHelp
        takeoverNoticeBox.isHidden = !showTakeover
        if showTakeover {
            takeoverNoticeBox.frame = NSRect(x: 12, y: sy, width: contentW - 24, height: 76)
            sy += 86
        }
        alertHelpBox.isHidden = !showingAlertHelp
        if showingAlertHelp {
            alertHelpBox.frame = NSRect(x: 12, y: sy, width: contentW - 24, height: 150)
            sy += 160
        }
        settingsCard.frame = NSRect(x: pad, y: settingsY, width: contentW, height: sy)

        // Main Footer (3 clean actions; Uninstall lives in Connection Details)
        let divY = settingsCard.frame.maxY + 10
        footerDivider.frame = NSRect(x: pad, y: divY, width: contentW, height: 1)
        let btnY = divY + 8
        let moreW = max(64, ceil(moreButton.intrinsicContentSize.width) + 14)
        let updateW = max(68, ceil(updateButton.intrinsicContentSize.width) + 14)
        let quitW = max(76, ceil(quit.intrinsicContentSize.width) + 14)
        moreButton.frame = NSRect(x: pad - 6, y: btnY, width: moreW, height: 26)
        updateButton.frame = NSRect(x: moreButton.frame.maxX + 4, y: btnY, width: updateW, height: 26)
        quit.frame = NSRect(x: panelWidth - pad + 6 - quitW, y: btnY, width: quitW, height: 26)

        let mainH = btnY + 36

        // Details footer layout
        let detailsDivY: CGFloat = detailsIssueCard.isHidden ? 338 : 420
        detailsFooterDivider.frame = NSRect(x: pad, y: detailsDivY, width: contentW, height: 1)
        let detailsBtnY = detailsDivY + 8
        let removeW = max(56, ceil(removeButton.intrinsicContentSize.width) + 14)
        removeButton.frame = NSRect(x: panelWidth - pad + 6 - removeW, y: detailsBtnY, width: removeW, height: 26)
        detailsVersion.frame = NSRect(x: pad, y: detailsBtnY + 5, width: max(120, removeButton.frame.minX - pad - 8), height: 16)
        let detailsH = detailsBtnY + 36

        let totalH = showingDetails ? detailsH : mainH
        let targetSize = NSSize(width: panelWidth, height: totalH)
        view.frame = NSRect(origin: .zero, size: targetSize)
        mainContainer.frame = NSRect(origin: .zero, size: targetSize)
        detailsContainer.frame = NSRect(origin: .zero, size: targetSize)
        if preferredContentSize != targetSize {
            preferredContentSize = targetSize
            onSizeChange?(targetSize)
        }
    }

    private func buildMainView() {
        let contentW = panelWidth - pad * 2

        func styleLabel(_ t: NSTextField, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                        _ color: NSColor = .labelColor) {
            t.font = .systemFont(ofSize: size, weight: weight)
            t.textColor = color
        }

        // --- Header ---
        styleLabel(titleLabel, 15, .semibold)
        styleLabel(targetLabel, 12, .regular, .secondaryLabelColor)
        targetLabel.lineBreakMode = .byTruncatingTail
        styleLabel(hint, 11.5, .regular, .secondaryLabelColor)
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byTruncatingTail
        for v in [badge, titleLabel, targetLabel, statusPill, hint] { mainContainer.addSubview(v) }

        // --- Card 1: Volume ---
        mainContainer.addSubview(volumeCard)

        styleLabel(caption, 12, .medium)
        caption.frame = NSRect(x: 14, y: 10, width: 210, height: 17)
        volumeCard.addSubview(caption)

        percent.alignment = .right
        percent.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        percent.textColor = .labelColor
        percent.frame = NSRect(x: contentW - 94, y: 10, width: 80, height: 17)
        volumeCard.addSubview(percent)

        mute.title = ""
        mute.isBordered = false
        mute.imagePosition = .imageOnly
        mute.cornerRadius = 7
        mute.target = self
        mute.action = #selector(toggle)
        mute.frame = NSRect(x: 8, y: 32, width: 28, height: 28)
        volumeCard.addSubview(mute)

        volume.target = self
        volume.action = #selector(change(_:))
        volume.isContinuous = true
        volume.altIncrementValue = 0.01
        volume.setAccessibilityLabel("DellAudio 音量")
        volume.frame = NSRect(x: 40, y: 34, width: contentW - 54, height: 24)
        volumeCard.addSubview(volume)

        recoveryButton.bezelStyle = .rounded
        recoveryButton.font = .systemFont(ofSize: 12.5, weight: .medium)
        recoveryButton.bezelColor = .controlAccentColor
        recoveryButton.target = self
        recoveryButton.action = #selector(recoverAction)
        recoveryButton.isHidden = true
        volumeCard.addSubview(recoveryButton)

        // --- Card 2: Settings & Alerts ---
        mainContainer.addSubview(settingsCard)

        func rowIcon(_ name: String, _ y: CGFloat) {
            let iv = NSImageView(frame: NSRect(x: 14, y: y, width: 16, height: 16))
            iv.image = tintedSymbol(name, size: 13, weight: .medium, color: .secondaryLabelColor)
            settingsCard.addSubview(iv)
        }

        // Row 1: Login item (40pt height)
        rowIcon("power.circle", 12)
        let login = NSTextField(labelWithString: "登录时启动")
        styleLabel(login, 13, .medium)
        login.frame = NSRect(x: 38, y: 11, width: 200, height: 18)
        settingsCard.addSubview(login)
        startup.controlSize = .small
        startup.target = self
        startup.action = #selector(autoStart)
        startup.setAccessibilityLabel("登录时启动 DellAudio")
        startup.frame = NSRect(x: contentW - 52, y: 9, width: 38, height: 22)
        settingsCard.addSubview(startup)

        settingsCard.addSubview(CardDivider(frame: NSRect(x: 38, y: 40, width: contentW - 52, height: 1)))

        // Row 2: Auto takeover (40pt height)
        rowIcon("display", 52)
        let takeover = NSTextField(labelWithString: "自动接管戴尔显示器")
        styleLabel(takeover, 13, .medium)
        takeover.frame = NSRect(x: 38, y: 51, width: 210, height: 18)
        settingsCard.addSubview(takeover)
        automatic.controlSize = .small
        automatic.target = self
        automatic.action = #selector(autoRoute)
        automatic.toolTip = "选中绑定的戴尔时切到 DellAudio。切换前可能短暂直出。"
        automatic.setAccessibilityLabel(takeover.stringValue)
        automatic.frame = NSRect(x: contentW - 52, y: 49, width: 38, height: 22)
        settingsCard.addSubview(automatic)

        settingsCard.addSubview(CardDivider(frame: NSRect(x: 38, y: 80, width: contentW - 52, height: 1)))

        // Row 3: System alerts picker + info toggle
        rowIcon("bell", 93)
        styleLabel(notification, 13, .medium)
        notification.frame = NSRect(x: 38, y: 92, width: 68, height: 18)
        settingsCard.addSubview(notification)

        alertInfoButton.title = ""
        alertInfoButton.isBordered = false
        alertInfoButton.imagePosition = .imageOnly
        alertInfoButton.cornerRadius = 6
        alertInfoButton.target = self
        alertInfoButton.action = #selector(toggleAlertHelp)
        alertInfoButton.toolTip = "查看「DellAudio 接管」与「直通 / 其他设备」的区别"
        alertInfoButton.setAccessibilityLabel("系统提示音模式说明")
        alertInfoButton.frame = NSRect(x: 105, y: 90, width: 22, height: 22)
        settingsCard.addSubview(alertInfoButton)

        alertPicker.isBordered = false
        alertPicker.controlSize = .small
        alertPicker.font = .systemFont(ofSize: 12, weight: .medium)
        alertPicker.target = self
        alertPicker.action = #selector(alertDeviceChanged(_:))
        alertPicker.setAccessibilityLabel("系统提示音输出设备")
        alertPicker.frame = NSRect(x: contentW - 14 - 168, y: 89, width: 168, height: 24)
        settingsCard.addSubview(alertPicker)

        styleLabel(alertRoute, 11.5, .regular, .secondaryLabelColor)
        alertRoute.lineBreakMode = .byTruncatingTail
        alertRoute.frame = NSRect(x: 38, y: 118, width: contentW - 52, height: 16)
        settingsCard.addSubview(alertRoute)

        // Managed direct indented sub-row (strictly aligned with rows above, no nested box)
        managedDirectDivider.isHidden = true
        settingsCard.addSubview(managedDirectDivider)

        managedDirectTitle.font = .systemFont(ofSize: 12.5, weight: .medium)
        managedDirectTitle.textColor = .labelColor
        managedDirectTitle.frame = NSRect(x: 38, y: 7, width: contentW - 96, height: 16)
        managedDirectRow.addSubview(managedDirectTitle)

        managedDirectSubtitle.font = .systemFont(ofSize: 11.5)
        managedDirectSubtitle.textColor = .secondaryLabelColor
        managedDirectSubtitle.lineBreakMode = .byTruncatingTail
        managedDirectSubtitle.frame = NSRect(x: 38, y: 25, width: contentW - 96, height: 16)
        managedDirectRow.addSubview(managedDirectSubtitle)

        managedDirectSwitch.controlSize = .small
        managedDirectSwitch.target = self
        managedDirectSwitch.action = #selector(managedDirectChanged)
        managedDirectSwitch.setAccessibilityLabel("受管直通")
        managedDirectSwitch.frame = NSRect(x: contentW - 52, y: 13, width: 38, height: 22)
        managedDirectRow.addSubview(managedDirectSwitch)
        managedDirectRow.isHidden = true
        settingsCard.addSubview(managedDirectRow)

        // Inline takeover notice box (auto-shown when switching alerts to DellAudio)
        takeoverNoticeBox.tint = .controlAccentColor
        let noticeW = contentW - 24
        let noticeTitle = NSTextField(labelWithString: "已由 DellAudio 接管系统提示音")
        noticeTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        noticeTitle.textColor = .controlAccentColor
        noticeTitle.frame = NSRect(x: 10, y: 8, width: noticeW - 40, height: 16)
        takeoverNoticeBox.addSubview(noticeTitle)

        let closeNotice = HoverButton()
        closeNotice.title = ""
        closeNotice.isBordered = false
        closeNotice.image = tintedSymbol("xmark", size: 9.5, weight: .semibold, color: .secondaryLabelColor)
        closeNotice.target = self
        closeNotice.action = #selector(dismissTakeoverNotice)
        closeNotice.frame = NSRect(x: noticeW - 26, y: 6, width: 20, height: 20)
        takeoverNoticeBox.addSubview(closeNotice)

        let noticeBody = NSTextField(wrappingLabelWithString: "提示音现跟随音量与静音控制；静默 3 秒休眠后，极短提示音在唤醒瞬间可能播放不全，如需完整播放可改选其他设备。")
        noticeBody.font = .systemFont(ofSize: 11)
        noticeBody.textColor = .secondaryLabelColor
        noticeBody.frame = NSRect(x: 10, y: 26, width: noticeW - 20, height: 44)
        takeoverNoticeBox.addSubview(noticeBody)
        takeoverNoticeBox.isHidden = true
        settingsCard.addSubview(takeoverNoticeBox)

        // Expandable mode comparison box (toggled by ⓘ button)
        alertHelpBox.subtle = true
        let helpW = contentW - 24
        let helpHeading = NSTextField(labelWithString: "接管与直通的区别")
        helpHeading.font = .systemFont(ofSize: 11.5, weight: .semibold)
        helpHeading.textColor = .labelColor
        helpHeading.frame = NSRect(x: 10, y: 8, width: helpW - 20, height: 16)
        alertHelpBox.addSubview(helpHeading)

        let items: [(String, String, NSColor)] = [
            ("DellAudio 接管", "跟随软件音量与静音、避免爆音；但静默 3 秒休眠后，极短提示音唤醒瞬间可能播放不全。", .controlAccentColor),
            ("戴尔显示器直通", "不经休眠、播放完整，绕过软件音量可能很响；开启受管直通时跟随媒体静音。", .systemOrange),
            ("其他设备（推荐）", "如内置扬声器或耳机，独立直通发声，播放完整且不受显示器音量限制。", .systemGreen),
        ]
        var hy: CGFloat = 28
        for (head, desc, dotColor) in items {
            let dot = NSView(frame: NSRect(x: 11, y: hy + 4.5, width: 5.5, height: 5.5))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 2.75
            dot.layer?.backgroundColor = dotColor.cgColor
            alertHelpBox.addSubview(dot)

            let attr = NSMutableAttributedString(
                string: head + "：",
                attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor]
            )
            attr.append(NSAttributedString(
                string: desc,
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
            ))
            let field = NSTextField(wrappingLabelWithString: "")
            field.attributedStringValue = attr
            field.frame = NSRect(x: 22, y: hy, width: helpW - 32, height: 36)
            alertHelpBox.addSubview(field)
            hy += 38
        }
        alertHelpBox.isHidden = true
        settingsCard.addSubview(alertHelpBox)

        // --- Footer Bar ---
        mainContainer.addSubview(footerDivider)

        func footerAction(_ b: NSButton, _ title: String, _ selector: Selector) {
            b.isBordered = false
            b.title = title
            b.target = self
            b.action = selector
            b.font = .systemFont(ofSize: 12, weight: .medium)
            b.contentTintColor = .secondaryLabelColor
            if let hb = b as? HoverButton { hb.cornerRadius = 6 }
            mainContainer.addSubview(b)
        }
        footerAction(moreButton, "连接详情", #selector(info))
        footerAction(updateButton, "检查更新", #selector(updateSettings))
        footerAction(quit, "退出", #selector(quitApp))
    }

    private func buildDetailsView() {
        let contentW = panelWidth - pad * 2

        let back = HoverButton()
        back.isBordered = false
        back.title = "返回"
        back.image = tintedSymbol("chevron.left", size: 12, weight: .semibold)
        back.imagePosition = .imageLeading
        back.imageHugsTitle = true
        back.font = .systemFont(ofSize: 12.5, weight: .medium)
        back.contentTintColor = .controlAccentColor
        back.target = self
        back.action = #selector(backToMain)
        back.frame = NSRect(x: pad - 6, y: 12, width: 62, height: 26)
        detailsContainer.addSubview(back)

        let title = NSTextField(labelWithString: "连接详情")
        title.font = .systemFont(ofSize: 13.5, weight: .semibold)
        title.alignment = .center
        title.frame = NSRect(x: 86, y: 15, width: panelWidth - 172, height: 20)
        detailsContainer.addSubview(title)

        detailsCopyButton.isBordered = false
        detailsCopyButton.title = "复制诊断"
        detailsCopyButton.image = tintedSymbol("doc.on.doc", size: 10.5, weight: .medium)
        detailsCopyButton.imagePosition = .imageLeading
        detailsCopyButton.imageHugsTitle = true
        detailsCopyButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        detailsCopyButton.pillColor = .controlAccentColor
        detailsCopyButton.target = self
        detailsCopyButton.action = #selector(copyDiagnostics)
        detailsCopyButton.frame = NSRect(x: panelWidth - pad - 82, y: 13, width: 82, height: 24)
        detailsContainer.addSubview(detailsCopyButton)

        // Structured Key-Value Overview card
        let infoCard = PanelCard(frame: NSRect(x: pad, y: 48, width: contentW, height: 124))
        let devLabel = NSTextField(labelWithString: Build.targetName)
        devLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        devLabel.frame = NSRect(x: 14, y: 12, width: 200, height: 20)
        infoCard.addSubview(devLabel)

        detailsStagePill.frame = NSRect(x: contentW - 100, y: 11, width: 86, height: 22)
        infoCard.addSubview(detailsStagePill)

        infoCard.addSubview(CardDivider(frame: NSRect(x: 14, y: 42, width: contentW - 28, height: 1)))

        let kvRows: [(String, NSTextField, CGFloat)] = [
            ("音频格式", detailsFormatValue, 52),
            ("转发通道", detailsChannelValue, 74),
            ("提示音路由", detailsAlertValue, 96),
        ]
        for (k, valField, y) in kvRows {
            let keyLabel = NSTextField(labelWithString: k)
            keyLabel.font = .systemFont(ofSize: 12, weight: .regular)
            keyLabel.textColor = .secondaryLabelColor
            keyLabel.frame = NSRect(x: 14, y: y, width: 68, height: 16)
            infoCard.addSubview(keyLabel)

            valField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            valField.textColor = .labelColor
            valField.alignment = .right
            valField.lineBreakMode = .byTruncatingTail
            valField.frame = NSRect(x: 86, y: y, width: contentW - 100, height: 16)
            infoCard.addSubview(valField)
        }
        detailsContainer.addSubview(infoCard)

        // Metrics card (2 x 3 tiles)
        let metricCard = PanelCard(frame: NSRect(x: pad, y: 182, width: contentW, height: 146))
        let metricTitle = NSTextField(labelWithString: "音频计数")
        metricTitle.font = .systemFont(ofSize: 12, weight: .medium)
        metricTitle.textColor = .labelColor
        metricTitle.frame = NSRect(x: 14, y: 11, width: 120, height: 16)
        metricCard.addSubview(metricTitle)

        let sampleNote = NSTextField(labelWithString: "每 10 秒采样")
        sampleNote.font = .systemFont(ofSize: 11, weight: .regular)
        sampleNote.textColor = .tertiaryLabelColor
        sampleNote.alignment = .right
        sampleNote.frame = NSRect(x: contentW - 114, y: 11, width: 100, height: 16)
        metricCard.addSubview(sampleNote)

        let titles = ["已渲染帧", "欠载次数", "时钟重置", "丢弃帧数", "异常次数", "削波次数"]
        let gap: CGFloat = 6
        let cellW = floor((contentW - 28 - gap * 2) / 3)
        let cellH: CGFloat = 48
        for i in 0..<6 {
            let col = CGFloat(i % 3)
            let row = CGFloat(i / 3)
            let x = 14 + col * (cellW + gap)
            let y = 35 + row * (cellH + gap)
            let tile = detailsMetricTiles[i]
            tile.frame = NSRect(x: x, y: y, width: cellW, height: cellH)

            let val = detailsMetrics[i]
            val.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            val.textColor = .labelColor
            val.lineBreakMode = .byTruncatingTail
            val.frame = NSRect(x: 8, y: 6, width: cellW - 16, height: 20)
            tile.addSubview(val)

            let cap = NSTextField(labelWithString: titles[i])
            cap.font = .systemFont(ofSize: 11)
            cap.textColor = .secondaryLabelColor
            cap.frame = NSRect(x: 8, y: 27, width: cellW - 16, height: 14)
            tile.addSubview(cap)

            metricCard.addSubview(tile)
        }
        detailsContainer.addSubview(metricCard)

        // Last issue card (shown only when non-empty)
        detailsIssueCard.frame = NSRect(x: pad, y: 338, width: contentW, height: 72)
        let issueTitle = NSTextField(labelWithString: "最近一次提示")
        issueTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        issueTitle.textColor = .systemOrange
        issueTitle.frame = NSRect(x: 14, y: 9, width: contentW - 28, height: 16)
        detailsIssueCard.addSubview(issueTitle)
        detailsIssueLabel.font = .systemFont(ofSize: 11.5)
        detailsIssueLabel.textColor = .labelColor
        detailsIssueLabel.maximumNumberOfLines = 2
        detailsIssueLabel.frame = NSRect(x: 14, y: 28, width: contentW - 28, height: 34)
        detailsIssueCard.addSubview(detailsIssueLabel)
        detailsIssueCard.isHidden = true
        detailsContainer.addSubview(detailsIssueCard)

        // Details Footer: Short version on left + Uninstall on right
        detailsContainer.addSubview(detailsFooterDivider)

        detailsVersion.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        detailsVersion.textColor = .tertiaryLabelColor
        detailsVersion.lineBreakMode = .byTruncatingTail
        detailsContainer.addSubview(detailsVersion)

        removeButton.isBordered = false
        removeButton.title = "卸载…"
        removeButton.font = .systemFont(ofSize: 12, weight: .medium)
        removeButton.contentTintColor = .secondaryLabelColor
        removeButton.hoverTintColor = .systemRed
        removeButton.cornerRadius = 6
        removeButton.target = self
        removeButton.action = #selector(removeApp)
        removeButton.setAccessibilityLabel("卸载 DellAudio")
        detailsContainer.addSubview(removeButton)
    }

    private func stageColor(_ stage: Stage) -> NSColor {
        switch stage {
        case .live:
            return NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? .systemGreen
                    : NSColor(srgbRed: 0.04, green: 0.50, blue: 0.32, alpha: 1)
            }
        case .muted, .zero: return .systemTeal
        case .waiting, .inactive, .held: return .systemOrange
        case .error: return .systemRed
        case .other, .off: return .secondaryLabelColor
        default: return .controlAccentColor
        }
    }

    private func renderUpdateButton() {
        updateButton.contentTintColor = updateHighlight ? .controlAccentColor : .secondaryLabelColor
        updateLayout()
    }

    private func rebuildAlertMenu(_ m: MenuState) {
        alertPicker.removeAllItems()
        alertMenuMap.removeAll()
        let menu = NSMenu()

        func menuTitle(for dev: AlertDevice) -> String {
            switch dev.kind {
            case .virtual: return "DellAudio（接管）"
            case .display: return "\(dev.name)（直通）"
            default: return dev.name
            }
        }

        let dellGroup = m.alertDevices.filter { $0.kind == .virtual || $0.kind == .display }
        let otherGroup = m.alertDevices.filter { $0.kind != .virtual && $0.kind != .display }

        var nextTag = 1
        var selectedTag: Int?

        func appendDevice(_ dev: AlertDevice) {
            let item = NSMenuItem(title: menuTitle(for: dev), action: nil, keyEquivalent: "")
            item.tag = nextTag
            alertMenuMap[nextTag] = dev.uid
            menu.addItem(item)
            let matchDirect = m.isDellDirectMode && dev.kind == .display
            let matchExact = !m.isDellDirectMode && (dev.uid == m.alertUID || (m.alertUID.isEmpty && dev.kind == m.alerts))
            if matchDirect || matchExact {
                selectedTag = nextTag
            }
            nextTag += 1
        }

        for dev in dellGroup { appendDevice(dev) }
        if !dellGroup.isEmpty && !otherGroup.isEmpty { menu.addItem(.separator()) }
        for dev in otherGroup { appendDevice(dev) }

        if m.alertDevices.isEmpty {
            let fallbackTitle: String
            switch m.alerts {
            case .virtual: fallbackTitle = "DellAudio（接管）"
            case .display: fallbackTitle = (m.alertName.isEmpty ? Build.targetName : m.alertName) + "（直通）"
            case .foreign: fallbackTitle = m.alertName.isEmpty ? "其他设备" : m.alertName
            case .unknown: fallbackTitle = "未识别设备"
            }
            let placeholder = NSMenuItem(title: fallbackTitle, action: nil, keyEquivalent: "")
            placeholder.tag = 0
            menu.addItem(placeholder)
            selectedTag = 0
        }

        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let settingsItem = NSMenuItem(title: "系统声音设置…", action: nil, keyEquivalent: "")
        settingsItem.tag = soundSettingsTag
        menu.addItem(settingsItem)

        alertPicker.menu = menu
        if let tag = selectedTag, alertPicker.selectItem(withTag: tag) {
            // selected
        } else if menu.numberOfItems > 0 {
            alertPicker.selectItem(at: 0)
        }
        alertPicker.isEnabled = !m.unavailable && ![.working, .inactive].contains(m.stage)
    }

    private func render() {
        let m = model
        let color = stageColor(m.stage)
        badge.color = color

        statusPill.color = color
        statusPill.text = m.stage.rawValue

        let targetName = Build.targetName.isEmpty ? "Dell Display" : Build.targetName
        targetLabel.stringValue = (m.stage == .live && !m.unavailable) ? "\(targetName) · 48 kHz" : targetName
        hint.stringValue = m.detail
        hint.toolTip = m.detail

        if m.active {
            caption.stringValue = m.level.muted ? "音量 · 已静音" : "音量"
        } else if m.first {
            caption.stringValue = m.level.muted ? "首次音量 · 静音" : "首次音量"
        } else {
            caption.stringValue = "上次音量" + (m.level.muted ? " · 静音" : "")
        }

        if !volume.tracking || !m.active {
            volume.floatValue = m.level.scalar
            percent.stringValue = m.first ? (m.level.muted ? "静音" : m.percentage) : m.percentage
        }
        volume.modernCell?.fillColor = .controlAccentColor
        volume.modernCell?.mutedAppearance = m.level.muted || m.level.scalar == 0
        volume.needsDisplay = true

        let muteLabel = m.level.muted ? "解除静音" : "静音"
        let speakerSymbol: String
        if m.level.muted {
            speakerSymbol = "speaker.slash.fill"
        } else if m.level.scalar == 0 {
            speakerSymbol = "speaker.fill"
        } else if m.level.scalar < 0.34 {
            speakerSymbol = "speaker.wave.1.fill"
        } else if m.level.scalar < 0.67 {
            speakerSymbol = "speaker.wave.2.fill"
        } else {
            speakerSymbol = "speaker.wave.3.fill"
        }
        let iconColor: NSColor = m.level.muted ? .controlAccentColor : .secondaryLabelColor
        mute.image = tintedSymbol(speakerSymbol, size: 13.5, weight: .medium, color: iconColor)
        mute.setAccessibilityLabel(muteLabel)
        mute.toolTip = muteLabel
        mute.isEnabled = m.active
        volume.isEnabled = m.active

        recoveryButton.title = m.stage == .error ? "重试连接" : "恢复连接"
        recoveryButton.isEnabled = showsRecoveryButton(m)

        alertInfoButton.image = tintedSymbol(
            showingAlertHelp ? "info.circle.fill" : "info.circle",
            size: 12.5,
            weight: .medium,
            color: showingAlertHelp ? .controlAccentColor : .secondaryLabelColor
        )
        rebuildAlertMenu(m)

        alertRoute.stringValue = m.alertDescription
        alertRoute.toolTip = m.alertDescription
        if m.isDellDirectMode {
            showingAlertTakeoverNotice = false
            managedDirectTitle.stringValue = "受管直通"
            if m.managedDirectOn {
                if !m.active {
                    managedDirectSubtitle.stringValue = "转发恢复后生效，掉线自动收回"
                } else if m.level.quiet {
                    managedDirectSubtitle.stringValue = "已随媒体静音，恢复音量后直通"
                } else {
                    managedDirectSubtitle.stringValue = "跟随媒体静音，掉线自动收回"
                }
                managedDirectSubtitle.textColor = .secondaryLabelColor
            } else {
                managedDirectSubtitle.stringValue = "系统直通 · 不跟随媒体静音"
                managedDirectSubtitle.textColor = amberTextColor()
            }
            managedDirectSubtitle.toolTip = m.alertDescription
            managedDirectSwitch.state = m.managedDirectOn ? .on : .off
            managedDirectSwitch.isEnabled = m.canToggleManagedDirect
            managedDirectSwitch.toolTip = m.managedDirectOn
                ? "关闭后将转为系统直通，提示音不再跟随媒体静音"
                : "开启后由 DellAudio 托管直通，媒体静音或 0% 时提示音跟随静音"
        } else if m.alerts == .virtual {
            alertRoute.textColor = .controlAccentColor
        } else {
            alertRoute.textColor = .secondaryLabelColor
            showingAlertTakeoverNotice = false
        }

        startup.state = m.startup ? .on : .off
        startup.isEnabled = !m.unavailable && ![.working, .inactive].contains(m.stage)
        automatic.state = m.automatic ? .on : .off
        automatic.isEnabled = startup.isEnabled

        quit.title = m.usesVirtual ? "停止并退出" : "退出 DellAudio"
        quit.isEnabled = m.stage != .working && m.stage != .inactive
        renderUpdateButton()

        if showingDetails { renderDetails() }
        updateLayout()
    }

    private func renderDetails() {
        let m = model
        let x = m.stats
        let color = stageColor(m.stage)
        detailsStagePill.color = color
        detailsStagePill.text = m.stage.rawValue
        let psz = detailsStagePill.intrinsicContentSize
        detailsStagePill.frame = NSRect(x: panelWidth - 32 - 14 - psz.width, y: 11, width: psz.width, height: psz.height)

        let blockText = m.physicalFrames > 0 ? " · \(m.physicalFrames) 帧" : ""
        detailsFormatValue.stringValue = "48 kHz · 双声道\(blockText)"

        let channelText: String
        if m.active {
            channelText = x.idle ? "空闲 · 已释放物理输出" : "运行中"
        } else {
            channelText = "已停止"
        }
        detailsChannelValue.stringValue = channelText
        detailsChannelValue.toolTip = m.detail

        detailsAlertValue.stringValue = m.alertDescription
        detailsAlertValue.toolTip = m.alertDescription

        let values = [x.frames, x.underruns, x.resets, x.discarded, x.invalid, x.clipped]
        let anomalyIndices: Set<Int> = [1, 2, 4, 5]
        for (idx, val) in values.enumerated() {
            let field = detailsMetrics[idx]
            let tile = detailsMetricTiles[idx]
            if idx == 0 {
                field.stringValue = compactCount(val, threshold: 10_000)
                let tip = "精确值：\(groupedNumber(val)) 帧\(durationHint(frames: val))"
                tile.toolTip = tip
                field.toolTip = tip
            } else {
                field.stringValue = compactCount(val, threshold: 1_000_000)
                let tip = groupedNumber(val)
                tile.toolTip = tip
                field.toolTip = tip
            }
            if val == 0 {
                field.textColor = .tertiaryLabelColor
            } else if anomalyIndices.contains(idx) {
                field.textColor = amberTextColor()
            } else {
                field.textColor = .labelColor
            }
        }

        detailsIssueCard.isHidden = m.lastIssue.isEmpty
        detailsIssueLabel.stringValue = m.lastIssue
        detailsVersion.stringValue = shortVersionDisplay(versionText)
        detailsVersion.toolTip = versionText.isEmpty ? "DellAudio" : "DellAudio \(versionText)"
    }

    private func diagnosticsReport() -> String {
        let m = model
        let x = m.stats
        let live = m.active ? (x.idle ? "空闲，已释放物理输出" : "转发已连接") : "转发已停止"
        let size = m.physicalFrames > 0 ? "，每次 \(m.physicalFrames) 帧" : ""
        let issue = m.lastIssue.isEmpty ? "" : "\n最近一次提示：\(m.lastIssue)"
        return """
        DellAudio · \(m.stage.rawValue)
        绑定设备：\(Build.targetName)（48 kHz 双声道）
        转发状态：\(live)\(size)
        详情：\(m.detail)
        提示音：\(m.alertDescription)
        采样计数：已渲染 \(x.frames) 帧，欠载 \(x.underruns)，时钟重置 \(x.resets)，丢弃 \(x.discarded)，异常 \(x.invalid)，削波 \(x.clipped)
        版本：\(versionText)\(issue)
        """
    }

    // MARK: - Actions

    @objc private func toggle() { dispatch?(.toggleMute) }
    @objc private func change(_ sender: NSSlider) {
        percent.stringValue = "\(Int((sender.doubleValue * 100).rounded()))%"
        dispatch?(.level(sender.floatValue))
    }
    @objc private func recoverAction() {
        guard showsRecoveryButton(model) else { return }
        dispatch?(.resume)
    }
    @objc private func alertDeviceChanged(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem else { return }
        if item.tag == soundSettingsTag {
            rebuildAlertMenu(model)
            soundSettings?()
            return
        }
        guard let uid = alertMenuMap[item.tag],
              let chosen = model.alertDevices.first(where: { $0.uid == uid }) else {
            rebuildAlertMenu(model)
            return
        }
        if uid == model.alertUID && !(chosen.kind == .display && !model.bypass) &&
            !(chosen.kind == .virtual && model.bypass) {
            return
        }
        if chosen.kind == .display {
            rebuildAlertMenu(model)
            confirm?(
                "让系统提示音直通戴尔显示器？",
                "直通可完整播放短提示音，但会绕过 DellAudio 软件音量控制，可能很响，请先调低音箱和系统提示音量。防打扰：媒体静音或音量为零时，提示音会跟随静音。",
                "开启戴尔直通",
                .selectAlertDevice(uid)
            )
            return
        }
        if chosen.kind == .virtual {
            showingAlertTakeoverNotice = true
            showingAlertHelp = false
            updateLayout()
        } else {
            showingAlertTakeoverNotice = false
            updateLayout()
        }
        dispatch?(.selectAlertDevice(uid))
    }
    @objc private func toggleAlertHelp() {
        showingAlertHelp.toggle()
        if showingAlertHelp { showingAlertTakeoverNotice = false }
        alertInfoButton.image = tintedSymbol(
            showingAlertHelp ? "info.circle.fill" : "info.circle",
            size: 12.5,
            weight: .medium,
            color: showingAlertHelp ? .controlAccentColor : .secondaryLabelColor
        )
        updateLayout()
    }
    @objc private func dismissTakeoverNotice() {
        showingAlertTakeoverNotice = false
        updateLayout()
    }
    @objc private func managedDirectChanged() {
        guard model.canToggleManagedDirect else {
            managedDirectSwitch.state = model.managedDirectOn ? .on : .off
            return
        }
        let enable = managedDirectSwitch.state == .on
        managedDirectSwitch.state = model.managedDirectOn ? .on : .off
        if !enable && model.level.quiet {
            confirm?(
                "关闭受管直通？",
                "当前媒体处于静音状态。关闭受管直通后，系统提示音将直接以戴尔显示器电平播放，不再跟随媒体静音。",
                "关闭受管直通",
                .managedDirect(false)
            )
            return
        }
        dispatch?(.managedDirect(enable))
    }
    @objc private func autoRoute() {
        let enabled = automatic.state == .on
        automatic.state = model.automatic ? .on : .off
        dispatch?(.automatic(enabled))
    }
    @objc private func autoStart() {
        let on = startup.state == .on
        startup.state = model.startup ? .on : .off
        if !on && (model.usesVirtual || model.active) {
            confirm?("关闭登录时启动？", "将暂停音频转发并保持虚拟输出静音。", "暂停并关闭", .startup(false))
        } else { dispatch?(.startup(on)) }
    }
    @objc private func updateSettings() { updates?() }
    @objc private func removeApp() { uninstall?() }
    @objc private func info() {
        if let diagnostics { diagnostics() }
        else { showDetails() }
    }
    @objc private func backToMain() { showMain() }
    @objc private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticsReport(), forType: .string)
        detailsCopyButton.title = "已复制"
        detailsCopyButton.image = tintedSymbol("checkmark", size: 10.5, weight: .semibold)
        detailsCopyButton.pillColor = stageColor(.live)
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.detailsCopyButton.title = "复制诊断"
            self.detailsCopyButton.image = tintedSymbol("doc.on.doc", size: 10.5, weight: .medium)
            self.detailsCopyButton.pillColor = .controlAccentColor
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
    @objc private func openAppsFolder() { openApplications?() }
    @objc private func dismissBanner() {
        bannerDismissed = true
        updateLayout()
    }
    @objc private func quitApp() {
        if model.usesVirtual {
            confirm?("停止并退出？", "将停止音频转发并保持虚拟输出静音。", "保持静音并退出", .exit)
        } else { dispatch?(.exit) }
    }
}
