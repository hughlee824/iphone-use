import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    func testDirectPastesOnlyReadNewTextAndNeedNoIntermediateFinish() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let host = try makeHost(editorWorker(), clipboard: clipboard, transport: transport, policy: .replace)
        let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
        var tokens = Set<String>()
        for (index, value) in ["第一段", "Emoji 🧪"].enumerated() {
            clipboard.onRead = { [weak clipboard] in
                XCTAssertEqual(clipboard?.writes, index + 1)
            }
            let capture = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
            let reply = try issue(host, "type-with-method", [
                "reference": ref, "mode": "insert", "text": value, "textMethod": index == 0 ? "paste" : "auto"
            ])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            XCTAssertEqual(facts["pasteShortcutQueued"] as? Bool, true)
            let board = try XCTUnwrap(facts["pasteboard"] as? TaskReply)
            XCTAssertEqual(board["policy"] as? String, "replace")
            XCTAssertEqual(board["ownershipConfirmed"] as? Bool, true)
            XCTAssertEqual(board["restorePending"] as? Bool, false)
            tokens.insert(try XCTUnwrap(board["transactionID"] as? String))
            XCTAssertNil(backend.upgradeBlocker)
            XCTAssertEqual(clipboard.items.first?.flavors["public.text"], Data(value.utf8))
            XCTAssertEqual(clipboard.writes, index + 1)
            XCTAssertEqual(clipboard.reads, (index + 1) * 2)
            XCTAssertEqual(clipboard.snapshots, (index + 1) * 5)
        }
        XCTAssertEqual(tokens.count, 2)
        _ = backend.pasteboard?.close()
        XCTAssertEqual(clipboard.writes, 2)
    }

    func testUncertainDirectWriteNeverQueuesShortcutOrRetries() throws {
        for lostReply in [false, true] {
            let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
            clipboard.failWrite = lostReply
            clipboard.unresolvedReads = lostReply ? 0 : 1
            let host = try makeHost(editorWorker(), clipboard: clipboard, transport: transport, policy: .replace)
            let capture = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
            let reply = try issue(host, "type-with-method", [
                "reference": ref, "mode": "insert", "text": "Δ", "textMethod": "paste"
            ])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            let board = try XCTUnwrap(facts["pasteboard"] as? TaskReply)
            XCTAssertEqual(board["writeUncertain"] as? Bool, true)
            XCTAssertNotEqual(facts["pasteShortcutQueued"] as? Bool, true)
            XCTAssertTrue(transport.reports.isEmpty)
            XCTAssertEqual(clipboard.writes, 1)
        }
    }

    private func backupEdit(_ text: String, clipboard: TouchPasteTestIO, delegated: Bool = true,
                            changing: Bool = false) throws -> (TaskReply, Int) {
        let transport = KeyboardTransport()
        let worker = try editorWorker(search: true)
        if changing {
            let changed = try XCTUnwrap(worker.arguments.last) + ".changed"
            clipboard.onRead = { XCTAssertTrue(FileManager.default.createFile(atPath: changed, contents: Data())) }
        }
        let host = try makeHost(worker, clipboard: clipboard, transport: transport)
        let capture = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        let node = try XCTUnwrap(capture.nodes.first { $0.role == "search_field" })
        let response = try issue(host, "type-with-method", [
            "reference": ref + ":" + node.ref, "text": text, "mode": "insert", "textMethod": "paste",
            "expectedText": "", "includeTaskFrame": true, "taskSearchEdit": delegated
        ])
        return (response, transport.reports.count)
    }

    func testUnresolvedOriginalMayBeReadTwiceBeforeOneWrite() throws {
        let board = TouchPasteTestIO()
        board.unresolvedReads = 1
        let (reply, count) = try backupEdit("林间", clipboard: board)
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertEqual(facts["textInputMethod"] as? String, "apple-pasteboard-hid-paste")
        XCTAssertEqual(facts["pasteShortcutQueued"] as? Bool, true)
        XCTAssertEqual(facts["keyboardReleaseQueued"] as? Bool, true)
        XCTAssertEqual(count, 3)
        XCTAssertEqual(board.writes, 1)
    }

    func testFallbackUsesFreshEditorValidationAndOneASCIISequenceWithoutPaste() throws {
        let board = TouchPasteTestIO()
        board.unresolvedReads = 3
        let original = board.items
        let phrase = "Silver Trail"
        let (reply, count) = try backupEdit(phrase, clipboard: board)
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        let checks = try XCTUnwrap(facts["preInputChecks"] as? [TaskReply])
        XCTAssertEqual(checks.compactMap { $0["stage"] as? String }, ["before_clipboard", "before_input"])
        XCTAssertTrue(checks.allSatisfy { $0["sameTextResponderConfirmed"] as? Bool == true })
        XCTAssertEqual(facts["textInputMethod"] as? String, "ascii-hid")
        XCTAssertEqual(facts["charactersQueued"] as? Int, phrase.utf8.count)
        XCTAssertEqual(facts["keyboardReleaseQueued"] as? Bool, true)
        XCTAssertNil(facts["pasteShortcutQueued"])
        XCTAssertNil(facts["pasteboard"])
        XCTAssertGreaterThan(count, 0)
        XCTAssertEqual(board.reads, 2)
        XCTAssertEqual(board.writes, 0)
        XCTAssertEqual(board.items, original)
    }

    func testCannotSwitchTransportAcrossAChangeOrWhenKeysCannotRepresentTheRequestedText() throws {
        for reason in ["focus", "owner", "manual", "unicode", "newline", "read_error"] {
            let clipboard = TouchPasteTestIO()
            clipboard.unresolvedReads = 3
            clipboard.changeOnRead = reason == "owner"
            clipboard.failRead = reason == "read_error"
            let text = ["unicode": "银杉", "newline": "Trail\n"][reason] ?? "Silver Trail"
            let (reply, count) = try backupEdit(text, clipboard: clipboard, delegated: reason != "manual",
                                                changing: reason == "focus")
            XCTAssertEqual(reply["outcome"] as? String, "not_dispatched", reason)
            XCTAssertEqual(count, 0, reason)
            XCTAssertEqual(clipboard.writes, 0, reason)
            XCTAssertEqual(clipboard.reads, ["manual", "owner", "read_error"].contains(reason) ? 1 : 2, reason)
        }
    }
}
