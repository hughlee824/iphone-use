import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskSearchContinuityTests: XCTestCase {
    private func editor(_ value: String?, key: String = "field", ref: String = "e1") -> TaskElement {
        var item = TaskHarness.row("Filter", 102, role: "search_field", ref: ref, value: value, focused: value != nil)
        item.identifier = "native-search"
        item.identity = key
        return item
    }

    func testGenericSearchPrefixCanBeSatisfiedAcrossLanguages() throws {
        let host = try TaskHarness()
        let heading = TaskHarness.row("Rechercher", 45, role: "heading", ref: "e2")
        let tab = TaskHarness.row("Rechercher", 758, role: "tab", ref: "e3")
        let scope = TaskHarness.row("Search folder", 355, role: "button", ref: "e4")
        let field = editor(nil)
        let steps = try TaskRoute(["route": ["Search"], "queries": ["leaf"]]).compile()
        var narrowed = TaskCriteria()
        narrowed.scopeTitle = "Journal"
        func count(_ rows: [TaskElement], criteria: TaskCriteria = TaskCriteria(), partial: Bool = false) -> Int {
            var frame = host.frame(1, rows)
            frame.partial = partial
            let page = TaskPage(frame, result: [:])
            return page.scopedSteps(steps, criteria: criteria).count
        }
        XCTAssertEqual(count([heading, field, tab]), 1)
        var placeholder = field
        placeholder.value = "Titles, authors or dates"
        XCTAssertEqual(count([heading, placeholder, tab]), 1)
        placeholder.state = "nonempty"
        XCTAssertEqual(count([heading, placeholder, tab]), 2)
        XCTAssertEqual(count([heading, field], criteria: narrowed), 2)
        XCTAssertEqual(count([heading, field], partial: true), 2)
        XCTAssertEqual(count([heading, field, scope]), 2)
        XCTAssertEqual(count([heading, field, editor(nil, key: "second", ref: "e5")]), 2)
        XCTAssertEqual(count([heading, editor("old")]), 2)
        XCTAssertEqual(count([heading, tab]), 2)
        XCTAssertEqual(count([field, tab]), 2)
    }

    private func pasted(_ host: TaskHarness, change: String) throws -> [TaskReply] {
        let token = UUID().uuidString
        var start = host.frame(1, [editor("")])
        start.axLease = "old"
        var receipt = editor(change == "value" ? "other" : "leaf", ref: "e4")
        if change == "element" { receipt.identity = "different" }
        if change == "name" { receipt.identifier = "different" }
        if change == "focus" { receipt.focused = false }
        let other = change == "conflict" ? [editor("", key: "other")] : (change == "second" ? [editor(nil)] : [])
        var page = host.frame(2, [receipt] + other)
        if change == "display" || change == "app" {
            page = TaskFrame(observation: page.observation, screen: page.screen,
                             display: change == "display" ? "two" : page.display,
                             bundle: change == "app" ? "another.app" : page.bundle,
                             digest: page.digest, elements: page.elements)
        }
        page.axLease = change == "absent" ? nil : (change == "finish" ? "old" : "current")
        page.partial = change == "partial"
        page.stable = change != "unstable"
        let board: TaskReply = ["restorePending": true, "writeUncertain": false,
                                "ownershipConfirmed": change != "owner", "sourceObservationID": "o1",
                                "transactionID": token]
        var facts: TaskReply = ["keyboardReleaseQueued": change != "held", "controlAvailable": true,
                                "pasteShortcutQueued": change != "shortcut"]
        if change != "keys" { facts["pasteboard"] = board }
        var end = editor(change == "changed" ? "other" : "leaf", ref: "e8")
        if change == "renamed" { end.identifier = "different" }
        var final = host.frame(3, change == "late" ? [] : [end])
        final.axLease = change == "again" ? "next" : "current"
        final.partial = change == "truncated"
        var ack = try host.reply(final, source: "o2", facts: ["pasteboardRestoreAcknowledged": true])
        ack["ok"] = true
        ack["outcome"] = "completed"
        ack["error"] = nil
        return try [host.reply(start), host.reply(page, source: "o1", facts: facts), ack]
    }

    func testNewAXLeaseCanOnlyConfirmACompletedOwnedPasteInOneMatchingNativeField() throws {
        let valid = ["none", "second", "unstable", "again", "finish"]
        for change in valid + ["value", "name", "element", "focus", "conflict", "absent", "partial",
                       "display", "app", "owner", "held", "shortcut", "keys", "changed",
                       "renamed", "truncated"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Filter for leaf"])
            let route = try TaskRoute(["queries": ["leaf"], "live": true])
            controller.routeReady = PreparedRoute(stop: {}, prepare: { route })
            host.replies = try pasted(host, change: change)
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed",
                                              outcome: valid.contains(change) ? .answer : .blocked)]
            let response = try host.continuous(controller, planner: planner)
            let finish = valid.contains(change) || ["changed", "renamed", "truncated"].contains(change)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"] + (finish ? ["text-finish"] : []), change)
            XCTAssertEqual(response["ok"] as? Bool, valid.contains(change), change)
            if finish { XCTAssertEqual(host.fields.last?["reference"] as? String, "o2", change) }
        }
    }

    func testRestoredClipboardWithMissingEditorOnlyReacquiresTheSubmissionTarget() throws {
        for live in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Search for leaf"])
            control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["leaf"]]) })
            host.replies = try pasted(host, change: "late")
            var fresh = host.frame(4, [editor("leaf", key: live ? "field" : "foreign", ref: "e8")])
            fresh.axLease = "renewed"
            host.replies.append(try host.reply(fresh))
            var result = editor("leaf")
            result.focused = false
            host.replies.append(try host.reply(host.frame(5, [result, TaskHarness.row("Match", 260)]), source: "o4"))
            planner.decisions = [TaskDecision(steps: [], note: "Review", outcome: live ? .answer : .blocked)]
            let reply = try host.continuous(control, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, live)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "text-finish", "observe"] + (live ? ["press"] : []))
            if live {
                XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
            } else {
                XCTAssertEqual(planner.contexts.first?["enteredQueries"] as? [String], ["leaf"])
            }
        }
    }

    func testNativeKeystrokesCanProveAnEditAcrossReconnectionWithoutClipboardOwnership() throws {
        for change in ["ok", "partial", "held", "wrongMode", "shortcut"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let task = try TaskController(entry: .delegated, fields: ["goal": "Filter on leaf"])
            task.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["leaf"], "live": true]) })
            var start = host.frame(1, [editor("")])
            start.axLease = "old"
            var result = host.frame(2, [editor("leaf", ref: "e9")])
            result.axLease = "renewed"
            var facts: TaskReply = ["textInputMethod": "ascii-hid", "textMode": change == "wrongMode" ? "replace"
                : "insert", "charactersQueued": change == "partial" ? 2 : 4, "keyboardReleaseQueued": change != "held"]
            if change == "shortcut" { facts["pasteShortcutQueued"] = true }
            host.replies = try [host.reply(start), host.reply(result, source: "o1", facts: facts)]
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
            let output = try host.continuous(task, planner: planner)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"], change)
            XCTAssertEqual(output["ok"] as? Bool, change == "ok")
        }
    }

    func testRefusedClipboardRestoreCannotCauseAnotherInputOrDecision() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let task = try TaskController(entry: .delegated, fields: ["goal": "Search for leaf"])
        task.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["leaf"]]) })
        host.replies = try pasted(host, change: "none")
        host.replies[2] = ["result": ["sourceObservationID": "o2", "controlAvailable": true, "sessionClosing": false],
                           "outcome": "not_dispatched", "ok": false, "error": ["code": "stale_observation"]]
        host.replies.append(try host.reply(host.frame(3, [editor("leaf")])))
        let reply = try host.continuous(task, planner: planner)
        XCTAssertTrue(planner.contexts.isEmpty)
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, true)
        XCTAssertEqual(host.calls.filter { $0 != "observe" }, ["batch-inspect", "type", "text-finish"])
    }

    func testOnlyTheRestoredCurrentObservationCanSubmitAfterAXReplacement() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Search for leaf"])
        let route = try TaskRoute(["queries": ["leaf"]])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { route })
        host.replies = try pasted(host, change: "none")
        var result = editor("leaf", ref: "e9")
        result.focused = false
        let card = TaskHarness.row("leaf example", 235, ref: "e10")
        host.replies.append(try host.reply(host.frame(4, [result, card]), source: "o3"))
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        let response = try host.continuous(controller, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "text-finish", "press"])
        XCTAssertEqual(host.fields.dropFirst().compactMap { $0["reference"] as? String }, ["o1:e1", "o2", "o3"])
        XCTAssertEqual(host.fields.last?["expectedText"] as? String, "leaf")
    }
}
