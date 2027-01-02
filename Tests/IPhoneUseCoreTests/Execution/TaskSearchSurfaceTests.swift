import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskSearchSurfaceTests: XCTestCase {
    private let key: TaskReply = ["keyboardReleaseQueued": true]
    private let touch: TaskReply = ["contactReleaseQueued": true]
    private let query = "pine tree"

    private func element(_ role: String, _ name: String, rect: CGRect, ref: String = "e1") -> TaskElement {
        TaskElement(ref: ref, role: role, label: name, rect: ScreenRect(rect))
    }

    private func local() throws -> TaskController {
        try TaskController(entry: .local, fields: ["goal": "Read", "queries": [query]])
    }

    func testSemanticSearchMovesFocusFromAnotherEditorEvenWithSearchReturn() throws {
        let search = TaskHarness.row("Search", 80, role: "search_field", value: "old")
        let draft = TaskHarness.row("Draft", 360, role: "text_view", ref: "e2", value: query, focused: true)
        for rows in [[search, draft], [draft, search]] {
            for action in [true, false] {
                let host = try TaskHarness()
                var opening = host.frame(1, rows)
                opening.keyboard = true
                opening.inputKeyboard = SystemKeyboard(pinyin: false, choices: [], searchAction: action)
                // A released tap is enough. The destination need not expose an AX editor again.
                host.replies = try [
                    host.reply(opening), host.reply(host.frame(2), source: "o1", facts: touch),
                    host.reply(host.frame(3), source: "o2", facts: key),
                    host.reply(host.frame(4), source: "o3", facts: key)
                ]
                let result = try host.continuous(local())
                XCTAssertEqual(result["ok"] as? Bool, true)
                XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type", "press"])
                XCTAssertEqual(host.fields.dropFirst().first?["y"] as? CGFloat, search.center.y)
                XCTAssertEqual(host.fields.compactMap { $0["reference"] as? String }, ["o1", "o1", "o2", "o3"])
                XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, [query])
            }
        }
    }

    func testExplicitTypeTargetsCurrentFocusWithoutSearchPlanning() throws {
        let host = try TaskHarness()
        let search = TaskHarness.row("Search", 80, role: "search_field")
        let draft = TaskHarness.row("Draft", 340, role: "text_view", ref: "e2", focused: true)
        var page = host.frame(1, [search, draft])
        page.keyboard = true
        host.replies = try [host.reply(page), host.reply(host.frame(2), source: "o1", facts: key)]
        let reply = try host.run([["op": "type", "text": query, "mode": "replace"]])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["mode"] as? String, "replace")
    }

    func testOnlyCompleteProjectedTextCanSkipAQueryEdit() throws {
        for size in [511, 512, 513] {
            let term = String(repeating: "e\u{301}", count: size)
            for suffix in ["", "-stale"] {
                let host = try TaskHarness()
                let field = try host.projectedEditor(term + suffix)
                let reuse = suffix.isEmpty && size <= 512
                host.replies = [try host.reply(host.frame(1, [field]))]
                if !reuse { host.replies.append(try host.reply(host.frame(2), source: "o1", facts: key)) }
                host.replies.append(try host.reply(host.frame(3), source: reuse ? "o1" : "o2", facts: key))
                let result = try host.run([["op": "query", "text": term]])
                XCTAssertEqual(result["ok"] as? Bool, true)
                XCTAssertEqual(host.calls, reuse ? ["batch-inspect", "press"] : ["batch-inspect", "type", "press"])
                if !reuse {
                    XCTAssertEqual(host.fields.dropFirst().first?["mode"] as? String, "replace")
                    XCTAssertEqual(host.fields.dropFirst().first?["text"] as? String, term)
                }
            }
        }
    }

    func testTruncatedFieldPreservesPreviewButDoesNotConfirmOrResumeAnotherQuery() throws {
        let host = try TaskHarness()
        let term = String(repeating: "a", count: 511) + "👩🏾‍💻"
        let original = TaskPage(host.frame(1), result: [:])
        for suffix in ["", "-tail"] {
            var field = try host.projectedEditor(term + suffix)
            field.identity = "search"
            let marker = TaskHarness.row("No results", 260, role: "text", ref: "e3")
            let current = TaskPage(host.frame(2, [field, marker]), result: [:])
            let edit = TaskSearchEdit(source: original, field: field, before: "", text: term)
            var evidence = TaskSearchEvidence(term, live: true, original: original)
            XCTAssertEqual(edit.echo(on: current, continuous: false) != nil, suffix.isEmpty)
            XCTAssertEqual(evidence.context(on: current) != nil, suffix.isEmpty)
            XCTAssertEqual(TaskLiveResults(current, query: term) != nil, suffix.isEmpty)
            field.focused = false
            let row = TaskHarness.row("New results", 250, ref: "e3")
            let result = TaskPage(host.frame(3, [field, row]), result: [:])
            XCTAssertEqual(result.showsQuery(term), suffix.isEmpty)
            XCTAssertEqual(result.recoveredSubmission(term, from: current), suffix.isEmpty)
        }
    }

    func testKeyboardIsEnoughWithMissingUnfocusedOrAmbiguousEditors() throws {
        let bar = TaskHarness.row("Search", 80, role: "search_field", value: "oak")
        let other = TaskHarness.row("Search", 130, role: "search_field", ref: "e3")
        let action = TaskHarness.row("Search", 730, role: "key", ref: "e4")
        let custom = TaskHarness.row("oak", 80, role: "unknown")
        for rows in [[action], [action, custom], [action, bar], [action, bar, other], []] {
            let host = try TaskHarness()
            var opening = host.frame(1, rows)
            if rows.isEmpty {
                opening.inputKeyboard = SystemKeyboard(pinyin: false, choices: [], searchAction: true)
            }
            host.onRequest = { [weak host] _, _ in XCTAssertEqual(host?.reads, 0) }
            host.replies = try [
                host.reply(opening), host.reply(host.frame(2), source: "o1", facts: key),
                host.reply(host.frame(3, [TaskHarness.row("Forest", 230)]), source: "o2", facts: key)
            ]
            let reply = try host.continuous(local())
            XCTAssertEqual(reply["ok"] as? Bool, true, String(describing: reply["error"]))
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
            XCTAssertEqual(host.fields.dropFirst().first?["mode"] as? String, "replace")
            XCTAssertEqual(host.fields.dropFirst().first?["text"] as? String, query)
            XCTAssertEqual(host.fields.last?["key"] as? String, "return")
            XCTAssertEqual(host.reads, 0)
        }
    }

    func testSearchEntryPrefersTextAreaBesideSubmitAndAccessory() throws {
        let host = try TaskHarness()
        let accessory = element("button", "Image search", rect: CGRect(x: 10, y: 75, width: 30, height: 30))
        let prompt = element("text", "Recent term", rect: CGRect(x: 52, y: 80, width: 180, height: 20), ref: "e2")
        let button = element("button", "Search", rect: CGRect(x: 295, y: 72, width: 72, height: 36), ref: "e3")
        let result = host.frame(4, [TaskHarness.row("Forest", 260)])
        let editor = host.frame(2, [TaskHarness.row("Search", 710, role: "key")])
        host.replies = try [
            host.reply(host.frame(1, [accessory, prompt, button])),
            host.reply(editor, source: "o1", facts: touch),
            host.reply(host.frame(3), source: "o2", facts: key),
            host.reply(result, source: "o3", facts: key)
        ]
        let reply = try host.continuous(local())
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type", "press"])
        XCTAssertEqual(host.fields.dropFirst().first?["x"] as? CGFloat, prompt.center.x)
    }

    func testHiddenKeysAndUnclassifiedFindBarAllowALiveEditWithoutReturn() throws {
        let host = try TaskHarness()
        let bar = TaskHarness.row("", 746, role: "unknown", value: "Find")
        host.replies = try [
            host.reply(host.frame(1, [bar])), host.reply(host.frame(2, [bar]), source: "o1", facts: touch),
            host.reply(host.frame(3), source: "o2", facts: key)
        ]
        let result = try host.run([["op": "query", "text": query, "submit": false]])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
    }

    func testRestoredKeyboardDoesNotRestartCompositionFromOldPicture() throws {
        try checkOldKeyboard(restored: true)
        try checkOldKeyboard(restored: false)
    }

    private func checkOldKeyboard(restored: Bool) throws {
        let host = try TaskHarness()
        var first = host.frame(1)
        first.keyboard = true
        first.inputKeyboard = SystemKeyboard(pinyin: true, choices: [])
        var facts: TaskReply = [
            "keyboardReleaseQueued": true, "charactersQueued": 4, "textInputMethod": "ascii-hid",
            "textMode": "replace", "editingShortcutQueued": true
        ]
        if restored { facts["inputSource"] = ["sourceChanges": 2, "sourceRestoration": "observed"] as TaskReply }
        host.replies = try [
            host.reply(first), host.reply(host.frame(2), source: "o1", facts: facts),
            host.reply(host.frame(3), source: "o2", facts: key)
        ]
        let control = try TaskController(entry: .local, fields: ["goal": "Search", "queries": ["leaf"]])
        let reply = try host.continuous(control)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
        XCTAssertNil(control.composition)
    }

    func testEntryFeedbackChangesAutomaticChoiceOnly() throws {
        let host = try TaskHarness()
        let button = element("button", "Search", rect: CGRect(x: 312, y: 79, width: 55, height: 32))
        let first = TaskPage(host.frame(1, [button]), result: [:])
        let hit = try XCTUnwrap(first.searchEntry())
        var memory = SearchEntryHistory()
        let after = TaskPage(host.frame(2, [TaskHarness.row("Unrelated", 200)]), result: [:])
        memory.record(hit, from: first, to: after)
        XCTAssertEqual(memory.lastEffect?["keyboardOrEditor"] as? Bool, false)
        let alt = element("tab", "Search", rect: CGRect(x: 165, y: 735, width: 56, height: 40), ref: "e2")
        let live = TaskPage(host.frame(3, [button, alt]), result: [:])
        XCTAssertEqual(try live.searchEntry(history: memory)?.point, alt.center)
        let point = try TaskLocator(["x": button.center.x, "y": button.center.y], caption: "Search")
        XCTAssertEqual(try point.locate(on: live, decision: live).point, button.center)
    }
}
