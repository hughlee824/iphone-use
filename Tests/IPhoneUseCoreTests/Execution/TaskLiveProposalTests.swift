import XCTest
@testable import IPhoneUseCore

final class TaskLiveProposalTests: XCTestCase {
    private func field(_ value: String, owner: String = "one") -> TaskElement {
        var editor = TaskHarness.row("Search", 55, role: "search_field", value: value, focused: true)
        editor.identity = owner
        return editor
    }

    func testNewResultCannotSuppressSubmissionAfterClipboardRestoration() throws {
        for old in [false, true] {
            let host = try TaskHarness()
            let planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Find moss"])
            controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["moss"]]) })
            let marker = TaskHarness.row("No matches", 270, role: "text", ref: "e2")
            let typed = [field("moss"), marker]
            let origin = host.frame(1, old ? [field(""), marker] : [field("")])
            var finish = host.frame(3, typed, lines: [TaskLine(text: marker.label, box: marker.box)])
            finish.stable = old
            let paste: TaskReply = ["transactionID": UUID().uuidString, "ownershipConfirmed": true,
                                    "sourceObservationID": "o1", "writeUncertain": false, "restorePending": true]
            var done = try host.reply(finish, source: "o2", facts: ["pasteboardRestoreAcknowledged": true])
            done["ok"] = true
            done["outcome"] = "completed"
            done["error"] = nil
            host.replies = try [
                host.reply(origin), host.reply(host.frame(2, typed), source: "o1", facts: ["pasteboard": paste]), done
            ]
            let result = TaskHarness.row("Search", 70, role: "search_field", value: "moss")
            host.replies.append(try host.reply(host.frame(4, [result, marker]), source: "o3"))
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
            let reply = try host.continuous(controller, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "text-finish", "press"])
            XCTAssertEqual(controller.issued, ["moss"])
        }
    }

    func testNativeResultNeedsTheRightEditorAndQueryButNoSecondSource() throws {
        let host = try TaskHarness()
        let marker = TaskHarness.row("No results", 290, role: "static_text", ref: "e2")
        let origin = TaskPage(host.frame(1, [field("")]), result: [:])
        var frame = host.frame(2, [field("moss"), marker])
        frame.partial = true
        frame.stable = false
        let result = TaskPage(frame, result: [:])
        let other = TaskPage(host.frame(3, [field("moss", owner: "other"), marker]), result: [:])
        XCTAssertTrue(TaskLiveResults.appeared(since: origin, on: result, query: "moss"))
        XCTAssertFalse(TaskLiveResults.appeared(since: origin, on: result, query: "Moss"))
        XCTAssertFalse(TaskLiveResults.appeared(since: origin, on: other, query: "moss"))
        XCTAssertFalse(TaskLiveResults.appeared(since: result, on: result, query: "moss"))
    }

    func testExplicitLiveQueryDoesNotPressReturnOrRunOCR() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Find moss"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["moss"], "live": true]) })
        let marker = TaskHarness.row("No matches", 270, role: "text", ref: "e2")
        let typed = host.frame(2, [field("moss"), marker])
        host.replies = try [host.reply(host.frame(1, [field("")])), host.reply(typed, source: "o1")]
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.reads, 0)
        XCTAssertEqual(controller.issued, ["moss"])
    }

    func testResultArrivingDuringRestoreIsEvidenceOnly() throws {
        for mode in ["arrived", "other", "loading", "stale", "unstable", "wrong", "noPixels"] {
            let host = try TaskHarness()
            let planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Find moss"])
            controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["moss"]]) })
            let message = TaskHarness.row("No results", 275, role: "text", ref: "e2")
            let origin = host.frame(1, [field("")] + (mode == "stale" ? [message] : []))
            let entered = host.frame(2, [field("moss")])
            let owner = mode == "other" ? "changed" : "one"
            var rows = [field(mode == "wrong" ? "other" : "moss", owner: owner), message]
            if mode == "loading" {
                rows.append(TaskHarness.row("", 138, role: "progress_indicator", ref: "e3"))
            }
            let lines = [TaskLine(text: message.label, box: message.box)]
            var finish = host.frame(3, rows, lines: mode == "noPixels" ? [] : lines)
            finish.stable = mode != "unstable"
            let paste: TaskReply = ["transactionID": UUID().uuidString, "ownershipConfirmed": true,
                                    "sourceObservationID": "o1", "writeUncertain": false, "restorePending": true]
            var restored = try host.reply(finish, source: "o2", facts: ["pasteboardRestoreAcknowledged": true])
            restored["ok"] = true
            restored["outcome"] = "completed"
            restored["error"] = nil
            host.replies = try [
                host.reply(origin), host.reply(entered, source: "o1", facts: ["pasteboard": paste]), restored
            ]
            host.replies.append(try host.reply(host.frame(4), source: "o3", facts: ["keyboardReleaseQueued": true]))
            let live = ["arrived", "unstable", "noPixels"].contains(mode)
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: live ? .answer : .blocked)]
            let result = try host.continuous(controller, planner: planner)
            let steps = try XCTUnwrap(result["steps"] as? [TaskReply])
            XCTAssertEqual(steps.contains { $0["progress"] as? String == "live_search_result" }, live, mode)
            XCTAssertEqual(result["ok"] as? Bool, live, mode)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "text-finish", "press"], mode)
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o3", mode)
        }
    }

    func testPositiveFilterNeedsACountAndAnActualResultBelowIt() throws {
        let host = try TaskHarness()
        let heading = TaskHarness.row("3 results", 145, role: "heading", ref: "e2")
        let item = TaskHarness.row("Fern and moss", 255, ref: "e3")
        let editor = field("moss")
        for elements in [[editor, heading], [editor, item], [editor, heading, TaskHarness.row("moss", 200)]] {
            XCTAssertNil(TaskLiveResults(TaskPage(host.frame(1, elements), result: [:]), query: "moss"))
        }
        let frame = host.frame(2, [editor, heading, item])
        XCTAssertNotNil(TaskLiveResults(TaskPage(frame, result: [:]), query: "moss"))
    }

    func testCurrentImageIsSharedOnlyOnTheThreadThatAlreadyReceivedIt() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read"])
        let frame = host.frame(1)
        let page = try TaskPage(frame, result: XCTUnwrap(host.reply(frame)["result"] as? TaskReply))
        var first: TaskReply = [:]
        XCTAssertEqual(try controller.reviewImages(page, context: &first).map(\.encoded.data), [Data([1])])
        var next: TaskReply = [:]
        XCTAssertTrue(try controller.reviewImages(page, context: &next).isEmpty)
        XCTAssertEqual(next["imageAlreadyProvided"] as? Bool, true)
        let fresh = try TaskController(entry: .delegated, fields: ["goal": "Read"])
        XCTAssertEqual(try fresh.reviewImages(page, context: &first).map(\.encoded.data), [Data([1])])
    }

    func testReviewHistorySendsOnlyAdditionsAndUpdatedEvidence() throws {
        var history = TaskReviewHistory()
        let source: TaskReply = ["observation": "o1", "lines": ["Trees"]]
        var input: TaskReply = ["actions": [["op": "tap"]], "evidence": [source]]
        try history.update(&input)
        XCTAssertEqual((input["actions"] as? [TaskReply])?.count, 1)
        var second: TaskReply = ["actions": [["op": "tap"], ["op": "swipe"]], "evidence": [source]]
        try history.update(&second)
        XCTAssertEqual(second["priorEvidence"] as? [String], ["o1"])
        XCTAssertEqual((second["actions"] as? [TaskReply])?.first?["op"] as? String, "swipe")
        XCTAssertTrue(try XCTUnwrap(second["evidence"] as? [TaskReply]).isEmpty)
        var extra = source
        extra["lines"] = ["Trees", "Plants"]
        var late: TaskReply = ["actions": [["op": "tap"], ["op": "swipe"]], "evidence": [extra]]
        try history.update(&late)
        XCTAssertEqual((late["evidence"] as? [TaskReply])?.count, 1)
        XCTAssertTrue(try XCTUnwrap(late["actions"] as? [TaskReply]).isEmpty)
    }

    func testLongReviewsAppendOnlyNewRecordsAndKeepTheWholePendingPlan() throws {
        var history = TaskReviewHistory()
        let plan = [["op": "read"], ["op": "navigate"]]
        let records = (1...60).map { ["observation": "o\($0)"] }
        var first: TaskReply = ["completed": records, "reading": records, "remaining": plan]
        try history.update(&first)
        var next: TaskReply = ["completed": records + [["observation": "o61"]], "reading": records,
                               "remaining": plan]
        try history.update(&next)
        XCTAssertEqual(next["priorCompletedCount"] as? Int, 60)
        XCTAssertEqual(next["priorReadingCount"] as? Int, 60)
        XCTAssertEqual(next["completed"] as? [[String: String]], [["observation": "o61"]])
        XCTAssertEqual(next["remaining"] as? [[String: String]], plan)
        XCTAssertTrue(try XCTUnwrap(next["reading"] as? [TaskReply]).isEmpty)
    }

    func testLateEvidenceKeepsItsSourceWithoutGrowingCheckpointBudget() throws {
        let host = try TaskHarness()
        var local = TaskEvidence()
        var delegated = TaskEvidence(delegated: true)
        for index in 1...22 {
            let page = TaskPage(host.frame(index, [TaskHarness.row("Row \(index)", 190)], body: 32), result: [:])
            local.collect(page, vision: nil, terms: [])
            delegated.collect(page, vision: nil, terms: [])
        }
        XCTAssertTrue(local.truncated)
        XCTAssertEqual(local.pages.count, 16)
        XCTAssertFalse(delegated.truncated)
        XCTAssertEqual(delegated.pages.last?["observation"] as? String, "o22")
        XCTAssertEqual(delegated.pages.last?["lines"] as? [String], ["Row 22"])
    }
}
