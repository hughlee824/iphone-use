import XCTest
@testable import IPhoneUseCore

final class TaskNavigationFallbackTests: XCTestCase {
    func testSearchResultPolicyOnlyAfterDelegatedReturnRelease() throws {
        func policy(task: Bool, released: Bool = true, status: String = "sent", adaptive: Bool = true)
            throws -> KeyboardObservationPolicy {
            let action = try DeviceAction(operation: "press", request: [
                "reference": "o4", "key": "return", "searchSubmission": true, "expectedText": "books",
                "taskSearchReturn": task, "includeTaskFrame": true
            ], allowScreenText: true)
            let plan = ActionObservationPlan(operation: "press", action: action,
                facts: ["keyboardReleaseQueued": released, "transportStatus": status],
                preview: nil, source: nil, options: nil, standard: true, editor: nil)
            return plan.keyboardPolicy(adaptive: adaptive)
        }
        XCTAssertEqual(try policy(task: true), .searchResult)
        XCTAssertEqual(try policy(task: false), .settled)
        XCTAssertEqual(try policy(task: true, released: false), .settled)
        XCTAssertEqual(try policy(task: true, status: "uncertain"), .settled)
        XCTAssertEqual(try policy(task: true, adaptive: false), .settled)
    }

    func testExpiredSearchPreviewTakesOneFreshObservation() throws {
        var reads = 0
        func read() -> CapturedObservation {
            reads += 1
            return CapturedObservation(nodes: [], metadata: [:], screenshot: Data([42]))
        }
        let search = KeyboardObservationPolicy.searchResult
        XCTAssertNil(try search.afterPreview(elapsed: 0.4, read: read))
        XCTAssertNil(try KeyboardObservationPolicy.settled.afterPreview(elapsed: 2, read: read))
        let fresh = try XCTUnwrap(search.afterPreview(elapsed: 1.5, read: read))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(fresh.screenshot, Data([42]))
        XCTAssertEqual(fresh.stabilityReceipt?["stable"] as? Bool, false)
        XCTAssertEqual(fresh.stabilityReceipt?["automaticReplayAllowed"] as? Bool, false)
    }

    func testOnlyDelegatedTapsAskForRecovery() throws {
        for delegated in [false, true] {
            let host = try TaskHarness()
            let planner = TaskPlannerStub()
            let goal = "Check the library"
            let controller = try TaskController(entry: delegated ? .delegated : .local,
                fields: delegated ? ["goal": goal] : ["goal": goal, "route": ["Library"]])
            if delegated {
                controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Library"]]) })
                planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
            }
            let titles = [TaskHarness.row("Books", 250), TaskHarness.row("Magazines", 310, ref: "e2")]
            host.replies = try [host.reply(host.frame(1, [TaskHarness.row("Library", 201)])),
                                host.reply(host.frame(2, titles), source: "o1")]
            let output = try host.continuous(controller, planner: delegated ? planner : nil)
            XCTAssertEqual(output["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
            XCTAssertEqual(host.fields.last?["taskNavigationReceipt"] as? Bool, delegated ? true : nil)
        }
    }

    func testTransitionBudgetCannotWeakenHomeReadingOrInputChecks() {
        let unavailable = "preview_unavailable"
        let allowed = TaskNavigationFallback.eligible
        XCTAssertTrue(allowed(.tap, .receipt, 1.5, unavailable))
        XCTAssertFalse(allowed(.tap, .receipt, 0.5, unavailable))
        XCTAssertFalse(allowed(.tap, .receipt, .infinity, unavailable))
        XCTAssertFalse(allowed(.tap, .full, 2, unavailable))
        XCTAssertFalse(allowed(.home, .receipt, 2, unavailable))
        XCTAssertFalse(allowed(.swipe, .reading, 2, unavailable))
        XCTAssertFalse(allowed(.tap, .receipt, 2, "preview_pixel_mismatch"))
    }

    func testOnlyAnExpiredDelegatedReadingPreviewCanSkipAnotherNativeStabilityWindow() {
        let expired = TaskNavigationFallback.reading
        XCTAssertTrue(expired(true, .reading, 1.5, "preview_unavailable"))
        XCTAssertFalse(expired(false, .reading, 1.5, "preview_unavailable"))
        XCTAssertFalse(expired(true, .receipt, 1.5, "preview_unavailable"))
        XCTAssertFalse(expired(true, .reading, 0.4, "preview_unavailable"))
        XCTAssertFalse(expired(true, .reading, 1.5, "reading_in_motion"))
        XCTAssertFalse(expired(true, .reading, 1.5, "preview_pixel_mismatch"))
    }

    func testFreshEvidenceNeverReportsStabilityOrBorrowsPreviewData() throws {
        let result = try XCTUnwrap(TaskNavigationFallback.capture(elapsed: 1.5) {
            CapturedObservation(nodes: [], metadata: ["captureSource": "coredevice_screenshot"], screenshot: Data([4]))
        })
        XCTAssertEqual(result.screenshot, Data([4]))
        XCTAssertEqual(result.metadata["captureSource"] as? String, "coredevice_screenshot")
        XCTAssertNil(result.metadata["previewGeneration"])
        XCTAssertEqual(result.stabilityReceipt?["stable"] as? Bool, false)
        XCTAssertEqual(result.stabilityReceipt?["automaticReplayAllowed"] as? Bool, false)
        XCTAssertNil(try TaskNavigationFallback.capture(elapsed: 2) { throw IPhoneUseError("capture_timeout", "") })
        XCTAssertThrowsError(try TaskNavigationFallback.capture(elapsed: 2) {
            throw IPhoneUseError("task_cancelled", "")
        })
    }
}
