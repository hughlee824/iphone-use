import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeGestureValidationTests {
    func testHighDensitySwipeAcceleratesOnlyImplicitLongStandardMotions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        let png = try screenPNG(width: 1170, height: 2532)
        let screen = try jsonObject(JSONEncoder().encode(screenTestContext()))
        _ = try cache.store(CapturedObservation(nodes: [], metadata: [
            "backend": "apple-native", "screenContext": screen, "captureSource": "instruments_screenshot"
        ], screenshot: png))
        func plan(_ options: [String: Any] = [:], to row: Int = 300) throws -> NativeSwipePlan {
            var request: [String: Any] = ["reference": "o1", "fromX": 100, "fromY": 700, "toX": 100, "toY": row]
            request.merge(options) { _, value in value }
            let action = try DeviceAction(operation: "swipe", request: request, allowScreenText: true)
            return try NativeSwipePlan(resolved: XCTUnwrap(cache.resolveTarget(for: action).geometry),
                                       rotation: "rot0", reading: false)
        }
        let automatic = try plan()
        XCTAssertEqual(automatic.motion.velocity, 2500)
        XCTAssertEqual(automatic.movementDuration, 0.48, accuracy: 0.0001)
        XCTAssertEqual(try plan(to: 600).motion.velocity, SwipeMotion().velocity)
        for options in [["velocity": 500.0], ["pressDuration": 0.1], ["holdDuration": 0.1]] {
            let explicit = try plan(options)
            XCTAssertEqual(explicit.motion.velocity, 500)
            XCTAssertEqual(explicit.movementDuration, 2.4, accuracy: 0.0001)
            XCTAssertEqual(automatic.start.1, explicit.start.1)
            XCTAssertEqual(automatic.end.1, explicit.end.1)
        }
    }
}
