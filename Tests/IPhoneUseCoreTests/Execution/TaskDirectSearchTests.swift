import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskDirectSearchTests: XCTestCase {
    private func control(literal: Bool = false) throws -> TaskController {
        let result = try TaskController(entry: .delegated, fields: ["goal": "Search for North Trail"])
        result.routeReady = PreparedRoute(stop: {}, prepare: {
            var route = try TaskRoute(["queries": ["North Trail"]])
            route.criteria.literalInput = literal
            return route
        })
        return result
    }

    private func field(_ text: String) -> TaskElement {
        TaskElement(ref: "e1", role: "search_field", label: "Search",
                    rect: ScreenRect(CGRect(x: 20, y: 60, width: 220, height: 40)),
                    value: text, focused: true, state: text.isEmpty ? "empty" : "nonempty", identity: "field")
    }

    private func editor(_ text: String) -> [TaskElement] {
        let submit = TaskElement(ref: "e2", role: "button", label: "Search",
                                 rect: ScreenRect(CGRect(x: 251, y: 60, width: 85, height: 40)))
        let row = TaskHarness.row("North Trail", 202, role: "cell", ref: "e3")
        let key = TaskHarness.row("Search", 690, role: "key", ref: "e4")
        return [field(text), submit, row, key]
    }

    func testNativeReturnWinsOverMovingSuggestionsAndInlineButton() throws {
        for existing in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try control()
            let input = existing ? "North Trail" : ""
            host.replies = [try host.reply(host.frame(1, editor(input)))]
            if !existing {
                host.replies.append(try host.reply(host.frame(2, editor("North Trail")), source: "o1",
                                                   facts: ["keyboardReleaseQueued": true]))
            }
            let results = [TaskHarness.row("Walking directions", 160)]
            let latest = existing ? "o1" : "o2"
            host.replies.append(try host.reply(host.frame(3, results), source: latest,
                                               facts: ["keyboardReleaseQueued": true]))
            planner.decisions = [TaskDecision(steps: [], note: "Directions", outcome: .answer, sources: ["o3"])]
            let reply = try host.continuous(control, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect"] + (existing ? [] : ["type"]) + ["press"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, latest)
            XCTAssertEqual(host.fields.last?["key"] as? String, "return")
            XCTAssertEqual(host.fields.last?["expectedText"] as? String, "North Trail")
            XCTAssertEqual(host.reads, 0)
            XCTAssertEqual(control.issued, ["North Trail"])
            XCTAssertFalse(control.pictures.contains { $0.id == "o1" })
            let history = try XCTUnwrap(reply["evidence"] as? [TaskReply])
            let blank = history.filter { $0["emptySearchBeforeInput"] as? Bool == true }
            XCTAssertEqual(blank.compactMap { $0["observation"] as? String }, existing ? [] : ["o1"])
            let trace = try XCTUnwrap(reply["steps"] as? [TaskReply])
            XCTAssertEqual(trace.last?["outcome"] as? String, "unknown")
            XCTAssertEqual(trace.last?["progress"] as? String, "search_submitted")
        }
    }

    func testExplicitTypingCarriesOnlyTheActualSourceAfterARefusal() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub(), controller = try control(literal: true)
        let refusal: TaskReply = ["ok": false, "outcome": "not_dispatched",
                                  "error": ["code": "native_keyboard_focus_unverified"],
                                  "result": ["rejectedObservationID": "o2", "sourceObservationID": "o1"]]
        let result = host.frame(4, [TaskHarness.row("Directions", 160)])
        let release: TaskReply = ["keyboardReleaseQueued": true]
        host.replies = try [
            host.reply(host.frame(1, editor(""))), refusal, host.reply(host.frame(2, editor(""))),
            host.reply(host.frame(3, editor("North Trail")), source: "o2", facts: release),
            host.reply(result, source: "o3", facts: release)
        ]
        planner.decisions = [TaskDecision(steps: [], note: "Typed", outcome: .answer, sources: ["o2", "o4"])]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "batch-inspect", "type", "press"])
        XCTAssertEqual(planner.contexts.count, 1)
        let captured = try XCTUnwrap(planner.contexts.first?["evidence"] as? [TaskReply])
        let blank = captured.filter { $0["emptySearchBeforeInput"] as? Bool == true }
        XCTAssertEqual(blank.compactMap { $0["observation"] as? String }, ["o2"])
        XCTAssertEqual(blank.first?["lines"] as? [String], [])
        var context: TaskReply = [:]
        let live = TaskPage(result, result: ["screenshot": host.folder.appendingPathComponent("o4").path])
        XCTAssertEqual(try controller.reviewImages(live, context: &context).map(\.encoded.data), [Data([2]), Data([4])])
        XCTAssertEqual(context["earlierImages"] as? [String], ["o2"])
        XCTAssertEqual(try controller.reviewImages(live, context: &context).map(\.encoded.data), [])
        XCTAssertEqual(host.reads, 0)
    }

    func testSubmitUsesTheReleasedKeyboardAndReturnsTheActualEditorToThePlanner() throws {
        let host = try TaskHarness()
        host.replies = try [
            host.reply(host.frame(1, editor(""))),
            host.reply(host.frame(2, editor("North Train")), source: "o1", facts: ["keyboardReleaseQueued": true]),
            host.reply(host.frame(3, editor("North Train")), source: "o2", facts: ["keyboardReleaseQueued": true])
        ]
        let planner = TaskPlannerStub()
        planner.decisions = [TaskDecision(steps: [], note: "Editor differs", outcome: .blocked)]
        let reply = try host.continuous(control(), planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o3")
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, false)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
        XCTAssertEqual(host.fields.last?["key"] as? String, "return")
    }

    func testCurrentToolbarNeedsNoSecondPositiveOCRVote() throws {
        try exerciseToolbar(useReturn: false)
    }

    func testCustomEditorWithSystemSearchKeySubmitsByReturnWithoutToolbarOrOCR() throws {
        try exerciseToolbar(useReturn: true)
    }

    private func exerciseToolbar(useReturn: Bool) throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try control()
        func frame(_ index: Int, _ value: String) -> TaskFrame {
            var item = field(value)
            item = TaskElement(ref: item.ref, role: "text_view", label: "", rect: item.rect,
                               value: value, focused: true, state: item.state, identity: item.identity)
            let submit = ScreenRect(CGRect(x: 251, y: 60, width: 85, height: 40))
            var page = host.frame(index)
            page.keyboard = true
            page.axLease = "new"
            if useReturn { page.inputKeyboard = SystemKeyboard(pinyin: false, choices: [], searchAction: true) }
            page.searchHint = TaskSearchAccessory(field: item.rect, value: value, clear: nil, responder: item,
                                                  submit: submit,
                                                  toolbar: useReturn ? .readback : .visual)
            return page
        }
        let results = [TaskHarness.row("Map", 170)]
        host.replies = try [host.reply(frame(1, "")),
                            host.reply(frame(2, "North Trail"), source: "o1"),
                            host.reply(host.frame(3, results), source: "o2",
                                       facts: [useReturn ? "keyboardReleaseQueued" : "contactReleaseQueued": true])]
        planner.decisions = [TaskDecision(steps: [], note: "Map", outcome: .answer, sources: ["o3"])]
        let reply = try host.continuous(control, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", useReturn ? "press" : "tap"])
        XCTAssertEqual(host.fields[1]["toolbarSearchText"] as? String, "")
        XCTAssertEqual(host.fields[2]["reference"] as? String, "o2")
        XCTAssertEqual(host.reads, 0)
        if useReturn {
            XCTAssertEqual(host.fields[2]["key"] as? String, "return")
            XCTAssertEqual(host.fields[2]["taskSearchReturn"] as? Bool, true)
            XCTAssertEqual(host.fields[2]["expectedText"] as? String, "North Trail")
        }
    }

    func testPersistentNavigationCanDeliverTheAnswerInPlaceWithOneReceipt() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read sites"])
        control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Sites"]]) })
        let tab = TaskHarness.row("Sites", 390, role: "tab")
        let answer = TaskHarness.row("One trail", 510, ref: "e2")
        host.replies = try [
            host.reply(host.frame(1, [tab])),
            host.reply(host.frame(2, [tab, answer]), source: "o1", facts: ["contactReleaseQueued": true])
        ]
        planner.decisions = [TaskDecision(steps: [], note: "One trail", outcome: .answer, sources: ["o2"])]
        let reply = try host.continuous(control, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(planner.contexts.count, 1)
        XCTAssertEqual(host.reads, 0)
    }
}
