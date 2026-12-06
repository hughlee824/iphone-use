import XCTest
@testable import IPhoneUseCore

final class SessionViewerTests: XCTestCase {
    private final class Window: ViewerProcess {
        var running = true
        var closes = 0
        var stuck = false
        func close() -> Bool {
            closes += 1
            if !stuck { running = false }
            return !running
        }
    }

    private let generation = UUID().uuidString
    private let stream = UUID().uuidString
    private var owned: [String: Any] { ["ownsWarmPreview": true, "generation": stream + ":0"] }
    private var windows: [Window] = []

    private func manager(_ automatic: Bool = true) -> SessionViewer {
        SessionViewer(prewarm: true, automatic: automatic) { [unowned self] _ in
            let child = Window()
            self.windows.append(child)
            return child
        }
    }

    func testOneLaunchUntilExplicitShowIncludingAfterManualClose() throws {
        let viewer = manager()
        XCTAssertEqual(viewer.status["state"], "pending")
        viewer.attach(owned, capture: generation)
        try viewer.show { XCTAssertEqual($0, generation); return owned }
        XCTAssertEqual(windows.count, 1)
        windows[0].running = false
        viewer.attach(owned, capture: generation)
        XCTAssertEqual(viewer.status["state"], "closed")
        XCTAssertEqual(windows.count, 1)
        try viewer.show { _ in ["ownsWarmPreview": true, "generation": stream + ":1"] }
        XCTAssertEqual(windows.count, 2)
        viewer.release()
        viewer.release()
        XCTAssertEqual(windows.map(\.closes), [1, 1])
        XCTAssertThrowsError(try viewer.show { _ in self.owned })
    }

    func testHideWhileStartingAndExplicitShowWithViewerDisabled() throws {
        for automatic in [true, false] {
            let viewer = manager(automatic)
            if automatic { try viewer.hide() }
            viewer.attach(owned, capture: generation)
            XCTAssertEqual(viewer.status["state"], "closed")
            try viewer.show { _ in owned }
            XCTAssertEqual(viewer.status["state"], "running")
            try viewer.hide()
            XCTAssertEqual(viewer.status["state"], "closed")
            viewer.release()
        }
        XCTAssertEqual(windows.map(\.closes), [1, 1])
    }

    func testPendingExitRetainsHandleAndPreventsDuplicateShow() throws {
        let viewer = manager()
        viewer.attach(owned, capture: generation)
        let first = try XCTUnwrap(windows.first)
        first.stuck = true
        XCTAssertThrowsError(try viewer.hide()) {
            XCTAssertEqual(($0 as? ActionFailure)?.code, "viewer_cleanup_pending")
            XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, true)
        }
        XCTAssertEqual(viewer.status["state"], "closing")
        XCTAssertThrowsError(try viewer.show { _ in XCTFail("Pending exit must block show"); return self.owned })
        XCTAssertEqual(windows.count, 1)
        first.running = false
        XCTAssertFalse(viewer.cleanupPending)
        try viewer.show { _ in owned }
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(first.closes, 2)
        viewer.release()
        XCTAssertFalse(viewer.cleanupPending)
    }

    func testReleaseWinsOverLateStartAndBorrowedStreamNeverOpens() throws {
        let late = manager(false)
        try late.show { _ in XCTFail("Still starting"); return [:] }
        late.release()
        late.attach(owned, capture: generation)
        let borrowed = manager()
        borrowed.attach(["ownsWarmPreview": false, "generation": stream + ":0"], capture: generation)
        XCTAssertThrowsError(try borrowed.show { _ in self.owned })
        XCTAssertTrue(windows.isEmpty)
    }

    func testReopenRejectsOwnerOrStreamReplacementAndLaunchFailureIsNonfatal() {
        let viewer = manager(false)
        viewer.attach(owned, capture: generation)
        XCTAssertThrowsError(try viewer.show { _ in ["ownsWarmPreview": true, "generation": "\(UUID()):1"] })
        XCTAssertThrowsError(try viewer.show { _ in ["generation": self.stream + ":1"] })
        XCTAssertTrue(windows.isEmpty)
        let failed = SessionViewer(prewarm: true, automatic: true) { _ in nil }
        failed.attach(owned, capture: generation)
        XCTAssertEqual(failed.status["state"], "closed")
        XCTAssertThrowsError(try failed.show { _ in self.owned })
    }
}
