import Foundation
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeEditorFocusTests {
    func testDispatchUsesResponderReadStartEvenWhenAXReplyIsSlow() throws {
        var timing = try NativeInputTiming(captured: 1, now: 2, policy: .keyboard)
        let budget = try timing.captureBudget(now: 2)
        try budget.beginValidation(now: 2, source: NativeCaptureBudget.focusSource)
        for invalid in [nil, 1.99, Double.nan, .infinity, 3.51] as [Double?] {
            budget.focusCheckUptime = invalid
            XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 3.5))
            XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 3.5, direct: true))
            XCTAssertFalse(timing.needsFreshFocus(budget, now: 3.5, direct: true))
        }
        budget.focusCheckUptime = 3
        XCTAssertFalse(timing.needsFreshFocus(budget, now: 3.5, direct: true))
        XCTAssertTrue(timing.needsFreshFocus(budget, now: 3.501, direct: true))
        XCTAssertNoThrow(try timing.checkBeforeDispatch(now: 3.535, direct: true))
        XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 10, direct: true))
        XCTAssertNoThrow(try timing.checkBeforeDispatch(now: 3.5))
        XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 3.501)) { error in
            XCTAssertEqual((error as? ActionFailure)?.code, "native_keyboard_focus_unverified")
        }
    }

    func testInsertionIgnoresCoverageOnlyForTheSameOnscreenLocalFocus() throws {
        let target = try original()
        let attrs: TaskReply = ["visible": false, "externalProcessReference": false]
        let covered = field(attrs)
        func resolves(_ live: AXPSnapshot) -> Bool {
            target.focusedNode(live, source: source, screen: screen, inserting: true) != nil
        }
        XCTAssertTrue(resolves(snapshot([covered])))
        XCTAssertFalse(resolves(snapshot([covered, field(index: 1)])))
        XCTAssertFalse(resolves(snapshot([covered], bundle: "other.app")))
        XCTAssertFalse(resolves(snapshot([covered], generation: UUID().uuidString)))
        XCTAssertFalse(resolves(snapshot([covered], coverage: "unavailable")))
        XCTAssertFalse(resolves(snapshot([covered], omitted: 1)))
        let changes: [TaskReply] = [
            ["keyboardFocus": false], ["enabled": false], ["externalProcessReference": true],
            ["hidden": true], ["structurallyHidden": true],
            ["nativeElement": ["pid": 4, "objectID": "18"]],
            ["nativeElement": ["pid": 8, "objectID": "17"]],
            ["frame": ["x": 20, "y": 900, "width": 350, "height": 44]]
        ]
        for change in changes {
            let node = field(attrs.merging(change) { _, new in new })
            XCTAssertFalse(resolves(snapshot([node])), String(describing: change))
        }
    }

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
