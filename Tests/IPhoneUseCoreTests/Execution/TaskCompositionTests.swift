import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskCompositionTests: XCTestCase {
    private let layout = SystemKeyboard(pinyin: true, choices: [])

    private func field(_ text: String, id: String = "editor") -> TaskElement {
        var node = TaskHarness.row("Search", 55, role: "search_field", value: text, focused: true)
        node.identity = id
        return node
    }

    private func frame(_ host: TaskHarness, _ id: Int, _ value: String, choices: [String] = [],
                       identity: String = "editor") -> TaskFrame {
        var frame = host.frame(id, [field(value, id: identity)])
        frame.axLease = "one"
        frame.inputKeyboard = SystemKeyboard(pinyin: true, choices: choices.enumerated().map {
            SystemKeyboard.Choice(key: String($0.offset + 1), word: $0.element)
        })
        return frame
    }

    private func sent(_ host: TaskHarness, _ page: TaskFrame, from: String, count: Int,
                      released: Bool = true) throws -> TaskReply {
        try host.reply(page, source: from, facts: [
            "keyboardReleaseQueued": released, "charactersQueued": count, "textMode": "insert",
            "textInputMethod": "ascii-hid", "editingShortcutQueued": false
        ])
    }

    private func run(_ host: TaskHarness, term: String, blocked: Bool = false) throws -> TaskReply {
        let control = try TaskController(entry: .delegated, fields: ["goal": "Find " + term])
        var route = try TaskRoute(["queries": [term], "live": true])
        route.criteria.literalInput = true
        control.routeReady = PreparedRoute(stop: {}, prepare: { [route] in route })
        let planner = TaskPlannerStub()
        planner.decisions = [TaskDecision(steps: [], note: "Review", outcome: blocked ? .blocked : .answer)]
        return try host.continuous(control, planner: planner)
    }

    func testMandarinUsesWholeWordsAndDeclinesUnsupportedText() {
        XCTAssertEqual(TaskSearchKeys.transcription("银行"), "yinhang")
        XCTAssertEqual(TaskSearchKeys.transcription("重庆"), "chongqing")
        XCTAssertEqual(TaskSearchKeys.transcription("绿色"), "lvse")
        for text in ["", "hǎo", "1\n2", "火车7", "天气🌱", String(repeating: "明", count: 25)] {
            XCTAssertNil(TaskSearchKeys.transcription(text))
        }
        XCTAssertNil(TaskSearchKeys.plan("明天", keyboard: nil))
        XCTAssertNil(TaskSearchKeys.plan("明天", keyboard: SystemKeyboard(pinyin: false, choices: [])))
    }

    func testCommitPrecedesFirstNumericShortcutAndPreservesSpace() {
        XCTAssertEqual(TaskSearchKeys.plan("ID-UNIT-104", keyboard: layout), .latin("ID-UNIT- 104"))
        XCTAssertEqual(TaskSearchKeys.plan("Entry-26-04", keyboard: layout), .latin("Entry- 26-04"))
        XCTAssertEqual(TaskSearchKeys.plan("A89", keyboard: layout), .latin("A 89"))
        XCTAssertEqual(TaskSearchKeys.plan("Blue Sky", keyboard: layout), .latin("Blue  Sky "))
        for word in ["word-104", "7ABC", "4", "ID-1-A", "More  Space", "R&D", "a b",
                     String(repeating: "W", count: 62) + "-1"] {
            XCTAssertNil(TaskSearchKeys.plan(word, keyboard: layout))
        }
        let composing = SystemKeyboard(pinyin: true, choices: [.init(key: "1", word: "X")])
        XCTAssertNil(TaskSearchKeys.plan("ID-1", keyboard: composing))
    }

    func testSingleLatinRunPlansSelectionIndependentOfAppSubmission() {
        for word in ["Compass", "compass", "UPPER", String(repeating: "X", count: 64)] {
            XCTAssertEqual(TaskSearchKeys.plan(word, keyboard: layout), .literal(word))
        }
        XCTAssertNil(TaskSearchKeys.plan("Compass", keyboard: nil))
        XCTAssertNil(TaskSearchKeys.plan("Compass", keyboard: SystemKeyboard(pinyin: false, choices: [])))
        let active = SystemKeyboard(pinyin: true, choices: [.init(key: "1", word: "X")])
        XCTAssertNil(TaskSearchKeys.plan("Compass", keyboard: active))
        XCTAssertNil(TaskSearchKeys.plan(String(repeating: "X", count: 65), keyboard: layout))
    }

    func testSingleLatinQueryKeepsTheCommitKeyOutOfTheSubmission() throws {
        for live in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Find Compass"])
            control.routeReady = PreparedRoute(stop: {}, prepare: {
                try TaskRoute(["queries": ["Compass"], "live": live])
            })
            let marked = frame(host, 2, "C\u{2006}om\u{2006}pass", choices: ["C哦", "C", "Compass"])
            host.replies = try [
                host.reply(frame(host, 1, "")), sent(host, marked, from: "o1", count: 7),
                sent(host, frame(host, 3, "Compass"), from: "o2", count: 1),
                host.reply(host.frame(4, [TaskHarness.row("Compass results", 256)]), source: "o3",
                           facts: ["keyboardReleaseQueued": true])
            ]
            planner.decisions = [TaskDecision(steps: [], note: "Done", outcome: .answer)]
            let reply = try host.continuous(control, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "type"] + (live ? [] : ["press"]))
            XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["Compass", "3"])
            XCTAssertEqual(host.fields.dropFirst(2).first?["taskSearchCandidate"] as? String, "Compass")
            XCTAssertEqual(host.fields.last?["key"] as? String, live ? nil : "return")
            XCTAssertEqual(host.fields.last?["searchSubmission"] as? Bool, live ? nil : true)
        }
    }

    func testCompositionUsesNumberedExactChoiceNotTheFirstCandidate() throws {
        let host = try TaskHarness()
        let blank = frame(host, 1, "")
        let spelling = frame(host, 2, "tian\u{2006}qi", choices: ["天启", "天", "天气"])
        let final = frame(host, 3, "天气")
        host.replies = try [host.reply(blank), sent(host, spelling, from: "o1", count: 6),
                            sent(host, final, from: "o2", count: 1)]
        let report = try run(host, term: "天气")
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "type"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["tianqi", "3"])
        XCTAssertEqual(host.fields.last?["expectedText"] as? String, "tian\u{2006}qi")
        XCTAssertEqual(host.fields.last?["taskSearchCandidate"] as? String, "天气")
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2:e1")
        XCTAssertEqual(host.fields.compactMap { $0["textMethod"] as? String }, ["keys", "keys"])
    }

    func testDelegatePagesOnlyInsideCurrentCandidateGridWithoutRetyping() throws {
        let host = try TaskHarness()
        let grid = ScreenRect(CGRect(x: 30, y: 310, width: 300, height: 145))
        func strip(_ index: Int, _ word: String) -> TaskFrame {
            var value = frame(host, index, "hai")
            value.inputKeyboard?.grid = grid
            value.inputKeyboard?.cells = [
                .init(word: word, rect: ScreenRect(CGRect(x: 54, y: 330, width: 60, height: 40)))
            ]
            return value
        }
        let released: TaskReply = ["contactReleaseQueued": true]
        host.replies = try [
            host.reply(frame(host, 1, "")), sent(host, strip(2, "还"), from: "o1", count: 3),
            host.reply(strip(3, "还")), host.reply(strip(4, "海"), source: "o3", facts: released),
            host.reply(frame(host, 5, "海"), source: "o4", facts: released)
        ]
        let result = try run(host, term: "海")
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe", "swipe", "tap"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["hai"])
        let swipe = try XCTUnwrap(host.fields.first { $0["fromX"] != nil })
        XCTAssertEqual(swipe["reference"] as? String, "o3")
        for prefix in ["from", "to"] {
            let point = try CGPoint(x: XCTUnwrap(swipe[prefix + "X"] as? CGFloat),
                                    y: XCTUnwrap(swipe[prefix + "Y"] as? CGFloat))
            XCTAssertTrue(grid.cgRect.contains(point))
        }
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
    }

    func testIncrementalCompositionRequiresShorterConfirmedRemainder() throws {
        let host = try TaskHarness()
        let interim = frame(host, 2, "jintianxiayu", choices: ["今天"])
        let half = frame(host, 3, "今天xia yu", choices: ["夏雨", "下雨"])
        let final = frame(host, 4, "今天下雨")
        host.replies = try [host.reply(frame(host, 1, "")), sent(host, interim, from: "o1", count: 12),
                            sent(host, half, from: "o2", count: 1), sent(host, final, from: "o3", count: 1)]
        let report = try run(host, term: "今天下雨")
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["jintianxiayu", "1", "2"])
        XCTAssertEqual(host.fields.last?["expectedText"] as? String, "今天xia yu")
    }

    func testDelayedCandidateRefreshesOnlyTheObservation() throws {
        let host = try TaskHarness()
        let early = frame(host, 2, "tianqi")
        let late = frame(host, 3, "tianqi", choices: ["天气"])
        host.replies = try [host.reply(frame(host, 1, "")), sent(host, early, from: "o1", count: 6),
                            host.reply(late), sent(host, frame(host, 4, "天气"), from: "o3", count: 1)]
        let report = try run(host, term: "天气")
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe", "type"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3:e1")
    }

    func testConflictingOrUncertainEditsDoNotAuthorizeCandidateKeys() throws {
        for fault in ["unreleased", "short", "other", "wrong", "interrupted", "disappeared"] {
            let host = try TaskHarness()
            let old = frame(host, 1, "")
            let spelling = fault == "wrong" ? "tian" : "tianqi"
            let who = fault == "other" ? "another" : "editor"
            let words = fault == "disappeared" ? ["天启"] : ["天气"]
            var edited = frame(host, 2, spelling, choices: words, identity: who)
            edited.interrupted = fault == "interrupted"
            let late = frame(host, 3, spelling, choices: words, identity: who)
            host.replies = try [host.reply(old), sent(host, edited, from: "o1", count: fault == "short" ? 3 : 6,
                                                      released: fault != "unreleased"), host.reply(late)]
            let result = try run(host, term: "天气", blocked: true)
            XCTAssertNotEqual(result["ok"] as? Bool, true, fault)
            XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["tianqi"], fault)
            XCTAssertFalse(host.calls.contains("press"))
        }
    }

    func testMixedIdentifierSentOnceWhenFinalEchoLosesADigit() throws {
        let host = try TaskHarness()
        let value = "CASE-812"
        host.replies = try [host.reply(frame(host, 1, "")),
                            sent(host, frame(host, 2, "CASE-82"), from: "o1", count: 9)]
        let result = try run(host, term: value)
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["text"] as? String, "CASE- 812")
        XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
    }
}

extension TaskCompositionTests {
    func testUnsegmentedSpellingWithAnActiveConversionStillSelectsTheLiteral() throws {
        for initiallyKnown in [true, false] {
            let host = try TaskHarness()
            var blank = frame(host, 1, "")
            if !initiallyKnown { blank.inputKeyboard = nil }
            let pending = frame(host, 2, "mai", choices: ["买", "m", "mai"])
            let final = frame(host, 3, "mai")
            host.replies = try [host.reply(blank), sent(host, pending, from: "o1", count: 3),
                                sent(host, final, from: "o2", count: 1)]
            let answer = try run(host, term: "mai")
            XCTAssertEqual(answer["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "type"])
            XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["mai", "3"])
            XCTAssertEqual(host.fields.last?["taskSearchCandidate"] as? String, "mai")
        }
    }

    func testOnlyAPrefixAndWrongConversionsAreReturnedForReviewWithoutCommitting() throws {
        let host = try TaskHarness()
        let text = "Sea\u{2006}son"
        host.replies = try [
            host.reply(frame(host, 1, "")),
            sent(host, frame(host, 2, text, choices: ["S饿", "S"]), from: "o1", count: 6),
            host.reply(frame(host, 3, text, choices: ["Sea", "season"]))
        ]
        let result = try run(host, term: "Season", blocked: true)
        XCTAssertEqual(result["inputUnresolved"] as? Bool, false)
        XCTAssertEqual(result["stopReason"] as? String, "task_composing")
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["Season"])
    }

    func testExpandOnlyTheKeyboardAndPickAnUnnumberedLiteralFromTheNewView() throws {
        let host = try TaskHarness()
        let spelling = "S\u{2006}ea\u{2006}son"
        let row = TaskHarness.row("Season", 220, ref: "e2")
        func strip(_ index: Int) -> TaskFrame {
            var page = host.frame(index, [field(spelling), row])
            page.axLease = "one"
            page.inputKeyboard = SystemKeyboard(pinyin: true, choices: [
                .init(key: "1", word: "S额"), .init(key: "2", word: "S")
            ])
            page.inputKeyboard?.expand = ScreenRect(CGRect(x: 320, y: 95, width: 40, height: 40))
            return page
        }
        var expanded = strip(4)
        expanded.inputKeyboard?.cells = [
            .init(word: "Season", rect: ScreenRect(CGRect(x: 94, y: 140, width: 98, height: 40)))
        ]
        let released: TaskReply = ["contactReleaseQueued": true]
        host.replies = try [
            host.reply(frame(host, 1, "")), sent(host, strip(2), from: "o1", count: 6), host.reply(strip(3)),
            host.reply(expanded, source: "o3", facts: released),
            host.reply(frame(host, 5, "Season"), source: "o4", facts: released)
        ]
        let result = try run(host, term: "Season")
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe", "tap", "tap"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["Season"])
        XCTAssertEqual(host.fields.compactMap { $0["x"] as? CGFloat }, [340, 143])
        XCTAssertEqual(host.fields.suffix(2).compactMap { $0["reference"] as? String }, ["o3", "o4"])
    }

    func testIdleEchoSkipsSelectionAndLiveSubmission() throws {
        let host = try TaskHarness()
        host.replies = try [
            host.reply(frame(host, 1, "")), sent(host, frame(host, 2, "Season"), from: "o1", count: 6)
        ]
        let result = try run(host, term: "Season")
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["text"] as? String, "Season")
    }

    func testAnExactLateEchoCancelsChoiceAndAnEarlyMarkedEchoIsReobservedOnlyOnce() throws {
        for late in [true, false] {
            let host = try TaskHarness()
            let early = frame(host, 2, "tianqi", choices: late ? ["天气"] : [])
            host.replies = try [host.reply(frame(host, 1, "")), sent(host, early, from: "o1", count: 6)]
            if late {
                let waiting = frame(host, 3, "tianqi", choices: ["天气"])
                host.replies.append(try sent(host, waiting, from: "o2", count: 1))
            }
            host.replies.append(try host.reply(frame(host, 4, "天气")))
            let answer = try run(host, term: "天气")
            XCTAssertEqual(answer["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"] + (late ? ["type"] : []) + ["observe"])
        }
    }

    func testRefusedCandidateDoesNotRestartTheQuery() throws {
        let host = try TaskHarness()
        let early = frame(host, 2, "tianqi", choices: ["天气"])
        let refused: TaskReply = [
            "outcome": "not_dispatched", "ok": false, "error": ["code": "stale_observation"],
            "result": ["sourceObservationID": "o2", "controlAvailable": true, "sessionClosing": false] as TaskReply
        ]
        host.replies = try [host.reply(frame(host, 1, "")), sent(host, early, from: "o1", count: 6),
                            refused, host.reply(frame(host, 3, "tianqi", choices: ["天气"]))]
        let report = try run(host, term: "天气", blocked: true)
        XCTAssertNotEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "type", "observe"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["tianqi", "1"])
    }

    func testPinyinSeparatesIdentifiersBeforeLiveResults() throws {
        let host = try TaskHarness()
        host.replies = try [host.reply(frame(host, 1, "")),
                            sent(host, frame(host, 2, "ITEM-784"), from: "o1", count: 9)]
        let report = try run(host, term: "ITEM-784")
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["text"] as? String, "ITEM- 784")
    }
}

extension TaskSearchValueTests {
    func testToolbarPinyinDoesNotNeedTheSoftKeyboardToStayVisible() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Find 天气"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["天气"]]) })
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        let line = TaskLine(text: "Search", box: CGRect(x: 308, y: 63, width: 42, height: 17))
        var blank = host.frame(1, lines: [line])
        blank.searchHint = TaskSearchAccessory.project(indirect(), screen: screen, allowSuggestions: true)
        blank.keyboard = true
        blank.axLease = "one"
        blank.inputKeyboard = SystemKeyboard(pinyin: true, choices: [])
        var marked = host.frame(2, lines: [line])
        marked.axLease = "one"
        marked.searchEcho = TaskSearchAccessory.project(indirect(value: "tian qi", keys: false), screen: screen,
                                                        allowSuggestions: true)
        marked.inputKeyboard = SystemKeyboard(pinyin: true, choices: [.init(key: " ", word: "天气")])
        var selected = host.frame(3, lines: [line])
        selected.axLease = "one"
        selected.searchEcho = TaskSearchAccessory.project(indirect(value: "天气", keys: false), screen: screen,
                                                          allowSuggestions: true)
        let result = host.frame(4, [TaskHarness.row("Search", 65, role: "search_field", value: "天气"),
                                    TaskHarness.row("天气预报", 200, ref: "e2")])
        let facts: TaskReply = ["keyboardReleaseQueued": true, "textMode": "insert",
                                "editingShortcutQueued": false, "textInputMethod": "ascii-hid"]
        host.replies = try [
            host.reply(blank), host.reply(marked, source: "o1", facts: facts.merging(["charactersQueued": 6]) { $1 }),
            host.reply(selected, source: "o2", facts: facts.merging(["charactersQueued": 1]) { $1 }),
            host.reply(result, source: "o3")
        ]
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        let response = try host.continuous(controller, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "type", "tap"])
        let choice = try XCTUnwrap(host.fields.first { $0["taskSearchCandidate"] != nil })
        XCTAssertEqual(choice["toolbarSearchText"] as? String, "tian qi")
        XCTAssertEqual(choice["reference"] as? String, "o2")
        XCTAssertEqual(choice["text"] as? String, " ")
        XCTAssertNoThrow(try DeviceAction(operation: "type", request: choice, allowScreenText: true))
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
    }
}
