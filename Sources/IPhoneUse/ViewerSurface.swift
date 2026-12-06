import AppKit
import QuartzCore
import IPhoneUseCore

/// A read-only compositor. Only the display layer changes for a normal frame.
@MainActor
final class ViewerSurface: NSView {
    var onFirstDraw: (() -> Void)?
    private let screen = CALayer()
    private let artwork = CALayer()
    private var profile: ViewerProfile?
    private var model = "iPhone"
    private var rotation = "rot0"
    private var pixels = CGSize.zero
    private let identity = ViewerIdentity(frame: .zero)
    private var productType = ""
    private var handset: PreviewHandset?
    private var official: CGImage?
    private var drawing: CGImage?
    private var forceDrawing = false
    private var canToggle = false
    private var drawnRim: CGFloat?
    private var hasFrame = false
    private(set) var health = ViewerHealth.connecting
    private var epoch = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        screen.masksToBounds = true
        screen.contentsGravity = .resizeAspect
        screen.backgroundColor = NSColor(srgbRed: 0.06, green: 0.08, blue: 0.12, alpha: 1).cgColor
        layer?.addSublayer(screen)
        layer?.addSublayer(artwork)
        addSubview(identity)
        identity.onToggle = { [weak self] in
            guard let self, self.canToggle else { return }
            self.forceDrawing.toggle()
            self.needsLayout = true
        }
    }

    required init?(coder: NSCoder) { return nil }

    var longEdge: Int {
        let size = convertToBacking(screen.frame).size
        return Int(min(16_384, max(1, ceil(max(size.width, size.height)))))
    }

    func configure(state: [String: Any], bezel: NSImage?) {
        let info = state["bezel"] as? [String: Any] ?? [:]
        let device = state["device"] as? [String: Any]
        let product = device?["productType"] as? String ?? ""
        if product != productType {
            productType = product
            handset = PreviewHandset.models[product]
            drawing = nil
            forceDrawing = false
        }
        model = info["name"] as? String ?? handset?.name ?? device?["name"] as? String ?? "iPhone"
        profile = ViewerProfile(info)
        official = bezel?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        needsLayout = true
        needsDisplay = true
    }

    func clear(health: ViewerHealth = .connecting) {
        self.health = health
        epoch += 1
        hasFrame = false
        updateIdentity()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screen.contents = nil
        screen.sublayers = nil
        CATransaction.commit()
        needsDisplay = true
    }

    func present(_ image: CGImage, rotation: String) {
        let size = CGSize(width: image.width, height: image.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if pixels != size || self.rotation != rotation {
            self.rotation = rotation
            pixels = size
            screen.sublayers = nil
            needsLayout = true
        }
        layoutSubtreeIfNeeded()
        if !hasFrame {
            hasFrame = true
            updateIdentity()
            needsDisplay = true
            let current = epoch
            CATransaction.setCompletionBlock { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.epoch == current, self.window?.isVisible == true else { return }
                    self.onFirstDraw?()
                    self.onFirstDraw = nil
                }
            }
        }
        screen.contents = image
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let size = pixels == .zero ? profile?.screen.size ?? handset?.size ?? CGSize(width: 390, height: 844) : pixels
        let landscape = size.width > size.height
        let ratio = min(size.width, size.height) / max(size.width, size.height)
        let tolerance = max(0.002, 1 / max(size.width, size.height))
        let exact = handset.flatMap { abs($0.size.width / $0.size.height - ratio) < tolerance ? $0 : nil }
        let available = profile.flatMap {
            official != nil && rotation != "rot180" && abs($0.aspect - ratio) < tolerance ? $0 : nil
        }
        canToggle = PreviewHandset.compareArtwork && available != nil
        let drawn = ViewerProfile(ratio: available?.aspect ?? exact.map { $0.size.width / $0.size.height } ?? ratio,
                                  model: exact)
        let useOfficial = available != nil && !forceDrawing
        let geometry = useOfficial ? available ?? drawn : drawn
        let aperture = geometry.screen
        let canvas = geometry.canvas
        let fit = drawn.envelope(including: available, landscape: landscape)
        let screenScale = max(0, min((bounds.width - 40) / fit.width, (bounds.height - 88) / fit.height))
        let scale = screenScale / aperture.width
        let center = CGPoint(x: bounds.midX, y: bounds.midY + 24)
        let width = (landscape ? aperture.height : aperture.width) * scale
        let height = (landscape ? aperture.width : aperture.height) * scale
        let caption = center.y - fit.height * screenScale / 2 - 48
        identity.frame = CGRect(x: 0, y: caption, width: bounds.width, height: 32)
        updateIdentity()
        let angle: CGFloat = landscape ? (rotation == "rot90" ? -.pi / 2 : .pi / 2) : (rotation == "rot180" ? .pi : 0)
        if !useOfficial, let exact, drawing == nil {
            drawing = ViewerBezel(model: exact, screen: CGRect(origin: .zero, size: aperture.size)).image()
        }
        drawnRim = useOfficial ? nil : drawn.screen.minX
        let bleed = useOfficial ? 0 : ViewerBezel.bleed
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screen.frame = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        screen.cornerRadius = geometry.radius * scale
        artwork.contents = useOfficial ? official : (exact == nil ? nil : drawing)
        artwork.isHidden = artwork.contents == nil
        artwork.anchorPoint = CGPoint(x: aperture.midX / canvas.width, y: 1 - aperture.midY / canvas.height)
        artwork.bounds = CGRect(x: 0, y: 0, width: (canvas.width + 2 * bleed) * scale,
                                height: (canvas.height + 2 * bleed) * scale)
        artwork.position = center
        artwork.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        CATransaction.commit()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let background = dark ? NSColor(srgbRed: 0.086, green: 0.086, blue: 0.098, alpha: 1)
            : NSColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1)
        background.setFill()
        bounds.fill()
        guard let drawnRim else { return }
        let unit = min(screen.frame.width, screen.frame.height) / 400
        let rim = drawnRim * unit
        let radius = screen.cornerRadius + rim
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shadow = NSShadow()
        shadow.shadowColor = dark ? .black.withAlphaComponent(0.33)
            : NSColor(srgbRed: 0.12, green: 0.19, blue: 0.26, alpha: 0.16)
        shadow.shadowOffset = NSSize(width: 0, height: -10 * unit)
        shadow.shadowBlurRadius = 28 * unit
        shadow.set()
        NSColor.black.setFill()
        NSBezierPath(roundedRect: screen.frame.insetBy(dx: -rim, dy: -rim), xRadius: radius, yRadius: radius).fill()
    }

    func updateHealth(_ value: ViewerHealth) {
        guard value != health, value != .live || hasFrame else { return }
        health = value
        updateIdentity()
    }

    private func updateIdentity() {
        identity.update(model: model, health: health, canToggle: canToggle, drawn: forceDrawing)
    }
}

private struct ViewerProfile {
    let screen: CGRect
    let canvas: CGSize
    let radius: CGFloat

    init?(_ info: [String: Any]) {
        guard let width = info["canvasWidth"] as? Double, let height = info["canvasHeight"] as? Double,
            let left = info["screenX"] as? Double, let top = info["screenY"] as? Double,
            let screenWidth = info["screenWidth"] as? Double, let screenHeight = info["screenHeight"] as? Double,
            let corner = info["cornerRadius"] as? Double,
            width > 0, height > 0, left >= 0, top >= 0, screenWidth > 0, screenHeight > 0,
            left + screenWidth <= width, top + screenHeight <= height, corner >= 0
        else { return nil }
        canvas = CGSize(width: width, height: height)
        screen = CGRect(x: left, y: top, width: screenWidth, height: screenHeight)
        radius = corner
    }

    var aspect: CGFloat { screen.width / screen.height }

    private var extent: CGSize {
        CGSize(width: 2 * max(screen.midX, canvas.width - screen.midX) / screen.width,
               height: 2 * max(screen.midY, canvas.height - screen.midY) / screen.width)
    }

    // Fit both bezel variants against one screen-centred envelope, as in the web preview.
    func envelope(including other: ViewerProfile?, landscape: Bool) -> CGSize {
        let width = max(extent.width, other?.extent.width ?? 0)
        let height = max(extent.height, other?.extent.height ?? 0)
        return landscape ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    init(ratio: CGFloat, model: PreviewHandset?) {
        let rim = model?.rim ?? 12
        canvas = CGSize(width: 400 + rim * 2, height: 400 / ratio + rim * 2)
        screen = CGRect(x: rim, y: rim, width: 400, height: 400 / ratio)
        radius = model?.radius ?? 32
    }
}

extension ViewerSurface {
    @discardableResult
    func showGesture(_ gesture: PreviewGestureCursor.Event) -> Bool {
        let durations = ["tap": 0.6, "double-tap": 0.85, "long-press": 1.2, "swipe": 0.9, "drag": 1.4, "pinch": 1]
        let paths = gesture.paths, kind = gesture.kind
        guard hasFrame, gesture.rotation == rotation, abs(gesture.aspect - pixels.width / pixels.height) < 0.005,
            let duration = durations[kind], (1...2).contains(paths.count),
            paths.allSatisfy({ path in
                path.count == 2 && path.allSatisfy { $0.count == 2 && $0.allSatisfy { (0...1).contains($0) } }
            }) else { return false }
        screen.sublayers = nil
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for path in paths {
            let points = path.map { CGPoint(x: $0[0] * screen.bounds.width, y: (1 - $0[1]) * screen.bounds.height) }
            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: 28, height: 28)
            dot.cornerRadius = 14
            dot.backgroundColor = NSColor.systemGray.withAlphaComponent(0.48).cgColor
            dot.borderColor = NSColor.white.withAlphaComponent(0.72).cgColor
            dot.borderWidth = 1
            dot.position = points[1]
            screen.addSublayer(dot)
            if !reduced {
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = points[0]
                move.toValue = points[1]
                move.duration = duration * 0.75
                dot.add(move, forKey: "travel")
                let press = CAKeyframeAnimation(keyPath: "opacity")
                press.values = kind == "double-tap" ? [0, 1, 1, 0, 1, 1, 0] : [0, 1, 1, 0]
                press.duration = duration
                dot.add(press, forKey: "press")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak dot] in dot?.removeFromSuperlayer() }
        }
        return true
    }
}
