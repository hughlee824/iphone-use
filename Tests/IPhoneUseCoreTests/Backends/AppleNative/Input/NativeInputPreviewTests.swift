import Foundation
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class NativeInputPreviewTests: XCTestCase {
    private let source = "preview_decoded_frame"
    private func budget() -> NativeCaptureBudget {
        .init(requestDeadline: ProcessInfo.processInfo.systemUptime + 3)
    }

    func testNativeTargetsStayNativeAndMissingPreviewCannotSwitchSources() throws {
        var nativeReads = 0
        let frame = CapturedObservation(nodes: [], metadata: [:], screenshot: Data())
        for source in ["coredevice_screenshot", "instruments_screenshot"] {
            let route = try NativeInputFrames(source: source) { XCTFail("Unrelated preview"); return nil }
            _ = try route.capture(budget: budget()) { nativeReads += 1; return frame }
            try route.verify(budget: budget())
        }
        XCTAssertEqual(nativeReads, 2)
        for source in [self.source, nil, "unknown"] {
            XCTAssertThrowsError(try NativeInputFrames(source: source) { nil }) {
                XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, false)
                XCTAssertEqual(($0 as? ActionFailure)?.requiresObservation, true)
            }
        }
    }

    func testPreviewPixelsStillPassThroughTheOriginalScreenAndTargetGuard() throws {
        let original = try screenPNG(width: 12, height: 18)
        let changed = try screenPNG(width: 12, height: 18,
                                    patches: [(CGRect(x: 0, y: 0, width: 8, height: 9), [0, 0, 0])])
        let screen = ScreenRect(CGRect(x: 0, y: 0, width: 12, height: 18))
        let context = ScreenContext(screen: screen, scope: screen, orientation: 1, keyboardCount: 0)
        let guardValue = try ScreenGuard(png: original, context: context, rects: [context.screen], policy: .init())
        let metadata: [String: Any] = ["displayID": UInt64(1), "captureID": "fresh",
            "screenContext": try jsonObject(JSONEncoder().encode(context)), "captureSource": source]
        var current = original, bound = true, reads = 0, verifications = 0
        let frames = try NativeInputFrames(source: source) {
            NativeInputFrames.Preview(read: { _ in
                reads += 1
                return .init(nodes: [], metadata: metadata, screenshot: current)
            }, verify: { _, _ in
                verifications += 1
                if !bound { throw PreviewSampleClient.unavailable }
            })
        }
        func check(_ budget: NativeCaptureBudget) throws -> ScreenGuard.Check {
            try NativeInputPreflight.check(guard: guardValue, displayID: 1, captureSource: source,
                deadline: budget.deadline, maximumCaptures: 1, budget: budget) {
                    try frames.capture(budget: budget) {
                        XCTFail("Unexpected native read"); throw NativeInputFrames.stale
                    }
                }.0
        }
        let first = budget()
        XCTAssertTrue(try check(first).accepted)
        XCTAssertEqual(first.validationSource, "preview_frame_request")
        try frames.verify(budget: first)
        current = changed
        let second = budget()
        XCTAssertThrowsError(try check(second)) { error in
            guard let failure = error as? ActionFailure else { return XCTFail("Unclassified failure") }
            XCTAssertFalse(failure.possiblyExecuted)
            XCTAssertEqual(frames.checkedRejection(failure).rejectedCapture?.screenshot, changed)
            bound = false
            XCTAssertNil(frames.checkedRejection(failure).rejectedCapture)
        }
        XCTAssertThrowsError(try frames.verify(budget: second))
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(verifications, 4)
    }

    func testFailedNewFrameCannotReuseLastSuccessfulGuard() throws {
        var healthy = true
        let frames = try NativeInputFrames(source: source) {
            .init(read: { _ in
                if !healthy { throw PreviewSampleClient.unavailable }
                return .init(nodes: [], metadata: [:], screenshot: Data())
            }, verify: { _, _ in })
        }
        let budget = budget()
        _ = try frames.capture(budget: budget) { throw NativeInputFrames.stale }
        healthy = false
        XCTAssertThrowsError(try frames.capture(budget: budget) {
            XCTFail("Unexpected fallback"); throw NativeInputFrames.stale
        })
        XCTAssertThrowsError(try frames.verify(budget: budget))
    }

    func testLastClipboardGuardChecksAgeWithoutAnotherRemoteRead() throws {
        var age = 0.01, reads = 0, remoteVerifications = 0
        let frames = try NativeInputFrames(source: source) {
            .init(read: { _ in
                reads += 1
                let first = ProcessInfo.processInfo.systemUptime - age
                return .init(nodes: [], metadata: ["captureStartedUptime": first, "previewFrameCompletedUptime": first],
                             screenshot: Data())
            }, verify: { _, _ in remoteVerifications += 1 })
        }
        let budget = budget()
        _ = try frames.capture(budget: budget) { throw NativeInputFrames.stale }
        XCTAssertNoThrow(try frames.checkLifetime(budget: budget))
        age = 1
        _ = try frames.capture(budget: budget) { throw NativeInputFrames.stale }
        XCTAssertThrowsError(try frames.checkLifetime(budget: budget))
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(remoteVerifications, 0)
    }

    func testKeyboardHandoffPrecedesInputOnlyWhenRegistrationWouldReleaseTheOriginalPreview() throws {
        XCTAssertThrowsError(try NativeInputFrames.checkKeyboardHandoff(
            source: source, keyboardAction: true, registrationWillReleasePreview: true)) {
                XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, false)
                XCTAssertEqual(($0 as? ActionFailure)?.requiresObservation, true)
                XCTAssertEqual(($0 as? ActionFailure)?.result?["inputReportsSent"] as? Int, 0)
            }
        for (source, keyboard, releases) in [(source, true, false), (source, false, true),
                                            ("instruments_screenshot", true, true)] {
            try NativeInputFrames.checkKeyboardHandoff(
                source: source, keyboardAction: keyboard, registrationWillReleasePreview: releases)
        }
    }
}
