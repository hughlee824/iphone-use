import Foundation
import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    private typealias Record = [String: Any]

    private func insertPayload(
        _ lease: String, editorID: String = "2", window: Int = 3, secondOwner: String = "",
        top: Int = 10, visible: Bool = true, shifted: Bool = false, unique: Bool = false, row: String? = nil,
        repeatedButton: Bool = false, hiddenParent: Bool = false
    ) -> Record {
        func wrapper(_ id: Int, _ kind: String, _ children: [Record], label: String = "") -> Record {
            var node = record(id, children: children)
            node["attributes"] = [
                "5003": kind, "5004": kind, "2001": label,
                "2003": ["x": 0, "y": 0, "width": 390, "height": 844]
            ] as Record
            return node
        }
        var editor = repeatedEditor(top: top, visible: visible)
        let token: Record = ["pid": 123, "objectID": editorID]
        editor["element"] = token.merging(["application": false]) { _, value in value }
        let first = wrapper(4, row ?? "UIView", [editor])
        let second = wrapper(5, row ?? "UITransitionView", [editor], label: secondOwner)
        var children = unique ? [first] : [first, second]
        if hiddenParent { children[children.count - 1]["structurallyHidden"] = true }
        if row != nil { children = [wrapper(7, "UITableView", children)] }
        if shifted { children.insert(wrapper(6, "UIView", []), at: 0) }
        if repeatedButton {
            var button = record(8)
            button["attributes"] = [
                "5004": "UIButton", "2001": "Other", "2025": true,
                "2003": ["x": 10, "y": 100, "width": 90, "height": 44]
            ] as Record
            children += [button, button]
        }
        var value = duplicateCandidatePayload(children: [wrapper(window, "UIWindow", children)])
        if repeatedButton {
            value["candidateCount"] = 2
            value["duplicateCandidateCount"] = unique ? 1 : 2
        } else if unique {
            value["visibilityCoverage"] = "semantic_candidates"
            value.removeValue(forKey: "reason")
            value.removeValue(forKey: "duplicateCandidateCount")
        }
        value["textResponder"] = token
        value.removeValue(forKey: "cleanup")
        value["connectionLease"] = ["state": "current", "generation": lease, "requestID": UUID().uuidString]
        return value
    }

    private func insertObservation(_ value: Record) throws -> CapturedObservation {
        let image = try screenshot()
        var metadata = image.metadata
        metadata["nativeRotation"] = "rot0"
        metadata["displayID"] = UInt64(1)
        metadata["screenshotWidth"] = 390
        metadata["screenshotHeight"] = 844
        return try AXPObservation.capture(
            device: "device", generation: "generation", read: { _ in value },
            screenshot: { CapturedObservation(nodes: [], metadata: metadata, screenshot: image.screenshot) },
            checkCancellation: {})
    }

    private func insertAction(_ overrides: Record = [:]) throws -> DeviceAction {
        let request: Record = ["reference": "o1", "mode": "insert", "text": "搜索"]
        return try DeviceAction(operation: "type", request: request.merging(overrides) { _, new in new },
                                allowScreenText: true)
    }

    private func insertCache() -> ObservationCache {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return ObservationCache(directory: directory)
    }

    func testFocusedInsertUsesTheResponderAcrossEquivalentPathsAndIndexChanges() throws {
        let lease = UUID().uuidString
        let source = try insertObservation(insertPayload(lease))
        let cache = insertCache()
        let receipt = try cache.store(source)
        let text = try XCTUnwrap(receipt["text"] as? String)
        for field in ["ax=partial", "refs=inspect_only", "truncated=true",
                      "keyboard_focus_at_capture=e4", "focused_insert=e4"] {
            XCTAssertTrue(text.contains(field), field)
        }
        XCTAssertNil(NativeTextResponder(source))
        let target = try cache.resolveTarget(for: insertAction())
        let editor = try XCTUnwrap(target.textEditor)
        XCTAssertNotNil(target.focusedTextContext)
        XCTAssertNil(target.textGuard)
        let live = try AXPSnapshot.decode(insertPayload(lease, shifted: true), device: "device")
        XCTAssertTrue(editor.matchesFocus(live, source: target.context, screen: live.screen))
        let unique = try AXPSnapshot.decode(insertPayload(lease, unique: true), device: "device")
        XCTAssertTrue(editor.matchesFocus(unique, source: target.context, screen: unique.screen))
        var lostFocus = insertPayload(lease)
        lostFocus.removeValue(forKey: "textResponder")
        for value in [lostFocus, insertPayload(UUID().uuidString), insertPayload(lease, editorID: "9"),
                      insertPayload(lease, window: 8)] {
            let changed = try AXPSnapshot.decode(value, device: "device")
            XCTAssertFalse(editor.matchesFocus(changed, source: target.context, screen: changed.screen))
        }
        _ = try cache.store(source)
        XCTAssertThrowsError(try cache.resolveTarget(for: insertAction()))
    }

    func testFocusedInsertRechecksSinglePathWhenOnlyAnotherButtonRepeats() throws {
        let lease = UUID().uuidString
        let cache = insertCache()
        _ = try cache.store(insertObservation(insertPayload(lease)))
        let target = try cache.resolveTarget(for: insertAction())
        let editor = try XCTUnwrap(target.textEditor)
        let value = insertPayload(lease, shifted: true, unique: true, repeatedButton: true)
        let live = try AXPSnapshot.decode(value, device: "device")
        XCTAssertTrue(live.hasPartialCandidates)
        XCTAssertNil(live.collection["responderAliases"])
        XCTAssertTrue(editor.matchesFocus(live, source: target.context, screen: live.screen))
        var lostFocus = value
        lostFocus.removeValue(forKey: "textResponder")
        for changed in [lostFocus, insertPayload(lease, editorID: "9", unique: true, repeatedButton: true),
                        insertPayload(lease, visible: false, unique: true, repeatedButton: true)] {
            let snapshot = try AXPSnapshot.decode(changed, device: "device")
            XCTAssertFalse(editor.matchesFocus(snapshot, source: target.context, screen: live.screen))
        }

        // Live evidence for a previously admitted insert cannot grant a new insert on its own.
        let receipt = try cache.store(insertObservation(value))
        XCTAssertFalse(try XCTUnwrap(receipt["text"] as? String).contains("focused_insert="))
        XCTAssertThrowsError(try cache.resolveTarget(for: insertAction(["reference": "o2"]))) {
            XCTAssertEqual(($0 as? ActionFailure)?.code, "native_keyboard_focus_unverified")
        }
    }

    func testHiddenNoncandidateParentVetoesInsertWithoutHidingOtherCandidates() throws {
        let lease = UUID().uuidString
        let source = try insertObservation(insertPayload(lease))
        let editor = try XCTUnwrap(NativeTextResponder.focusedInsert(source))
        for unique in [false, true] {
            let value = insertPayload(lease, unique: unique, repeatedButton: true, hiddenParent: true)
            let capture = try insertObservation(value)
            let lines = StandardCompactAX.lines(capture, id: "o1")
            XCTAssertTrue(capture.hasDeduplicatedCandidates)
            XCTAssertFalse(lines[0].contains("keyboard_focus_at_capture="))
            XCTAssertFalse(lines[0].contains("focused_insert="))
            XCTAssertEqual(lines.filter { $0.contains("search_field") }.count, unique ? 0 : 1)
            XCTAssertEqual(lines.filter { $0.contains("Other") }.count, 1)
            XCTAssertNil(NativeTextResponder.focusedInsert(capture))
            let live = try AXPSnapshot.decode(value, device: "device")
            XCTAssertEqual(live.collection["candidateCount"] as? Int, 2)
            XCTAssertEqual(live.collection["unknownVisibilityCandidateCount"] as? Int, 0)
            XCTAssertFalse(editor.matchesFocus(live, source: source.metadata, screen: live.screen))
        }
    }

    func testFocusedInsertDoesNotExpandOtherActionsOrBypassExplicitFieldChecks() throws {
        let source = try insertObservation(insertPayload(UUID().uuidString))
        let cache = insertCache()
        _ = try cache.store(source)
        XCTAssertFalse(try insertAction(["textMethod": "touch-paste"]).isKeyboardTextEdit)
        for options in [["mode": "replace"], ["mode": "replace", "text": ""], ["mode": "append"]] {
            let target = try cache.resolveTarget(for: insertAction(options))
            XCTAssertNil(target.textEditor)
            XCTAssertNil(target.focusedTextContext)
        }
        let backspace = try DeviceAction(operation: "press", request: ["reference": "o1", "key": "backspace"],
                                         allowScreenText: true)
        let deletion = try cache.resolveTarget(for: backspace)
        XCTAssertNil(deletion.textEditor)
        XCTAssertNotNil(deletion.textFieldGuard)
        let visual = try cache.resolveTarget(for: insertAction(["fieldRect": "8,10,310,36"]))
        XCTAssertNil(visual.textEditor)
        XCTAssertNotNil(visual.textFieldGuard)
        for ref in ["o1:e4", "o1:e6"] {
            XCTAssertThrowsError(try cache.resolveTarget(for: insertAction(["reference": ref])))
        }
    }

    func testFocusedInsertRejectsAmbiguousOrIncompleteEvidenceAtCaptureAndBeforeDispatch() throws {
        let lease = UUID().uuidString
        let cache = insertCache()
        _ = try cache.store(insertObservation(insertPayload(lease)))
        let target = try cache.resolveTarget(for: insertAction())
        let editor = try XCTUnwrap(target.textEditor)
        var omitted = insertPayload(lease)
        omitted["candidateCount"] = 2
        omitted["keyboardWindowProbed"] = true
        omitted["keyboardWindowMatchedCount"] = 0
        omitted["omittedSupplementalCandidateCount"] = 1
        var unknown = insertPayload(lease)
        unknown["candidateCount"] = 2
        unknown["supplementalElements"] = [[
            "element": record(7)["element"]!, "attributes": ["2025": NSNull()], "reportedChildCount": 0,
            "parent": NSNull(), "hierarchyKnown": false, "childrenTraversed": false
        ] as Record]
        for value in [omitted, unknown, insertPayload(lease, secondOwner: "Another row"),
                      insertPayload(lease, row: "UITableViewCellAccessibilityElement"),
                      insertPayload(lease, row: "UICollectionViewListCell"),
                      insertPayload(lease, top: -10), insertPayload(lease, visible: false)] {
            let capture = try insertObservation(value)
            XCTAssertTrue(capture.hasDeduplicatedCandidates)
            let output = try cache.store(capture)
            XCTAssertFalse(try XCTUnwrap(output["text"] as? String).contains("focused_insert="))
            let reference = try XCTUnwrap(output["observation"] as? String)
            XCTAssertNil(try cache.resolveTarget(for: insertAction(["reference": reference])).textEditor)
            let live = try AXPSnapshot.decode(value, device: "device")
            XCTAssertFalse(editor.matchesFocus(live, source: target.context, screen: live.screen))
        }
    }
}
