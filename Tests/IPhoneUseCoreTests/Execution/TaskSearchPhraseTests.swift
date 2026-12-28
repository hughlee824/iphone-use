import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskSearchPhraseTests: XCTestCase {
    private let phrase = "Silver Cloud"

    private func editor(_ value: String, identity: String = "one") -> TaskElement {
        var element = TaskHarness.row("Search", 61, role: "search_field", value: value, focused: true)
        element.identity = identity
        return element
    }

    private func suggestion(_ label: String, top: CGFloat = 180) -> TaskElement {
        var row = TaskHarness.row(label, top, ref: "e2")
        row.identity = "option"
        row.searchCaption = TaskSearchCaption(
            glyph: ScreenRect(CGRect(x: 25, y: top + 5, width: 23, height: 20)),
            title: ScreenRect(CGRect(x: 56, y: top + 5, width: 122, height: 20)))
        return row
    }

    private func first(_ host: TaskHarness) -> TaskFrame {
        let keys = ["ABC", "DEF", "GHI"].enumerated().map {
            TaskHarness.row($0.element, 660, role: "key", ref: "e\($0.offset + 3)")
        }
        return host.frame(1, [editor(""), TaskHarness.row("Forecast", 215, ref: "e2")] + keys)
    }

    private func receipt(_ host: TaskHarness, _ frame: TaskFrame, _ flags: TaskReply = [:]) throws -> TaskReply {
        let facts: TaskReply = ["keyboardReleaseQueued": true, "charactersQueued": phrase.utf8.count,
                                "textMode": "insert", "textInputMethod": "ascii-hid"]
        return try host.reply(frame, source: "o1", facts: facts.merging(flags) { _, new in new })
    }

    private func run(_ host: TaskHarness, text: String? = nil, literal: Bool = false,
                     label: String? = nil, blocked: Bool = false) throws -> TaskReply {
        let query = text ?? phrase
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Search for " + query])
        var route = try TaskRoute(["queries": [query]])
        route.criteria.literalInput = literal
        route.criteria.searchLabel = label
        controller.routeReady = PreparedRoute(stop: {}, prepare: { [route] in route })
        let planner = TaskPlannerStub()
        planner.decisions = [TaskDecision(steps: [], note: "Review", outcome: blocked ? .blocked : .answer)]
        return try host.continuous(controller, planner: planner)
    }

    func testJoinedWordsDoNotActivateAnAppCompletion() throws {
        for label in [nil, "Search", "Search in folder"] {
            let host = try TaskHarness()
            let initial = host.frame(1, [editor("")])
            let field = editor("SilverCloud")
            var typed = host.frame(2, [field, suggestion(phrase)])
            typed.partial = true
            typed.keyboard = true
            let later = host.frame(3, [field, suggestion(phrase, top: 270)])
            host.replies = try [host.reply(initial), receipt(host, typed), host.reply(later)]
            let result = try run(host, label: label, blocked: true)
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(host.calls.filter { $0 != "observe" }, ["batch-inspect", "type"])
            XCTAssertFalse(host.calls.contains("tap"))
        }
    }

    func testCorrectMissingSpaceInPlaceOnlyOnReviewAndSubmitSeparately() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let field = editor("SilverCloud")
        let typed = host.frame(2, [field, suggestion(phrase)])
        let changed = host.frame(3, [field, suggestion("Silver Clouds"), suggestion(phrase, top: 280)])
        let corrected = host.frame(4, [editor(phrase), suggestion(phrase)])
        let results = host.frame(5, [TaskHarness.row("Clouds", 190, ref: "e4")])
        let facts: TaskReply = ["keyboardReleaseQueued": true, "charactersQueued": 13, "textMode": "replace",
                                "textInputMethod": "ascii-hid", "editingShortcutQueued": true]
        host.replies = try [
            host.reply(first(host)), receipt(host, typed), host.reply(changed),
            host.reply(corrected, source: "o3", facts: facts),
            host.reply(results, source: "o4", facts: ["keyboardReleaseQueued": true])
        ]
        let query = try TaskStep(["op": "query", "text": phrase], continuous: true)
        planner.decisions = [
            TaskDecision(steps: [query], note: "Restore the space", outcome: .act),
            TaskDecision(steps: [], note: "Read result", outcome: .answer)
        ]
        let control = try TaskController(entry: .delegated, fields: ["goal": "Find " + phrase])
        let plan = try TaskRoute(["queries": [phrase]])
        control.routeReady = PreparedRoute(stop: {}, prepare: { plan })
        let result = try host.continuous(control, planner: planner)
        let input = try XCTUnwrap(planner.contexts.first?["queryContinuation"] as? TaskReply)
        XCTAssertEqual(input["canCorrectSpelling"] as? Bool, true)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe", "type", "press"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, [phrase, "Silver  Cloud"])
        XCTAssertEqual(host.fields.compactMap { $0["mode"] as? String }, ["insert", "replace"])
        XCTAssertEqual(host.fields.last?["expectedText"] as? String, phrase)
        XCTAssertEqual(host.fields.last?["key"] as? String, "return")
    }

    func testOnlyMissingSeparatorsAreRepaired() {
        XCTAssertEqual(TaskSearchKeys.repair("River Park Trail", joined: "RiverPark Trail"), "River  Park Trail")
        XCTAssertEqual(TaskSearchKeys.repair("River Park Trail", joined: "River ParkTrail"), "River Park  Trail")
    }

    func testWrongOrUncertainEchoNeverRetypesOrSubmits() throws {
        for mode in ["missing", "mixed", "different", "held", "short", "changed", "duplicate", "plain", "literal",
                     "focus", "shortcut"] {
            let host = try TaskHarness()
            let typed = mode == "missing" ? "SilverClou" : "SilverCloud"
            let field = editor(typed, identity: mode == "different" ? "other" : "one")
            var row = suggestion(mode == "changed" ? "Silver Clouds" : phrase)
            if mode == "plain" { row.searchCaption = nil }
            let rows = [field, row] + (mode == "duplicate" ? [suggestion(phrase, top: 260)] : [])
            let flags: TaskReply = ["keyboardReleaseQueued": mode != "held", "focusTapQueued": mode == "focus",
                                    "editingShortcutQueued": mode == "shortcut",
                                    "charactersQueued": mode == "short" ? 2 : phrase.utf8.count]
            host.replies = try [host.reply(first(host)), receipt(host, host.frame(2, rows), flags),
                                host.reply(host.frame(3, rows))]
            let result = try run(host, text: mode == "mixed" ? "Cloud-99" : nil, literal: mode == "literal",
                                 blocked: true)
            XCTAssertEqual(result["ok"] as? Bool, false, mode)
            let visible = ["changed", "duplicate", "plain"].contains(mode)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, !visible, mode)
            XCTAssertEqual(host.calls.filter { $0 != "observe" }, ["batch-inspect", "type"], mode)
            XCTAssertLessThanOrEqual(host.calls.count, 3)
            let paste = ["mixed", "literal"].contains(mode)
            XCTAssertEqual(host.fields.dropFirst().first?["textMethod"] as? String, paste ? "paste" : nil)
        }
    }

    func testPhraseComparisonPreservesSymbolsLettersAndSpacing() {
        XCTAssertTrue(TaskSearchPhrase.joined("NorthWind", matches: "North Wind"))
        XCTAssertTrue(TaskSearchPhrase.joined("NorthWind Bay", matches: "North Wind Bay"))
        XCTAssertFalse(TaskSearchPhrase.joined("NorthW indBay", matches: "North Wind Bay"))
        for text in ["NorthWind", "North  Wind", "North Wing", "north Wind", " North Wind",
                     "North Wind ", "North-Wind", "North W1nd", "North Ω", "North\tWind"] {
            XCTAssertFalse(TaskSearchPhrase.joined("NorthWind", matches: text), text)
        }
    }
}
