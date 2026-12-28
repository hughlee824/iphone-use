import XCTest
@testable import IPhoneUseCore

final class TaskObservationGapTests: XCTestCase {
    private func route() throws -> TaskController {
        try TaskController(entry: .local, fields: ["goal": "Read the catalog", "route": ["Catalog"]])
    }

    private func gap(_ host: TaskHarness, _ index: Int, kind: TaskFrame.MissingTree,
                     foreground: String? = nil) -> TaskFrame {
        let source = host.frame(index)
        var frame = TaskFrame(observation: source.observation, screen: source.screen, display: source.display,
                              bundle: nil, digest: source.digest, elements: [])
        frame.partial = true
        frame.missingTree = kind
        frame.reportedForeground = foreground
        return frame
    }

    private func refusal(_ extra: TaskReply = [:]) -> TaskReply {
        let facts: TaskReply = ["sourceObservationID": "o1", "rejectedObservationID": "o2",
                                "controlAvailable": true, "sessionClosing": false]
        return ["ok": false, "outcome": "not_dispatched", "error": ["code": "target_region_changed"],
                "result": facts.merging(extra) { _, new in new }]
    }

    func testRefusalWithoutATreeUsesOnlyNewCoordinates() throws {
        let host = try TaskHarness()
        let first = host.frame(1, [TaskHarness.row("Catalog", 200)])
        let last = host.frame(4, [TaskHarness.row("New", 120), TaskHarness.row("Books", 300, ref: "e2")])
        host.replies = try [
            host.reply(first), refusal(), host.reply(gap(host, 2, kind: .guardImage, foreground: "test.reader")),
            host.reply(host.frame(3, [TaskHarness.row("Catalog", 500, ref: "e4")])),
            host.reply(last, source: "o3")
        ]
        let result = try host.continuous(route())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "batch-inspect", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, 522)
        XCTAssertEqual(result["automaticReplayAllowed"] as? Bool, false)
    }

    func testDifferentForegroundDisplayOrInterruptedReadCannotRebind() throws {
        for index in 0...3 {
            let host = try TaskHarness()
            let first = host.frame(1, [TaskHarness.row("Catalog", 200)])
            var missing = gap(host, 2, kind: .guardImage, foreground: index == 0 ? "another" : nil)
            if index == 1 { missing.interrupted = true }
            var rejected = try host.reply(missing)
            if index == 2 {
                var body = try XCTUnwrap(rejected["taskFrame"] as? TaskReply)
                body["display"] = "two"
                rejected["taskFrame"] = body
            }
            host.replies = try [host.reply(first), refusal(index == 3 ? ["sessionClosing": true] : [:]), rejected]
            let result = try host.continuous(route())
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "batch-inspect"])
        }
    }

    func testReadbackCannotContinueOnAnotherApp() throws {
        let host = try TaskHarness()
        let first = host.frame(1, [TaskHarness.row("Catalog", 200)])
        var other = try host.reply(host.frame(3, [TaskHarness.row("Catalog", 200)]))
        var body = try XCTUnwrap(other["taskFrame"] as? TaskReply)
        body["bundle"] = "test.different"
        other["taskFrame"] = body
        host.replies = try [host.reply(first), refusal(), host.reply(gap(host, 2, kind: .guardImage)), other]
        let result = try host.continuous(route())
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "batch-inspect", "observe"])
    }

    func testChangedRootGetsOneReadWithoutReissuingTheAction() throws {
        for repeated in [false, true] {
            let host = try TaskHarness()
            let start = host.frame(1, [TaskHarness.row("Catalog", 200)])
            let after = host.frame(2, [TaskHarness.row("Catalog", 200)], body: 32)
            let ready = host.frame(4, [TaskHarness.row("Books", 120), TaskHarness.row("Maps", 300, ref: "e2")])
            let next = repeated ? gap(host, 4, kind: .changingRoot) : ready
            host.replies = try [host.reply(start), host.reply(after, source: "o1"),
                                host.reply(gap(host, 3, kind: .changingRoot)), host.reply(next)]
            let result = try host.continuous(route())
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "observe"])
            XCTAssertEqual(result["ok"] as? Bool, !repeated)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, repeated)
        }
    }

    func testCandidateVisibilityLossRefreshesEvidenceOnlyOnceWithoutInput() throws {
        for lostAgain in [false, true] {
            let host = try TaskHarness()
            let start = host.frame(1, [TaskHarness.row("Catalog", 200)])
            let same = host.frame(2, [TaskHarness.row("Catalog", 200)], body: 32)
            let changed = host.frame(4, [TaskHarness.row("One", 120), TaskHarness.row("Two", 300, ref: "e2")])
            let last = lostAgain ? gap(host, 4, kind: .unavailableCandidates) : changed
            host.replies = try [host.reply(start), host.reply(same, source: "o1"),
                                host.reply(gap(host, 3, kind: .unavailableCandidates)), host.reply(last)]
            let result = try host.continuous(route())
            XCTAssertEqual(result["ok"] as? Bool, !lostAgain)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, lostAgain)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "observe"])
        }
    }

    func testLaunchReadbackIsBoundedAndNeverOpensTheAppTwice() throws {
        for mode in ["ready", "missing", "foreign", "interrupt"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let task = try TaskController(entry: .delegated, fields: ["goal": "Read", "app": "Library"])
            let origin = host.frame(1)
            let start = TaskFrame(observation: "o1", screen: origin.screen, display: origin.display,
                                  bundle: "reader.source", digest: origin.digest, elements: [])
            let target = "test.reader"
            var first = gap(host, 2, kind: .changingRoot, foreground: mode == "foreign" ? "other" : target)
            first.interrupted = mode == "interrupt"
            var ack = try host.reply(first, source: "o1", facts: ["bundleId": target])
            ack["ok"] = true
            ack["outcome"] = "completed"
            ack["error"] = nil
            let last = mode == "ready" ? host.frame(4) : gap(host, 4, kind: .changingRoot)
            host.replies = try [host.reply(start), ack, host.reply(gap(host, 3, kind: .unavailableCandidates)),
                                host.reply(last)]
            planner.decisions = [TaskDecision(steps: [], note: "Ready", outcome: .answer, sources: ["o4"])]
            let result = try host.continuous(task, planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, mode == "ready", mode)
            let extra = ["missing", "ready"].contains(mode) ? ["observe", "observe"] : []
            XCTAssertEqual(host.calls, ["batch-inspect", "task-open"] + extra, mode)
            XCTAssertEqual(planner.contexts.count, mode == "ready" ? 1 : 0, mode)
        }
    }

    func testFailedCaptureAfterReleaseOnlyReplacesObservationAndStillNeedsTheDestination() throws {
        let faults: [TaskReply] = [[:], ["contactReleaseQueued": false], ["transportStatus": "uncertain"],
                                   ["controlAvailable": false], ["sessionClosing": true], ["cleanup": [:]],
                                   ["afterObservationID": "o2"], ["sourceObservationID": "other"]]
        for (index, fault) in (faults + [[:]]).enumerated() {
            let host = try TaskHarness(), row = TaskHarness.row("Catalog", 200)
            let facts: TaskReply = ["sourceObservationID": "o1", "transportStatus": "sent",
                                    "contactReleaseQueued": true, "controlAvailable": true, "sessionClosing": false]
            let receipt: TaskReply = ["ok": false, "outcome": "unknown",
                                      "error": ["code": "native_input_unacknowledged"],
                                      "result": facts.merging(fault) { _, value in value },
                                      "observation": ["ok": false, "error": "capture failed"]]
            let changed = host.frame(3, [TaskHarness.row("Books", 120), TaskHarness.row("Maps", 300, ref: "e2")])
            let next = index == 0 ? changed : host.frame(3, [row])
            host.replies = try [host.reply(host.frame(1, [row])), receipt, host.reply(next),
                                host.reply(host.frame(4, [row]))]
            let result = try host.continuous(route())
            XCTAssertEqual(result["ok"] as? Bool, index == 0)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, index != 0)
            let reads = index == 0 ? 1 : (fault.isEmpty ? 2 : 0)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"] + Array(repeating: "observe", count: reads))
        }
    }

    func testOnlyReportedReadFailuresWithinTheApplicationPermitRecovery() {
        let facts: TaskReply = ["axStatus": "unavailable", "axScope": "application",
                                "axErrorCode": "observation_service_failed",
                                "axReadDiagnostics": ["firstFailure": ["stage": "ax.root_after"]]]
        XCTAssertEqual(TaskFrame.MissingTree(metadata: facts), .changingRoot)
        for stage in ["ax.candidates", "ax.candidate_visibility", "ax.keyboard_visibility"] {
            var transient = facts
            transient["axReadDiagnostics"] = ["firstFailure": ["stage": stage]]
            XCTAssertEqual(TaskFrame.MissingTree(metadata: transient), .unavailableCandidates)
            transient["sourceBundleId"] = "other"
            XCTAssertNil(TaskFrame.MissingTree(metadata: transient))
        }
        for override in [["axApplicationBundleId": "other"], ["readingLease": "old"],
                         ["axScope": "system"], ["axErrorCode": "timeout"], ["axStatus": "available"]] {
            XCTAssertNil(TaskFrame.MissingTree(metadata: facts.merging(override) { _, value in value }))
        }
        XCTAssertNil(TaskFrame.MissingTree(metadata: ["axErrorCode": "permission_denied"]))
    }
}
