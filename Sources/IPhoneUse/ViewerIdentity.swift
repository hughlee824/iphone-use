import AppKit

// Match NativePreviewPage's 32-point device label and optional comparison control.
@MainActor
final class ViewerIdentity: NSView {
    var onToggle: (() -> Void)?
    private let name = NSTextField(labelWithString: "")
    private let toggle = AppearanceButton(frame: .zero)
    private var health = ViewerHealth.connecting
    private var drawn = false
    private var pill = NSRect.zero
    private let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true

    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        toggle.isHidden = true
        toggle.isBordered = false
        toggle.title = ""
        toggle.target = self
        toggle.action = #selector(changeAppearance)
        addSubview(name)
        addSubview(toggle)
        name.textColor = secondary
    }

    required init?(coder: NSCoder) { return nil }

    @objc private func changeAppearance() { onToggle?() }

    func update(model: String, health: ViewerHealth, canToggle: Bool, drawn: Bool) {
        guard model != name.stringValue || self.health != health || toggle.isHidden == canToggle || self.drawn != drawn
        else { return }
        self.health = health
        self.drawn = drawn
        name.stringValue = model
        let state = health.label(chinese: chinese)
        name.setAccessibilityLabel(model + " · " + state)
        name.toolTip = model + " · " + state
        toggle.isHidden = !canToggle
        let action = drawn ? (chinese ? "切换官方外观" : "Use official frame")
            : (chinese ? "切换自绘外观" : "Use drawn frame")
        toggle.toolTip = action
        toggle.setAccessibilityLabel(action)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let extra: CGFloat = toggle.isHidden ? 0 : 40
        let width = min(ceil(name.intrinsicContentSize.width) + 52, max(52, bounds.width - 40 - extra))
        pill = NSRect(x: bounds.midX - (width + extra) / 2, y: bounds.midY - 16, width: width, height: 32)
        let height = ceil(name.intrinsicContentSize.height)
        name.frame = NSRect(x: pill.minX + 37, y: round(pill.midY - height / 2), width: width - 48, height: height)
        toggle.frame = NSRect(x: pill.maxX + 8, y: pill.minY, width: 32, height: 32)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        name.textColor = secondary
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        drawCapsule(pill, fill: color(0xfafafb, 0x29292e))
        let ink = switch health.kind {
        case .live: color(0x168447, 0x80d7a5)
        case .waiting: color(0x96601d, 0xe4b670)
        case .error: color(0xc33630, 0xff9b95)
        }
        ink.setStroke()
        let center = NSPoint(x: pill.minX + 22, y: pill.midY)
        let phone = NSBezierPath(roundedRect: NSRect(x: center.x - 4.5, y: center.y - 7.875,
                                                     width: 9, height: 15.75), xRadius: 1.6875, yRadius: 1.6875)
        phone.appendRect(NSRect(x: center.x - 1.125, y: center.y + 6.75, width: 2.25, height: 1.125))
        phone.move(to: NSPoint(x: center.x - 1.125, y: center.y - 6.1875))
        phone.relativeLine(to: NSPoint(x: 2.25, y: 0))
        phone.lineCapStyle = .round
        phone.lineJoinStyle = .round
        phone.lineWidth = 1.125
        phone.stroke()
    }
}

@MainActor
private final class AppearanceButton: NSButton {
    override var isFlipped: Bool { false }
    private var hovered = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { return nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let fill = isHighlighted ? color(0xe8e9ed, 0xffffff, 1, 0.14)
            : color(0xffffff, 0xffffff, hovered ? 1 : 0.5, hovered ? 0.094 : 0.035)
        drawCapsule(bounds, fill: fill)
        secondary.setStroke()
        let icon = NSBezierPath(roundedRect: NSRect(x: 13.5, y: 10.5, width: 8, height: 8), xRadius: 1.5, yRadius: 1.5)
        icon.move(to: NSPoint(x: 13.5, y: 13))
        icon.line(to: NSPoint(x: 12, y: 13))
        icon.appendArc(from: NSPoint(x: 10.5, y: 13), to: NSPoint(x: 10.5, y: 21.5), radius: 1.5)
        icon.appendArc(from: NSPoint(x: 10.5, y: 21.5), to: NSPoint(x: 19, y: 21.5), radius: 1.5)
        icon.appendArc(from: NSPoint(x: 19, y: 21.5), to: NSPoint(x: 19, y: 18.5), radius: 1.5)
        icon.line(to: NSPoint(x: 19, y: 18.5))
        icon.lineCapStyle = .round
        icon.stroke()
    }
}

private extension NSView {
    var secondary: NSColor { color(0x515158, 0xc3c3ca) }

    func color(_ light: Int, _ dark: Int, _ lightAlpha: CGFloat = 1, _ darkAlpha: CGFloat = 1) -> NSColor {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rgb = isDark ? dark : light
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
    }

    func drawCapsule(_ rect: NSRect, fill: NSColor) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 15.5, yRadius: 15.5)
        fill.setFill()
        path.fill()
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        (highContrast ? secondary : color(0x283044, 0xffffff, 0.05, 0.035)).setStroke()
        path.stroke()
    }
}
