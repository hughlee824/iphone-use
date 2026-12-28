import Foundation
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeEditorFocusTests {
    func testTaskInsertCanJoinRegistrationOnlyInTheFocusedEmptySearchField() throws {
        let lease = UUID().uuidString
        func plan(_ state: String, expected: String, switching: Bool = false) throws -> NativeEditorCheck? {
            let node = AXNode(index: 0, parent: nil, role: "search_field",
                              attributes: field(["textState": state]).attributes)
            let source = CapturedObservation(nodes: [node], metadata: [
                "axStatus": "available", "axApplicationBundleId": "test.app",
                "axCleanup": ["connectionLease": ["generation": lease]]
            ], screenshot: Data())
            let editor = try XCTUnwrap(NativeTextResponder(source))
            return NativeEditorCheck(source: source, editor: editor, mode: "insert",
                                     expected: expected, switching: switching)
        }
        let ready = try XCTUnwrap(plan("empty", expected: ""))
        XCTAssertEqual(ready.lease, lease)
        XCTAssertTrue(ready.joinsRegistration(stage: "before_input", input: .keyboard([[4]])))
        XCTAssertNil(try plan("nonempty", expected: ""))
        XCTAssertNil(try plan("empty", expected: "old"))
        XCTAssertNil(try plan("empty", expected: "", switching: true))
    }

    func testOnlyBoundInsertsShareRegistrationAndAlwaysKeepTheFinalGuard() throws {
        let lease = UUID().uuidString
        func source(state: String, duplicate: Bool = false) -> CapturedObservation {
            let nodes = [field(["textState": state])] + (duplicate ? [field(index: 1)] : [])
            return CapturedObservation(nodes: nodes, metadata: [
                "axStatus": "available", "axApplicationBundleId": "test.app",
                "axCleanup": ["connectionLease": ["generation": lease]]
            ], screenshot: Data())
        }
        let editor = try XCTUnwrap(NativeTextResponder(source(state: "empty")))
        func plan(_ state: String = "empty", mode: String = "insert", expected: String? = nil,
                  switching: Bool = false, duplicate: Bool = false) -> NativeEditorCheck? {
            NativeEditorCheck(source: source(state: state, duplicate: duplicate), editor: editor,
                              mode: mode, expected: expected, switching: switching)
        }
        let ready = try XCTUnwrap(plan())
        XCTAssertTrue(ready.joinsRegistration(stage: "before_input", input: .keyboard([[4]])))
        XCTAssertTrue(ready.joinsRegistration(stage: "before_clipboard", input: .pasteboard("é")))
        XCTAssertFalse(ready.joinsRegistration(stage: "after_clipboard", input: .pasteboard("é")))
        XCTAssertFalse(ready.joinsRegistration(stage: "before_input", input: .clear))
        XCTAssertFalse(try XCTUnwrap(plan("nonempty")).joinsRegistration(stage: "before_input", input: .keyboard([])))
        XCTAssertNil(plan("unknown"))
        XCTAssertNil(plan(mode: "replace"))
        XCTAssertNil(plan(expected: ""))
        XCTAssertNil(plan(switching: true))
        XCTAssertNil(plan(duplicate: true))

        for first in ["empty", "nonempty", "unknown"] {
            var reads = [Bool]()
            _ = try ActionObservationPlan.observeInsertion(editor) { overlap in
                reads.append(overlap)
                return source(state: first)
            }
            XCTAssertEqual(reads, first == "empty" ? [true, false] : [true])
        }
    }
}

extension NativeEditorFocusTests {
    func testVerifiedSearchHitCanIgnoreOnlyAnUnrelatedBanner() throws {
        let context = screenTestContext()
        func search(_ png: Data, object: String = "17") -> CapturedObservation {
            let capture = focusTapFrame(png, hitChanges: ["objectID": object])
            let item = AXNode(index: 0, parent: nil, role: "search_field", attributes: capture.nodes[0].attributes)
            return CapturedObservation(nodes: [item], metadata: capture.metadata, screenshot: png)
        }
        let source = search(try screenPNG())
        let selected = source.nodes[0]
        let editor = try XCTUnwrap(NativeTextResponder(source, selecting: selected))
        let baseline = try ScreenGuard(png: source.screenshot, context: context, rects: [editor.field], policy: .init())
        func check(_ frame: CapturedObservation, local: Bool) throws -> ScreenGuard.Check? {
            try editor.focusTapCheck(in: frame, selecting: selected, guard: baseline, context: context,
                                     switchingFrom: nil, allowLocalSearch: local)
        }
        let banner = CGRect(x: 10, y: 280, width: 370, height: 180)
        let changed = try screenPNG(patches: [(banner, [0, 0, 0])])
        let obscured = try screenPNG(patches: [(editor.field.cgRect, [0, 0, 0])])
        XCTAssertEqual(try check(search(changed), local: false)?.accepted, false)
        XCTAssertEqual(try check(search(changed), local: true)?.accepted, true)
        XCTAssertEqual(try check(search(obscured), local: true)?.accepted, false)
        XCTAssertNil(try check(search(changed, object: "other"), local: true))
    }
}
