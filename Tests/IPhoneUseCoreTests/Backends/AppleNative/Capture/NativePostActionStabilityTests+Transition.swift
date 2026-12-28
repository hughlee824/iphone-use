import XCTest
@testable import IPhoneUseCore

extension NativePostActionStabilityTests {
    func testEarlyReadinessNeedsAVisibleTransitionAndTheEntireStableWindow() throws {
        let before = try frame(), after = try frame(200)
        let status = try observeFrames([before, after])
        XCTAssertEqual(status["stable"] as? Bool, true)
        XCTAssertEqual(status["settledAfterTransition"] as? Bool, true)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(status["consecutiveFrames"] as? Int), 3)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(status["stableForMs"] as? Double), 400)
        XCTAssertLessThan(try XCTUnwrap(status["elapsedMs"] as? Double), 1500)
        XCTAssertEqual(status["automaticReplayAllowed"] as? Bool, false)
    }

    func testNoEarlyReadinessForQuietOldScreenReversalTinyChangesOrRotation() throws {
        let before = try frame(), after = try frame(200), rotated = try frame(200, rotation: "rot270")
        let tiny = try frame(patch: true)
        for frames in [[before], [before, after, before], [before, tiny], [before, rotated, after]] {
            let status = try observeFrames(frames)
            XCTAssertEqual(status["settledAfterTransition"] as? Bool, false)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(status["elapsedMs"] as? Double), 1500)
        }
    }

    private func observeFrames(_ frames: [CapturedObservation]) throws -> [String: Any] {
        var time = 0.0, index = 0
        return try facts(NativePostActionStability.capture(
            now: { time }, pause: { time += $0 }, checkCancellation: {},
            sample: { _ in
                defer { index += 1 }
                return frames[min(index, frames.count - 1)]
            }))
    }
}
