import Foundation
import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    private func range(_ start: Int, _ length: Int) -> [String: Int] {
        ["location": start, "length": length]
    }

    private func editorPayload(_ overrides: [String: Any], focused: Bool = true,
                               ancestors: [[String: Any]] = []) -> [String: Any] {
        var editor = repeatedEditor()
        var native = editor["attributes"] as? [String: Any] ?? [:]
        native["2004"] = 0x40000
        native.merge(overrides) { _, new in new }
        editor["attributes"] = native
        var subtree = editor
        for (index, attributes) in ancestors.enumerated() {
            subtree = record(3 + index, children: [subtree])
            subtree["attributes"] = attributes
        }
        var input = duplicateCandidatePayload(children: [subtree])
        input["candidateCount"] = 1 + ancestors.filter { $0["2025"] != nil }.count
        input["visibilityCoverage"] = "semantic_candidates"
        input.removeValue(forKey: "reason")
        input.removeValue(forKey: "duplicateCandidateCount")
        if !focused { input.removeValue(forKey: "textResponder") }
        return input
    }

    private func editor(_ overrides: [String: Any], focused: Bool = true) throws -> AXNode {
        try AXPSnapshot.decode(editorPayload(overrides, focused: focused), device: "device").nodes[1]
    }

    func testSelectionIsPrivateAndOnlyAvailableForTheFullyVisibleFocusedValue() throws {
        let fields: [String: Any] = ["2006": "abc", "2216": range(0, 3), "2005": range(1, 2)]
        let source = editorPayload(fields)
        let snapshot = try AXPSnapshot.decode(source, device: "device")
        XCTAssertEqual(snapshot.editorSelection, 1..<3)
        XCTAssertNil((snapshot.nodes[1].attributes["nativeAttributes"] as? TaskReply)?["2005"])
        XCTAssertNil(try AXPSnapshot.decode(editorPayload(fields, focused: false), device: "device").editorSelection)
        let partial = editorPayload(fields.merging(["2216": range(1, 2)]) { $1 })
        XCTAssertNil(try AXPSnapshot.decode(partial, device: "device").editorSelection)
        let privateRead = source.merging(["keyboardProjection": true]) { $1 }
        XCTAssertThrowsError(try AXPSnapshot.decode(privateRead, device: "device"))
    }

    func testTextStateSeparatesMissingValueEmptyStringPlaceholderAndRealContent() throws {
        let zero = range(0, 0)
        let chat = try editor(["5004": "UITextView", "2216": zero, "2005": zero])
        XCTAssertEqual(chat.attributes["textState"] as? String, "empty")
        XCTAssertNil(chat.attributes["value"])
        let note = try editor(["5004": "UITextView", "2216": zero, "2006": ""])
        XCTAssertEqual(note.attributes["textState"] as? String, "empty")
        XCTAssertEqual(note.attributes["value"] as? String, "")
        for length in [0, 6] {
            let field = try editor(["2006": "Search", "valueMatchesPlaceholder": true,
                                    "2216": range(0, length), "2005": zero])
            XCTAssertEqual(field.attributes["textState"] as? String, length == 0 ? "empty" : "nonempty")
            XCTAssertEqual(field.attributes["value"] as? String, "Search")
            let native = try XCTUnwrap(field.attributes["nativeAttributes"] as? [String: Any])
            XCTAssertNil(native["valueMatchesPlaceholder"])
        }
        for (value, start, length) in [(" ", 0, 1), ("测🙂\n", 0, 4), (String(repeating: "a", count: 224), 46, 178)] {
            let field = try editor(["2006": value, "2216": range(start, length)])
            XCTAssertEqual(field.attributes["textState"] as? String, "nonempty")
        }
    }

    func testTextStateRequiresVisibleAncestryAndAnUnclippedEditor() throws {
        let image = try screenshot()
        func scroll(_ top: Int, visible: Bool = true) -> [String: Any] {
            ["5004": "UIScrollView", "2025": visible, "2003": ["x": 0, "y": top, "width": 390, "height": 300]]
        }
        let cases: [([[String: Any]], Bool)] = [
            ([scroll(0)], true),
            ([["5004": "UIView"], scroll(0, visible: false)], false),
            ([scroll(20)], false), // Partially clipped. The editor spans y=10...46.
            ([scroll(100)], false),
            ([["5004": "UITableViewCell"], ["5004": "UITableView"]], false)
        ]
        for (ancestors, exposed) in cases {
            for length in [0, 1] {
                let input = editorPayload(["2216": range(0, length), "2005": range(0, 0)], ancestors: ancestors)
                let capture = try AXPObservation.capture(
                    device: "device", generation: "generation", read: { _ in input },
                    screenshot: { image }, checkCancellation: {})
                let field = try XCTUnwrap(capture.nodes.last)
                let state = length == 0 ? "empty" : "nonempty"
                XCTAssertEqual(field.attributes["keyboardFocus"] as? Bool, true)
                XCTAssertEqual(field.attributes["textState"] as? String, exposed ? state : "unknown")
                let lines = StandardCompactAX.lines(capture, id: "o1")
                XCTAssertEqual(lines.contains { $0.contains("text_state=\(state)") }, exposed)
            }
        }
    }

    func testTextStateRejectsConflictsUnsupportedRangesAndAmbiguousEditors() throws {
        let zero = range(0, 0)
        let inputs: [[String: Any]] = [
            [:], ["2006": ""], ["2216": NSNull()], ["2216": range(-1, 0)], ["2216": range(0, -1)],
            ["2216": range(Int(Int32.max), 0)], ["2216": range(1, Int(Int32.max) - 1)],
            ["2216": ["location": false, "length": 0] as [String: Any]], ["2216": range(1, 0)],
            ["2216": zero, "2006": "draft"], ["2216": zero, "2006": NSNull()], ["2216": zero, "2006": 0],
            ["2216": zero, "2006": "draft", "valueMatchesPlaceholder": false],
            ["2216": zero, "2006": "draft", "valueMatchesPlaceholder": 1],
            ["2216": zero, "2006": "draft", "5043": "draft"],
            ["2216": zero, "2005": range(1, 0)], ["2216": zero, "2005": NSNull()],
            ["2216": range(0, 1), "2006": ""], ["2216": zero, "2025": false], ["2216": zero, "2025": NSNull()],
            ["2216": zero, "2004": 0x1040000], ["2216": zero, "2004": false],
            ["2216": zero, "2003": ["x": 10, "y": -10, "width": 60, "height": 44]]
        ]
        for input in inputs {
            XCTAssertEqual(try editor(input).attributes["textState"] as? String, "unknown", "\(input)")
        }
        XCTAssertEqual(try editor(["2216": zero], focused: false).attributes["textState"] as? String, "unknown")
        XCTAssertNil(try editor(["5004": "UIButton"]).attributes["textState"])
    }

    func testTextStateAppearsInCompactAndInspectWithoutChangingResponderIdentity() throws {
        let image = try screenshot()
        let lease = UUID().uuidString
        func capture(_ attributes: [String: Any]) throws -> CapturedObservation {
            var input = editorPayload(attributes)
            input.removeValue(forKey: "cleanup")
            input["connectionLease"] = ["state": "current", "generation": lease, "requestID": UUID().uuidString]
            return try AXPObservation.capture(
                device: "device", generation: "generation", read: { _ in input },
                screenshot: { image }, checkCancellation: {})
        }
        let before = try capture([:])
        let after = try capture(["2216": range(0, 0), "2005": range(0, 0), "5043": "Search"])
        XCTAssertEqual(try XCTUnwrap(NativeTextResponder(before)), try XCTUnwrap(NativeTextResponder(after)))
        XCTAssertEqual(before.nodes[1].attributes["nativeAttributes"] as? NSDictionary,
                       after.nodes[1].attributes["nativeAttributes"] as? NSDictionary)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        let output = try cache.store(after)
        let text = try XCTUnwrap(output["text"] as? String)
        XCTAssertTrue(text.contains("keyboard_focus=true text_state=empty"))
        XCTAssertFalse(text.contains("ax_value="))
        let detail = try cache.inspect(ObservationReference("o1:e2"), offset: 0, query: nil)
        XCTAssertTrue(try XCTUnwrap(detail["text"] as? String).contains("\"textState\":\"empty\""))
    }
}
