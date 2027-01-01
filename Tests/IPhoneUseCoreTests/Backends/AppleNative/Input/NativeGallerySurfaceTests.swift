import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class NativeGallerySurfaceTests: XCTestCase {
    private func frame(change: String = "") throws -> CapturedObservation {
        let photo = CGRect(x: 0, y: 135, width: 390, height: 440)
        let heading = CGRect(x: 40, y: 75, width: 130, height: 22)
        let footer = CGRect(x: 55, y: 714, width: 148, height: 42)
        let spot = CGRect(x: 274, y: 345, width: 28, height: 39)
        let roles = ["collection_view", "image", "text", "button", change]
        let nodes = zip(roles, [photo, photo, heading, footer, spot]).enumerated().map { index, pair in
            let (role, box) = pair
            return AXNode(index: index, parent: nil, role: role, attributes: [
                "label": "Caption \(index)", "visible": true,
                "frame": ["x": box.minX, "y": box.minY, "width": box.width, "height": box.height]
            ])
        }
        let ink: [UInt8] = [0, 0, 0]
        let stripe = CGRect(x: 0, y: 150, width: 58, height: 375)
        var patches = [(heading, ink), (footer, ink), (stripe, ink)]
        if !change.isEmpty, change != "blank" { patches.append((spot, ink)) }
        if change == "header" { patches.removeFirst() }
        if change == "footer" { patches.remove(at: 1) }
        if change == "replace" { patches.append((photo, ink)) }
        if change == "blank" { patches.remove(at: 2) }
        return CapturedObservation(nodes: nodes, metadata: [
            "backend": "apple-native", "axApplicationBundleId": "test.reader",
            "screenContext": try jsonObject(JSONEncoder().encode(screenTestContext())),
            "axStatus": "available", "axScope": "application", "sourceTruncated": change == "partial",
            "axCleanup": ["connectionLease": ["generation": UUID().uuidString, "state": "current"]]
        ], screenshot: try screenPNG(patches: patches))
    }

    func testMovingContentCanBeTrackedWithoutGatingGestures() throws {
        let original = try frame()
        let bounds = screenTestContext().screen
        let pane = try XCTUnwrap(NativeGallerySurface.pane(original, bounds: bounds.cgRect))
        let gallery = NativeGallerySurface(pane: pane, bounds: bounds.cgRect, source: original.screenshot)
        for change in ["moving", "replace", "header", "footer"] {
            let image = try ScreenImage(png: frame(change: change).screenshot)
            XCTAssertEqual(gallery.matches(image, screen: bounds), change == "moving", change)
        }
    }
}
