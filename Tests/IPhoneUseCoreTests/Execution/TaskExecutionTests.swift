import XCTest
@testable import IPhoneUseCore

final class TaskExecutionTests: XCTestCase {
    private let navigate: TaskReply = ["op": "navigate", "text": "Catalog"]
    private let find: TaskReply = ["op": "find", "text": "Details"]

    func testLocalSelectionCollapsesDuplicateAXAnchorsAndUsesAttachedFrames() throws {
        let host = try TaskHarness()
        let label = TaskHarness.row("Catalog", 200)
        let second = TaskHarness.row("Catalog", 200, ref: "e8")
        let detail = TaskHarness.row("Details", 140)
        let planner = TaskPlannerStub()
        host.replies = try [
            host.reply(host.frame(1, [label, second])),
            host.reply(host.frame(2, [detail, TaskHarness.row("Subject", 240)]), source: "o1")
        ]
        let reply = try host.run([navigate, find], options: ["allowCodex": true], planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o1")
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, false)
        XCTAssertEqual((reply["completed"] as? [TaskReply])?.count, 2)
        XCTAssertEqual((reply["steps"] as? [TaskReply])?.first?["outcome"] as? String, "unknown")
        XCTAssertEqual(reply["automaticReplayAllowed"] as? Bool, false)
        XCTAssertTrue(planner.contexts.isEmpty)
        XCTAssertEqual(host.reads, 0)
    }

    func testAmbiguousTargetReturnsLatestProgressAndRemainingWithoutInput() throws {
        let host = try TaskHarness()
        let origin = host.frame(1, [TaskHarness.row("Catalog", 210), TaskHarness.row("Catalog", 410, ref: "e3")])
        host.replies = [try host.reply(origin)]
        let reply = try host.run([navigate, find])
        XCTAssertEqual(reply["stopReason"] as? String, "task_ambiguous")
        XCTAssertEqual((reply["remaining"] as? [TaskReply])?.count, 2)
        XCTAssertEqual(reply["next"] as? String, "handoff")
        XCTAssertEqual(host.calls, ["batch-inspect"])
        XCTAssertNotNil(reply["observation"])
    }

    func testRejectionSentToSamePlannerWithCurrentImageAndEvidence() throws {
        let host = try TaskHarness()
        let planner = TaskPlannerStub()
        let landing = [TaskHarness.row("Details", 150), TaskHarness.row("Catalog", 240),
                       TaskHarness.row("Catalog", 440, ref: "e2")]
        host.replies = try [host.reply(host.frame(1, [TaskHarness.row("Index", 140)])),
                            host.reply(host.frame(2, landing), source: "o1")]
        let entry = try TaskStep(["op": "navigate", "text": "Index"])
        planner.decisions = [TaskDecision(steps: [entry, try TaskStep(navigate)], note: "Start"),
                             TaskDecision(steps: [try TaskStep(find)], note: "Use visible goal"),
                             TaskDecision(steps: [], note: "Review details")]
        let result = try host.run([], options: ["provider": "codex"], planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(planner.images, [Data([1]), Data([2]), Data([2])])
        XCTAssertTrue(planner.closed)
        let handoff = try XCTUnwrap(planner.contexts.dropFirst().first)
        XCTAssertNotNil(handoff["obstacle"])
        XCTAssertEqual(handoff["ax"] as? String, "obs=o2 test")
        XCTAssertEqual((handoff["completed"] as? [TaskReply])?.count, 1)
        XCTAssertEqual((handoff["remaining"] as? [TaskReply])?.count, 1)
    }

    func testUnknownDispatchStopsWithoutReplanningOrReplay() throws {
        for altered in [false, true] {
            let host = try TaskHarness()
            let planner = TaskPlannerStub()
            let start = try host.reply(host.frame(1, [TaskHarness.row("Catalog", 240)]))
            var sent = try host.reply(host.frame(2), source: "o1")
            if altered {
                sent["observation"] = ["ok": true, "result": ["observation": "o19"]] as TaskReply
            } else {
                sent["error"] = ["code": "transport_timeout"]
            }
            host.replies = [start, sent]
            let result = try host.run([navigate, find], options: ["allowCodex": true], planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
            XCTAssertTrue(planner.contexts.isEmpty)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        }
    }

    func testDisplaySwitchInvalidatesAddressesButAnAlertAloneDoesNot() throws {
        for change in ["display", "alert"] {
            let host = try TaskHarness()
            let start = host.frame(1, [TaskHarness.row("Catalog", 200)])
            var end = host.frame(2, [TaskHarness.row("Details", 310)])
            if change == "display" {
                end = TaskFrame(observation: "o2", screen: host.screen, display: "new", bundle: start.bundle,
                                digest: end.digest, elements: end.elements)
            } else { end.interrupted = true }
            host.replies = try [host.reply(start), host.reply(end, source: "o1")]
            let result = try host.run([navigate, find])
            if change == "display" {
                XCTAssertEqual(result["stopReason"] as? String, "task_context_changed")
            } else {
                XCTAssertEqual(result["ok"] as? Bool, true)
            }
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        }
    }

    func testStopAtBoundaryWhenCancelledAfterFirstInput() throws {
        let host = try TaskHarness()
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Catalog", 200)])),
            host.reply(host.frame(2, [TaskHarness.row("Details", 120), TaskHarness.row("Next", 220)]), source: "o1")
        ]
        let result = try host.run([navigate, find], cancelled: { host.calls.count >= 2 })
        XCTAssertEqual(result["stopReason"] as? String, "task_cancelled")
        XCTAssertEqual((result["actionReceipts"] as? [TaskReply])?.count, 1)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
    }
}
