import XCTest
@testable import IPhoneUseCore

final class NativeEditorFocusTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let lease = UUID().uuidString
    private let source: [String: Any] = [
        "displayID": UInt64(1), "displayUniqueID": "main", "displayRotation": "rot0", "nativeRotation": "rot0"
    ]

    private func field(_ changes: [String: Any] = [:], index: Int = 0) -> AXNode {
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
        let board = NativeTextPasteboard(pasteboardIO: clipboard)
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
