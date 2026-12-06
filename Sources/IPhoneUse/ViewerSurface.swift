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
    private var captionY: CGFloat = 0
    private var hasFrame = false
    private var epoch = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        screen.masksToBounds = true
        screen.contentsGravity = .resizeAspect
        screen.backgroundColor = NSColor(srgbRed: 0.06, green: 0.08, blue: 0.12, alpha: 1).cgColor
        layer?.addSublayer(screen)
        layer?.addSublayer(artwork)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { return nil }

    var longEdge: Int {
        let size = convertToBacking(screen.frame).size
        return Int(min(16_384, max(1, ceil(max(size.width, size.height)))))
    }

    func configure(state: [String: Any], bezel: NSImage?) {
        let info = state["bezel"] as? [String: Any] ?? [:]
        let device = state["device"] as? [String: Any]
        model = info["name"] as? String ?? device?["name"] as? String ?? "iPhone"
        profile = ViewerProfile(info)
        artwork.contents = bezel?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        needsLayout = true
        needsDisplay = true
    }

    func clear() {
        epoch += 1
        hasFrame = false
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
        let size = pixels == .zero ? profile?.screen.size ?? CGSize(width: 390, height: 844) : pixels
        let landscape = size.width > size.height
        let ratio = min(size.width, size.height) / max(size.width, size.height)
        let matches = profile.map { abs($0.screen.width / $0.screen.height - ratio) < 0.002 } ?? false
        let geometry = (matches ? profile : nil) ?? ViewerProfile(ratio: ratio)
        let aperture = geometry.screen
        let canvas = geometry.canvas
        let envelope = CGSize(width: 2 * max(aperture.midX, canvas.width - aperture.midX),
                              height: 2 * max(aperture.midY, canvas.height - aperture.midY))
        let fit = landscape ? CGSize(width: envelope.height, height: envelope.width) : envelope
        let scale = max(0, min((bounds.width - 40) / fit.width, (bounds.height - 88) / fit.height))
        let center = CGPoint(x: bounds.midX, y: bounds.midY + 24)
        let width = (landscape ? aperture.height : aperture.width) * scale
        let height = (landscape ? aperture.width : aperture.height) * scale
        captionY = center.y - fit.height * scale / 2 - 32
        let angle: CGFloat = landscape ? (rotation == "rot90" ? -.pi / 2 : .pi / 2) : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screen.frame = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        screen.cornerRadius = geometry.radius * scale
        artwork.isHidden = !matches || artwork.contents == nil || rotation == "rot180"
        artwork.anchorPoint = CGPoint(x: aperture.midX / canvas.width, y: 1 - aperture.midY / canvas.height)
        artwork.bounds = CGRect(x: 0, y: 0, width: canvas.width * scale, height: canvas.height * scale)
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
        if artwork.isHidden {
            let rim = max(2, min(screen.frame.width, screen.frame.height) * 0.03)
            let radius = screen.cornerRadius + rim
            NSColor.black.setFill()
            NSBezierPath(roundedRect: screen.frame.insetBy(dx: -rim, dy: -rim), xRadius: radius, yRadius: radius).fill()
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: model, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style
        ])
        let width = max(52, min(bounds.width - 40, label.size().width + 52))
        let pill = NSRect(x: bounds.midX - width / 2, y: captionY - 16, width: width, height: 32)
        let path = NSBezierPath(roundedRect: pill, xRadius: 16, yRadius: 16)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.07).setStroke()
        path.stroke()
        let icon = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
        let tint: NSColor = hasFrame ? .systemGreen : .systemOrange
        icon?.withSymbolConfiguration(.init(paletteColors: [tint]))?.draw(
            in: NSRect(x: pill.minX + 15, y: captionY - 9, width: 12, height: 18))
        label.draw(in: NSRect(x: pill.minX + 38, y: captionY - label.size().height / 2,
                              width: width - 49, height: label.size().height))
        setAccessibilityLabel(model + (hasFrame ? " · Live" : " · Connecting"))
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

    init(ratio: CGFloat) {
        canvas = CGSize(width: 424, height: 400 / ratio + 24)
        screen = CGRect(x: 12, y: 12, width: 400, height: 400 / ratio)
        radius = 32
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
