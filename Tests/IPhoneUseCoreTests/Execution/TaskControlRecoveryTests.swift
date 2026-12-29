import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskControlRecoveryTests: XCTestCase {
    private func controller(live: Bool = false) throws -> TaskController {
        let task = try TaskController(entry: .delegated, fields: ["goal": "Search for leaf"])
        task.standalone = true
        let route = try TaskRoute(["queries": ["leaf"], "live": live])
        task.routeReady = PreparedRoute(stop: {}, prepare: { route })
        return task
    }

    private var planner: TaskPlannerStub {
        let result = TaskPlannerStub()
        result.decisions = [TaskDecision(steps: [], note: "Reviewed results", outcome: .answer)]
        return result
    }

    private func editor(_ value: String, active: Bool = true, ref: String = "e1") -> TaskElement {
        var field = TaskHarness.row("Search", 56, role: "search_field", ref: ref, value: value, focused: active)
        field.identity = "editor"
        return field
    }

    private let lost: TaskReply = [
        "controlAvailable": false, "sessionClosing": false, "hidState": "disconnected",
        "controlErrorCode": "native_hid_disconnected"
    ]

    private func interruption(_ reply: TaskReply, _ kind: String) -> TaskReply {
        var response = reply
        response["id"] = "lost"
        response["session"] = "example"
        var facts = response["result"] as? TaskReply ?? [:]
        facts.merge(lost) { _, new in new }
        facts["taskControlLoss"] = kind
        response["result"] = facts
        return response
    }

    private func recovery(_ reply: TaskReply, matching: Bool = true) throws -> TaskReply {
        var response = reply
        response["id"] = "restore"
        response["session"] = "example"
        var result = try XCTUnwrap(reply["result"] as? TaskReply)
        result["taskControlRecovery"] = [
            "interruptedRequest": "lost", "replaced": true, "surfaceMatched": matching, "inputReportsSent": 0
        ] as TaskReply
        response["result"] = result
        return response
    }

    func testSubmitInterruptedAfterReleaseNeedsFreshResultsAndNeverResubmits() throws {
        for change in ["ok", "focus", "missing", "mismatch", "borrowed", "held"] {
            let host = try TaskHarness(), task = try controller()
            task.standalone = change != "borrowed"
            let hit = TaskHarness.row("Leaf handbook", 240, ref: "e3")
            let field = editor("leaf", active: false)
            let results = [field, hit]
            let fresh = change == "missing" ? [field] : change == "focus" ? [editor("leaf"), hit] : results
            let facts = ["keyboardReleaseQueued": change != "held"]
            host.replies = try [
                host.reply(host.frame(1, [editor("leaf")])),
                interruption(host.reply(host.frame(2, results), source: "o1", facts: facts), "released"),
                recovery(host.reply(host.frame(3, fresh)), matching: change != "mismatch"),
                host.reply(host.frame(4, fresh))
            ]
            let result = try host.continuous(task, planner: planner, start: nil)
            XCTAssertEqual(result["ok"] as? Bool, change == "ok", change)
            XCTAssertEqual(task.issued.contains("leaf"), change == "ok", change)
            XCTAssertEqual(host.calls.filter { $0 != "observe" }, ["press"], change)
            if change == "borrowed" || change == "held" {
                XCTAssertEqual(host.calls, ["observe", "press"])
            } else {
                let read = try XCTUnwrap(host.fields.dropFirst(2).first)
                XCTAssertEqual(read["restoreTaskControl"] as? String, "lost")
                XCTAssertEqual(read["reference"] as? String, "o2")
            }
        }
    }

    func testPreDispatchLossResolvesOnlyOnTheNewEditorReference() throws {
        let host = try TaskHarness(), task = try controller(live: true)
        let failure: TaskReply = ["ok": false, "outcome": "not_dispatched",
                                  "error": ["code": "native_control_unavailable"]]
        host.replies = try [
            host.reply(host.frame(1, [editor("")])),
            interruption(failure, "refused"),
            recovery(host.reply(host.frame(2, [editor("", ref: "e4")]))),
            host.reply(host.frame(3, [editor("leaf", ref: "e6")]), source: "o2")
        ]
        let outcome = try host.continuous(task, planner: planner, start: nil)
        XCTAssertEqual(outcome["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe", "type", "observe", "type"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2:e4")
    }

    func testFinishOwnedPasteBeforeReconnectingEvenOnDelayedEcho() throws {
        let token = UUID().uuidString
        let board: TaskReply = ["transactionID": token, "ownershipConfirmed": true, "writeUncertain": false,
                                "restorePending": true, "sourceObservationID": "o1"]
        let facts: TaskReply = ["pasteboard": board, "pasteShortcutQueued": true, "keyboardReleaseQueued": true]
        let host = try TaskHarness(), task = try controller(live: true)
        var finish = try host.reply(host.frame(4, [editor("leaf")]), source: "o3",
                                    facts: ["pasteboardRestoreAcknowledged": true])
        finish["ok"] = true
        finish["error"] = nil
        finish["outcome"] = "completed"
        var early = host.frame(2)
        early.stable = false
        host.replies = try [
            host.reply(host.frame(1, [editor("")])),
            interruption(host.reply(early, source: "o1", facts: facts), "finishPaste"),
            host.reply(host.frame(3, [editor("leaf")])),
            interruption(finish, "restored"),
            recovery(host.reply(host.frame(5, [editor("leaf")])))
        ]
        let outcome = try host.continuous(task, planner: planner, start: nil)
        XCTAssertEqual(outcome["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe", "type", "observe", "text-finish", "observe"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
        XCTAssertEqual(host.fields.last?["restoreTaskControl"] as? String, "lost")
        XCTAssertEqual(host.fields.compactMap { $0["transaction"] as? String }, [token])
    }

    func testDirectPasteReconnectsAfterReleaseWithoutReplayingOrRestoring() throws {
        let board: TaskReply = ["transactionID": UUID().uuidString, "ownershipConfirmed": true, "writeUncertain": false,
                                "policy": "replace", "restorePending": false, "sourceObservationID": "o1"]
        let facts: TaskReply = ["pasteboard": board, "pasteShortcutQueued": true, "keyboardReleaseQueued": true]
        let host = try TaskHarness(), task = try controller(live: true)
        host.replies = try [
            host.reply(host.frame(1, [editor("")])),
            interruption(host.reply(host.frame(2, [editor("leaf")]), source: "o1", facts: facts), "released"),
            recovery(host.reply(host.frame(3, [editor("leaf")])))
        ]
        let outcome = try host.continuous(task, planner: planner, start: nil)
        XCTAssertEqual(outcome["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe", "type", "observe"])
        XCTAssertEqual(host.fields.last?["restoreTaskControl"] as? String, "lost")
    }

    func testNoPreDispatchRecoveryForConflictingReceipts() {
        let reply: TaskReply = ["ok": false, "outcome": "not_dispatched",
                                "error": ["code": "native_control_unavailable"]]
        for key in ["focusTapQueued", "transportStatus", "pasteboard", "afterObservationID", "charactersQueued",
                    "cleanup", "writeUncertain", "keyboardReleaseQueued", "sessionClosing"] {
            var facts = lost
            facts[key] = true
            XCTAssertNil(TaskControlLoss("type", reply: reply, facts: facts), key)
        }
    }
}
