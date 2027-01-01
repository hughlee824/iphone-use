import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class TaskResultViewTests: XCTestCase {
    private let lease = UUID().uuidString
    private var context: ScreenContext {
        let screen = ScreenRect(CGRect(x: 0, y: 0, width: 390, height: 844))
        return ScreenContext(screen: screen, scope: screen, orientation: 1, keyboardCount: 0)
    }

    private func pixels(_ source: String) throws -> CapturedObservation {
        let metadata: TaskReply = [
            "captureSource": source, "backend": "apple-native", "displayRotation": "rot0", "displayID": UInt64(1),
            "sessionGeneration": "session", "screenContext": try jsonObject(JSONEncoder().encode(context))
        ]
        return CapturedObservation(nodes: [], metadata: metadata, screenshot: Data([1, 2, 3]))
    }

    func testVisualDecisionUsesOnlyPixelsBothBeforeAndAfterPreviewFallback() throws {
        for preview in [true, false] {
            var calls: [String] = []
            let view = TaskResultView.choice(lease)
            func receipt(_ source: String) throws -> CapturedObservation {
                try view.capture(pixels: {
                    calls.append(source)
                    return try pixels(source)
                }, controls: {
                    XCTFail("AX must not hold up delivery of the screen")
                    throw TaskPlan.invalid
                })
            }
            let frame = try NativeStandaloneObservation.capture(bind: { true }, preview: { _ in
                if !preview { throw PreviewSampleClient.unavailable }
                return try receipt("preview_decoded_frame")
            }, native: { try receipt("instruments_screenshot") }, checkCancellation: {}, invalidate: {})
            XCTAssertEqual(calls, [preview ? "preview_decoded_frame" : "instruments_screenshot"])
            let projection = try TaskFrame.project(frame, id: "o3")
            XCTAssertTrue(projection.visual)
            XCTAssertEqual(projection.visualReview, true)
            XCTAssertTrue(projection.elements.isEmpty)
            XCTAssertNil(projection.bundle)
            XCTAssertTrue(projection.partial)
            XCTAssertFalse(projection.stable)
            XCTAssertNil(frame.metadata["readingLease"])
            XCTAssertEqual((frame.metadata["axCollection"] as? TaskReply)?["activeRead"] as? Bool, false)
            let host = try TaskHarness()
            XCTAssertTrue(host.frame(1).acceptsReading(projection, lease: lease))
            XCTAssertFalse(host.frame(1).acceptsReading(projection, lease: UUID().uuidString))
            let cache = ObservationCache(directory: host.folder)
            let result = try cache.store(frame)
            XCTAssertEqual(result["refs"] as? String, "evidence")
            XCTAssertEqual(cache.currentID, "o1")
            XCTAssertNil(cache.entries.last?.inputID)
        }
    }

    func testBothPlannersReuseTheSubmissionViewForALiteralRewrite() throws {
        let host = try TaskHarness()
        let steps = try TaskRoute(["queries": ["cloud", "cloud forest"]]).compile()
        for entry in [TaskEntry.local, .delegated] {
            let controller = try TaskController(entry: entry, fields: ["goal": "Compare two searches"])
            let run = try host.execution(controller.plan, planner: nil, evidence: nil, cancelled: { false })
            run.controller = controller
            run.pending = steps
            XCTAssertEqual(run.resultView(after: steps[0]), .controls)
            XCTAssertNil(run.resultView(after: steps[1]))
        }
    }

    func testKnownRewriteNeedsControlsExactlyOnce() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Compare two searches"])
        controller.standalone = true
        let run = try host.execution(controller.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = controller
        let steps = try TaskRoute(["queries": ["cloud", "cloud forest"]]).compile()
        run.pending = steps
        XCTAssertEqual(run.resultView(after: steps[0]), .controls)
        XCTAssertNil(run.resultView(after: steps[1]))
        run.pending = try TaskRoute(["queries": ["cloud"], "target": "Cloud atlas"]).compile()
        XCTAssertEqual(run.resultView(after: steps[0]), .controls)
        controller.criteria.scopeTitle = "Collection"
        XCTAssertNil(run.resultView(after: steps[0]))
        var reads = 0
        let frame = try TaskResultView.controls.capture(pixels: {
            XCTFail("Do not capture a duplicate screenshot after a paired observation")
            throw TaskPlan.invalid
        }, controls: {
            reads += 1
            return try pixels("instruments_screenshot")
        })
        XCTAssertEqual(reads, 1)
        XCTAssertNil(frame.metadata["reviewLease"])
    }

    func testOnlyTheSubmittedTaskCanRequestAResultSurface() throws {
        let base: TaskReply = [
            "reference": "o4", "key": "return", "searchSubmission": true, "expectedText": "forest",
            "taskSearchReturn": true, "includeTaskFrame": true
        ]
        func action(_ change: TaskReply) throws -> DeviceAction {
            try DeviceAction(operation: "press", request: base.merging(change) { _, new in new }, allowScreenText: true)
        }
        let flags: TaskReply = ["taskVisualChoice": true, "taskReviewLease": lease]
        let choice = try action(flags)
        XCTAssertEqual(choice.resultView, .choice(lease))
        XCTAssertNil(try action(["taskVisualChoice": true]).resultView)
        XCTAssertNil(try action(["taskVisualChoice": true, "taskReviewLease": ""]).resultView)
        XCTAssertEqual(try action(["taskResultControls": true]).resultView, .controls)
        var plain = flags
        plain["taskSearchReturn"] = false
        XCTAssertNil(try action(plain).resultView)
        plain["includeTaskFrame"] = false
        XCTAssertNil(try action(plain).resultView)
        let pending = ActionObservationPlan(operation: "press", action: choice,
            facts: ["transportStatus": "sent"], preview: nil, source: nil, options: nil, standard: true, editor: nil)
        XCTAssertEqual(pending.keyboardPolicy(adaptive: true), .settled)
    }

    func testVisualSearchUsesNavigationWindowAndUnchangedSparseCutoff() throws {
        let binding = PreviewObservationBinding(identity: ("phone", "session"), previewGeneration: "live",
            geometry: "1:1:rot0", lease: "media", context: context, rotation: "rot0")
        let request = try XCTUnwrap(PreviewTapRequest(keyboardAt: 12, binding: binding, ignoring: nil,
                                                      resultSurface: true))
        var copy = try JSONDecoder().decode(PreviewTapRequest.self, from: JSONEncoder().encode(request))
        XCTAssertTrue(copy.validFloor)
        XCTAssertEqual(copy.earliestFirstPacket, 12.4)
        XCTAssertEqual(copy.candidateDeadline(started: 12, cutoff: 14, hasFrame: false), 12.9)
        copy.searchReceipt = nil
        XCTAssertFalse(copy.validFloor)
        let plain = try XCTUnwrap(PreviewTapRequest(keyboardAt: 12, binding: binding, ignoring: nil))
        XCTAssertTrue(plain.validFloor)
        XCTAssertEqual(plain.earliestFirstPacket, 12)
    }
}
