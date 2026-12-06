import CoreGraphics
import IPhoneUseCore

/// Draw once per geometry, not once per video frame. The clear aperture reveals the
/// video layer below, with the calibrated camera and speaker above it.
struct ViewerBezel {
    static let bleed: CGFloat = 4
    let model: PreviewHandset
    let screen: CGRect

    func image() -> CGImage? {
        let margin = model.rim + Self.bleed
        let size = screen.insetBy(dx: -margin, dy: -margin).size
        let scale: CGFloat = 3
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(ceil(size.width * scale)),
                height: Int(ceil(size.height * scale)), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: margin * scale, y: CGFloat(context.height) - margin * scale)
        context.scaleBy(x: scale, y: -scale)
        let body = screen.insetBy(dx: -model.rim, dy: -model.rim)
        let radius = model.radius + model.rim
        let shell = rounded(body, radius)
        context.addPath(shell)
        context.setLineWidth(2)
        context.setStrokeColor(color(model.polished ? 0x353a40 : 0x0a0b0d))
        context.strokePath()
        let finish = model.polished
            ? [0xe6e8e9, 0x656b72, 0xe3e5e6, 0x8c949b, 0xf7f8f8, 0x727980, 0xd5dadd]
            : [0x8d9298, 0xd1d5d8, 0x5a6068, 0x2b3036, 0x949ba2, 0xd9dde0, 0x646b73, 0xafb5bb]
        gradient(context, shell, finish, from: CGPoint(x: body.minX, y: body.midY - 95),
                 to: CGPoint(x: body.maxX, y: body.midY + 95))
        fill(context, rounded(body.insetBy(dx: 2.5, dy: 2.5), radius - 2.5), 0x08090b)
        drawKeys(context, body)
        context.setBlendMode(.clear)
        fill(context, rounded(screen, model.radius), 0)
        context.setBlendMode(.normal)
        drawHardware(context)
        return context.makeImage()
    }

    private func drawKeys(_ context: CGContext, _ body: CGRect) {
        func key(_ left: CGFloat, _ top: CGFloat, _ height: CGFloat, width: CGFloat = 3) {
            let rect = CGRect(x: left, y: body.minY + body.height * top, width: width, height: height)
            fill(context, rounded(rect.insetBy(dx: -0.5, dy: -0.5), 2), 0x17191b)
            gradient(context, rounded(rect, 2), [0x33383e, 0xb2b8be, 0x737b83],
                     from: CGPoint(x: left, y: 0), to: CGPoint(x: rect.maxX, y: 0))
        }
        key(body.minX - 2.5, 0.19, 27)
        key(body.minX - 2.5, 0.27, 49)
        key(body.minX - 2.5, 0.35, 49)
        key(body.maxX - 0.5, 0.30, 73)
        if model.cameraKey { key(body.maxX - 0.5, 0.64, 49, width: 2) }
        context.setFillColor(color(0x858990))
        for left in [body.minX, body.maxX - 3] {
            for top in [body.minY + body.height * 0.12, body.maxY - body.height * 0.12 - 5] {
                context.fill(CGRect(x: left, y: top, width: 3, height: 5))
            }
        }
    }

    private func drawHardware(_ context: CGContext) {
        let opening = model.cutout
        if model.notch {
            let path = CGMutablePath()
            let shoulder = model.shoulder
            let left = opening.minX, right = opening.maxX, bottom = opening.maxY
            let radius = min(model.corner, bottom)
            path.move(to: CGPoint(x: left - shoulder, y: 0))
            path.addLine(to: CGPoint(x: right + shoulder, y: 0))
            path.addArc(tangent1End: CGPoint(x: right, y: 0),
                        tangent2End: CGPoint(x: right, y: bottom), radius: shoulder)
            path.addArc(tangent1End: CGPoint(x: right, y: bottom),
                        tangent2End: CGPoint(x: left, y: bottom), radius: radius)
            path.addArc(tangent1End: CGPoint(x: left, y: bottom),
                        tangent2End: CGPoint(x: left, y: 0), radius: radius)
            path.addArc(tangent1End: CGPoint(x: left, y: 0),
                        tangent2End: CGPoint(x: left - shoulder, y: 0), radius: shoulder)
            fill(context, path, 0)
        } else {
            fill(context, rounded(opening, model.corner), 0)
        }
        let slot = model.speaker
        gradient(context, rounded(slot, slot.height / 2), [0x080a0d, 0x24272b, 0x090b0e],
                 from: slot.origin, to: CGPoint(x: slot.minX, y: slot.maxY))
        let camera = model.camera
        fill(context, CGPath(ellipseIn: camera, transform: nil), 0x101a28)
        fill(context, CGPath(ellipseIn: camera.insetBy(dx: 2, dy: 2), transform: nil), 0x080d15)
        fill(context, CGPath(ellipseIn: CGRect(x: camera.midX - 3, y: camera.midY - 4,
                                             width: 3, height: 3), transform: nil), 0x293d50)
    }

    private func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func color(_ value: Int) -> CGColor {
        CGColor(red: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    private func fill(_ context: CGContext, _ path: CGPath, _ rgb: Int) {
        context.setFillColor(color(rgb))
        context.addPath(path)
        context.fillPath()
    }

    private func gradient(_ context: CGContext, _ path: CGPath, _ stops: [Int], from: CGPoint, to end: CGPoint) {
        guard let gradient = CGGradient(colorsSpace: context.colorSpace, colors: stops.map(color) as CFArray,
                                        locations: nil) else { return }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(gradient, start: from, end: end, options: [.drawsBeforeStartLocation,
                                                                             .drawsAfterEndLocation])
        context.restoreGState()
    }
}
