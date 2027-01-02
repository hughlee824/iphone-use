import XCTest
@testable import IPhoneUseCore

final class TaskSearchRecoveryTests: XCTestCase {
    private func entry(_ top: CGFloat) -> TaskElement { TaskHarness.row("Search", top, role: "button") }
    private func field(_ value: String) -> TaskElement {
        TaskHarness.row("Search", 60, role: "search_field", ref: "e2", value: value, focused: true)
    }
    private func refusal(_ extra: TaskReply = [:]) -> TaskReply {
        let facts: TaskReply = ["sourceObservationID": "o1", "rejectedObservationID": "o2",
                                "sessionClosing": false, "controlAvailable": true]
        return ["ok": false, "outcome": "not_dispatched", "error": ["code": "target_region_changed"],
                "result": facts.merging(extra) { _, new in new }]
    }

    private func query() throws -> TaskController {
        try TaskController(entry: .local, fields: ["goal": "Find a guide", "queries": ["guide"], "live": true])
    }

    func testLocalSearchCanRebindTheSameFocusedEditorAfterKeyboardLayoutMoves() throws {
        let host = try TaskHarness()
        var original = field("")
        original.identity = "same"
        var source = host.frame(1, [original])
        source.axLease = "current"
        let page = TaskPage(source, result: [:])
        for change in ["layout", "lease", "nonempty", "identity", "focus"] {
            var moved = TaskHarness.row("Search", 620, role: "search_field", ref: "e9",
                                        value: change == "nonempty" ? "x" : "", focused: change != "focus")
            moved.identity = ["identity", "lease"].contains(change) ? "other" : "same"
            var next = host.frame(2, [moved])
            next.axLease = ["nonempty", "lease"].contains(change) ? "new" : "current"
            let fresh = TaskPage(next, result: [:])
            XCTAssertEqual(try fresh.reboundSearchField(original, from: page)?.ref,
                           ["layout", "lease"].contains(change) ? "e9" : nil, change)
        }
    }

    func testAlreadyFocusedSearchAfterRefusalUsesTheNewFieldWithoutAnotherTap() throws {
        let host = try TaskHarness()
        var ready = host.frame(2, [field("")])
        ready.stable = false
        ready.partial = true
        host.replies = try [
            host.reply(host.frame(1, [entry(75)])), refusal(), host.reply(ready),
            host.reply(host.frame(3, [field("guide")]), source: "o2")
        ]
        let result = try host.continuous(query())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
    }

    func testKnownNonDispatchCanContinueOnKeyboardOnlyAfterEntryFocusOrEdit() throws {
        for phase in ["entry", "focus", "edit"] {
            let host = try TaskHarness()
            let field = TaskHarness.row("Search", 60, role: "search_field", value: "", focused: phase == "edit")
            let initial = host.frame(1, [phase == "entry" ? entry(67) : field])
            var fresh = host.frame(2)
            fresh.keyboard = true
            fresh.partial = true
            host.replies = try [
                host.reply(initial), refusal(), host.reply(fresh),
                host.reply(host.frame(3), source: "o2", facts: ["keyboardReleaseQueued": true])
            ]
            let result = try host.continuous(query())
            XCTAssertEqual(result["ok"] as? Bool, true, phase)
            XCTAssertEqual(host.calls, ["batch-inspect", phase == "edit" ? "type" : "tap", "batch-inspect", "type"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
            let attempts = try XCTUnwrap(result["stepAttempts"] as? [TaskReply])
            XCTAssertEqual(attempts.last?["sent"] as? Int, 1)
        }
    }

    func testNonDispatchedEditCanRefocusOnTheCurrentObservation() throws {
        let host = try TaskHarness()
        let moved = TaskHarness.row("Search", 210, role: "search_field", ref: "e4", value: "")
        let draft = TaskHarness.row("Draft", 400, role: "text_view", value: "keep", focused: true)
        var changed = host.frame(2, [draft, moved])
        changed.keyboard = true
        host.replies = try [
            host.reply(host.frame(1, [field("")])), refusal(), host.reply(changed),
            host.reply(host.frame(3, [field("")]), source: "o2", facts: ["contactReleaseQueued": true]),
            host.reply(host.frame(4, [field("guide")]), source: "o3", facts: ["keyboardReleaseQueued": true])
        ]
        let result = try host.continuous(query())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "batch-inspect", "tap", "type"])
        XCTAssertEqual(host.fields.first { $0["y"] != nil }?["y"] as? CGFloat, moved.center.y)
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertEqual(host.fields.last?["text"] as? String, "guide")
    }

    func testRefusedVisualEntryContinuesFromTheNewUnfocusedSearchBar() throws {
        let host = try TaskHarness()
        let line = TaskLine(text: "Search library", box: CGRect(x: 40, y: 60, width: 170, height: 22))
        var collapsed = TaskHarness.row("", 108, role: "text_field", ref: "e4", value: "Search library")
        collapsed.state = "unknown"
        collapsed.identity = "bar"
        host.replies = try [
            host.reply(host.frame(1, lines: [line])), refusal(), host.reply(host.frame(2, [collapsed])),
            host.reply(host.frame(3, [field("")]), source: "o2", facts: ["contactReleaseQueued": true]),
            host.reply(host.frame(4, [field("guide")]), source: "o3")
        ]
        let result = try host.continuous(query())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "batch-inspect", "tap", "type"])
        guard host.calls.count == 5 else { return }
        XCTAssertEqual(host.fields[1]["y"] as? CGFloat, line.box.midY)
        XCTAssertEqual(host.fields[3]["reference"] as? String, "o2")
        XCTAssertEqual(host.fields[3]["y"] as? CGFloat, collapsed.center.y)
        XCTAssertEqual(host.fields[4]["reference"] as? String, "o3")
    }

    func testFreshResponderIsEvidenceEvenWithHiddenKeysAndSameBody() throws {
        let host = try TaskHarness()
        host.replies = try [
            host.reply(host.frame(1, [entry(75)], body: 40)),
            host.reply(host.frame(2, [field("")], body: 40), source: "o1"),
            host.reply(host.frame(3, [field("guide")], body: 40), source: "o2")
        ]
        let result = try host.continuous(query())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
    }

    func testMovedEntryIsRecomputedOnlyAfterNonDispatch() throws {
        let host = try TaskHarness()
        var editor = host.frame(3, [field("")])
        editor.keyboard = true
        host.replies = try [
            host.reply(host.frame(1, [entry(75)])), refusal(), host.reply(host.frame(2, [entry(445)])),
            host.reply(editor, source: "o2"), host.reply(host.frame(4, [field("guide")]), source: "o3")
        ]
        let result = try host.continuous(query())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "batch-inspect", "tap", "type"])
        XCTAssertEqual(host.fields[3]["reference"] as? String, "o2")
        XCTAssertEqual(host.fields[3]["y"] as? CGFloat, 467)
        XCTAssertEqual(host.fields[4]["reference"] as? String, "o3")
    }

    func testExplicitEditIsNotReplacedByHistoryAutocompleteOrMatchingEditorContents() throws {
        for value in ["", "guide", "different"] {
            let host = try TaskHarness()
            let key = TaskHarness.row("Search", 630, role: "key", ref: "e4")
            let title = TaskHarness.row("guide", 240, role: "text", ref: "e3")
            let rows = [field(value), key, title]
            host.replies = try [
                host.reply(host.frame(1, rows)),
                host.reply(host.frame(2, rows), source: "o1", facts: ["keyboardReleaseQueued": true]),
                host.reply(host.frame(3, [field("guide")]), source: "o2", facts: ["keyboardReleaseQueued": true])
            ]
            let control = try TaskController(entry: .local, fields: [
                "goal": "Read", "queries": ["guide"], "before": value
            ])
            let result = try host.continuous(control)
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
            XCTAssertEqual(host.fields[1]["text"] as? String, "guide")
            XCTAssertEqual(host.fields[1]["mode"] as? String, value.isEmpty ? "insert" : "replace")
            XCTAssertEqual(host.fields.last?["key"] as? String, "return")
        }
    }

    func testNoSecondEntryWithLostControlOrUncertainInput() throws {
        for condition in 0...2 {
            let host = try TaskHarness()
            var facts: TaskReply = [:]
            if condition == 0 { facts["contactReleaseQueued"] = true }
            if condition == 1 { facts["transportStatus"] = "sent" }
            if condition == 2 { facts["controlAvailable"] = false }
            let updated = host.frame(2, [entry(250)])
            host.replies = try [
                host.reply(host.frame(1, [entry(145)])), refusal(facts), host.reply(updated),
                ["ok": true, "ticket": UUID().uuidString]
            ]
            let result = try host.continuous(query())
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(host.calls.filter { $0 == "tap" }.count, 1)
            XCTAssertFalse(host.calls.contains("type"))
            if condition < 2 { XCTAssertEqual(result["inputUnresolved"] as? Bool, true) }
        }
    }
}
