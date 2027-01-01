import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeTextResponder {
    func resolvesCandidate(_ snapshot: AXPSnapshot, source: [String: Any], screen: CGRect) -> Bool {
        let read = AXCandidateRead(snapshot: snapshot, projected: false, lease: lease)
        return candidateNode(read, source: source, screen: screen) != nil
    }
}

final class NativeEditorFocusTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let lease = UUID().uuidString
    let source: [String: Any] = [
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

    func original() throws -> NativeTextResponder {
        let capture = CapturedObservation(nodes: [field()], metadata: [
            "axStatus": "available", "axApplicationBundleId": "test.app",
            "axCleanup": ["connectionLease": ["generation": lease]]
        ], screenshot: Data())
        return try XCTUnwrap(NativeTextResponder(capture))
    }

    func snapshot(_ nodes: [AXNode], bundle: String = "test.app", generation: String? = nil,
                  omitted: Int = 0, coverage: String = "semantic_candidates") -> AXPSnapshot {
        AXPSnapshot(nodes: nodes, bundle: bundle, screen: screen, displayID: 1, displayUniqueID: "main",
                    started: 1, finished: 2, cleanup: ["connectionLease": ["generation": generation ?? lease]],
                    collection: ["omittedSupplementalCandidateCount": omitted, "visibilityCoverage": coverage])
    }

    func testMissingCandidatesCannotRevalidateAnOtherwiseMatchingLiveResponder() throws {
        let target = try original()
        let unknown = field(["visible": NSNull()])
        XCTAssertTrue(target.resolvesCandidate(snapshot([unknown]), source: source, screen: screen))
        for node in [unknown, field()] {
            let partial = snapshot([node], coverage: "unavailable")
            XCTAssertFalse(target.resolvesCandidate(partial, source: source, screen: screen))
        }
    }

    func testMatchingFocusDoesNotDependOnFieldPositionOrImage() throws {
        let target = try original()
        let moved = field(["frame": ["x": 20, "y": 250, "width": 350, "height": 44]])
        XCTAssertTrue(target.resolvesCandidate(snapshot([field()]), source: source, screen: screen))
        XCTAssertTrue(target.resolvesCandidate(snapshot([moved]), source: source, screen: screen))
    }

    func testCandidateReadNeedsOneOnscreenEditor() throws {
        let target = try original()
        let second = field(["nativeElement": ["pid": 4, "objectID": "18"]], index: 1)
        let offscreen = field(["frame": ["x": 20, "y": 900, "width": 350, "height": 44]])
        for nodes in [[], [field(["keyboardFocus": false])], [field(), second], [offscreen],
                      [field(["enabled": false])],
                      [field(["externalProcessReference": true])]] {
            XCTAssertFalse(target.resolvesCandidate(snapshot(nodes), source: source, screen: screen))
        }
        XCTAssertFalse(target.resolvesCandidate(snapshot([field()], omitted: 1), source: source, screen: screen))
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
            XCTAssertFalse(target.resolvesCandidate(current, source: source, screen: screen))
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
            XCTAssertFalse(target.resolvesCandidate(current, source: changed, screen: screen), key)
        }
        XCTAssertFalse(target.resolvesCandidate(current, source: source, screen: screen.insetBy(dx: 1, dy: 1)))
    }

    func testCoveredFocusCanSupplyKeyboardCandidatesButNotATouchTarget() throws {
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
        XCTAssertNil(NativeTextResponder(capture, selecting: covered, use: .focusedEditor))
        let bound = try XCTUnwrap(NativeTextResponder(capture, use: .focusedEditor))
        XCTAssertTrue(bound.resolvesCandidate(snapshot([covered, key]), source: source, screen: screen))
        let other = field(["nativeElement": ["pid": 4, "objectID": "22"]])
        XCTAssertFalse(bound.resolvesCandidate(snapshot([other]), source: source, screen: screen))
        XCTAssertTrue(bound.resolvesCandidate(snapshot([field()]), source: source, screen: screen))
    }

    func testClipboardOwnershipReadUsesTheFinalDisplayBudget() throws {
        var timing = try NativeInputTiming(captured: 1, now: 2, policy: .keyboard)
        let clipboard = TouchPasteTestIO()
        let board = NativeTextPasteboard(pasteboardIO: clipboard, policy: .preserve)
        try board.stage("test")
        var now = 2.25
        clipboard.onRead = { now += 0.6 }
        let final = try timing.captureBudget(now: now)
        try final.beginValidation(now: now, source: "type_display")
        try board.validateForPaste()
        XCTAssertNoThrow(try timing.checkBeforeDispatch(now: now))
        XCTAssertEqual(board.status["restorePending"] as? Bool, true)
        XCTAssertEqual(clipboard.writes, 1)
    }

    func testClipboardConflictBeforeShortcutDoesNotDispatch() throws {
        let clipboard = TouchPasteTestIO()
        let board = NativeTextPasteboard(pasteboardIO: clipboard)
        try board.stage("test")
        clipboard.count += 1
        XCTAssertThrowsError(try board.validateForPaste()) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.code, "native_pasteboard_changed")
            XCTAssertEqual(failure?.possiblyExecuted, false)
            XCTAssertEqual(failure?.requiresObservation, true)
        }
    }

    func testCandidateSourceIdentityDistinguishesAnEditorSwitch() throws {
        let target = try original()
        let other = field(["nativeElement": ["pid": 4, "objectID": "18"]])
        XCTAssertTrue(target.resolvesCandidate(snapshot([field()]), source: source, screen: screen))
        XCTAssertFalse(target.resolvesCandidate(snapshot([other]), source: source, screen: screen))
    }
}
