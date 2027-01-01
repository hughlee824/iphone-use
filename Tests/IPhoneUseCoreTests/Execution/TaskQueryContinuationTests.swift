import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension TaskSearchValueTests {
    private func toolbarPage(_ host: TaskHarness, index: Int, suggestion: Bool,
                             rendered: Bool = false, clear: Bool = false,
                             value: String = "tian\u{2006}qi") -> TaskFrame {
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        let box = CGRect(x: 27, y: 186, width: 49, height: 18)
        let line = TaskLine(text: "Search", box: CGRect(x: 309, y: 63, width: 42, height: 17))
        let lines = rendered ? [line, TaskLine(text: "天气", box: box)] : [line]
        let button = TaskElement(ref: "e9", role: "button", label: "Clear Text",
                                 rect: ScreenRect(CGRect(x: 265, y: 62, width: 24, height: 24)))
        var nodes: [TaskElement] = clear ? [button] : []
        if suggestion {
            nodes.append(TaskHarness.row("天气", box.minY, ref: "e25"))
            nodes.append(TaskHarness.row("天气", 240, ref: "e26"))
        }
        var page = host.frame(index, nodes, lines: lines)
        page.axLease = "one"
        if index == 1 {
            page.searchHint = TaskSearchAccessory.project(indirect(), screen: screen, includeToolbar: true)
            page.keyboard = true
            page.inputKeyboard = SystemKeyboard(pinyin: true, choices: [])
        } else {
            let nodes = indirect(value: value.isEmpty && index == 3 ? nil : value, keys: false)
            page.searchEcho = TaskSearchAccessory.project(nodes, screen: screen, includeToolbar: true)
            page.inputKeyboard = SystemKeyboard(pinyin: true, choices: [.init(key: "1", word: "天启")])
        }
        return page
    }

    private func spelling(_ host: TaskHarness, value: String = "tian\u{2006}qi",
                          clear: Bool = false) throws -> [TaskReply] {
        let facts: TaskReply = ["keyboardReleaseQueued": true, "textMode": "insert", "charactersQueued": 6,
                                "editingShortcutQueued": false, "textInputMethod": "ascii-hid"]
        return try [
            host.reply(toolbarPage(host, index: 1, suggestion: false)),
            host.reply(toolbarPage(host, index: 2, suggestion: false, clear: clear, value: value),
                       source: "o1", facts: facts)
        ]
    }

    private func findWeather(literal: Bool = false) throws -> TaskController {
        let control = try TaskController(entry: .delegated, fields: ["goal": "Search for 天气"])
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            var route = try TaskRoute(["queries": ["天气"]])
            route.criteria.literalInput = literal
            return route
        })
        return control
    }

    private func converted(_ host: TaskHarness, index: Int) throws -> [TaskReply] {
        let selected = toolbarPage(host, index: index, suggestion: true, value: "天气")
        let final = host.frame(index + 1, [TaskHarness.row("天气预报", 214)])
        let facts: TaskReply = ["keyboardReleaseQueued": true, "textMode": "insert", "charactersQueued": 1,
                                "editingShortcutQueued": false, "textInputMethod": "ascii-hid"]
        return try [host.reply(selected, source: "o\(index - 1)", facts: facts),
                    host.reply(final, source: "o\(index)", facts: ["contactReleaseQueued": true])]
    }

    private func exact(_ host: TaskHarness, _ index: Int) -> TaskFrame {
        var choice = toolbarPage(host, index: index, suggestion: true, rendered: true)
        choice.inputKeyboard = SystemKeyboard(pinyin: true, choices: [.init(key: "4", word: "天气")])
        return choice
    }

    func testLateIMEChoiceWinsOverMovingAppRowsIncludingOnReview() throws {
        for choice in ["local", "query"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let local = choice == "local"
            let early = toolbarPage(host, index: 2, suggestion: true, rendered: true)
            let facts: TaskReply = ["keyboardReleaseQueued": true, "textMode": "insert", "charactersQueued": 6,
                                    "editingShortcutQueued": false, "textInputMethod": "ascii-hid"]
            host.replies = try [host.reply(toolbarPage(host, index: 1, suggestion: false)),
                                host.reply(early, source: "o1", facts: facts)]
            if !local {
                let operation: TaskReply = ["op": "query", "text": "天气"]
                let step = try TaskStep(operation)
                planner.decisions = [TaskDecision(steps: [step], note: "Continue", outcome: .act, replace: .insert)]
                host.replies.append(try host.reply(toolbarPage(host, index: 3, suggestion: true)))
            }
            let visible = local ? 3 : 4
            host.replies += try [host.reply(exact(host, visible))] + converted(host, index: visible + 1)
            planner.decisions.append(TaskDecision(steps: [], note: "天气预报", outcome: .answer))
            let control = try findWeather()
            let result = try host.continuous(control, planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, true, choice)
            let head = ["batch-inspect", "type", "observe"] + (local ? [] : ["observe"])
            XCTAssertEqual(host.calls, head + ["type", "tap"], choice)
            XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["天气", "4"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o\(visible + 1)")
            XCTAssertGreaterThan(host.fields.last?["x"] as? CGFloat ?? 0, 300)
            XCTAssertEqual(control.issued, ["天气"])
            XCTAssertNil(control.composition)
            XCTAssertEqual(planner.contexts.count, local ? 1 : 2)
            if !local {
                let context = try XCTUnwrap(planner.contexts.first)
                let continuation = try XCTUnwrap(context["queryContinuation"] as? TaskReply)
                XCTAssertEqual(continuation["canRetype"] as? Bool, false)
                XCTAssertEqual(continuation["allowSuggestion"] as? Bool, false)
                XCTAssertNil(continuation["matchingAppRows"])
                XCTAssertEqual(context["readOnly"] as? Bool, false)
                XCTAssertEqual(context["obstacleCode"] as? String, "task_composing")
            }
        }
    }

    func testExplicitPointDuringCompositionIsNotRewrittenAsCandidateSelection() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let step = try TaskStep(["op": "point", "text": "天气", "x": 50, "y": 249])
        planner.decisions = [TaskDecision(steps: [step], note: "Open row", outcome: .act, replace: .all),
                             TaskDecision(steps: [], note: "Done", outcome: .answer)]
        host.replies = try spelling(host) + [
            host.reply(toolbarPage(host, index: 3, suggestion: true)),
            host.reply(host.frame(4), source: "o3", facts: ["contactReleaseQueued": true])
        ]
        let control = try findWeather()
        let reply = try host.continuous(control, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe", "tap"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["天气"])
        XCTAssertEqual(host.fields.last?["x"] as? CGFloat, 50)
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, 249)
        XCTAssertTrue(control.issued.isEmpty)
    }

    func testRequestedLiteralTypingDoesNotQuietlyUseAnAppRow() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let late = toolbarPage(host, index: 3, suggestion: true, rendered: true)
        host.replies = try spelling(host) + [host.reply(late)]
        planner.decisions = [TaskDecision(steps: [], note: "No exact IME candidate", outcome: .blocked)]
        let result = try host.continuous(findWeather(literal: true), planner: planner)
        XCTAssertEqual(result["plannerOutcome"] as? String, "blocked")
        let continuation = try XCTUnwrap(planner.contexts.first?["queryContinuation"] as? TaskReply)
        XCTAssertEqual(continuation["allowSuggestion"] as? Bool, false)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe"])
    }

    func testExplicitSpellingUsesPacingWithoutBindingTheToolbarValue() throws {
        let data: TaskReply = ["reference": "o3", "includeTaskFrame": true, "text": "tianqi",
                               "toolbarSearchText": "", "mode": "insert", "taskSearchEdit": true,
                               "textMethod": "keys", "taskSearchSpelling": true, "taskSearchRefinement": true]
        let spelling = try DeviceAction(operation: "type", request: data, allowScreenText: true)
        XCTAssertTrue(spelling.taskSearchSpelling)
        XCTAssertEqual(spelling.fields["text"] as? String, "tianqi")
        for flag in ["taskSearchEdit", "taskSearchRefinement", "taskSearchSpelling"] {
            let modified = data.merging([flag: false]) { _, new in new }
            let edit = try DeviceAction(operation: "type", request: modified, allowScreenText: true)
            if flag != "taskSearchRefinement" { XCTAssertFalse(edit.taskSearchSpelling) }
        }
    }

    func testVisibleTranspositionWithoutClearCancelsMarkedTextOnlyOnce() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let typo = "tian\u{2006}iq"
        let other = toolbarPage(host, index: 3, suggestion: true, value: typo)
        let late = toolbarPage(host, index: 4, suggestion: true, value: typo)
        host.replies = try spelling(host, value: typo) + [
            host.reply(other, source: "o2", facts: ["keyboardReleaseQueued": true]), host.reply(late)
        ]
        planner.decisions = [TaskDecision(steps: [], note: "No clear control", outcome: .blocked)]
        let report = try host.continuous(findWeather(), planner: planner)
        XCTAssertEqual(report["ok"] as? Bool, false)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "press", "observe"])
        XCTAssertEqual(host.fields.compactMap { $0["key"] as? String }, ["escape"])
        let input = try XCTUnwrap(planner.contexts.first?["queryContinuation"] as? TaskReply)
        XCTAssertEqual(input["clearIssued"] as? Bool, true)
        XCTAssertNil(input["canCorrectSpelling"])
        XCTAssertEqual(input["allowSuggestion"] as? Bool, false)
    }

    func testCompleteTranspositionClearsAndInsertsAtTheNewEmptyEditorWithoutAReview() throws {
        for delayed in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let typo = "tian\u{2006}iq"
            let empty = delayed ? 4 : 3
            let facts: TaskReply = ["keyboardReleaseQueued": true, "textMode": "insert", "charactersQueued": 6,
                                    "editingShortcutQueued": false, "textInputMethod": "ascii-hid"]
            host.replies = try spelling(host, value: typo, clear: true)
            let edited = toolbarPage(host, index: 3, suggestion: true, value: delayed ? typo : "")
            if !delayed { XCTAssertEqual(edited.searchEcho?.responder?.value, "") }
            host.replies.append(try host.reply(edited, source: "o2", facts: ["contactReleaseQueued": true]))
            if delayed {
                host.replies.append(try host.reply(toolbarPage(host, index: 4, suggestion: true, value: "")))
            }
            host.replies.append(try host.reply(exact(host, empty + 1), source: "o\(empty)", facts: facts))
            host.replies += try converted(host, index: empty + 2)
            planner.decisions = [TaskDecision(steps: [], note: "Forecast", outcome: .answer,
                                              sources: ["o\(empty + 3)"])]
            let report = try host.continuous(findWeather(literal: true), planner: planner)
            XCTAssertEqual(report["ok"] as? Bool, true)
            XCTAssertEqual(planner.contexts.count, 1)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap"] + (delayed ? ["observe"] : [])
                + ["type", "type", "tap"])
            let edits = host.fields.filter { $0["mode"] != nil }
            XCTAssertEqual(edits.compactMap { $0["mode"] as? String }, ["insert", "insert", "insert"])
            XCTAssertEqual(edits.compactMap { $0["text"] as? String }, ["天气", "tianqi", "4"])
            XCTAssertEqual(edits.compactMap { $0["taskSearchSpelling"] as? Bool }, [true])
            let corrected = try XCTUnwrap(edits.dropFirst().first)
            XCTAssertEqual(corrected["reference"] as? String, "o\(empty)")
            XCTAssertEqual(corrected["toolbarSearchText"] as? String, "")
        }
    }

    func testStaleOrForeignEditorDoesNotCauseASecondClearOrAppend() throws {
        for mode in ["unchanged", "other", "prefix"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let typo = "tian\u{2006}iq"
            host.replies = try spelling(host, value: typo, clear: true)
            for index in 3...4 {
                let value = mode == "other" ? "" : (mode == "prefix" ? "tian" : typo)
                var page = toolbarPage(host, index: index, suggestion: true, clear: true, value: value)
                if mode == "other" { page.searchEcho?.responder?.identity = "other" }
                host.replies.append(try host.reply(page, source: index == 3 ? "o2" : nil,
                                                   facts: ["contactReleaseQueued": true]))
            }
            planner.decisions = [TaskDecision(steps: [], note: "Inspect the editor", outcome: .blocked)]
            let result = try host.continuous(findWeather(), planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap", "observe"])
        }
    }

    func testAVisiblePrefixIsAvailableForReviewButNeverReentered() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let prefix = "tian"
        let current = toolbarPage(host, index: 3, suggestion: false, value: prefix)
        host.replies = try spelling(host, value: prefix) + [host.reply(current)]
        planner.decisions = [TaskDecision(steps: [], note: "Wait for input", outcome: .blocked)]
        let result = try host.continuous(findWeather(), planner: planner)
        let input = try XCTUnwrap(planner.contexts.first?["queryContinuation"] as? TaskReply)
        XCTAssertEqual(input["markedText"] as? String, prefix)
        XCTAssertNil(input["canCorrectSpelling"])
        XCTAssertEqual(result["plannerOutcome"] as? String, "blocked")
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe"])
    }
}
