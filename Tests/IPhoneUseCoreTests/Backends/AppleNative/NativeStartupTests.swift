import Foundation
import XCTest
@testable import IPhoneUseCore

final class NativeStartupTests: XCTestCase {
    private enum Failure: Error { case expected }

    private func catalog() throws -> AppCatalog {
        try AppCatalog(["apps": [["name": "Library", "bundleIdentifier": "example.reader"]]])
    }

    func testInventoryIsOneShotAndBoundToTheExactOwnerAndGeneration() throws {
        let source = NativeCancellation()
        func make() throws -> LaunchInventory {
            let result = try catalog()
            return LaunchInventory(device: "device", generation: "original", cancellation: source) { _ in result }
        }
        let current = try make()
        let cached = try current.take(device: "device", generation: "original", owner: source)
        XCTAssertEqual(try cached?.taskApplication("Library"), "example.reader")
        XCTAssertNil(try current.take(device: "device", generation: "original", owner: source))
        XCTAssertNil(try make().take(device: "other", generation: "original", owner: source))
        XCTAssertNil(try make().take(device: "device", generation: "other", owner: source))
        XCTAssertNil(try make().take(device: "device", generation: "original", owner: NativeCancellation()))
        XCTAssertNil(try make().take(device: "device", generation: "original", owner: source, now: { .infinity }))
        let closed = try make()
        closed.close()
        XCTAssertNil(try closed.take(device: "device", generation: "original", owner: source))
    }

    func testBothStartupWorkersDrainEvenWhenControlFails() {
        let started = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        func prepare() {
            started.signal()
            _ = released.wait(timeout: .now() + 3)
            finished.signal()
        }
        XCTAssertThrowsError(try NativeStartup.prepare(screen: prepare, automation: prepare) {
            for _ in 0...1 { XCTAssertEqual(started.wait(timeout: .now() + 1), .success) }
            released.signal()
            released.signal()
            throw Failure.expected
        })
        for _ in 0...1 { XCTAssertEqual(finished.wait(timeout: .now()), .success) }
    }

    func testLaunchCanUseUnownedPixelsWithoutClaimingAnApplicationMatch() {
        let meta: TaskReply = ["axScope": "application", "scope": "screen", "axStatus": "unavailable"]
        func shot(_ more: TaskReply = [:]) -> CapturedObservation {
            CapturedObservation(nodes: [], metadata: meta.merging(more) { _, new in new }, screenshot: Data([1]))
        }
        XCTAssertFalse(LaunchObservation.matches(shot(), bundle: "target"))
        XCTAssertTrue(LaunchObservation.usable(shot(), for: "target"))
        let plain = CapturedObservation(nodes: [], metadata: ["scope": "screen",
            "observationAcquisition": ["strategy": "single_screenshot"]], screenshot: Data([1]))
        XCTAssertTrue(LaunchObservation.usable(plain, for: "target"))
        let guardImage = CapturedObservation(nodes: [], metadata: ["scope": "screen"], screenshot: Data([1]))
        XCTAssertFalse(LaunchObservation.usable(guardImage, for: "target"))
        for extra: TaskReply in [["foregroundBundleId": "other"], ["sourceBundleId": "other"],
                                 ["scope": "window"], ["readingLease": "borrowed"], ["reviewLease": "image"]] {
            XCTAssertFalse(LaunchObservation.usable(shot(extra), for: "target"))
        }
    }

    func testDelayedPreviewCannotMaskFailedNativeReadOrClaimWrongApp() throws {
        let gate = DispatchSemaphore(value: 0)
        let metadata: TaskReply = ["axScope": "application", "axApplicationBundleId": "target",
                                   "foregroundBundleId": "other"]
        let shot = CapturedObservation(nodes: [], metadata: metadata, screenshot: Data())
        let race = LaunchObservation {
            _ = gate.wait(timeout: .now() + 1)
            return shot
        }
        XCTAssertThrowsError(try race.image(grace: 0) {
            gate.signal()
            throw Failure.expected
        })
        XCTAssertFalse(LaunchObservation.matches(shot, bundle: "target"))
        let ready = LaunchObservation { shot }
        let output = try ready.image(grace: 1) { XCTFail("Unexpected native read"); throw Failure.expected }
        XCTAssertEqual(output.metadata["foregroundBundleId"] as? String, "other")
    }
}
