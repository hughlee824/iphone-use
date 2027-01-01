import XCTest
@testable import IPhoneUseCore

final class NativeTextSpaceTests: XCTestCase {
    private func sample(lease: String, field: String = "2", focus: Bool = true, display: String = "screen",
                        bundle: String = "example", pid: Int = 1, role: String = "text_field") -> CapturedObservation {
        let node = AXNode(index: 0, parent: nil, role: role, attributes: [
            "externalProcessReference": false, "keyboardFocus": focus, "visible": true,
            "frame": ["x": 2.0, "y": 140.0, "width": 280.0, "height": 42.0],
            "nativeElement": ["pid": pid, "objectID": field] as TaskReply,
            "textState": "empty", "value": "Placeholder"
        ])
        let metadata: TaskReply = ["axApplicationBundleId": bundle, "axStatus": "available", "displayID": UInt64(1),
                                   "axCleanup": ["connectionLease": ["generation": lease]], "displayUniqueID": display]
        return CapturedObservation(nodes: [node], metadata: metadata, screenshot: Data())
    }

    private func counter(_ label: String = "0/8", yPos: Double = 150, visible: Bool = true,
                         pid: Int = 1, role: String = "text") -> AXNode {
        AXNode(index: 1, parent: nil, role: role, attributes: [
            "externalProcessReference": false, "visible": visible, "label": label,
            "frame": ["x": 290.0, "y": yPos, "width": 80.0, "height": 20.0],
            "nativeElement": ["pid": pid, "objectID": "3"] as TaskReply
        ])
    }

    func testNearbyVisibleCounterBelongsToFocusedEditorAndIgnoresPlaceholder() throws {
        let capture = sample(lease: UUID().uuidString)
        let editor = try XCTUnwrap(NativeTextResponder(capture))
        let space = editor.space(in: capture.nodes + [counter()], selection: nil)
        XCTAssertEqual(space?.remaining(mode: "insert"), 8)
        for other in [counter(yPos: 420), counter(pid: 3), counter(visible: false),
                      counter("1/4"), counter(role: "button")] {
            XCTAssertNil(editor.space(in: capture.nodes + [other], selection: nil))
        }
        XCTAssertNil(editor.space(in: capture.nodes + [counter(), counter("0/4")], selection: nil))
        XCTAssertNil(editor.space(in: capture.nodes + capture.nodes + [counter()], selection: nil))
    }

    func testClippingPreferenceExpiresAtAnyObservedEditorBoundary() throws {
        let lease = UUID().uuidString
        let editor = try XCTUnwrap(NativeTextResponder(sample(lease: lease)))
        let hint = try XCTUnwrap(NativeClippedEdit(editor: editor, context: sample(lease: lease).metadata))
        let basic: TaskReply = ["displayID": UInt64(1), "displayUniqueID": NSNull()]
        let withoutName = try XCTUnwrap(NativeClippedEdit(editor: editor, context: basic))
        XCTAssertTrue(withoutName.matches(editor, context: basic))
        XCTAssertFalse(withoutName.matches(editor, context: ["displayID": UInt64(2)]))
        XCTAssertTrue(hint.matches(sample(lease: lease)))
        for other in [sample(lease: UUID().uuidString), sample(lease: lease, focus: false),
                      sample(lease: lease, display: "second"), sample(lease: lease, field: "3"),
                      sample(lease: lease, pid: 42), sample(lease: lease, bundle: "another"),
                      sample(lease: lease, role: "text_view")] {
            XCTAssertFalse(hint.matches(other))
        }
    }
}

extension NativeEditorClipboardTests {
    func testAutomaticReplaceUsesWholeValueBeforeSpellingWhenCounterIsNarrow() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let reader = try editorWorker(search: true, keyboard: """
            children[2]['attributes'].update({'2001':'0 / 4', '5003':'UILabel'})
            key = node('5', 'UIAccessibilityElementKBKey', '拼音', 600)
            key['attributes']['5003'] = 'UIAccessibilityElementKBKey'
            children.append(key)
            tree['childCount'] += 1
            value['candidateCount'] += 1
            """)
        let host = try makeHost(reader, clipboard: clipboard, transport: transport)
        let capture = try host.backend.observe()
        let editor = try XCTUnwrap(NativeTextResponder(capture))
        XCTAssertEqual(editor.space(in: capture.nodes, selection: nil)?.remaining(mode: "insert"), 4)
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        let reply = try issue(host, "type", ["reference": ref, "mode": "replace", "text": "中文"])
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertEqual(facts["textInputMethod"] as? String, "apple-pasteboard-hid-paste")
        XCTAssertEqual(facts["pasteShortcutQueued"] as? Bool, true)
        XCTAssertEqual(facts["editingShortcutQueued"] as? Bool, true)
        XCTAssertNil(facts["composition"])
        XCTAssertEqual(clipboard.writes, 1)
    }
}
