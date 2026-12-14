import Foundation
import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    private func structureOnly(_ reason: String) -> [String: Any] {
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
        value["reason"] = reason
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
        try checkPartialPresentation("candidate_result_missing")
        try checkPartialPresentation("candidate_identity_duplicate")
    }

    private func checkPartialPresentation(_ reason: String) throws {
        let capture = try observePartial(structureOnly(reason))
        XCTAssertEqual(capture.metadata["axStatus"] as? String, "partial")
        XCTAssertEqual(capture.metadata["sourceTruncated"] as? Bool, true)
        let collection = try XCTUnwrap(capture.metadata["axCollection"] as? [String: Any])
        XCTAssertTrue(collection["candidateCount"] is NSNull)
        XCTAssertEqual(collection["reason"] as? String, reason)
        XCTAssertEqual(capture.nodes.count, 4)
        XCTAssertTrue(capture.nodes.allSatisfy { $0.attributes["visible"] == nil })
        XCTAssertNil(NativeTextResponder(capture))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        let output = try cache.store(capture)
        let text = try XCTUnwrap(output["text"] as? String)
        XCTAssertEqual(output["axStatus"] as? String, "partial")
        XCTAssertTrue(text.contains("ax=partial reason=\(reason) visibility=unknown refs=inspect_only"))
        XCTAssertTrue(text.contains("[e2?] text_field"))
        XCTAssertTrue(text.contains("ax_value=\"测\" keyboard_focus=true"))
        XCTAssertTrue(text.contains("screenshot="))
        XCTAssertFalse(text.contains("Background content"))
        XCTAssertFalse(text.contains("Keyboard layout"))
        let detail = try cache.inspect(ObservationReference("o1"), offset: 0, query: "Background")
        let inspected = try XCTUnwrap(detail["text"] as? String)
        XCTAssertTrue(inspected.contains("reason=\(reason) visibility=unknown refs=inspect_only"))
        XCTAssertTrue(inspected.contains("Background content"))
    }

    func testDuplicateCandidatesCannotAuthorizeASelectedEditorOrRevalidateLiveFocus() throws {
        var value = structureOnly("candidate_identity_duplicate")
        value.removeValue(forKey: "cleanup")
        value["connectionLease"] = [
            "state": "current", "generation": UUID().uuidString, "requestID": UUID().uuidString
        ]
        let partial = try observePartial(value)
        let editor = try XCTUnwrap(partial.nodes.first { $0.role == "text_field" })
        XCTAssertNil(NativeTextResponder(partial))
        XCTAssertNil(NativeTextResponder(partial, selecting: editor))
        let duplicate = try AXPSnapshot.decode(value, device: "device")

        // The same editor, lease and display must otherwise pass the pre-input check.
        value["visibilityCoverage"] = "semantic_candidates"
        value["candidateCount"] = 0
        value.removeValue(forKey: "reason")
        let normal = try AXPSnapshot.decode(value, device: "device")
        let complete = try observePartial(value)
        let responder = try XCTUnwrap(NativeTextResponder(complete))
        let selected = try XCTUnwrap(complete.nodes.first { $0.role == "text_field" })
        XCTAssertNotNil(NativeTextResponder(complete, selecting: selected))
        let source: [String: Any] = [
            "displayRotation": "rot0", "nativeRotation": "rot0", "displayID": UInt64(1), "displayUniqueID": "display"
        ]
        XCTAssertTrue(responder.matchesFocus(normal, source: source, screen: normal.screen))
        XCTAssertFalse(responder.matchesFocus(duplicate, source: source, screen: normal.screen))
    }

    func testMissingCandidateListWithoutMatchingResponderDoesNotExpandStructure() throws {
        var value = structureOnly("candidate_result_missing")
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
        try checkPartialValidation("candidate_result_missing")
        try checkPartialValidation("candidate_identity_duplicate")
    }

    private func checkPartialValidation(_ reason: String) throws {
        let changes: [String: Any] = [
            "candidateCount": 0, "keyboardBatchedCandidateCount": 1, "reason": "invalid",
            "supplementalElements": [record(8)], "tree": record(1), "rootStable": false,
            "selectionStable": false, "collectionStrategy": "unknown", "keyboardWindowProbed": true
        ]
        for (key, change) in changes {
            var value = structureOnly(reason)
            value[key] = change
            XCTAssertThrowsError(try AXPSnapshot.decode(value, device: "device"), key)
        }
        var value = structureOnly(reason)
        var display = try XCTUnwrap(value["display"] as? [String: Any])
        display["displayID"] = 2
        value["display"] = display
        let rejected = try observePartial(value)
        XCTAssertTrue(rejected.nodes.isEmpty)
        XCTAssertEqual(rejected.metadata["axStatus"] as? String, "unavailable")
        XCTAssertEqual(rejected.screenshot, try screenshot().screenshot)
    }
}
