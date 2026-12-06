import AppKit
import XCTest
import IPhoneUseCore
@testable import IPhoneUse

final class ViewerSurfaceTests: XCTestCase {
    private let phone: [String: Any] = ["productType": "iPhone13,3"]
    private let profile: [String: Any] = [
        "canvasWidth": 1370.0, "canvasHeight": 2712.0, "screenX": 100.0, "screenY": 90.0,
        "screenWidth": 1170.0, "screenHeight": 2532.0, "cornerRadius": 145.0
    ]

    private func frame(_ width: Int = 580, _ height: Int = 1255) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.25, green: 0.58, blue: 0.88, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testCalibratedArtworkHasClearDisplayAndOpaqueKeysAndSensor() throws {
        let handset = try XCTUnwrap(PreviewHandset.models["iPhone13,3"])
        let screen = CGRect(x: 0, y: 0, width: 400, height: 400 * handset.size.height / handset.size.width)
        let image = try XCTUnwrap(ViewerBezel(model: handset, screen: screen).image())
        let bitmap = NSBitmapImageRep(cgImage: image)
        let margin = handset.rim + ViewerBezel.bleed
        func alpha(_ left: CGFloat, _ top: CGFloat) throws -> CGFloat {
            let pixel = Int((left + margin) * CGFloat(image.width) / (screen.width + 2 * margin))
            let line = Int((top + margin) * CGFloat(image.height) / (screen.height + 2 * margin))
            return try XCTUnwrap(bitmap.colorAt(x: pixel, y: line)).alphaComponent
        }
        XCTAssertEqual(try alpha(200, 400), 0)
        XCTAssertEqual(try alpha(200, 8), 1)
        XCTAssertEqual(try alpha(-handset.rim - 1, 160), 1)
        XCTAssertEqual(try alpha(-handset.rim - 2, 200), 0)
        XCTAssertEqual(try alpha(400 + handset.rim + 1, 280), 1)
    }

    @MainActor
    func testStandaloneViewerUsesCalibratedModelWithoutPNG() throws {
        _ = NSApplication.shared
        let surface = ViewerSurface(frame: NSRect(x: 0, y: 0, width: 385, height: 740))
        surface.configure(state: ["device": phone], bezel: nil)
        let image = try frame()
        surface.present(image, rotation: "rot0")
        let layers = try XCTUnwrap(surface.layer?.sublayers)
        let shell = try XCTUnwrap(layers[1].contents)
        XCTAssertFalse(layers[1].isHidden)
        let expected = 652 / (400 * 2532.0 / 1170 + 2 * 21.54)
        XCTAssertEqual(layers[0].cornerRadius, 49.57 * expected, accuracy: 0.01)
        let identity = try XCTUnwrap(surface.subviews.first as? ViewerIdentity)
        XCTAssertEqual((identity.subviews.first as? NSTextField)?.stringValue, "iPhone 12 Pro")
        XCTAssertTrue(try XCTUnwrap(identity.subviews.compactMap { $0 as? NSButton }.first).isHidden)
        surface.present(image, rotation: "rot0")
        XCTAssertTrue(layers[1].contents as AnyObject? === shell as AnyObject)
        surface.present(try frame(1255, 580), rotation: "rot90")
        XCTAssertEqual(layers[1].affineTransform().b, -1, accuracy: 0.001)
        surface.present(image, rotation: "rot180")
        XCTAssertEqual(layers[1].affineTransform().a, -1, accuracy: 0.001)
        surface.present(try frame(400, 600), rotation: "rot0")
        XCTAssertTrue(layers[1].isHidden)
        surface.configure(state: ["device": ["productType": "unknown"]], bezel: nil)
        surface.present(image, rotation: "rot0")
        XCTAssertTrue(layers[1].isHidden)
    }

    @MainActor
    func testAppearanceSwitchKeepsSameDisplayPositionAndScale() throws {
        _ = NSApplication.shared
        let surface = ViewerSurface(frame: NSRect(x: 0, y: 0, width: 385, height: 740))
        let png = NSImage(cgImage: try frame(1370, 2712), size: .zero)
        surface.configure(state: ["device": phone, "bezel": profile], bezel: png)
        surface.present(try frame(), rotation: "rot0")
        let layers = try XCTUnwrap(surface.layer?.sublayers)
        let screen = layers[0].frame
        let official = try XCTUnwrap(layers[1].contents)
        let identity = try XCTUnwrap(surface.subviews.first as? ViewerIdentity)
        let button = try XCTUnwrap(identity.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(button.isHidden, !PreviewHandset.compareArtwork)
        if !button.isHidden {
            button.performClick(nil)
            surface.layoutSubtreeIfNeeded()
            XCTAssertFalse(layers[1].contents as AnyObject? === official as AnyObject)
            XCTAssertEqual(layers[0].frame.width, screen.width, accuracy: 0.01)
            XCTAssertEqual(layers[0].frame.midY, screen.midY, accuracy: 0.01)
            button.performClick(nil)
            surface.layoutSubtreeIfNeeded()
            XCTAssertTrue(layers[1].contents as AnyObject? === official as AnyObject)
        }
    }
}
