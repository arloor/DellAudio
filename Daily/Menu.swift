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
        (dark ? NSColor(white: 1.0, alpha: 0.06) : NSColor(white: 1.0, alpha: 0.78)).setFill()
        path.fill()
        (dark ? NSColor(white: 1.0, alpha: 0.11) : NSColor(white: 0.0, alpha: 0.075)).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class InlineNoteBox: NSView {
    var tint: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    var subtle = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        if subtle {
            (dark ? NSColor(white: 1.0, alpha: 0.045) : NSColor(white: 0.0, alpha: 0.035)).setFill()
            path.fill()
            (dark ? NSColor(white: 1.0, alpha: 0.09) : NSColor(white: 0.0, alpha: 0.065)).setStroke()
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
        NSColor(white: dark ? 1.0 : 0.0, alpha: dark ? 0.09 : 0.065).setFill()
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
        return NSSize(width: ceil(sz.width) + 24, height: 22)
    }

    override func layout() {
        super.layout()
        let sz = label.intrinsicContentSize
        label.frame = NSRect(x: 16, y: floor((bounds.height - sz.height) / 2),
                             width: max(0, bounds.width - 24), height: sz.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        color.withAlphaComponent(dark ? 0.18 : 0.11).setFill()
        path.fill()
        color.withAlphaComponent(dark ? 0.32 : 0.22).setStroke()
        path.lineWidth = 1
        path.stroke()

        let dotRect = NSRect(x: 7.5, y: floor((bounds.height - 6) / 2), width: 6, height: 6)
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

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let dark = controlView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let r = rect.height / 2
        let track = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        (dark ? NSColor(white: 1.0, alpha: 0.14) : NSColor(white: 0.0, alpha: 0.10)).setFill()
        track.fill()

        let fraction = CGFloat((doubleValue - minValue) / max(0.0001, maxValue - minValue))
        let clamped = max(0, min(1, fraction))
        let fillW = max(rect.height, rect.width * clamped)
        if clamped > 0.001 {
            let activeRect = NSRect(x: rect.minX, y: rect.minY, width: min(rect.width, fillW), height: rect.height)
            let activePath = NSBezierPath(roundedRect: activeRect, xRadius: r, yRadius: r)
            let tint: NSColor
            if !isEnabled {
                tint = NSColor.secondaryLabelColor.withAlphaComponent(0.32)
            } else if mutedAppearance {
                tint = NSColor.secondaryLabelColor.withAlphaComponent(0.45)
            } else {
                tint = fillColor
            }
            tint.setFill()
            activePath.fill()
        }
    }

    override func knobRect(flipped: Bool) -> NSRect {
        let bar = barRect(flipped: flipped)
        let d: CGFloat = 18
        let fraction = CGFloat((doubleValue - minValue) / max(0.0001, maxValue - minValue))
        let clamped = max(0, min(1, fraction))
        let x = bar.minX + clamped * max(0, bar.width - d)
        return NSRect(x: x, y: floor(bar.midY - d / 2), width: d, height: d)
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

private final class HoverButton: NSButton {
    var cornerRadius: CGFloat = 7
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
        if hovered && isEnabled {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor(white: dark ? 1.0 : 0.0, alpha: dark ? 0.10 : 0.065).setFill()
            path.fill()
        }
        super.draw(dirtyRect)
    }
}

private final class StatusEmblem: NSView {
    var color = NSColor.systemTeal { didSet { needsDisplay = true } }
    override func draw(_ rect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
        color.withAlphaComponent(dark ? 0.20 : 0.13).setFill()
        bg.fill()
        color.withAlphaComponent(dark ? 0.34 : 0.22).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        color.setStroke()
        let display = NSBezierPath(roundedRect: NSRect(x: 9.5, y: 13.5, width: 21, height: 15.5),
                                   xRadius: 3, yRadius: 3)
        display.lineCapStyle = .round
        display.lineWidth = 1.65
        display.move(to: NSPoint(x: 20, y: 13))
        display.line(to: NSPoint(x: 20, y: 10))
        display.move(to: NSPoint(x: 15.5, y: 10))
        display.line(to: NSPoint(x: 24.5, y: 10))
        for (i, height) in [2.0, 5.5, 9.0, 4.8, 2.0].enumerated() {
            let x = 14.0 + CGFloat(i) * 3.0
            display.move(to: NSPoint(x: x, y: 21.25 - height / 2))
            display.line(to: NSPoint(x: x, y: 21.25 + height / 2))
        }
        display.stroke()
    }
}

private func tintedSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium, color: NSColor? = nil) -> NSImage? {
    var cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    if let color { cfg = cfg.applying(.init(hierarchicalColor: color)) }
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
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
    private let alertPicker = NSPopUpButton()
    private let alertRoute = NSTextField(labelWithString: "")
    private let managedDirectBox = InlineNoteBox()
    private let managedDirectTitle = NSTextField(labelWithString: "")
    private let managedDirectSubtitle = NSTextField(labelWithString: "")
    private let managedDirectSwitch = NSSwitch()
    private let takeoverNoticeBox = InlineNoteBox()
    private let alertHelpBox = InlineNoteBox()
    private var showingAlertTakeoverNotice = false
    private var showingAlertHelp = false
    private var alertMenuMap: [Int: String] = [:] // menu item tag -> uid ("__sound_settings__" for settings)
    private let soundSettingsTag = -999

    // Footer
    private let footerDivider = CardDivider()
    private let moreButton = HoverButton()
    private let removeButton = HoverButton()
    private let quit = HoverButton()

    // Inline Details subview
    private let detailsStagePill = StatusPill()
    private let detailsCopyButton = NSButton()
    private let detailsSummary = NSTextField(wrappingLabelWithString: "")
    private let detailsMetrics: [NSTextField] = (0..<6).map { _ in NSTextField(labelWithString: "0") }
    private let detailsVersion = NSTextField(labelWithString: "")
    private let detailsIssueCard = PanelCard()
    private let detailsIssueLabel = NSTextField(wrappingLabelWithString: "")
    private var copyResetWork: DispatchWorkItem?

    override func loadView() {
        let canvas = PanelCanvas(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 422))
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

    private func updateLayout() {
        let contentW = panelWidth - pad * 2
        let showBanner = showTranslocationBanner && !bannerDismissed
        banner.isHidden = !showBanner
        let topOffset: CGFloat = showBanner ? bannerHeight : 0

        // Header
        badge.frame = NSRect(x: pad, y: topOffset + 16, width: 40, height: 40)
        titleLabel.frame = NSRect(x: pad + 50, y: topOffset + 15, width: 130, height: 20)
        targetLabel.frame = NSRect(x: pad + 50, y: topOffset + 36, width: 190, height: 17)
        let pillSize = statusPill.intrinsicContentSize
        statusPill.frame = NSRect(x: panelWidth - pad - pillSize.width, y: topOffset + 17, width: pillSize.width, height: pillSize.height)
        hint.frame = NSRect(x: pad + 2, y: topOffset + 63, width: contentW - 4, height: 32)

        // Volume card (compact by default; expands only when error/held needs recovery)
        let hasRecovery = showsRecoveryButton(model)
        recoveryButton.isHidden = !hasRecovery
        let volH: CGFloat = hasRecovery ? 114 : 76
        volumeCard.frame = NSRect(x: pad, y: topOffset + 102, width: contentW, height: volH)
        recoveryButton.frame = NSRect(x: 14, y: 74, width: contentW - 28, height: 28)

        // Settings card (dynamic bottom expansion for managed direct toggle, takeover notice & mode comparison card)
        let settingsY = volumeCard.frame.maxY + 12
        var sy: CGFloat = 156
        let showManaged = model.isDellDirectMode
        managedDirectBox.isHidden = !showManaged
        if showManaged {
            managedDirectBox.frame = NSRect(x: 12, y: sy, width: contentW - 24, height: 50)
            sy += 60
        }
        let showTakeover = showingAlertTakeoverNotice && model.alerts == .virtual && !model.bypass && !showingAlertHelp
        takeoverNoticeBox.isHidden = !showTakeover
        if showTakeover {
            takeoverNoticeBox.frame = NSRect(x: 12, y: sy, width: contentW - 24, height: 78)
            sy += 88
        }
        alertHelpBox.isHidden = !showingAlertHelp
        if showingAlertHelp {
            alertHelpBox.frame = NSRect(x: 12, y: sy, width: contentW - 24, height: 152)
            sy += 162
        }
        settingsCard.frame = NSRect(x: pad, y: settingsY, width: contentW, height: sy)

        // Footer
        let divY = settingsCard.frame.maxY + 12
        footerDivider.frame = NSRect(x: pad, y: divY, width: contentW, height: 1)
        let btnY = divY + 10
        moreButton.frame = NSRect(x: pad - 4, y: btnY, width: 78, height: 28)
        updateButton.frame = NSRect(x: pad + 78, y: btnY, width: 88, height: 28)
        removeButton.frame = NSRect(x: pad + 170, y: btnY, width: 54, height: 28)
        quit.frame = NSRect(x: panelWidth - pad - 92, y: btnY, width: 96, height: 28)

        let mainH = btnY + 38
        let detailsH: CGFloat = detailsIssueCard.isHidden ? 386 : 464
        let totalH = showingDetails ? detailsH : mainH
        detailsVersion.frame = NSRect(x: pad, y: detailsH - 30, width: contentW, height: 18)

        view.frame = NSRect(x: 0, y: 0, width: panelWidth, height: totalH)
        mainContainer.frame = NSRect(x: 0, y: 0, width: panelWidth, height: totalH)
        detailsContainer.frame = NSRect(x: 0, y: 0, width: panelWidth, height: totalH)
        preferredContentSize = NSSize(width: panelWidth, height: totalH)
    }

    private func buildMainView() {
        let contentW = panelWidth - pad * 2

        func styleLabel(_ t: NSTextField, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                        _ color: NSColor = .labelColor) {
            t.font = .systemFont(ofSize: size, weight: weight)
            t.textColor = color
        }

        // --- Header ---
        styleLabel(titleLabel, 15.5, .semibold)
        styleLabel(targetLabel, 12, .medium, .secondaryLabelColor)
        styleLabel(hint, 11.5, .regular, .secondaryLabelColor)
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byTruncatingTail
        for v in [badge, titleLabel, targetLabel, statusPill, hint] { mainContainer.addSubview(v) }

        // --- Card 1: Volume ---
        mainContainer.addSubview(volumeCard)

        styleLabel(caption, 12.5, .medium)
        caption.frame = NSRect(x: 14, y: 12, width: 210, height: 18)
        volumeCard.addSubview(caption)

        percent.alignment = .right
        percent.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        percent.textColor = .labelColor
        percent.frame = NSRect(x: contentW - 94, y: 12, width: 80, height: 18)
        volumeCard.addSubview(percent)

        mute.title = ""
        mute.isBordered = false
        mute.imagePosition = .imageOnly
        mute.cornerRadius = 8
        mute.target = self
        mute.action = #selector(toggle)
        mute.frame = NSRect(x: 8, y: 36, width: 30, height: 28)
        volumeCard.addSubview(mute)

        volume.target = self
        volume.action = #selector(change(_:))
        volume.isContinuous = true
        volume.altIncrementValue = 0.01
        volume.setAccessibilityLabel("DellAudio 音量")
        volume.frame = NSRect(x: 42, y: 38, width: contentW - 56, height: 24)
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

        // Row 1: Login item
        rowIcon("power.circle", 16)
        let login = NSTextField(labelWithString: "登录时启动")
        styleLabel(login, 13, .medium)
        login.frame = NSRect(x: 38, y: 15, width: 200, height: 19)
        settingsCard.addSubview(login)
        startup.controlSize = .small
        startup.target = self
        startup.action = #selector(autoStart)
        startup.setAccessibilityLabel("登录时启动 DellAudio")
        startup.frame = NSRect(x: contentW - 52, y: 14, width: 38, height: 22)
        settingsCard.addSubview(startup)

        settingsCard.addSubview(CardDivider(frame: NSRect(x: 38, y: 48, width: contentW - 52, height: 1)))

        // Row 2: Auto takeover
        rowIcon("display", 64)
        let takeover = NSTextField(labelWithString: "自动接管戴尔显示器")
        styleLabel(takeover, 13, .medium)
        takeover.frame = NSRect(x: 38, y: 63, width: 210, height: 19)
        settingsCard.addSubview(takeover)
        automatic.controlSize = .small
        automatic.target = self
        automatic.action = #selector(autoRoute)
        automatic.toolTip = "选中绑定的戴尔时切到 DellAudio。切换前可能短暂直出。"
        automatic.setAccessibilityLabel(takeover.stringValue)
        automatic.frame = NSRect(x: contentW - 52, y: 62, width: 38, height: 22)
        settingsCard.addSubview(automatic)

        settingsCard.addSubview(CardDivider(frame: NSRect(x: 38, y: 96, width: contentW - 52, height: 1)))

        // Row 3: System alerts picker + info toggle + status line
        rowIcon("bell", 112)
        styleLabel(notification, 13, .medium)
        notification.frame = NSRect(x: 38, y: 109, width: 70, height: 19)
        settingsCard.addSubview(notification)

        alertInfoButton.title = ""
        alertInfoButton.isBordered = false
        alertInfoButton.imagePosition = .imageOnly
        alertInfoButton.cornerRadius = 6
        alertInfoButton.target = self
        alertInfoButton.action = #selector(toggleAlertHelp)
        alertInfoButton.toolTip = "查看「DellAudio 接管」与「直通 / 其他设备」的区别"
        alertInfoButton.setAccessibilityLabel("系统提示音模式说明")
        alertInfoButton.frame = NSRect(x: 106, y: 107, width: 22, height: 22)
        settingsCard.addSubview(alertInfoButton)

        alertPicker.controlSize = .small
        alertPicker.font = .systemFont(ofSize: 12, weight: .medium)
        alertPicker.target = self
        alertPicker.action = #selector(alertDeviceChanged(_:))
        alertPicker.setAccessibilityLabel("系统提示音输出设备")
        alertPicker.frame = NSRect(x: contentW - 14 - 166, y: 107, width: 166, height: 24)
        settingsCard.addSubview(alertPicker)

        styleLabel(alertRoute, 11, .regular, .secondaryLabelColor)
        alertRoute.lineBreakMode = .byTruncatingTail
        alertRoute.frame = NSRect(x: 38, y: 133, width: contentW - 52, height: 16)
        settingsCard.addSubview(alertRoute)

        // Managed direct sub-card (shown when alert output is Dell direct, distinguishing managed vs macOS Settings)
        managedDirectBox.subtle = true
        let managedW = contentW - 24
        managedDirectTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        managedDirectTitle.textColor = .labelColor
        managedDirectTitle.frame = NSRect(x: 10, y: 8, width: managedW - 64, height: 16)
        managedDirectBox.addSubview(managedDirectTitle)

        managedDirectSubtitle.font = .systemFont(ofSize: 11)
        managedDirectSubtitle.textColor = .secondaryLabelColor
        managedDirectSubtitle.lineBreakMode = .byTruncatingTail
        managedDirectSubtitle.frame = NSRect(x: 10, y: 26, width: managedW - 64, height: 16)
        managedDirectBox.addSubview(managedDirectSubtitle)

        managedDirectSwitch.controlSize = .small
        managedDirectSwitch.target = self
        managedDirectSwitch.action = #selector(managedDirectChanged)
        managedDirectSwitch.setAccessibilityLabel("受管直通")
        managedDirectSwitch.frame = NSRect(x: managedW - 48, y: 14, width: 38, height: 22)
        managedDirectBox.addSubview(managedDirectSwitch)
        managedDirectBox.isHidden = true
        settingsCard.addSubview(managedDirectBox)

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
        noticeBody.frame = NSRect(x: 10, y: 26, width: noticeW - 20, height: 46)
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
            hy += 39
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
        footerAction(moreButton, "连接详情…", #selector(info))
        footerAction(updateButton, "应用更新…", #selector(updateSettings))
        footerAction(removeButton, "卸载…", #selector(removeApp))
        footerAction(quit, "退出", #selector(quitApp))
        removeButton.setAccessibilityLabel("卸载 DellAudio")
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
        back.frame = NSRect(x: pad - 4, y: 14, width: 64, height: 26)
        detailsContainer.addSubview(back)

        let title = NSTextField(labelWithString: "连接详情")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.alignment = .center
        title.frame = NSRect(x: 90, y: 17, width: panelWidth - 180, height: 20)
        detailsContainer.addSubview(title)

        detailsCopyButton.bezelStyle = .rounded
        detailsCopyButton.controlSize = .small
        detailsCopyButton.title = "复制诊断"
        detailsCopyButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        detailsCopyButton.target = self
        detailsCopyButton.action = #selector(copyDiagnostics)
        detailsCopyButton.frame = NSRect(x: panelWidth - pad - 74, y: 15, width: 74, height: 24)
        detailsContainer.addSubview(detailsCopyButton)

        // Overview card
        let infoCard = PanelCard(frame: NSRect(x: pad, y: 52, width: contentW, height: 116))
        let devLabel = NSTextField(labelWithString: Build.targetName)
        devLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        devLabel.frame = NSRect(x: 14, y: 12, width: 200, height: 20)
        infoCard.addSubview(devLabel)

        detailsStagePill.frame = NSRect(x: contentW - 100, y: 11, width: 86, height: 22)
        infoCard.addSubview(detailsStagePill)

        detailsSummary.font = .systemFont(ofSize: 12)
        detailsSummary.textColor = .secondaryLabelColor
        detailsSummary.maximumNumberOfLines = 4
        detailsSummary.frame = NSRect(x: 14, y: 40, width: contentW - 28, height: 66)
        infoCard.addSubview(detailsSummary)
        detailsContainer.addSubview(infoCard)

        // Metrics card (2 x 3 grid)
        let metricCard = PanelCard(frame: NSRect(x: pad, y: 180, width: contentW, height: 152))
        let metricTitle = NSTextField(labelWithString: "本次连接音频计数（每 10 秒采样）")
        metricTitle.font = .systemFont(ofSize: 11.5, weight: .medium)
        metricTitle.textColor = .secondaryLabelColor
        metricTitle.frame = NSRect(x: 14, y: 12, width: contentW - 28, height: 16)
        metricCard.addSubview(metricTitle)

        let titles = ["已渲染帧", "欠载次数", "时钟重置", "丢弃帧数", "异常次数", "削波次数"]
        let cellW = (contentW - 28) / 3
        for i in 0..<6 {
            let col = CGFloat(i % 3)
            let row = CGFloat(i / 3)
            let x = 14 + col * cellW
            let y = 38 + row * 54
            let val = detailsMetrics[i]
            val.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
            val.textColor = .labelColor
            val.frame = NSRect(x: x, y: y, width: cellW - 6, height: 22)
            metricCard.addSubview(val)

            let cap = NSTextField(labelWithString: titles[i])
            cap.font = .systemFont(ofSize: 11)
            cap.textColor = .secondaryLabelColor
            cap.frame = NSRect(x: x, y: y + 23, width: cellW - 6, height: 15)
            metricCard.addSubview(cap)
        }
        detailsContainer.addSubview(metricCard)

        // Last issue card (shown only when non-empty)
        detailsIssueCard.frame = NSRect(x: pad, y: 344, width: contentW, height: 74)
        let issueTitle = NSTextField(labelWithString: "最近一次提示")
        issueTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        issueTitle.textColor = .systemOrange
        issueTitle.frame = NSRect(x: 14, y: 10, width: contentW - 28, height: 16)
        detailsIssueCard.addSubview(issueTitle)
        detailsIssueLabel.font = .systemFont(ofSize: 11.5)
        detailsIssueLabel.textColor = .labelColor
        detailsIssueLabel.maximumNumberOfLines = 2
        detailsIssueLabel.frame = NSRect(x: 14, y: 30, width: contentW - 28, height: 34)
        detailsIssueCard.addSubview(detailsIssueLabel)
        detailsIssueCard.isHidden = true
        detailsContainer.addSubview(detailsIssueCard)

        // Version footer
        detailsVersion.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        detailsVersion.textColor = .tertiaryLabelColor
        detailsVersion.alignment = .center
        detailsContainer.addSubview(detailsVersion)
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
        volume.modernCell?.fillColor = color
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
        mute.image = NSImage(systemSymbolName: speakerSymbol, accessibilityDescription: muteLabel)
        mute.contentTintColor = m.level.muted ? .systemTeal : .secondaryLabelColor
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
            alertRoute.textColor = .systemOrange
            showingAlertTakeoverNotice = false
            managedDirectTitle.stringValue = m.managedDirectOn ? "受管直通 · 已开启" : "受管直通 · 已关闭"
            managedDirectSubtitle.stringValue = m.managedDirectOn
                ? "静音或掉线时收回，系统改选后自动纠正"
                : "由系统声音设置直通，不跟随媒体静音"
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

        let live = m.active ? (x.idle ? "空闲，已释放物理输出" : "转发已连接") : "转发已停止"
        let size = m.physicalFrames > 0 ? " · 每块 \(m.physicalFrames) 帧" : ""
        detailsSummary.stringValue = "仅绑定 \(Build.targetName) · 48 kHz 双声道\n\(live)\(size)\n\(m.detail)"

        let values = [x.frames, x.underruns, x.resets, x.discarded, x.invalid, x.clipped]
        for (idx, val) in values.enumerated() {
            detailsMetrics[idx].stringValue = "\(val)"
        }
        detailsIssueCard.isHidden = m.lastIssue.isEmpty
        detailsIssueLabel.stringValue = m.lastIssue
        detailsVersion.stringValue = versionText.isEmpty ? "DellAudio" : "DellAudio \(versionText)"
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
        detailsCopyButton.title = "已复制 ✓"
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.detailsCopyButton.title = "复制诊断" }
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
