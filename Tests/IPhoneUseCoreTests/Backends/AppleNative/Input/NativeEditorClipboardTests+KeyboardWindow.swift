import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    func testPostInputExactTextComesOnlyFromTheSameEditorWithoutAcknowledgingHID() throws {
        for variant in ["same", "covered", "changed", "different"] {
            let transport = KeyboardTransport()
            let reader = try editorWorker(search: true, keyboard: """
                if os.path.exists(__file__ + '.typed'):
                    children[0]['attributes'].update({'2006':'y' if '\(variant)' == 'different' else 'x',
                                                     '2216':dict(location=0, length=1)})
                    if '\(variant)' == 'changed': value['textResponder']['objectID'] = '2'
                elif '\(variant)' == 'covered':
                    children[0]['attributes']['2025'] = False
                """)
            let host = try makeHost(reader, clipboard: TouchPasteTestIO(), transport: transport)
            let source = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(source)["observation"] as? String)
            let flag = try XCTUnwrap(reader.arguments.last) + ".typed"
            transport.onSend = { [weak transport] in
                transport?.onSend = nil
                XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data()))
            }
            let reply = try issue(host, "type", ["reference": ref, "mode": "insert", "text": "x"])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            let exact = variant == "same" || variant == "covered"
            XCTAssertEqual(facts["observedEditorTextMatches"] as? Bool, exact ? true : nil, variant)
            XCTAssertEqual(reply["outcome"] as? String, "unknown")
            XCTAssertEqual(transport.reports.count, 2)
        }
    }

    func testSlowDirectFocusReadRenewsLocallyWithoutReplayingTheTap() throws {
        for changed in [false, true] {
            let transport = KeyboardTransport()
            let reader = try editorWorker(afterFocus: """
                if not command.get('focusPoint'):
                    time.sleep(0.51)
                    responder = '\(changed ? "1" : "2")'
                """.replacingOccurrences(of: "\n", with: "\n    "))
            let host = try makeHost(reader, clipboard: TouchPasteTestIO(), transport: transport)
            let capture = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
            let reply = try issue(host, "type", ["reference": ref + ":e3", "text": "x", "mode": "insert"])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            let checks = try XCTUnwrap(facts["preInputChecks"] as? [TaskReply])
            XCTAssertEqual(checks.filter { $0["stage"] as? String == "before_input" }.count, 2)
            XCTAssertEqual(facts["focusTapQueued"] as? Bool, true)
            XCTAssertEqual(transport.destinations.filter { $0 == 987 }.count, 2)
            XCTAssertEqual(facts["charactersQueued"] as? Int, changed ? nil : 1)
            XCTAssertEqual(reply["outcome"] as? String, "unknown")
        }
    }

    private func numberedWindow(_ variant: String) throws -> NativeObservationWorker {
        try editorWorker(search: true, keyboard: """
            key = node('5', 'UIAccessibilityElementKBKey', '拼音', 620)
            key['attributes']['5003'] = 'UIAccessibilityElementKBKey'
            children.append(key)
            if os.path.exists(__file__ + '.typing'):
                scoped = command.get('axDemand') == 'keyboard'
                if scoped:
                    value['keyboardProjection'] = True
                    for k in ['collectionStrategy', 'visibilityCoverage', 'candidateCount',
                              'keyboardBatchedCandidateCount', 'supplementalElements']:
                        del value[k]
                if '\(variant)' == 'different': value['textResponder']['objectID'] = '2'
                digit = node('7', 'UILabel', '4' if scoped else '6', 530)
                digit['attributes']['5003'] = 'UILabel'
                cell = node('6', 'UICollectionViewCell', '', 530)
                word = '钟' if scoped and '\(variant)' == 'missing' else '中'
                cell['attributes'].update({'5003':'TUICandidateCell', '5019':word})
                cell.update(children=[digit], childCount=1)
                if scoped:
                    digit['attributes']['2025'] = False
                    strip = node('8', 'UIView', '', 530)
                    strip['attributes']['5003'] = 'UIKeyboardCandidateInlineFloatingView'
                    strip.update(children=[cell], childCount=1)
                    children.append(strip)
                else:
                    children.append(cell)
            tree['childCount'] = len(children)
            if 'candidateCount' in value: value['candidateCount'] = 4 if len(children)==4 else 6
            """)
    }

    func testNumberedChoicesUseLiveWindowAndFallBackWithoutRetyping() throws {
        for variant in ["match", "missing", "different"] {
            let transport = KeyboardTransport(), board = TouchPasteTestIO()
            let worker = try numberedWindow(variant)
            let host = try makeHost(worker, clipboard: board, transport: transport)
            let source = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(source)["observation"] as? String)
            let flag = try XCTUnwrap(worker.arguments.last) + ".typing"
            transport.onSend = { [weak transport] in
                transport?.onSend = nil
                XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data()))
            }
            let reply = try issue(host, "type", ["reference": ref, "mode": "insert", "text": "中"])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            XCTAssertEqual(board.writes, 0)
            if variant == "different" {
                XCTAssertEqual(facts["transportStatus"] as? String, "uncertain")
                XCTAssertEqual(transport.reports.count, 10)
                continue
            }
            let timing = try XCTUnwrap(facts["keyboardTiming"] as? TaskReply)
            XCTAssertEqual(timing["scopedReads"] as? Int, 1)
            XCTAssertEqual(timing["fullReads"] as? Int, variant == "match" ? 0 : 1)
            XCTAssertEqual(transport.reports.count, 12)
            let keys = try NativeKeyboard.keys(for: variant == "match" ? "4" : "6", mode: "insert")
            XCTAssertEqual(transport.reports.dropLast().last?.prefix(31),
                           NativeKeyboard.report(keys[0], timestamp: 0).prefix(31))
        }
    }
}
