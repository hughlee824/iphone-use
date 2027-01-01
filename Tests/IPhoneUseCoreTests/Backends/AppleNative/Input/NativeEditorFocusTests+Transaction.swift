import Foundation
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeEditorFocusTests {
    func testDisplayDispatchHasNoSeparateFocusExpiry() throws {
        var timing = try NativeInputTiming(captured: 1, now: 2, policy: .keyboard)
        let budget = try timing.captureBudget(now: 2)
        try budget.beginValidation(now: 2, source: "type_display")
        XCTAssertNoThrow(try timing.checkBeforeDispatch(now: 3.5))
        XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 10))
    }

    func testKeyboardUsesCoveredEditorsOnlyForTheSameOnscreenLocalFocus() throws {
        let target = try original()
        let attrs: TaskReply = ["visible": false, "externalProcessReference": false]
        let covered = field(attrs)
        func resolves(_ live: AXPSnapshot) -> Bool {
            target.resolvesCandidate(live, source: source, screen: screen)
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
}
