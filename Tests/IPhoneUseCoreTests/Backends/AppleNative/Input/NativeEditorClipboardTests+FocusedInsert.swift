import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    func testFocusedInsertUsesTheSameResponderEvenWhenAXReportsItCovered() throws {
        for (text, method) in [("a", "ascii-hid"), ("📝", "apple-pasteboard-hid-paste")] {
            let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
            let reader = try editorWorker(keyboard: """
                children[0]['attributes']['2025'] = False
                """)
            let host = try makeHost(reader, clipboard: clipboard, transport: transport, policy: .replace)
            let capture = try host.backend.observe()
            let editor = try XCTUnwrap(AXNode.keyboardFocus(in: capture.nodes))
            XCTAssertEqual(editor.attributes["visible"] as? Bool, false)
            let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
            let reply = try issue(host, "type", ["reference": ref, "mode": "insert", "text": text])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            XCTAssertEqual(facts["textInputMethod"] as? String, method)
            XCTAssertEqual(facts["focusTapQueued"] as? Bool, false)
            XCTAssertEqual(facts["preInputCaptures"] as? Int, 0)
            let checks = try XCTUnwrap(facts["preInputChecks"] as? [TaskReply])
            XCTAssertTrue(checks.allSatisfy { $0["sameTextResponderConfirmed"] as? Bool == true })
            XCTAssertEqual(checks.last?["stage"] as? String, text == "a" ? "before_input" : "after_clipboard")
            XCTAssertEqual(clipboard.writes, text == "a" ? 0 : 1)
            XCTAssertFalse(transport.reports.isEmpty)
        }
    }

    func testCoveredResponderChangingDuringPasteNeverReceivesTheShortcut() throws {
        let reader = try editorWorker(keyboard: """
            for field in children[:2]: field['attributes']['2025'] = False
            if staged: value['textResponder']['objectID'] = '2'
            """)
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let staged = try XCTUnwrap(reader.arguments.last) + ".staged"
        clipboard.onRead = { [weak clipboard] in
            if clipboard?.writes == 1 {
                XCTAssertTrue(FileManager.default.createFile(atPath: staged, contents: Data()))
            }
        }
        let host = try makeHost(reader, clipboard: clipboard, transport: transport, policy: .replace)
        let ref = try XCTUnwrap(host.observations.store(host.backend.observe())["observation"] as? String)
        let reply = try issue(host, "type", ["reference": ref, "mode": "insert", "text": "📝"])
        XCTAssertEqual((reply["error"] as? TaskReply)?["code"] as? String, "native_keyboard_focus_unverified")
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        let checks = try XCTUnwrap(facts["preInputChecks"] as? [TaskReply])
        XCTAssertEqual(checks.last?["stage"] as? String, "after_clipboard")
        XCTAssertEqual(checks.last?["sameTextResponderConfirmed"] as? Bool, false)
        XCTAssertEqual(clipboard.writes, 1)
        XCTAssertTrue(transport.reports.isEmpty)
    }

    func testCompositionKeepsTheSameCoveredRecipientAfterTheFirstKey() throws {
        let reader = try editorWorker(keyboard: """
            field = children[0]['attributes']
            field.update({'2006':'', '2025':False})
            key = node('5', 'UIAccessibilityElementKBKey', '拼音', 900)
            key['attributes']['5003'] = 'UIAccessibilityElementKBKey'
            children.append(key)
            tree['childCount'] += 1
            value['candidateCount'] += 1
            if os.path.exists(__file__ + '.composing'): field['2006'] = '中'
            """)
        let marker = try XCTUnwrap(reader.arguments.last) + ".composing"
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let host = try makeHost(reader, clipboard: clipboard, transport: transport)
        let ref = try XCTUnwrap(host.observations.store(host.backend.observe())["observation"] as? String)
        transport.onSend = { [weak transport] in
            transport?.onSend = nil
            XCTAssertTrue(FileManager.default.createFile(atPath: marker, contents: Data()))
        }
        let reply = try issue(host, "type", ["reference": ref, "mode": "insert", "text": "中"])
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertEqual(facts["textInputMethod"] as? String, "ime-hid")
        XCTAssertEqual(facts["transportStatus"] as? String, "sent")
        XCTAssertEqual((facts["composition"] as? TaskReply)?["keyboardReads"] as? Int, 1)
        XCTAssertEqual(clipboard.writes, 0)
    }

    func testCoveredEditorDoesNotBecomeAReplacementOrTapTarget() throws {
        let reader = try editorWorker(keyboard: """
            for field in children[:2]: field['attributes']['2025'] = False
            """)
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let host = try makeHost(reader, clipboard: clipboard, transport: transport)
        let capture = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        for (reference, mode) in [(ref, "replace"), (ref, "append"), (ref + ":e2", "insert"),
                                  (ref + ":e3", "insert")] {
            let action = try DeviceAction(operation: "type", request: [
                "reference": reference, "mode": mode, "text": "x"
            ], allowScreenText: true)
            XCTAssertThrowsError(try host.observations.resolveTarget(for: action))
        }
        XCTAssertTrue(transport.reports.isEmpty)
    }
}
