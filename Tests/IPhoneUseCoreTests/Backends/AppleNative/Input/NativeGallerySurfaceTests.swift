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

    private func check(_ change: String, source: String = "", task: Bool = true,
                       options: TaskReply = [:]) throws -> ScreenGuard.Check {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ObservationCache(directory: url)
        _ = try cache.store(frame(change: source))
        let args: TaskReply = ["reference": "o1", "fromX": 290, "fromY": 358, "toX": 110, "toY": 358]
        let action = try DeviceAction(operation: "swipe", request: args.merging(options) { $1 }, allowScreenText: true)
        let target = try cache.resolveTarget(for: action, readingLease: task ? UUID().uuidString : nil)
        let gesture = try XCTUnwrap(target.gesture)
        let validation = try NativeGestureValidation(action: action, gesture: gesture, gallery: target.gallerySurface)
        let guardValue = gesture.screenGuard
        let image = try ScreenImage(png: frame(change: change).screenshot)
        var check = try guardValue.check(image: image, context: screenTestContext())
        validation.apply(to: &check, baseline: guardValue, image: image)
        return check
    }

    func testMovingImageUsesItsSurroundingsOnlyForTaskReading() throws {
        let moved = try check("moving")
        XCTAssertTrue(moved.accepted)
        XCTAssertGreaterThan(moved.regionChanges[0], 0.05)
        XCTAssertEqual(moved.diagnosticOnlyRegions.sorted(), [0, 1])
        XCTAssertFalse(try check("moving", task: false).accepted)
        XCTAssertFalse(try check("moving", options: ["maxRegionChange": 0.0]).accepted)
        XCTAssertFalse(try check("moving", options: ["maxScreenChange": 0.1]).accepted)
        XCTAssertFalse(try check("moving", options: ["velocity": 500]).accepted)
        for change in ["replace", "header", "footer"] {
            XCTAssertFalse(try check(change).accepted, change)
        }
    }

    func testBlockedOriginAndMissingContextKeepTheOriginalGuard() throws {
        XCTAssertFalse(try check("moving", source: "blank").accepted)
        for kind in ["sheet", "alert", "key", "button", "slider", "text_view", "partial"] {
            XCTAssertFalse(try check("", source: kind).accepted, kind)
        }
    }
}
