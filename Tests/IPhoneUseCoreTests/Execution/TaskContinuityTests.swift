import XCTest
@testable import IPhoneUseCore

final class TaskContinuityTests: XCTestCase {
    private func stamp(_ sequence: Int, format: Int, extra: TaskReply = [:]) -> TaskReply {
        var metadata: TaskReply = [
            "captureSource": "preview_decoded_frame", "previewFrameSequence": sequence,
            "previewObservationGeometry": "4:\(format):rot0", "previewDecoderOrientationEpoch": 2,
            "displayRotation": "rot0", "nativeRotation": "rot0", "deviceID": "device",
            "screenshotWidth": 960, "screenshotHeight": 2_000, "pointScale": 2.0,
            "captureID": UUID().uuidString, "captureStartedUptime": Double(sequence),
            "previewFrameCompletedUptime": Double(sequence) + 0.03
        ]
        metadata.merge(extra) { _, new in new }
        return metadata
    }

    func testOnlyNewFullFramesOnTheOriginalSurfaceCanSpanAFormatChange() throws {
        let origin = stamp(10, format: 5)
        let first = try XCTUnwrap(TaskReadingSurface(metadata: origin))
        let next = try XCTUnwrap(TaskReadingSurface(metadata: stamp(14, format: 7)))
        XCTAssertTrue(next.follows(first))
        XCTAssertFalse(first.follows(next))
        XCTAssertFalse(first.follows(first))
        let invalid: [TaskReply] = [
            ["deviceID": "other"], ["previewDecoderOrientationEpoch": 3], ["nativeRotation": "rot90"],
            ["previewObservationGeometry": "5:7:rot0"], ["previewObservationGeometry": "4:3:rot0"],
            ["previewObservationGeometry": "4:7:rot90"], ["previewObservationGeometry": "4:+7:rot0"],
            ["previewDecoderOrientationEpoch": true], ["previewDecoderOrientationEpoch": NSNull()],
            ["screenshotHeight": 1_000], ["pointScale": 3.0], ["captureSource": "instruments_screenshot"],
            ["captureID": try XCTUnwrap(origin["captureID"])], ["previewFrameSequence": 10],
            ["captureStartedUptime": 9.0], ["previewFrameCompletedUptime": 8.0]
        ]
        for change in invalid {
            let candidate = TaskReadingSurface(metadata: stamp(14, format: 7, extra: change))
            XCTAssertNotEqual(candidate?.follows(first), true)
        }
    }

    func testReadingBindingStillRequiresPreviewOwnerAndCurrentLease() throws {
        let host = try TaskHarness()
        var first = host.frame(1)
        first.preview = "live"
        first.previewOwner = "origin"
        first.geometry = "4:3:rot0"
        first.readingSurface = TaskReadingSurface(metadata: stamp(1, format: 3))
        var second = host.frame(2)
        second.visualLease = "lease"
        second.preview = first.preview
        second.previewOwner = first.previewOwner
        second.geometry = "4:6:rot0"
        second.readingSurface = TaskReadingSurface(metadata: stamp(4, format: 6))
        XCTAssertTrue(first.acceptsReading(second, lease: "lease"))
        XCTAssertFalse(first.acceptsReading(second, lease: "new"))
        second.previewOwner = "replaced"
        XCTAssertFalse(first.acceptsReading(second, lease: "lease"))
        second.previewOwner = first.previewOwner
        second.preview = "new"
        XCTAssertFalse(first.acceptsReading(second, lease: "lease"))
        second.preview = first.preview
        first.readingSurface = nil
        XCTAssertFalse(first.acceptsReading(second, lease: "lease"))
    }

    private func editor(_ value: String?, identity: String = "field", ref: String = "e1") -> TaskElement {
        var item = TaskHarness.row("Search", value == nil ? 145 : 80, role: "search_field",
                                   ref: ref, value: value, focused: value != nil)
        item.identity = identity
        return item
    }

    private func filter() throws -> TaskController {
        try TaskController(entry: .local, fields: ["goal": "Filter for Green Lane",
                                                   "queries": ["Green Lane"], "live": true])
    }

    func testReleasedFocusGoesToTheKeyboardWithoutLookingForAnotherEditor() throws {
        for rows in [[], [editor(nil)], [editor("", identity: "different", ref: "e7")]] {
            let host = try TaskHarness()
            host.replies = try [
                host.reply(host.frame(1, [editor(nil)])),
                host.reply(host.frame(2, rows), source: "o1", facts: ["contactReleaseQueued": true]),
                host.reply(host.frame(3), source: "o2", facts: ["keyboardReleaseQueued": true])
            ]
            let result = try host.continuous(filter())
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
            XCTAssertEqual(host.fields.last?["text"] as? String, "Green Lane")
        }
    }

    func testUncertainFocusNeverRepeatsTheTap() throws {
        let host = try TaskHarness()
        host.replies = try [host.reply(host.frame(1, [editor(nil)])),
                            host.reply(host.frame(2, [editor(nil)]), source: "o1")]
        let result = try host.continuous(filter())
        XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
    }

    func testDelegateUsesTheFreshFocusedSearchWhenExpansionReplacesTheOldBar() throws {
        for empty in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Filter for Green Lane"])
            controller.routeReady = PreparedRoute(stop: {}, prepare: {
                try TaskRoute(["queries": ["Green Lane"], "live": true])
            })
            let fresh = editor(empty ? "" : "Saved filter", identity: "expanded", ref: "e7")
            let typed = editor("Green Lane", identity: "expanded", ref: "e7")
            host.replies = try [
                host.reply(host.frame(1, [editor(nil)])),
                host.reply(host.frame(2, [fresh]), source: "o1", facts: ["contactReleaseQueued": true]),
                host.reply(host.frame(3, [typed]), source: "o2", facts: ["keyboardReleaseQueued": true])
            ]
            planner.decisions = [TaskDecision(steps: [], note: "Review", outcome: .answer, sources: ["o3"])]
            let reply = try host.continuous(controller, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
            XCTAssertEqual(planner.contexts.count, 1)
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
            XCTAssertEqual(host.fields.last?["mode"] as? String, empty ? "insert" : "replace")
        }
    }

    func testPreflightWithoutReplacementCanReobserveOnlyWithZeroInput() throws {
        for unsafe in [false, true] {
            let host = try TaskHarness()
            var facts: TaskReply = ["sourceObservationID": "o1", "controlAvailable": true, "sessionClosing": false]
            if unsafe { facts["charactersQueued"] = 1 }
            let refusal: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                      "error": ["code": "stale_observation"]]
            host.replies = try [host.reply(host.frame(1, [editor("")])), refusal,
                                host.reply(host.frame(2, [editor("", ref: "e9")])),
                                host.reply(host.frame(3, [editor("Green Lane")]), source: "o2")]
            let result = try host.continuous(filter())
            XCTAssertEqual(result["ok"] as? Bool, !unsafe)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"] + (unsafe ? [] : ["observe", "type"]))
            if !unsafe { XCTAssertEqual(host.fields.last?["reference"] as? String, "o2:e9") }
        }
    }
}
