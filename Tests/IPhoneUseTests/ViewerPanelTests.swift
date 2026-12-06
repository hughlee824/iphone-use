import AppKit
import XCTest
@testable import IPhoneUse

final class ViewerPanelTests: XCTestCase {
    @MainActor
    func testNormalLevelPreviewIsExcludedFromMissionControlAndWindowCycling() {
        _ = NSApplication.shared
        let panel = ViewerPanel(frame: NSRect(x: 0, y: 0, width: 360, height: 720))
        defer { panel.close() }

        XCTAssertEqual(panel.level, .normal)
        XCTAssertTrue(panel.collectionBehavior.contains([.transient, .ignoresCycle]))
        XCTAssertTrue(panel.collectionBehavior.isDisjoint(with: [
            .managed, .stationary, .participatesInCycle, .canJoinAllSpaces, .moveToActiveSpace
        ]))
        XCTAssertTrue(panel.styleMask.contains([.closable, .resizable, .nonactivatingPanel]))
        XCTAssertTrue(panel.isMovable)
    }

    @MainActor
    func testPreviewUsesNormalWindowOrderingWithoutTakingFocus() {
        _ = NSApplication.shared
        let panel = ViewerPanel(frame: NSRect(x: 0, y: 0, width: 360, height: 720))
        defer { panel.close() }

        XCTAssertEqual(panel.level, .normal)
        XCTAssertFalse(panel.isFloatingPanel)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isVisible)
    }
}
