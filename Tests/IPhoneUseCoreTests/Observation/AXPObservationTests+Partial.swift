import Foundation
import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    private func missingCandidates() -> [String: Any] {
        func structural(_ identifier: Int, _ attributes: [String: Any],
                        children: [[String: Any]] = []) -> [String: Any] {
            var node = record(identifier, children: children)
            var native = node["attributes"] as? [String: Any] ?? [:]
            native.removeValue(forKey: "2025")
            native.merge(attributes) { _, new in new }
            node["attributes"] = native
            return node
        }
        let field = structural(2, ["5004": "UITextField", "2006": "测"])
        let behind = structural(3, ["2001": "Background content"])
        let keys = structural(4, ["5003": "UIKeyboardLayoutStar", "2001": "Keyboard layout"])
        var value = payload(tree: structural(1, [:], children: [field, behind, keys]))
        value["textResponder"] = ["pid": 123, "objectID": "2"]
        value["collectionStrategy"] = "full_tree_candidate_visibility_keyboard_batch_v1"
        value["visibilityCoverage"] = "unavailable"
        value["reason"] = "candidate_result_missing"
        value["candidateCount"] = NSNull()
        value["keyboardBatchedCandidateCount"] = 0
        value["supplementalElements"] = []
        return value
    }

    private func observePartial(_ value: [String: Any]) throws -> CapturedObservation {
        let image = try screenshot()
        return try AXPObservation.capture(
            device: "device", generation: "generation", read: { _ in value },
            screenshot: { image }, checkCancellation: {})
    }

    func testPartialAXKeepsStructureButPresentsOnlyIndependentFocus() throws {
        let capture = try observePartial(missingCandidates())
        XCTAssertEqual(capture.metadata["axStatus"] as? String, "partial")
        XCTAssertEqual(capture.metadata["sourceTruncated"] as? Bool, true)
        let collection = try XCTUnwrap(capture.metadata["axCollection"] as? [String: Any])
        XCTAssertTrue(collection["candidateCount"] is NSNull)
        XCTAssertEqual(collection["reason"] as? String, "candidate_result_missing")
        XCTAssertEqual(capture.nodes.count, 4)
        XCTAssertTrue(capture.nodes.allSatisfy { $0.attributes["visible"] == nil })
        XCTAssertNil(NativeTextResponder(capture))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        let output = try cache.store(capture)
        let text = try XCTUnwrap(output["text"] as? String)
        XCTAssertEqual(output["axStatus"] as? String, "partial")
        XCTAssertTrue(text.contains("ax=partial reason=candidate_result_missing visibility=unknown"))
        XCTAssertTrue(text.contains("[e2?] text_field"))
        XCTAssertTrue(text.contains("ax_value=\"测\" keyboard_focus=true"))
        XCTAssertTrue(text.contains("screenshot="))
        XCTAssertFalse(text.contains("Background content"))
        XCTAssertFalse(text.contains("Keyboard layout"))
        let detail = try cache.inspect(ObservationReference("o1"), offset: 0, query: "Background")
        let inspected = try XCTUnwrap(detail["text"] as? String)
        XCTAssertTrue(inspected.contains("visibility=unknown"))
        XCTAssertTrue(inspected.contains("Background content"))
    }

    func testMissingCandidateListWithoutMatchingResponderDoesNotExpandStructure() throws {
        var value = missingCandidates()
        value.removeValue(forKey: "textResponder")
        let capture = try observePartial(value)
        let lines = StandardCompactAX.lines(capture, id: "o1")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].hasPrefix("[app] example.test"))
        XCTAssertTrue(PresentedAX.project(capture).indices.isEmpty)
        value["visibilityCoverage"] = "semantic_candidates"
        value["candidateCount"] = 0
        value.removeValue(forKey: "reason")
        let empty = try observePartial(value)
        XCTAssertEqual(empty.metadata["axStatus"] as? String, "available")
        XCTAssertEqual(empty.metadata["sourceTruncated"] as? Bool, false)
    }

    func testPartialAXRequiresConsistentEvidenceAndOriginalContext() throws {
        let changes: [String: Any] = [
            "candidateCount": 0, "keyboardBatchedCandidateCount": 1, "reason": "invalid",
            "supplementalElements": [record(8)], "tree": record(1), "rootStable": false,
            "selectionStable": false, "collectionStrategy": "unknown", "keyboardWindowProbed": true
        ]
        for (key, change) in changes {
            var value = missingCandidates()
            value[key] = change
            XCTAssertThrowsError(try AXPSnapshot.decode(value, device: "device"), key)
        }
        var value = missingCandidates()
        var display = try XCTUnwrap(value["display"] as? [String: Any])
        display["displayID"] = 2
        value["display"] = display
        let rejected = try observePartial(value)
        XCTAssertTrue(rejected.nodes.isEmpty)
        XCTAssertEqual(rejected.metadata["axStatus"] as? String, "unavailable")
        XCTAssertEqual(rejected.screenshot, try screenshot().screenshot)
    }
}
