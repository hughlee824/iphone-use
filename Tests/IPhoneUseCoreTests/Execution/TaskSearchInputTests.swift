import XCTest
@testable import IPhoneUseCore

final class TaskSearchInputTests: XCTestCase {
    private let phrase = "Silver Cloud"

    private func page(_ host: TaskHarness, _ index: Int, value: String, keys: [String] = []) -> TaskFrame {
        let input = TaskHarness.row("Search", 60, role: "search_field", value: value, focused: true)
        let keys = keys.enumerated().map { offset, label in
            TaskHarness.row(label, 520, role: "key", ref: "e\(offset + 2)")
        }
        return host.frame(index, [input] + keys)
    }

    func testUsesCurrentVisibleKeyboardOnlyForSeparatedOrMixedASCII() throws {
        let host = try TaskHarness()
        let grouped = page(host, 1, value: "", keys: ["A B C ", "D E F ", "JKL", "space"])
        XCTAssertTrue(grouped.needsLiteralSearchPaste(phrase))
        for term in ["Trail-8B", "Slope2", "87.9", "Ice-cold"] {
            XCTAssertTrue(grouped.needsLiteralSearchPaste(term))
        }
        let plain = page(host, 2, value: "", keys: ["A", "B", "C", "1", "2"])
        XCTAssertFalse(plain.needsLiteralSearchPaste("Trial-8B"))
        XCTAssertFalse(grouped.needsLiteralSearchPaste("123456"))
        XCTAssertFalse(grouped.needsLiteralSearchPaste("Silver"))
        XCTAssertFalse(grouped.needsLiteralSearchPaste("Café Bleu"))
        for keys in [[], ["A", "B", "C", "space"], ["ABC", "ABC", "ABC", "More", "Done", "Next"]] {
            XCTAssertFalse(page(host, 2, value: "", keys: keys).needsLiteralSearchPaste(phrase))
        }
        let rows = ["ABC", "DEF", "GHI"].map { TaskHarness.row($0, 200) }
        XCTAssertFalse(host.frame(3, rows).needsLiteralSearchPaste(phrase))
    }

    func testPinyinLayoutKeepsMixedQueriesOnAutomaticInputForBothEntries() throws {
        try assertAutomaticQuery("side B7", reports: 9, segments: 4)
        try assertAutomaticQuery("海Blue7", reports: 10, segments: 3)
    }

    private func assertAutomaticQuery(_ phrase: String, reports: Int, segments: Int) throws {
        for delegated in [true, false] {
            let host = try TaskHarness()
            var start = page(host, 1, value: "", keys: ["ABC", "DEF", "GHI"])
            start.inputKeyboard = SystemKeyboard(pinyin: true, choices: [])
            let final = page(host, 2, value: phrase)
            let input = try host.reply(final, source: "o1", facts: [
                "keyboardReleaseQueued": true, "textInputMethod": "ime-hid", "textMode": "insert",
                "charactersQueued": reports, "composition": ["segments": segments, "selections": 2]
            ])
            host.replies = try [host.reply(start), input]
            if delegated {
                let control = try TaskController(entry: .delegated, fields: ["goal": "Find " + phrase])
                let route = try TaskRoute(["queries": [phrase], "live": true])
                control.routeReady = PreparedRoute(stop: {}, prepare: { route })
                let planner = TaskPlannerStub()
                planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
                _ = try host.continuous(control, planner: planner)
            } else {
                let control = try TaskController(entry: .local, fields: [
                    "goal": "Find", "queries": [phrase], "live": true
                ])
                _ = try host.continuous(control)
            }
            XCTAssertEqual(host.calls, ["batch-inspect", "type"])
            XCTAssertEqual(host.fields.last?["text"] as? String, phrase)
            XCTAssertNil(host.fields.last?["textMethod"])
        }
    }

    func testOnePasteRestoresOnlyItsTransactionAfterVerifyingTheSearchText() throws {
        let host = try TaskHarness()
        let transaction = UUID().uuidString
        let board: TaskReply = ["transactionID": transaction, "restorePending": true, "writeUncertain": false,
                                "ownershipConfirmed": true, "sourceObservationID": "o1"]
        let initial = page(host, 1, value: "", keys: ["ABC", "DEF", "GHI"])
        let typed = try host.reply(page(host, 2, value: phrase), source: "o1", facts: ["pasteboard": board])
        var done = try host.reply(page(host, 3, value: phrase), source: "o2",
                                  facts: ["pasteboardRestoreAcknowledged": true])
        done["ok"] = true
        done["outcome"] = "completed"
        done.removeValue(forKey: "error")
        host.replies = [try host.reply(initial), typed, done]
        let control = try TaskController(entry: .local, fields: ["goal": "Filter", "queries": [phrase], "live": true])
        let result = try host.continuous(control)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "text-finish"])
        XCTAssertEqual(host.fields[1]["textMethod"] as? String, "paste")
        XCTAssertEqual(host.fields[1]["text"] as? String, phrase)
        XCTAssertEqual(host.fields[1]["reference"] as? String, "o1:e1")
        XCTAssertEqual(host.fields[2]["transaction"] as? String, transaction)
        XCTAssertEqual(host.fields[2]["reference"] as? String, "o2")
    }

    func testDirectPasteNeedsTheTypedValueButNoTextFinish() throws {
        let host = try TaskHarness()
        let board: TaskReply = ["transactionID": UUID().uuidString, "restorePending": false, "policy": "replace",
                                "writeUncertain": false, "ownershipConfirmed": true, "sourceObservationID": "o1"]
        let initial = page(host, 1, value: "", keys: ["ABC", "DEF", "GHI"])
        let typed = try host.reply(page(host, 2, value: phrase), source: "o1", facts: [
            "pasteboard": board, "pasteShortcutQueued": true, "keyboardReleaseQueued": true
        ])
        host.replies = [try host.reply(initial), typed]
        let control = try TaskController(entry: .local, fields: ["goal": "Filter", "queries": [phrase], "live": true])
        let result = try host.continuous(control)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields[1]["textMethod"] as? String, "paste")
    }

    func testOnlyUntouchedClipboardReadRefusalsHaveNoPendingInput() throws {
        let pending: [TaskReply] = [["restorePending": true], ["ownershipConfirmed": true], ["writeUncertain": true],
                                    ["transactionID": UUID().uuidString], ["preparationPhase": "write_payload"]]
        let effects: [TaskReply] = [["focusTapQueued": true], ["charactersQueued": 1], ["pasteShortcutQueued": true],
                                    ["keyboardReleaseQueued": true], ["cleanup": [:]], ["sourceObservationID": "o5"],
                                    ["transportStatus": "sent"]]
        var cases: [(TaskReply, TaskReply)] = [([:], [:])]
        cases += pending.map { ($0, [:]) }
        cases += effects.map { ([:], $0) }
        for (phase, changes, extra) in ["read_original", "snapshot_before_write"].flatMap({ phase in
            cases.map { (phase, $0.0, $0.1) }
        }) {
            let uncertain = !changes.isEmpty || !extra.isEmpty
            let host = try TaskHarness()
            var board: TaskReply = ["method": "apple-pasteboard-hid-paste", "preparationPhase": phase,
                                    "restorePending": false, "ownershipConfirmed": false, "writeUncertain": false]
            board.merge(changes) { _, new in new }
            var facts: TaskReply = ["sourceObservationID": "o1", "controlAvailable": true,
                                    "sessionClosing": false, "pasteboard": board]
            facts.merge(extra) { _, new in new }
            let refusal: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                      "error": ["code": "native_pasteboard_unavailable"]]
            host.replies = [try host.reply(page(host, 1, value: "")), refusal]
            let result = try host.run([["op": "query", "text": "林中"]])
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, uncertain)
            XCTAssertEqual(result["stopReason"] as? String, "native_pasteboard_unavailable")
            XCTAssertEqual(host.calls, ["batch-inspect", "type"])
            XCTAssertNil(result["ticket"])
        }
    }

    func testNoReplayOrImplicitClipboardForLegacyQueries() throws {
        for legacy in [true, false] {
            let host = try TaskHarness()
            let start = page(host, 1, value: "", keys: ["ABC", "DEF", "GHI"])
            let mismatch = page(host, 2, value: "SilverCloud")
            host.replies = try [host.reply(start), host.reply(mismatch, source: "o1")]
            let control = try TaskController(entry: .local, fields: ["goal": "Find", "queries": [phrase]])
            let result = try legacy ? host.run([["op": "query", "text": phrase]]) : host.continuous(control)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"])
            XCTAssertEqual(host.fields[1]["textMethod"] as? String, legacy ? nil : "paste")
            XCTAssertNil(result["ticket"])
        }
    }
}
