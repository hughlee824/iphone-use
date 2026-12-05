import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeInputPreviewTests {
    func testPreviewReadsCountActualAttemptsAndSeparateClipboardStages() throws {
        let frame = CapturedObservation(nodes: [], metadata: [:], screenshot: Data())
        let budget = NativeCaptureBudget(requestDeadline: ProcessInfo.processInfo.systemUptime + 3)
        var attempts = 0
        let route = try NativeInputFrames(source: "preview_decoded_frame") {
            .init(read: { _ in
                attempts += 1
                if attempts == 3 { throw PreviewSampleClient.unavailable }
                return frame
            }, verify: { _, _ in })
        }
        let start = route.reads
        for _ in 0..<2 {
            _ = try route.capture(budget: budget) { throw NativeInputFrames.stale }
        }
        try route.verify(budget: budget)
        var before: [String: Any] = ["stage": "before_clipboard"]
        route.reads.record(in: &before, since: start)
        XCTAssertEqual(before["previewFrameReads"] as? Int, 2)
        XCTAssertEqual(before["previewFrameReadFailures"] as? Int, 0)
        let staged = route.reads
        XCTAssertThrowsError(try route.capture(budget: budget) { frame })
        var after: [String: Any] = ["stage": "after_clipboard"]
        route.reads.record(in: &after, since: staged)
        XCTAssertEqual(after["previewFrameReads"] as? Int, 1)
        XCTAssertEqual(after["previewFrameReadFailures"] as? Int, 1)
        var totals: [String: Any] = ["preInputCaptures": 1]
        route.reads.record(in: &totals)
        XCTAssertEqual(totals["preInputCaptures"] as? Int, 1)
        XCTAssertEqual(totals["previewFrameReads"] as? Int, attempts)
        XCTAssertEqual(totals["previewFrameReadFailures"] as? Int, 1)
    }

    func testDisplayRefusalAndNativeScreenshotDoNotCountAsPreviewReads() throws {
        let frame = CapturedObservation(nodes: [], metadata: [:], screenshot: Data())
        let budget = NativeCaptureBudget(requestDeadline: ProcessInfo.processInfo.systemUptime + 3)
        let route = try NativeInputFrames(source: "preview_decoded_frame") {
            .init(read: { _ in XCTFail("Display must be checked first"); return frame },
                  verify: { _, _ in }, checkDisplay: { _ in throw NativeInputFrames.stale })
        }
        XCTAssertThrowsError(try route.capture(budget: budget) { frame })
        let native = try NativeInputFrames(source: "instruments_screenshot") { nil }
        _ = try native.capture(budget: budget) { frame }
        var facts: [String: Any] = [:]
        route.reads.record(in: &facts)
        native.reads.record(in: &facts)
        XCTAssertTrue(facts.isEmpty)
    }
}
