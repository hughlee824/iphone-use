import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class NativeEditorFocusTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let lease = UUID().uuidString
    private let source: [String: Any] = [
        "displayID": UInt64(1), "displayUniqueID": "main", "displayRotation": "rot0", "nativeRotation": "rot0"
    ]

    func field(_ changes: [String: Any] = [:], index: Int = 0) -> AXNode {
        let attributes: [String: Any] = [
            "attributeSource": "axp-native-snapshot", "keyboardFocus": true, "visible": true, "enabled": true,
            "identifier": "name", "nativeElement": ["pid": 4, "objectID": "17"],
            "frame": ["x": 20, "y": 100, "width": 350, "height": 44]
        ]
        return AXNode(index: index, parent: nil, role: "text_field",
                      attributes: attributes.merging(changes) { _, new in new })
    }

    private func original() throws -> NativeTextResponder {
        let capture = CapturedObservation(nodes: [field()], metadata: [
            "axStatus": "available", "axApplicationBundleId": "test.app",
            "axCleanup": ["connectionLease": ["generation": lease]]
        ], screenshot: Data())
        return try XCTUnwrap(NativeTextResponder(capture))
    }

    private func snapshot(_ nodes: [AXNode], bundle: String = "test.app", generation: String? = nil,
                          omitted: Int = 0, coverage: String = "semantic_candidates") -> AXPSnapshot {
        AXPSnapshot(nodes: nodes, bundle: bundle, screen: screen, displayID: 1, displayUniqueID: "main",
                    started: 1, finished: 2, cleanup: ["connectionLease": ["generation": generation ?? lease]],
                    collection: ["omittedSupplementalCandidateCount": omitted, "visibilityCoverage": coverage])
    }

    func testMissingCandidatesCannotRevalidateAnOtherwiseMatchingLiveResponder() throws {
        let target = try original()
        let unknown = field(["visible": NSNull()])
        XCTAssertTrue(target.matchesFocus(snapshot([unknown]), source: source, screen: screen))
        for node in [unknown, field()] {
            let partial = snapshot([node], coverage: "unavailable")
            XCTAssertFalse(target.matchesFocus(partial, source: source, screen: screen))
        }
    }

    func testMatchingFocusDoesNotDependOnFieldPositionOrImage() throws {
        let target = try original()
        let moved = field(["frame": ["x": 20, "y": 250, "width": 350, "height": 44]])
        XCTAssertTrue(target.matchesFocus(snapshot([field()]), source: source, screen: screen))
        XCTAssertTrue(target.matchesFocus(snapshot([moved]), source: source, screen: screen))
    }

    func testFocusMustBeUniqueVisibleAndComplete() throws {
        let target = try original()
        let second = field(["nativeElement": ["pid": 4, "objectID": "18"]], index: 1)
        let offscreen = field(["frame": ["x": 20, "y": 900, "width": 350, "height": 44]])
        for nodes in [[], [field(["keyboardFocus": false])], [field(), second], [offscreen],
                      [field(["visible": false])], [field(["enabled": false])],
                      [field(["externalProcessReference": true])]] {
            XCTAssertFalse(target.matchesFocus(snapshot(nodes), source: source, screen: screen))
        }
        XCTAssertFalse(target.matchesFocus(snapshot([field()], omitted: 1), source: source, screen: screen))
    }

    func testSameCoordinatesCannotAuthorizeAnotherEditorOrLease() throws {
        let target = try original()
        let changed = [
            snapshot([field()], generation: UUID().uuidString),
            snapshot([field()], bundle: "another.app"),
            snapshot([field(["nativeElement": ["pid": 5, "objectID": "17"]])]),
            snapshot([field(["nativeElement": ["pid": 4, "objectID": "18"]])]),
            snapshot([field(["identifier": "address"])])
        ]
        for current in changed {
            XCTAssertFalse(target.matchesFocus(current, source: source, screen: screen))
        }
    }

    func testFocusMustMatchTheOriginalDisplayAndOrientation() throws {
        let target = try original()
        let current = snapshot([field()])
        let changes: [String: Any] = [
            "displayID": UInt64(2), "displayUniqueID": "other", "displayRotation": "rot90", "nativeRotation": "rot90"
        ]
        for (key, value) in changes {
            var changed = source
            changed[key] = value
            XCTAssertFalse(target.matchesFocus(current, source: changed, screen: screen), key)
        }
        XCTAssertFalse(target.matchesFocus(current, source: source, screen: screen.insetBy(dx: 1, dy: 1)))
    }

    func testCoveredFocusOnlyBindsIdentityUntilKeyboardRegistration() throws {
        let covered = field(["visible": false, "externalProcessReference": false])
        let key = AXNode(index: 1, parent: nil, role: "key", attributes: [
            "nativeAttributes": ["5003": "UIAccessibilityElementKBKey"], "label": "A",
            "externalProcessReference": false, "nativeElement": ["pid": 4]
        ])
        let capture = CapturedObservation(nodes: [covered, key], metadata: [
            "axStatus": "available", "axApplicationBundleId": "test.app",
            "axCleanup": ["connectionLease": ["generation": lease]]
        ], screenshot: Data())
        XCTAssertNil(NativeTextResponder(capture))
        XCTAssertNil(NativeTextResponder(capture, selecting: covered, preparingKeyboard: true))
        let bound = try XCTUnwrap(NativeTextResponder(capture, preparingKeyboard: true))
        XCTAssertFalse(bound.matchesFocus(snapshot([covered, key]), source: source, screen: screen))
        let other = field(["nativeElement": ["pid": 4, "objectID": "22"]])
        XCTAssertFalse(bound.matchesFocus(snapshot([other]), source: source, screen: screen))
        XCTAssertTrue(bound.matchesFocus(snapshot([field()]), source: source, screen: screen))
    }

    func testExpiredFocusReadPreservesDispatchDeadline() {
        let budget = NativeCaptureBudget(requestDeadline: 0)
        XCTAssertThrowsError(try NativeInputFrames.focusPayload({
            throw IPhoneUseError("native_cancelled", "AX read stopped")
        }, checkCancellation: { try budget.check() })) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "input_preflight_timeout")
        }
    }

    func testDispatchUsesResponderReadStartEvenWhenAXReplyIsSlow() throws {
        var timing = try NativeInputTiming(captured: 1, now: 2, policy: .keyboard)
        let budget = try timing.captureBudget(now: 2)
        try budget.beginValidation(now: 2, source: NativeCaptureBudget.focusSource)
        for invalid in [nil, 1.99, Double.nan, .infinity, 3.51] as [Double?] {
            budget.focusCheckUptime = invalid
            XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 3.5))
        }
        budget.focusCheckUptime = 3
        XCTAssertNoThrow(try timing.checkBeforeDispatch(now: 3.5))
        XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 3.501)) { error in
            XCTAssertEqual((error as? ActionFailure)?.code, "native_keyboard_focus_unverified")
        }
    }

    func testSlowClipboardReadCannotAuthorizePasteAfterFocusChange() throws {
        var timing = try NativeInputTiming(captured: 1, now: 2, policy: .keyboard)
        let first = try timing.captureBudget(now: 2)
        try first.beginValidation(now: 2, source: NativeCaptureBudget.focusSource)
        first.focusCheckUptime = 2.1
        let clipboard = TouchPasteTestIO()
        let board = NativeTextPasteboard(pasteboardIO: clipboard, policy: .preserve)
        try board.stage("test")
        var now = 2.25
        let target = try original()
        var editor = field()
        clipboard.onRead = {
            editor = self.field(["nativeElement": ["pid": 4, "objectID": "18"]])
            now += 0.6
        }
        try board.validateForPaste {
            let final = try timing.captureBudget(now: now)
            try final.beginValidation(now: now, source: NativeCaptureBudget.focusSource)
            XCTAssertThrowsError(try timing.checkBeforeDispatch(now: now))
            XCTAssertTrue(target.matchesFocus(snapshot([editor]), source: source, screen: screen))
            final.focusCheckUptime = now
            try timing.checkBeforeDispatch(now: now)
        }
        XCTAssertFalse(target.matchesFocus(snapshot([editor]), source: source, screen: screen))
        XCTAssertThrowsError(try timing.checkBeforeDispatch(now: now)) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.code, "native_keyboard_focus_unverified")
            XCTAssertEqual(failure?.possiblyExecuted, false)
            XCTAssertEqual(failure?.requiresObservation, true)
        }
        XCTAssertEqual(board.status["restorePending"] as? Bool, true)
        XCTAssertEqual(clipboard.writes, 1)
    }

    func testClipboardConflictDuringFocusCheckNeverAuthorizesPaste() throws {
        let clipboard = TouchPasteTestIO()
        let board = NativeTextPasteboard(pasteboardIO: clipboard)
        try board.stage("test")
        XCTAssertThrowsError(try board.validateForPaste {
            clipboard.count += 1
            return true
        }) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.code, "native_pasteboard_changed")
            XCTAssertEqual(failure?.possiblyExecuted, false)
            XCTAssertEqual(failure?.requiresObservation, true)
        }
    }

    func testLazyKeyboardRegistrationRejectsAnEditorSwitchBeforeSendingInput() throws {
        let target = try original()
        let other = field(["nativeElement": ["pid": 4, "objectID": "18"]])
        var stages: [String] = []
        XCTAssertThrowsError(try AppleInputAttempt.checkEditorStages("before_input", registered: true) { stage in
            stages.append(stage)
            let live = snapshot([stages.count == 1 ? field() : other])
            guard target.matchesFocus(live, source: source, screen: screen) else { throw NativeInputFrames.stale }
        })
        XCTAssertEqual(stages, ["after_keyboard_registration", "before_input"])
    }

    func testWarmEditorAndPostClipboardEachCheckFocusOnce() {
        var stages: [String] = []
        AppleInputAttempt.checkEditorStages("before_input", registered: false) { stages.append($0) }
        AppleInputAttempt.checkEditorStages("before_clipboard", registered: true) { stages.append($0) }
        AppleInputAttempt.checkEditorStages("after_clipboard", registered: true) { stages.append($0) }
        XCTAssertEqual(stages, ["before_input", "after_keyboard_registration", "before_clipboard", "after_clipboard"])
    }
}

extension NativeEditorFocusTests {
    func focusTapFrame(
        _ png: Data, fieldChanges: [String: Any] = [:], hitChanges: [String: Any] = [:], others: [AXNode] = []
    ) -> CapturedObservation {
        let hit: [String: Any] = ["pid": 4, "objectID": "17", "x": 195.0, "y": 122.0]
        let target = field(["keyboardFocus": false].merging(fieldChanges) { _, new in new })
        return CapturedObservation(nodes: [target] + others, metadata: [
            "axStatus": "available", "axApplicationBundleId": "test.app",
            "axCleanup": ["connectionLease": ["generation": lease]],
            "axCollection": ["focusHit": hit.merging(hitChanges) { _, new in new },
                             "visibilityCoverage": "semantic_candidates"]
        ], screenshot: png)
    }

    func testFocusTapMeasuresUnrelatedChangesButStillRejectsAnObscuredEditor() throws {
        let context = screenTestContext()
        let first = field(["nativeElement": ["pid": 4, "objectID": "18"]], index: 1)
        let source = focusTapFrame(try screenPNG(), others: [first]), selected = source.nodes[0]
        let editor = try XCTUnwrap(NativeTextResponder(source, selecting: selected))
        let prior = try XCTUnwrap(NativeEditorContext(source: source, destination: editor))
        let baseline = try ScreenGuard(png: source.screenshot, context: context, rects: [editor.field], policy: .init())
        let banner = CGRect(x: 12, y: 20, width: 366, height: 60)
        for rect in [CGRect.null, banner, editor.field.cgRect] {
            let png = try screenPNG(patches: rect.isNull ? [] : [(rect, [0, 0, 0])])
            let current = focusTapFrame(png, others: [first])
            let check = try XCTUnwrap(editor.focusTapCheck(
                in: current, selecting: selected, guard: baseline, context: context, switchingFrom: prior))
            XCTAssertEqual(check.accepted, rect != editor.field.cgRect)
            XCTAssertEqual(check.regionsAccepted, rect != editor.field.cgRect)
            XCTAssertEqual(check.result["diagnosticOnlyGlobal"] as? Bool, true)
            XCTAssertEqual(check.diagnosticOnlyRegions, [])
            if rect == banner {
                XCTAssertGreaterThan(check.screenChange, 0.01)
                XCTAssertEqual(check.regionChanges, [0])
                for origin in [nil, prior] {
                    let firstActivation = try XCTUnwrap(editor.focusTapCheck(
                        in: focusTapFrame(png), selecting: selected, guard: baseline, context: context,
                        switchingFrom: origin))
                    XCTAssertFalse(firstActivation.accepted)
                    XCTAssertFalse(firstActivation.diagnosticOnlyGlobal)
                }
            }
        }
    }

    func testUnchangedPixelsCannotOverrideFocusHitIdentityOrGeometry() throws {
        let editor = try original(), context = screenTestContext(), png = try screenPNG()
        let baseline = try ScreenGuard(png: png, context: context, rects: [editor.field], policy: .init())
        let selected = focusTapFrame(png).nodes[0]
        for current in [
            focusTapFrame(png, hitChanges: ["pid": 5]),
            focusTapFrame(png, hitChanges: ["objectID": "18"]),
            focusTapFrame(png, hitChanges: ["y": 123.0]),
            focusTapFrame(png, fieldChanges: ["identifier": "other"]),
            focusTapFrame(png, fieldChanges: ["frame": ["x": 20, "y": 101, "width": 350, "height": 44]]),
            focusTapFrame(png, fieldChanges: ["visible": false])
        ] {
            XCTAssertNil(try editor.focusTapCheck(
                in: current, selecting: selected, guard: baseline, context: context, switchingFrom: nil))
        }
        let resized = focusTapFrame(try screenPNG(width: 780, height: 1688))
        XCTAssertThrowsError(try editor.focusTapCheck(
            in: resized, selecting: selected, guard: baseline, context: context, switchingFrom: nil))
        let other = try ScreenGuard(png: png, context: context, rects: [context.screen], policy: .init())
        XCTAssertNil(try editor.focusTapCheck(
            in: focusTapFrame(png), selecting: selected, guard: other, context: context, switchingFrom: nil))
    }

    func testContextRequiresAnUnambiguousSwitchFromAnotherVisibleEditor() throws {
        let target = try original()
        let first = field(["nativeElement": ["pid": 4, "objectID": "18"]], index: 1)
        let unknown = field(["nativeElement": ["pid": 4, "objectID": "19"], "visible": NSNull()], index: 2)
        let source = focusTapFrame(Data(), others: [first])
        XCTAssertNotNil(NativeEditorContext(source: source, destination: target))
        XCTAssertNil(NativeEditorContext(source: source, destination: try XCTUnwrap(NativeTextResponder(source))))
        for others in [[], [unknown], [first, unknown], [first, first]] {
            XCTAssertNil(NativeEditorContext(source: focusTapFrame(Data(), others: others), destination: target))
        }
    }

    func testSwitchKeepsTheOriginalContextThroughFocusAndClipboardChecks() throws {
        let token = ["pid": 4, "objectID": "18"] as [String: Any]
        let from = field(["nativeElement": token], index: 1)
        func title(_ label: String, id: String = "19") -> AXNode {
            AXNode(index: 2, parent: nil, role: "text", attributes: [
                "nativeElement": ["pid": 4, "objectID": id], "label": label, "visible": true])
        }
        let source = focusTapFrame(Data(), others: [from, title("Record A")])
        let context = try XCTUnwrap(NativeEditorContext(source: source, destination: original()))
        let collection = ["visibilityCoverage": "semantic_candidates"]
        let ambiguous = focusTapFrame(Data(), others: [from, title("Record A"), title("Record A")])
        let guarded = try XCTUnwrap(NativeEditorContext(source: ambiguous, destination: original()))
        XCTAssertFalse(guarded.compare(source.nodes, collection: collection).accepted)
        let withBanner = context.compare(source.nodes + [title("Notice", id: "20")], collection: collection)
        XCTAssertTrue(withBanner.accepted)
        XCTAssertEqual(withBanner.added, 1)
        let moved = field(["frame": ["x": 20, "y": 250, "width": 350, "height": 44]])
        let prior = field(["nativeElement": token, "keyboardFocus": false], index: 1)
        let focused = [moved, prior, title("Record A")]
        XCTAssertTrue(context.compare(focused, collection: collection).accepted)
        let changed = context.compare([moved, prior, title("Record B")], collection: collection)
        XCTAssertFalse(changed.accepted)
        XCTAssertEqual(changed.changed, 1)
        XCTAssertFalse(String(describing: changed.result).contains("Record"))
        for edits in [focused + [title("Record A")], [moved, prior],
                      [moved, prior, title("Record A", id: "21")],
                      [field(["value": 1]), prior, title("Record A")]] {
            XCTAssertFalse(context.compare(edits, collection: collection).accepted)
        }
        XCTAssertFalse(context.compare(focused, collection: ["visibilityCoverage": "unavailable"]).accepted)
        XCTAssertFalse(context.compare(focused, collection: [
            "visibilityCoverage": "semantic_candidates", "omittedSupplementalCandidateCount": 1]).accepted)
    }

    private func contextNode(_ name: String, type: String = "UILabel", traits: Int = 0,
                             visibility: Any? = true, supplemental: Bool = false) throws -> AXNode {
        var raw: [String: Any] = ["5004": type, "2004": traits, "2001": name]
        raw["5003"] = type
        raw["2025"] = visibility
        var fields = try AXPSnapshot.attributes(raw)
        fields["nativeElement"] = ["pid": 4, "objectID": "19"] as [String: Any]
        fields["attributeSource"] = supplemental ? "axp-semantic-supplement" : "axp-native-snapshot"
        return AXNode(index: 2, parent: nil, role: AXPSnapshot.role(raw), attributes: fields)
    }

    private func compareSwitch(_ before: AXNode, _ after: AXNode) throws -> NativeEditorContext.Comparison {
        let token = ["pid": 4, "objectID": "18"] as [String: Any]
        let first = field(["nativeElement": token], index: 1)
        let source = focusTapFrame(Data(), others: [first, before])
        let prior = field(["nativeElement": token, "keyboardFocus": false], index: 1)
        let context = try XCTUnwrap(NativeEditorContext(source: source, destination: original()))
        return context.compare([field(), prior, after], collection: ["visibilityCoverage": "semantic_candidates"])
    }

    func testNativeTraitsIdentifyRecordTitlesWithoutIncludingButtonsOrKeyboardKeys() throws {
        for (type, traits, protected) in [
            ("UIView", 0x10000, true), ("UIAccessibilityElement", 0x40, true), ("UIView", 0x10048, true),
            ("UIView", 0, false), ("UIView", 0x10041, false), ("UIButton", 0x40, false),
            ("UIControl", 0x40, false), ("UIAccessibilityElementKBKey", 0x40, false)
        ] {
            let comparison = try compareSwitch(contextNode("A", type: type, traits: traits),
                                               contextNode("B", type: type, traits: traits))
            XCTAssertEqual(comparison.changed, protected ? 1 : 0, type)
            XCTAssertEqual(comparison.accepted, !protected, type)
        }
    }

    func testUnresolvedTitleIsNotNewWhenVisibilityRecovers() throws {
        let plain = try compareSwitch(contextNode("A", visibility: NSNull()), contextNode("B"))
        XCTAssertEqual(plain.changed, 1)
        XCTAssertFalse(plain.accepted)
        let unknown = try contextNode("A", type: "UIView", traits: 0x40, visibility: NSNull(), supplemental: true)
        let same = try contextNode("A", type: "UIView", traits: 0x40)
        XCTAssertTrue(try compareSwitch(unknown, same).accepted)
        XCTAssertTrue(try compareSwitch(unknown, unknown).accepted)
        let lost = try compareSwitch(same, unknown)
        XCTAssertFalse(lost.accepted)
        XCTAssertEqual(lost.missing, 1)
        XCTAssertEqual(lost.added, 0)
        for visibility: Any in [true, NSNull()] {
            let changed = try contextNode("B", type: "UIView", traits: 0x40, visibility: visibility)
            let check = try compareSwitch(unknown, changed)
            XCTAssertEqual(check.added, 0)
            XCTAssertEqual(check.changed, 1)
            XCTAssertFalse(check.accepted)
        }
        for visibility: Any? in [false, nil] {
            XCTAssertTrue(try compareSwitch(contextNode("A", visibility: visibility), contextNode("B")).accepted)
        }
    }

    func testContextUsesSemanticEmptyValuesAndPreservesNumbers() throws {
        let from = field(["nativeElement": ["pid": 4, "objectID": "18"]], index: 1)
        let previous = field(["nativeElement": ["pid": 4, "objectID": "18"], "keyboardFocus": false], index: 1)
        for value: Any? in [nil, NSNull(), "", 0, 1, "new"] {
            let source = focusTapFrame(Data(), fieldChanges: value.map { ["value": $0] } ?? [:], others: [from])
            let context = try XCTUnwrap(NativeEditorContext(source: source, destination: original()))
            for live: Any? in [nil, NSNull(), "", " ", "new", 0, 1] {
                let target = field(live.map { ["value": $0] } ?? [:])
                let check = context.compare(
                    [target, previous], collection: ["visibilityCoverage": "semantic_candidates"])
                let empty = value == nil || value is NSNull || value as? String == ""
                let same = empty ? live == nil || live is NSNull || live as? String == ""
                    : (live as? NSObject) == (value as? NSObject)
                XCTAssertEqual(check.accepted, same)
            }
        }
    }
}
