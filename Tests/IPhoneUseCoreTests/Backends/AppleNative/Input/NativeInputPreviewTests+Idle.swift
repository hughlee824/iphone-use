import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeInputPreviewTests {
    func testIdleGuardScopeExcludesFieldOnlyInputAndNonCoordinateGestures() throws {
        func eligible(_ kind: String, _ fields: [String: Any]) throws -> Bool {
            var request = fields
            request["reference"] = request["reference"] ?? "o1"
            return try DeviceAction(operation: kind, request: request, allowScreenText: true).allowsIdlePreviewGuard
        }
        for kind in ["tap", "double-tap"] {
            XCTAssertTrue(try eligible(kind, ["x": 100, "y": 200]))
        }
        XCTAssertFalse(try eligible("tap", ["reference": "o1:e1"]))
        XCTAssertThrowsError(try eligible("double-tap", ["reference": "o1:e1"]))
        XCTAssertTrue(try eligible("long-press", ["x": 100, "y": 200, "duration": 0.5]))
        XCTAssertTrue(try eligible("swipe", ["fromX": 100, "fromY": 600, "toX": 100, "toY": 200]))
        XCTAssertTrue(try eligible("pinch", ["x": 150, "y": 200, "fromDistance": 80, "toDistance": 200]))
        XCTAssertFalse(try eligible("home", [:])) // Home never requires a frame for dispatch.
        XCTAssertTrue(try eligible("type", ["reference": "o1:e1", "mode": "insert", "text": "k"]))
        XCTAssertFalse(try eligible("type", ["mode": "insert", "text": "k"]))
        XCTAssertFalse(try eligible("type", ["mode": "insert", "text": "k", "fieldRect": "18,146,354,36"]))
        XCTAssertFalse(try eligible("press", ["key": "backspace"]))
    }

    func testIdleGuardMustPrecedeLiveFocusQueryAndCannotRenewClipboardGuard() throws {
        let now = ProcessInfo.processInfo.systemUptime
        let budget = NativeCaptureBudget(requestDeadline: now + 5)
        try budget.beginValidation(now: now - 2, source: "preview_frame_request")
        var checked = now - 0.1
        let frames = try NativeInputFrames(source: "preview_decoded_frame") {
            .init(read: { _ in
                .init(nodes: [], metadata: [
                    "captureStartedUptime": now - 10, "previewFrameCompletedUptime": now - 9,
                    "idleTapCheckedAt": checked, "captureID": "held"
                ], screenshot: Data())
            }, verify: { _, _ in throw PreviewSampleClient.unavailable })
        }
        func read() throws -> CapturedObservation {
            try frames.capture(budget: budget) { throw NativeInputFrames.stale }
        }
        let held = try read()
        XCTAssertNoThrow(try frames.checkLifetime(budget: budget, focusCutoff: now))
        XCTAssertThrowsError(try frames.checkLifetime(budget: budget, focusCutoff: now - 0.2))
        XCTAssertThrowsError(try frames.checkLifetime(budget: budget))
        XCTAssertThrowsError(try frames.verify(budget: budget))
        let failure = ActionFailure(code: "target_region_changed", description: "changed", possiblyExecuted: false,
                                    requiresObservation: true, rejectedCapture: held)
        XCTAssertNil(frames.checkedRejection(failure).rejectedCapture)
        var result: [String: Any] = [:]
        frames.reads.record(in: &result)
        XCTAssertEqual(result["idlePreviewReused"] as? Bool, true)
        checked = now - 1
        _ = try read()
        XCTAssertThrowsError(try frames.checkLifetime(budget: budget, focusCutoff: now)) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.code, "stale_observation")
            XCTAssertEqual(failure?.possiblyExecuted, false)
            XCTAssertEqual(failure?.requiresObservation, true)
            XCTAssertEqual(failure?.result?["previewFrameFailureReason"] as? String, "export_invalidated")
        }
        XCTAssertEqual(frames.reads.failures, 0)
        for invalid in [now - 3, now + 1, Double.nan] {
            checked = invalid
            _ = try read()
            XCTAssertThrowsError(try frames.checkLifetime(budget: budget, focusCutoff: now)) { error in
                XCTAssertNil((error as? ActionFailure)?.result?["previewFrameFailureReason"])
            }
        }
    }

    func testPreviewFailureReasonSurvivesFocusAndVisualGuardRejection() throws {
        let frames = try NativeInputFrames(source: "preview_decoded_frame") {
            .init(read: { _ in throw PreviewInputFailure.idleUnverified.error },
                  verify: { _, _ in XCTFail("No frame to verify") })
        }
        let budget = NativeCaptureBudget(requestDeadline: ProcessInfo.processInfo.systemUptime + 2)
        XCTAssertThrowsError(try NativeInputFrames.focusPayload({
            _ = try frames.capture(budget: budget) { throw NativeInputFrames.stale }
            return [:]
        }, checkCancellation: {})) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.code, "stale_observation")
            XCTAssertEqual(failure?.result?["previewFrameFailureReason"] as? String, "idle_unverified")
            XCTAssertEqual(failure?.possiblyExecuted, false)
            XCTAssertEqual(failure?.requiresObservation, true)
        }
        XCTAssertEqual(frames.reads.failures, 1)
    }
}
