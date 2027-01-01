import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskHandoffTests: XCTestCase {
    private func route(_ fields: TaskReply) throws -> TaskController {
        try TaskController(entry: .local, fields: fields.merging(["goal": "Find\npublic material"]) { old, _ in old })
    }

    func testMultilineScopeNeverSuppliesExecutableText() throws {
        XCTAssertThrowsError(try route(["goal": "bad\0goal"]))
        XCTAssertThrowsError(try route(["queries": ["a\nb"]]))
        XCTAssertThrowsError(try route(["bounds": "local"]))
        let request = try TaskController(entry: .delegated, fields: [
            "goal": "Find a title.\nReview it.", "bounds": "Public.\nNo links."
        ])
        XCTAssertTrue(request.plan.steps.isEmpty)
        XCTAssertFalse(request.plan.goal.contains("Public"))
        XCTAssertTrue(request.plan.mayDelegate)
    }

    func testSelectAfterAmbiguityReplacesOnlyTheAmbiguousStep() throws {
        let host = try TaskHarness()
        let first = host.frame(1, [TaskHarness.row("Journal", 220), TaskHarness.row("Journal", 516, ref: "e2")])
        let token = UUID().uuidString
        host.replies = try [host.reply(first), ["ok": true, "ticket": token]]
        let result = try host.continuous(route(["route": ["Journal"], "terms": ["Hike"]]))
        XCTAssertEqual(result["ticket"] as? String, token)
        let checkpoint = try XCTUnwrap(host.fields.last?["taskCheckpoint"] as? TaskReply)
        let correction = ["op": "select", "text": "o1:e2"]
        let fields: TaskReply = ["ticket": token, "steps": [correction]]
        let resumed = try TaskController(entry: .resume, fields: fields) { _ in checkpoint }
        let last = host.frame(2, [TaskHarness.row("Hike", 400), TaskHarness.row("Title", 200, ref: "e2")])
        host.replies = try [host.reply(first), host.reply(last, source: "o1")]
        let response = try host.continuous(resumed)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o1:e2")
        XCTAssertNil(host.fields.last?["y"])
        XCTAssertEqual(host.calls.filter { $0 == "tap" }.count, 1)
        XCTAssertEqual((response["completed"] as? [TaskReply])?.count, 2)
        XCTAssertNoThrow(try TaskStep(correction))
        let invalid: TaskReply = ["ticket": token, "steps": [["op": "read"], ["op": "select", "text": "e2"]]]
        XCTAssertThrowsError(try TaskController(entry: .resume, fields: invalid) { _ in
            XCTFail("A malformed correction must not consume the ticket")
            return checkpoint
        })
    }

    func testDelayedSelectionUsesOnlyTheSelectedObjectOnItsOwnConnection() throws {
        let host = try TaskHarness()
        var button = TaskHarness.row("Summer", 215, role: "button")
        button.identity = "one"
        var old = host.frame(1, [button])
        old.axLease = "lease"
        let select = try TaskStep(["op": "select", "text": "o1:e1"])
        func resolve(_ item: TaskElement, lease: String?) throws -> TaskTarget {
            var fresh = host.frame(2, [item])
            fresh.axLease = lease
            return try TaskPage(fresh, result: [:]).selection(select, decision: old)
        }
        XCTAssertEqual(try resolve(button, lease: "lease").point.y, button.center.y)
        XCTAssertThrowsError(try resolve(button, lease: nil))
        XCTAssertThrowsError(try resolve(button, lease: "reconnected"))
        var moved = TaskHarness.row("Summer", 402, role: "button", ref: "e7")
        moved.identity = button.identity
        XCTAssertEqual(try resolve(moved, lease: "lease").point, moved.center)
        XCTAssertThrowsError(try resolve(moved, lease: "reconnected"))
        button.identity = "other"
        XCTAssertThrowsError(try resolve(button, lease: "lease"))
        var two = host.frame(3, [button, moved])
        two.axLease = "lease"
        XCTAssertEqual(try TaskPage(two, result: [:]).selection(select, decision: old).point, moved.center)
        two.axLease = "new"
        XCTAssertThrowsError(try TaskPage(two, result: [:]).selection(select, decision: old))
        button.identity = "one"
        button.disabled = true
        XCTAssertEqual(try resolve(button, lease: "lease").point, button.center)
    }

    func testContradictoryReceiptCannotLeadToRecoveryOrAnotherAction() throws {
        for key in ["focusTapQueued", "keyboardReleaseQueued", "contactReleaseQueued", "writeUncertain"] {
            let host = try TaskHarness()
            let initial = host.frame(1, [TaskHarness.row("Journal", 220)])
            host.replies = try [host.reply(initial), [
                "ok": false, "outcome": "not_dispatched", "error": ["code": "screen_changed"],
                "result": ["rejectedObservationID": "o2", key: true]
            ]]
            let result = try host.continuous(route(["route": ["Journal"]]))
            XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
            XCTAssertNil(result["ticket"])
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        }
    }

    func testSubmittedSearchLeavesOnlyTheResultStepPending() throws {
        let host = try TaskHarness()
        let field = TaskHarness.row("Search", 60, role: "search_field", value: "path", focused: true)
        let first = host.frame(1, [field])
        var result = host.frame(2, [field])
        result.keyboard = true
        let ticket = UUID().uuidString
        host.replies = try [host.reply(first), host.reply(result, source: "o1"),
                            ["ok": true, "ticket": ticket]]
        let response = try host.continuous(route(["queries": ["path"], "target": "Map"]))
        XCTAssertEqual(response["stopReason"] as? String, "task_target_missing")
        XCTAssertEqual((response["remaining"] as? [TaskReply])?.first?["op"] as? String, "choose")
        XCTAssertEqual((response["completed"] as? [TaskReply])?.count, 1)
        let saved = try XCTUnwrap(host.fields.last?["taskCheckpoint"] as? TaskReply)
        XCTAssertEqual(saved["issued"] as? [String], ["path"])
        let retry = ["op": "query", "text": "path"]
        let fields: TaskReply = ["ticket": ticket, "steps": [retry]]
        let newAction = try TaskController(entry: .resume, fields: fields) { _ in saved }
        XCTAssertEqual(newAction.plan.steps.first?.text, "path")
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "batch-inspect"])
    }

    func testOnlyAnAnswerBasedOnDeliveredEvidenceCanFinish() throws {
        let answer: TaskReply = ["steps": [], "note": "Daylight", "outcome": "answer",
                                 "replace": "all", "sources": ["o1", "o5"]]
        let text = try XCTUnwrap(String(data: jsonData(answer), encoding: .utf8))
        XCTAssertThrowsError(try TaskReview.parse(text, delivered: ["o5"]))
        let response = try TaskReview.parse(text, delivered: ["o1", "o5"])
        XCTAssertEqual(response.outcome, .answer)
        XCTAssertEqual(response.sources, ["o1", "o5"])
    }

    func testDistinctRowsIgnoreAXAliasesAndOverlappingScreens() throws {
        let host = try TaskHarness()
        let plan = try route(["terms": ["Guide"], "minimum": 2])
        let step = try XCTUnwrap(plan.plan.steps.first)
        XCTAssertEqual(step.minimum, 2)
        var found = TaskReadCondition(step)
        for (idx, term) in ["Field guide", "Field guide", "City guide"].enumerated() {
            let item = TaskHarness.row(term, CGFloat(idx * 80 + 240))
            let copy = TaskHarness.row(term + ", more", CGFloat(idx * 80 + 240), ref: "e2")
            let frame = host.frame(idx + 1, [item, copy])
            let page = TaskPage(frame, result: [:])
            let image = TaskVision(lines: [TaskLine(text: term + " OCR", box: item.box)],
                                   body: Data(), header: Data(), height: 844)
            found.scan(page, image: image)
            XCTAssertEqual(found.ready, idx == 2)
        }
        XCTAssertThrowsError(try TaskStep(step.value))
        XCTAssertThrowsError(try route(["terms": ["a", "b"], "minimum": 2]))
    }
}
