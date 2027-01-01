import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeInputPreviewTests {
    func testIdlePreviewEligibilityRequiresARequestedGestureComparison() throws {
        func eligible(_ kind: String, _ fields: [String: Any]) throws -> Bool {
            var request = fields
            request["reference"] = request["reference"] ?? "o1"
            if ["tap", "double-tap", "long-press", "swipe", "pinch"].contains(kind) {
                let direct = try DeviceAction(operation: kind, request: request, allowScreenText: true)
                XCTAssertFalse(direct.allowsIdlePreviewGuard)
                request["maxRegionChange"] = 0
            }
            return try DeviceAction(operation: kind, request: request, allowScreenText: true).allowsIdlePreviewGuard
        }
        for kind in ["tap", "double-tap"] {
            XCTAssertTrue(try eligible(kind, ["x": 100, "y": 200]))
            XCTAssertTrue(try eligible(kind, ["reference": "o1:e1"]))
        }
        XCTAssertTrue(try eligible("long-press", ["x": 100, "y": 200, "duration": 0.5]))
        XCTAssertTrue(try eligible("swipe", ["fromX": 100, "fromY": 600, "toX": 100, "toY": 200]))
        XCTAssertTrue(try eligible("pinch", ["x": 150, "y": 200, "fromDistance": 80, "toDistance": 200]))
        XCTAssertFalse(try eligible("home", [:])) // Home never requires a frame for dispatch.
        XCTAssertFalse(try eligible("type", ["reference": "o1:e1", "mode": "insert", "text": "k"]))
        XCTAssertFalse(try eligible("type", ["mode": "insert", "text": "k"]))
        XCTAssertFalse(try eligible("type", ["mode": "insert", "text": "k", "fieldRect": "18,146,354,36"]))
        XCTAssertFalse(try eligible("press", ["key": "backspace"]))
    }

    func testPreviewFailureReasonSurvivesRequestedVisualComparison() throws {
        let frames = try NativeInputFrames(source: "preview_decoded_frame") {
            .init(read: { _ in throw PreviewInputFailure.idleUnverified.error },
                  verify: { _, _ in XCTFail("No frame to verify") })
        }
        let budget = NativeCaptureBudget(requestDeadline: ProcessInfo.processInfo.systemUptime + 2)
        XCTAssertThrowsError(try frames.capture(budget: budget) { throw NativeInputFrames.stale }) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.code, "stale_observation")
            XCTAssertEqual(failure?.result?["previewFrameFailureReason"] as? String, "idle_unverified")
            XCTAssertEqual(failure?.possiblyExecuted, false)
            XCTAssertEqual(failure?.requiresObservation, true)
        }
        XCTAssertEqual(frames.reads.failures, 1)
    }
}
