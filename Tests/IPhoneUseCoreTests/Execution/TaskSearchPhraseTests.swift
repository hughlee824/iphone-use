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

    func testReleasedQueryDoesNotTapACompletionOrAddSeparators() throws {
        for role in ["search_field", "text_field", "text_view"] {
            for echo in ["", "SilverCloud", "Silver Clouds", phrase] {
                let host = try TaskHarness(), planner = TaskPlannerStub()
                func screen(_ index: Int, _ value: String) -> TaskFrame {
                    var field = TaskHarness.row("Search", 60, role: role, value: value, focused: true)
                    field.identity = index == 1 ? "one" : "other"
                    var page = host.frame(index, [field, suggestion(phrase, top: index == 1 ? 180 : 260)])
                    page.inputKeyboard = SystemKeyboard(pinyin: true, choices: [], searchAction: true)
                    page.keyboard = true
                    return page
                }
                let release = ["keyboardReleaseQueued": true]
                host.replies = try [
                    host.reply(screen(1, "")),
                    host.reply(screen(2, echo), source: "o1", facts: release),
                    host.reply(host.frame(3, [TaskHarness.row("Results", 212)]), source: "o2", facts: release)
                ]
                let control = try TaskController(entry: .delegated, fields: ["goal": "Search " + phrase])
                let route = try TaskRoute(["queries": [phrase]])
                control.routeReady = PreparedRoute(stop: {}, prepare: { route })
                planner.decisions = [TaskDecision(steps: [], note: "Review", outcome: .answer)]
                let report = try host.continuous(control, planner: planner)
                XCTAssertEqual(report["ok"] as? Bool, true)
                XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
                XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, [phrase])
                XCTAssertEqual(host.fields.last?["key"] as? String, "return")
                XCTAssertEqual(planner.contexts.count, 1)
            }
        }
    }

    func testNewEditIsThePlannersTextEvenWhenSimilarToThePriorOne() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let update = "Silver  Cloud"
        let release = ["keyboardReleaseQueued": true]
        let control = try TaskController(entry: .delegated, fields: ["goal": "Filter the list"])
        let route = try TaskRoute(["queries": [phrase], "live": true])
        control.routeReady = PreparedRoute(stop: {}, prepare: { route })
        let command = try TaskStep(["op": "query", "text": update, "before": "SilverCloud", "submit": false])
        planner.decisions = [TaskDecision(steps: [command], note: "Edit", outcome: .act),
                             TaskDecision(steps: [], note: "Read", outcome: .answer)]
        host.replies = try [
            host.reply(host.frame(1, [editor("")])),
            host.reply(host.frame(2, [editor("SilverCloud")]), source: "o1", facts: release),
            host.reply(host.frame(3, [editor(update)]), source: "o2", facts: release)
        ]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "type"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, [phrase, update])
        XCTAssertEqual(host.fields.last?["mode"] as? String, "replace")
    }

    func testUnknownWriteIsNotRetriedAfterAChangedEcho() throws {
        let host = try TaskHarness()
        host.replies = try [host.reply(host.frame(1, [editor("")])),
                            host.reply(host.frame(2, [editor("SilverClou")]), source: "o1",
                                       facts: ["keyboardReleaseQueued": false])]
        let report = try host.run([["op": "query", "text": phrase]])
        XCTAssertEqual(report["inputUnresolved"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["text"] as? String, phrase)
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
