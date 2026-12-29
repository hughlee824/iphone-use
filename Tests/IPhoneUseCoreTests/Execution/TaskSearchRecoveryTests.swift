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
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2:e2")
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
        XCTAssertEqual(host.fields[4]["reference"] as? String, "o3:e2")
    }

    func testRefusedSuggestionRequiresSameEditorAndFreshMatchingRow() throws {
        for condition in 0...3 {
            let host = try TaskHarness()
            func suggestions(_ index: Int) -> TaskFrame {
                var search = field(index == 2 && condition == 1 ? "changed" : "")
                search.identity = index == 2 && condition == 2 ? "other" : "same"
                let title = index == 2 && condition == 3 ? "different" : "guide"
                let row = TaskHarness.row(title, index == 2 ? 230 : 160, role: "text", ref: "e3")
                let key = TaskHarness.row("Search", 600, role: "key", ref: "e4")
                return host.frame(index, [search, row, key], lines: [TaskLine(text: title, box: row.box)])
            }
            let heading = TaskHarness.row("guide", 78, role: "text")
            let result = host.frame(3, [heading, TaskHarness.row("Details", 440, ref: "e5")],
                                    lines: [TaskLine(text: "guide", box: heading.box)])
            host.replies = try [
                host.reply(suggestions(1)), refusal(), host.reply(suggestions(2)),
                host.reply(result, source: "o2")
            ]
            if condition != 0 { host.replies[3] = ["ok": true, "ticket": UUID().uuidString] }
            let controller = try TaskController(entry: .local, fields: ["goal": "Read", "queries": ["guide"]])
            let output = try host.continuous(controller)
            XCTAssertEqual(output["ok"] as? Bool, condition == 0)
            XCTAssertEqual(host.calls.filter { $0 == "tap" }.count, condition == 0 ? 2 : 1)
            XCTAssertFalse(host.calls.contains("type") || host.calls.contains("press"))
            if condition == 0 {
                XCTAssertEqual(host.fields[3]["reference"] as? String, "o2")
                XCTAssertEqual(host.fields[1]["y"] as? CGFloat, 182)
                XCTAssertEqual(host.fields[3]["y"] as? CGFloat, 252)
            }
        }
    }

    func testSuggestionConfirmsFromQueryWithoutWaitingForScreenReplacement() throws {
        let host = try TaskHarness()
        let title = TaskHarness.row("guide", 240, role: "text", ref: "e3")
        let key = TaskHarness.row("Search", 630, role: "key", ref: "e4")
        let source = host.frame(1, [field(""), title, key], body: 80)
        let updated = host.frame(2, [field("guide"), title, key], body: 80)
        let done = TaskHarness.row("Search", 65, role: "search_field", value: "guide")
        host.replies = try [host.reply(source), host.reply(updated, source: "o1"),
                            host.reply(host.frame(3, [done, title], body: 80))]
        let task = try TaskController(entry: .local, fields: ["goal": "Find", "queries": ["guide"]])
        let output = try host.continuous(task)
        XCTAssertEqual(output["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe"])
        XCTAssertEqual(task.issued, ["guide"])
    }

    func testNoSecondEntryWithChangedScopeOrUncertainInput() throws {
        for condition in 0...4 {
            let host = try TaskHarness()
            var facts: TaskReply = [:]
            if condition == 0 { facts["focusTapQueued"] = true }
            if condition == 1 { facts["transportStatus"] = "sent" }
            if condition == 2 { facts["controlAvailable"] = false }
            var items = [entry(250)]
            if condition == 3 { items.append(TaskHarness.row("Search files", 355, role: "button", ref: "e5")) }
            var updated = host.frame(2, items)
            if condition == 4 { updated.interrupted = true }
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
