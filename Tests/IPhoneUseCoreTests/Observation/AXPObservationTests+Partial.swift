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

    func testApplicationOnlyPreservesScreenshotAndIdentityWithoutActionableElements() throws {
        var value = structureOnly("application_only")
        var root = record(1)
        root["attributes"] = ["3003": "example.test"]
        value["tree"] = root
        value.removeValue(forKey: "textResponder")
        let capture = try observePartial(value)
        XCTAssertEqual(capture.partialAXReason, .applicationOnly)
        XCTAssertEqual(capture.metadata["sourceTruncated"] as? Bool, true)
        XCTAssertFalse(capture.screenshot.isEmpty)
        XCTAssertNil(NativeTextResponder(capture))
        var metadata = capture.metadata
        metadata["displayID"] = UInt64(1)
        let screen = CapturedObservation(nodes: capture.nodes, metadata: metadata, screenshot: capture.screenshot)
        let frame = try TaskFrame.project(screen, id: "o4")
        XCTAssertEqual(frame.bundle, "example.test")
        XCTAssertTrue(frame.partial && frame.elements.isEmpty)
        XCTAssertTrue(frame.deferredSearchEditor)
        for key in ["rootStable", "selectionStable"] {
            var conflict = value
            conflict[key] = false
            XCTAssertThrowsError(try AXPSnapshot.decode(conflict, device: "device"))
        }
        XCTAssertThrowsError(try AXPSnapshot.decode(structureOnly("application_only"), device: "device"))
    }

    func testPartialAXKeepsStructureButPresentsOnlyIndependentFocus() throws {
        try checkPartialPresentation("candidate_result_missing")
        try checkPartialPresentation("candidate_identity_duplicate")
        try checkPartialPresentation("visual_review")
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
        XCTAssertTrue(text.contains("ax_value=\"测\" keyboard_focus=true text_state=unknown"))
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

    private func deduplicatedPayload() -> [String: Any] {
        var value = keyboardPayload()
        value["visibilityCoverage"] = "deduplicated_candidates"
        value["duplicateCandidateCount"] = 2
        value["reason"] = "candidate_identity_duplicate"
        return value
    }

    private func duplicateEditorPayload(_ field: [String: Any], _ other: [String: Any]) -> [String: Any] {
        duplicateCandidatePayload(children: [field, other])
    }

    func duplicateCandidatePayload(children: [[String: Any]]) -> [String: Any] {
        var root = record(1, children: children)
        var attrs = root["attributes"] as? [String: Any] ?? [:]
        attrs.removeValue(forKey: "2025")
        root["attributes"] = attrs
        var input = payload(tree: root)
        input["collectionStrategy"] = "full_tree_candidate_visibility_keyboard_batch_v1"
        input["visibilityCoverage"] = "deduplicated_candidates"
        input["reason"] = "candidate_identity_duplicate"
        input["candidateCount"] = 1
        input["duplicateCandidateCount"] = 1
        input["keyboardBatchedCandidateCount"] = 0
        input["supplementalElements"] = []
        input["textResponder"] = ["pid": 123, "objectID": "2"] as [String: Any]
        return input
    }

    func repeatedEditor(top: Int = 10, visible: Bool = true) -> [String: Any] {
        var data = record(2)
        data["attributes"] = [
            "5004": "UISearchBarTextField", "5003": "UISearchBarTextField", "2001": "Search",
            "2003": ["x": 8, "y": top, "width": 310, "height": 36], "2025": visible
        ] as [String: Any]
        return data
    }

    private func aliasLines(_ value: [String: Any]) throws -> [String] {
        let capture = try observePartial(value)
        let lines = StandardCompactAX.lines(capture, id: "o1")
        XCTAssertTrue(lines[0].contains("ax=partial"))
        XCTAssertTrue(lines[0].contains("refs=inspect_only"))
        XCTAssertNil(NativeTextResponder(capture))
        XCTAssertFalse(capture.nodes.contains { $0.attributes["keyboardFocus"] as? Bool == true })
        return lines
    }

    func testDuplicateResponderReportsOnlyTheFoldedEditorAtCapture() throws {
        let editor = repeatedEditor()
        let value = duplicateEditorPayload(editor, editor)
        let lines = try aliasLines(value)
        XCTAssertTrue(lines[0].contains("keyboard_focus_at_capture=e2"))
        XCTAssertEqual(lines.filter { $0.contains("search_field") }.count, 1)
        for candidate in [nil, ["pid": 123, "objectID": "1"], ["pid": 144, "objectID": "2"],
                          ["pid": 123, "objectID": "3"]] as [[String: Any]?] {
            var missing = value
            missing["textResponder"] = candidate
            let other = try aliasLines(missing)
            XCTAssertFalse(other[0].contains("keyboard_focus_at_capture"))
            XCTAssertEqual(other.dropFirst(), lines.dropFirst())
        }
    }

    func testDuplicateResponderDoesNotSelectAnAmbiguousOrClippedEditor() throws {
        let editor = repeatedEditor()
        let clipped = repeatedEditor(top: -10)
        let hidden = repeatedEditor(visible: false)
        let pairs = [(editor, repeatedEditor(top: 50)), (editor, hidden), (clipped, clipped), (hidden, hidden)]
        for (first, other) in pairs {
            let lines = try aliasLines(duplicateEditorPayload(first, other))
            XCTAssertFalse(lines[0].contains("keyboard_focus_at_capture"))
        }
    }

    func testDeduplicatedSupplementStaysInspectableButCannotBeTappedByReference() throws {
        let capture = try observePartial(deduplicatedPayload())
        XCTAssertTrue(capture.hasDeduplicatedCandidates)
        XCTAssertEqual(capture.metadata["sourceTruncated"] as? Bool, true)
        let collection = try XCTUnwrap(capture.metadata["axCollection"] as? [String: Any])
        XCTAssertEqual(collection["candidateCount"] as? Int, 4)
        XCTAssertEqual(collection["duplicateCandidateCount"] as? Int, 2)
        XCTAssertEqual(collection["keyboardBatchedCandidateCount"] as? Int, 2)
        XCTAssertEqual(collection["supplementalNodeCount"] as? Int, 1)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        let output = try cache.store(capture)
        let text = try XCTUnwrap(output["text"] as? String)
        XCTAssertTrue(text.contains("ax=partial"))
        XCTAssertTrue(text.contains("refs=inspect_only"))
        XCTAssertTrue(text.contains("Security, WPA2"))
        XCTAssertFalse(text.contains("\"q\""))
        let detail = try cache.inspect(ObservationReference("o1:e6"), offset: 0)
        XCTAssertTrue((detail["text"] as? String)?.contains("Security, WPA2") == true)
        let tap = try DeviceAction(operation: "tap", request: ["reference": "o1:e6"])
        XCTAssertThrowsError(try cache.resolveTarget(for: tap)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "native_action_unsupported")
        }
    }

    func testDeduplicatedCandidatesDoNotAuthorizeTextEvenWithUniqueVisibleFocus() throws {
        var value = deduplicatedPayload()
        var root = try XCTUnwrap(value["tree"] as? [String: Any])
        var children = try XCTUnwrap(root["children"] as? [[String: Any]])
        var field = try XCTUnwrap(children[1]["attributes"] as? [String: Any])
        field["5004"] = "UITextField"
        children[1]["attributes"] = field
        root["children"] = children
        value["tree"] = root
        value["textResponder"] = ["pid": 123, "objectID": "5"]
        value.removeValue(forKey: "cleanup")
        value["connectionLease"] = [
            "state": "current", "generation": UUID().uuidString, "requestID": UUID().uuidString
        ]
        let capture = try observePartial(value)
        XCTAssertEqual(capture.nodes[4].attributes["keyboardFocus"] as? Bool, true)
        XCTAssertEqual(capture.nodes[4].attributes["visible"] as? Bool, true)
        XCTAssertNil(NativeTextResponder(capture))
        XCTAssertNil(NativeTextResponder(capture, selecting: capture.nodes[4]))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        _ = try cache.store(capture)
        let backspace = try DeviceAction(operation: "press", request: ["reference": "o1", "key": "backspace"],
                                         allowScreenText: true)
        XCTAssertThrowsError(try cache.resolveTarget(for: backspace)) {
            XCTAssertEqual(($0 as? ActionFailure)?.code, "native_keyboard_focus_unverified")
        }
        let live = try AXPSnapshot.decode(value, device: "device")
        value["visibilityCoverage"] = "semantic_candidates"
        value.removeValue(forKey: "duplicateCandidateCount")
        value.removeValue(forKey: "reason")
        let normal = try AXPSnapshot.decode(value, device: "device")
        let responder = try XCTUnwrap(NativeTextResponder(try observePartial(value)))
        let source: [String: Any] = [
            "displayRotation": "rot0", "nativeRotation": "rot0", "displayID": UInt64(1), "displayUniqueID": "display"
        ]
        XCTAssertTrue(responder.matchesFocus(normal, source: source, screen: normal.screen))
        XCTAssertFalse(responder.matchesFocus(live, source: source, screen: normal.screen))
    }

    func testDeduplicatedCandidatesRequireConsistentReasonAndRawLimit() throws {
        var value = deduplicatedPayload()
        value["duplicateCandidateCount"] = 252
        XCTAssertNoThrow(try AXPSnapshot.decode(value, device: "device"))
        for invalid in [true, 0, -1, 253, 1.5, "2", NSNull()] as [Any] {
            value["duplicateCandidateCount"] = invalid
            XCTAssertThrowsError(try AXPSnapshot.decode(value, device: "device"))
        }
        value = deduplicatedPayload()
        value.removeValue(forKey: "duplicateCandidateCount")
        XCTAssertThrowsError(try AXPSnapshot.decode(value, device: "device"))
        value = deduplicatedPayload()
        value["reason"] = "candidate_result_missing"
        XCTAssertThrowsError(try AXPSnapshot.decode(value, device: "device"))
        for var other in [payload(), keyboardPayload(), structureOnly("candidate_identity_duplicate")] {
            other["duplicateCandidateCount"] = 1
            XCTAssertThrowsError(try AXPSnapshot.decode(other, device: "device"))
        }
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
