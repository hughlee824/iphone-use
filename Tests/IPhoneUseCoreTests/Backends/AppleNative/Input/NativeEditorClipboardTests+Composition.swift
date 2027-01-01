import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    func testMultilineAutoUsesOnlyTheKeyboardOfTheNewlyFocusedEditor() throws {
        for (previous, current) in [("Return", "Send"), ("Send", "Return"), ("Return", "")] {
            let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
            let reader = try editorWorker(keyboard: """
                if os.path.exists(__file__ + '.tapped'):
                    responder = '2'
                    value['textResponder']['objectID'] = responder
                for field in children[:2]: field['attributes']['5004'] = 'UITextView'
                label = '\(previous)' if responder == '1' else '\(current)'
                if label:
                    key = node('5', 'UIAccessibilityElementKBKey', label, 620)
                    key['attributes']['5003'] = 'UIAccessibilityElementKBKey'
                    children.append(key)
                    tree['childCount'] += 1
                    value['candidateCount'] += 1
                """)
            let host = try makeHost(reader, clipboard: clipboard, transport: transport)
            // The simulated focus change follows the actual HID touch, not an AX hit query.
            let tapped = try XCTUnwrap(reader.arguments.last) + ".tapped"
            transport.onSend = { [weak transport] in
                if transport?.destinations.count == 2 {
                    XCTAssertTrue(FileManager.default.createFile(atPath: tapped, contents: Data()))
                }
            }
            let capture = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
            let destination = try XCTUnwrap(capture.nodes.last { $0.role == "text_view" })
            let currentRef = try tap(host, ref + ":" + destination.ref)
            let reply = try issue(host, "type", [
                "reference": currentRef, "mode": "insert", "text": "a\nb"
            ])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            XCTAssertEqual(transport.destinations.filter { $0 == 987 }.count, 2)
            let newline = current == "Return"
            XCTAssertEqual(facts["textInputMethod"] as? String, newline ? "ime-hid" : "apple-pasteboard-hid-paste")
            let composition = facts["composition"] as? TaskReply
            XCTAssertEqual(composition?["lineBreaks"] as? Int, newline ? 1 : nil)
            XCTAssertEqual(clipboard.writes, newline ? 0 : 1)
        }
    }

    func testPinyinReadsTheCurrentResponderAcrossDuplicatePaths() throws {
        try checkAliasComposition(committed: false)
        try checkAliasComposition(committed: true)
    }

    func testPinyinBeforeAnExistingCopyUsesTheActualEdit() throws {
        try checkAliasComposition(committed: false, existing: "中")
        try checkAliasComposition(committed: true, existing: "中")
    }

    private func checkAliasComposition(committed: Bool, existing: String = "") throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let reader = try editorWorker(search: true, keyboard: """
            field = children[0]
            field['attributes']['2006'] = '\(existing)'
            window = node('5', 'UIWindow', '', 0)
            window['attributes'] = {'5003':'UIWindow', '5004':'UIWindow',
                                    '2003':dict(x=0, y=0, width=390, height=844)}
            key = node('6', 'UIAccessibilityElementKBKey', '拼音', 600)
            key['attributes']['5003'] = 'UIAccessibilityElementKBKey'
            paths = [field, field, key]
            if os.path.exists(__file__ + '.composing'):
                paths = [key, field, field]
                if \(committed ? "True" : "False"):
                    field['attributes']['2006'] = '中\(existing)'
                else:
                    field['attributes']['2006'] = 'zhong\(existing)'
                    cell = node('7', 'UICollectionViewCell', '', 510)
                    cell['attributes'].update({'5003':'TUICandidateCell', '5019':'中'})
                    paths.append(cell)
            window.update(children=paths, childCount=len(paths))
            tree.update(children=[window], childCount=1)
            value.update(visibilityCoverage='deduplicated_candidates', reason='candidate_identity_duplicate',
                         candidateCount=len(paths)-1, duplicateCandidateCount=1)
            """)
        let flag = try XCTUnwrap(reader.arguments.last) + ".composing"
        let host = try makeHost(reader, clipboard: clipboard, transport: transport)
        let capture = try host.backend.observe()
        XCTAssertNotNil(NativeTextResponder.focusedInsert(capture))
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        transport.onSend = { [weak transport] in
            transport?.onSend = nil
            XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data()))
        }
        let reply = try issue(host, "type", ["reference": ref, "mode": "insert", "text": "中"])
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertEqual(facts["textInputMethod"] as? String, "ime-hid")
        XCTAssertEqual(facts["transportStatus"] as? String, "sent")
        XCTAssertEqual(facts["charactersQueued"] as? Int, 5)
        let composition = try XCTUnwrap(facts["composition"] as? TaskReply)
        XCTAssertEqual(composition["keyboardReads"] as? Int, 1)
        XCTAssertEqual(composition["selections"] as? Int, committed ? 0 : 1)
        XCTAssertEqual(composition["touches"] as? Int, committed ? 0 : 1)
        XCTAssertEqual(clipboard.writes, 0)
    }
}
