import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskInterruptedEditTests: XCTestCase {
    private let titleText = "Orchid"
    private let marked = "Or\u{2006}chi\u{2006}d"
    private let release: TaskReply = ["contactReleaseQueued": true]
    private let grid = ScreenRect(CGRect(x: 70, y: 505, width: 200, height: 186))

    private func page(_ host: TaskHarness, _ index: Int, value: String, owner: String = "editor") -> TaskFrame {
        var input = TaskHarness.row("Search", 55, role: "text_field", value: value, focused: true)
        input.identity = owner
        var nodes = [input]
        if !value.isEmpty { nodes.append(TaskHarness.row("Orchid, museum", 174, ref: "e2")) }
        var frame = host.frame(index, nodes)
        frame.axLease = "live"
        return frame
    }

    private func interrupted(_ host: TaskHarness, page: TaskFrame, changes: TaskReply = [:]) throws -> TaskReply {
        var facts: TaskReply = [
            "transportStatus": "uncertain", "textInputMethod": "ime-hid", "textMode": "insert",
            "keyboardReleaseQueued": true, "contactReleaseQueued": true, "charactersQueued": titleText.count,
            "controlAvailable": true, "sessionClosing": false,
            "composition": ["segments": 0, "selections": 0, "expansions": 1, "scrolls": 1, "touches": 2]
        ]
        facts.merge(changes) { _, new in new }
        var result = try host.reply(page, source: "o1", facts: facts)
        result["error"] = ["code": "native_ime_selection", "message": "Inspect input"]
        return result
    }

    private func run(_ host: TaskHarness, planner: TaskPlannerStub) throws -> TaskReply {
        let control = try TaskController(entry: .delegated, fields: ["goal": "Open " + titleText])
        let route = try TaskRoute(["queries": [titleText], "target": titleText, "qualifiers": ["museum"]])
        control.routeReady = PreparedRoute(stop: {}, prepare: { route })
        return try host.continuous(control, planner: planner)
    }

    private func corrected(_ operation: String = "choose", ref: String = "o2:e2") throws -> TaskPlannerStub {
        let planner = TaskPlannerStub()
        let step = try TaskStep(["op": operation, "text": operation == "select" ? ref : titleText])
        planner.decisions = [TaskDecision(steps: [step], note: "", outcome: .act),
                             TaskDecision(steps: [], note: "Opened", outcome: .answer)]
        return planner
    }

    func testUnfinishedNativeSelectionShowsTheSamePlannerTheReceiptAndLetsItOpenTheResult() throws {
        for operation in ["choose", "select"] {
            let host = try TaskHarness(), planner = try corrected(operation)
            let ready = page(host, 2, value: marked)
            host.replies = try [
                host.reply(page(host, 1, value: "")), interrupted(host, page: ready),
                host.reply(host.frame(3, [TaskHarness.row("Exhibits", 207)]), source: "o2", facts: release)
            ]
            let result = try run(host, planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, false)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, operation == "select" ? "o2:e2" : "o2")
            XCTAssertEqual(planner.images, [Data([2]), Data([3])])
            let review = try XCTUnwrap(planner.contexts.first)
            XCTAssertEqual(review["ax"] as? String, "obs=o2 test")
            XCTAssertEqual(review["obstacleCode"] as? String, "native_ime_selection")
            XCTAssertEqual(review["readOnly"] as? Bool, false)
            XCTAssertEqual((review["remaining"] as? [TaskReply])?.count, 2)
            let continuation = try XCTUnwrap(review["queryContinuation"] as? TaskReply)
            XCTAssertEqual(continuation["markedText"] as? String, marked)
            XCTAssertEqual(continuation["literalChoiceVisible"] as? Bool, false)
            XCTAssertEqual(continuation["resumeSelectionOnly"] as? Bool, true)
            let actions = try XCTUnwrap(review["actions"] as? [TaskReply])
            XCTAssertEqual(actions.last?["progress"] as? String, "spelling_visible")
            XCTAssertEqual(actions.last?["outcome"] as? String, "unknown")
            XCTAssertEqual(actions.last?["transportStatus"] as? String, "uncertain")
            XCTAssertNil(planner.contexts.last?["submitted"])
            XCTAssertNil(planner.contexts.last?["queryContinuation"])
            XCTAssertEqual(planner.contexts.last?["remainingQueries"] as? [String], [])
        }
    }

    func testClippedSpellingGoesBackToTheSamePlannerWithoutAContinuationOrReplay() throws {
        let host = try TaskHarness(), planner = try corrected("select")
        let hint = ["committedCharacters": 0, "remainingCharacters": 6, "retainedLetters": 3, "spellingLetters": 6]
        let failure = try interrupted(host, page: page(host, 2, value: "Or\u{2006}c"),
                                      changes: ["possibleClipping": hint])
        host.replies = try [host.reply(page(host, 1, value: "")), failure,
                            host.reply(host.frame(3), source: "o2", facts: release)]
        let result = try run(host, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap"])
        let review = try XCTUnwrap(planner.contexts.first)
        XCTAssertEqual(review["readOnly"] as? Bool, false)
        XCTAssertNil(review["queryContinuation"])
        let actions = try XCTUnwrap(review["actions"] as? [TaskReply])
        XCTAssertEqual(actions.last?["progress"] as? String, "partial_spelling")
        XCTAssertEqual(actions.last?["possibleClipping"] as? [String: Int], hint)
        XCTAssertEqual(actions.last?["outcome"] as? String, "unknown")
        XCTAssertEqual(review["remainingQueries"] as? [String], [titleText])
    }

    func testObservationFailureReadsNewEditorOnceWithoutRetryingInput() throws {
        let host = try TaskHarness(), planner = try corrected()
        let live = page(host, 3, value: marked)
        var gap = try interrupted(host, page: live)
        gap["observation"] = ["ok": false, "error": "No post-action picture"] as TaskReply
        gap["taskFrame"] = nil
        var facts = try XCTUnwrap(gap["result"] as? TaskReply)
        facts["afterObservationID"] = nil
        gap["result"] = facts
        host.replies = try [host.reply(page(host, 1, value: "")), gap, host.reply(live),
                            host.reply(host.frame(4), source: "o3", facts: release)]
        let result = try run(host, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe", "tap"])
        XCTAssertEqual(planner.images, [Data([3]), Data([4])])
        let actions = try XCTUnwrap(planner.contexts.first?["actions"] as? [TaskReply])
        XCTAssertEqual(actions.first?["progress"] as? String, "spelling_visible")
        XCTAssertNil(actions.last?["progress"])
    }

    func testMissingReleasesPartialEditsAndWrongResponderOnlyAllowEvidenceReview() throws {
        for (value, owner, changes) in [
            (marked, "editor", ["keyboardReleaseQueued": false] as TaskReply),
            (marked, "editor", ["contactReleaseQueued": false]),
            (marked, "editor", ["charactersQueued": 3]),
            (marked, "different", [:]),
            ("Or", "editor", [:])
        ] {
            let host = try TaskHarness(), planner = try corrected()
            host.replies = try [host.reply(page(host, 1, value: "")),
                                interrupted(host, page: page(host, 2, value: value, owner: owner), changes: changes)]
            let result = try run(host, planner: planner)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"])
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
            XCTAssertEqual(planner.images, [Data([2])])
            XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, true)
            XCTAssertNil(planner.contexts.first?["queryContinuation"])
        }
    }

    func testForeignObservationIsNeverOfferedAsAnEditOrReview() throws {
        for mismatch in ["owner", "display", "id"] {
            let host = try TaskHarness(), planner = try corrected()
            var reply = try interrupted(host, page: page(host, 2, value: marked))
            var projection = try XCTUnwrap(reply["taskFrame"] as? TaskReply)
            switch mismatch {
            case "owner": projection["bundle"] = "other.app"
            case "display": projection["display"] = "different"
            default: projection["observation"] = "o0"
            }
            reply["taskFrame"] = projection
            host.replies = try [host.reply(page(host, 1, value: "")), reply]
            let result = try run(host, planner: planner)
            XCTAssertTrue(planner.contexts.isEmpty)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"])
            XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
        }
    }

    func testCustomEditorUsesSameLiteralPathAndNeverScrollsConversionGrid() throws {
        let host = try TaskHarness(), planner = try corrected()
        var initial = page(host, 1, value: "")
        initial.inputKeyboard = SystemKeyboard(pinyin: true, choices: [])
        func result(_ id: Int) -> TaskFrame {
            var frame = page(host, id, value: marked)
            var keys = SystemKeyboard(pinyin: true, choices: [.init(key: "1", word: "哦")])
            keys.grid = grid
            keys.cells = [.init(word: "或", rect: grid)]
            frame.inputKeyboard = keys
            return frame
        }
        let facts: TaskReply = ["keyboardReleaseQueued": true, "textMode": "insert", "textInputMethod": "ascii-hid",
                                "charactersQueued": titleText.count]
        host.replies = try [host.reply(initial), host.reply(result(2), source: "o1", facts: facts),
                            host.reply(result(3)), host.reply(host.frame(4), source: "o3", facts: release)]
        let report = try run(host, planner: planner)
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "observe", "tap"])
        XCTAssertTrue(host.fields.allSatisfy { $0["textMethod"] == nil })
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, [titleText])
        XCTAssertEqual(planner.contexts.first?["obstacleCode"] as? String, "task_composing")
    }
}
