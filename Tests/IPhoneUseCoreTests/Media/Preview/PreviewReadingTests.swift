import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class PreviewReadingTests: XCTestCase {
    private func request(_ kind: PreviewActionKind = .swipe, keyboard: Int = 0) throws -> PreviewTapRequest {
        let check: TaskReply = ["captureSource": "instruments_screenshot",
                                "stage": "before_input", "screenGuard": ["accepted": true], "inTime": true]
        let result: TaskReply = ["hostCompletedUptime": 5.0, "contactReleaseQueued": true, "preInputChecks": [check]]
        var request = try XCTUnwrap(PreviewTapRequest(actionResult: result, rotation: "rot0",
            context: screenTestContext(keyboardCount: keyboard), ignoring: nil, kind: kind, reading: true))
        request.readerPair = true
        return request
    }

    private func sample(_ sequence: Int, at time: Double, geometry: String = "a") -> PreviewFrameDescriptor {
        PreviewFrameDescriptor(firstPacket: time - 0.01, completed: time, displayID: 1,
            nativeWidth: 100, nativeHeight: 100, rotation: "rot0", scale: 1, uniqueID: "one",
            nativeRotation: "rot0", pin: UUID(), sequence: sequence,
            observationGeometry: geometry, decoderOrientationEpoch: 3)
    }

    func testPairRequiresIndependentPostReleaseSamplesOfOneOrientation() throws {
        let request = try request()
        let pixels = try FrameFingerprint(png: screenPNG(width: 100, height: 100))
        let first = sample(1, at: 5.27)
        var pair = PreviewReadingPair()
        XCTAssertNil(try pair.consider(first, pixels: pixels, request: request, now: 5.28))
        XCTAssertThrowsError(try pair.consider(first, pixels: pixels, request: request, now: 5.39))
        var rotated = pair
        XCTAssertThrowsError(try rotated.consider(sample(2, at: 5.38, geometry: "b"), pixels: pixels,
                                                   request: request, now: 5.39))
        XCTAssertNil(try pair.consider(sample(2, at: 5.32), pixels: pixels, request: request, now: 5.34))
        let actual = try pair.consider(sample(3, at: 5.38), pixels: pixels, request: request, now: 5.39)
        XCTAssertEqual(actual?["frameHash"] as? String, pixels.hash)
        XCTAssertEqual(actual?["stable"] as? Bool, true)
        pair.interrupt()
        XCTAssertNil(try pair.consider(sample(4, at: 5.51), pixels: pixels, request: request, now: 5.52))
    }

    func testMotionChoosesAReadTimeAndNeverClaimsInputStability() throws {
        let request = try request()
        let pixels = try FrameFingerprint(png: screenPNG(width: 100, height: 100))
        var window = PreviewReadingWindow()
        var values = [UInt8](repeating: 0, count: 200)
        for index in 0...3 {
            values[index] = 120
            let time = 5.25 + Double(index) * 0.04
            let ready = try window.observe(sample(index, at: time), luma: values, request: request, now: time)
            XCTAssertEqual(ready, index == 3)
        }
        let facts = window.receipt(hash: pixels.hash)
        XCTAssertEqual(facts["stable"] as? Bool, false)
        XCTAssertTrue(PreviewReadingWindow.qualifies(facts, count: 4))
        let metadata: TaskReply = ["postActionStability": facts, "captureSource": "preview_decoded_frame",
                                   "previewGuardLease": "owner"]
        let delivery = CapturedObservation(nodes: [], metadata: metadata, screenshot: Data(), validatedPixels: pixels)
        let reading = try AppleDeviceBackend.readingImage(delivery, lease: UUID().uuidString)
        XCTAssertEqual(reading.metadata["readingQuiet"] as? Bool, true)
        XCTAssertEqual(reading.stabilityReceipt?["stable"] as? Bool, false)
        XCTAssertTrue(reading.nodes.isEmpty)
        let missing = CapturedObservation(nodes: [], metadata: metadata, screenshot: Data())
        XCTAssertThrowsError(try AppleDeviceBackend.readingImage(missing, lease: UUID().uuidString))
    }

    func testMovementGapsOrWrongActionsCannotInheritQuietWindow() throws {
        let request = try request()
        var window = PreviewReadingWindow()
        let row = [UInt8](repeating: 123, count: 400)
        for index in 0...4 {
            let time = [5.32, 5.36, 5.40, 5.44, 5.90][index]
            let luma = index < 3 ? row : [UInt8](repeating: 0, count: 400)
            XCTAssertFalse(try window.observe(sample(index, at: time), luma: luma, request: request, now: time))
        }
        XCTAssertEqual(window.times.count, 1)
        XCTAssertThrowsError(try window.observe(sample(5, at: 5.94, geometry: "other"), luma: row,
                                                request: request, now: 5.95))
        XCTAssertFalse(try self.request(.tap).validFloor)
        XCTAssertFalse(try self.request(keyboard: 1).validFloor)
    }
}
