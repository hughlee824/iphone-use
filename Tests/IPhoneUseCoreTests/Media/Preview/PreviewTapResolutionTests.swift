import CoreVideo
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func decodedImage(canvas: (Int, Int), native: (Int, Int), active: (Int, Int)) throws
        -> NativeDecodedVideoFrame {
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, canvas.0, canvas.1, kCVPixelFormatType_32BGRA, nil, &pixels),
                       kCVReturnSuccess)
        return NativeDecodedVideoFrame(pixels: try XCTUnwrap(pixels), nativeWidth: native.0, nativeHeight: native.1,
                                       activeWidth: active.0, activeHeight: active.1)
    }

    private func tapRequest(_ display: NativeDisplay, rotation: String = "rot0") throws -> PreviewTapRequest {
        let check: [String: Any] = ["captureSource": "instruments_screenshot",
                                    "stage": "before_input", "screenGuard": ["accepted": true],
                                    "inTime": true]
        return try XCTUnwrap(PreviewTapRequest(actionResult: ["contactReleaseQueued": true,
            "hostCompletedUptime": 1.0, "preInputChecks": [check]], rotation: rotation,
            context: display.context, ignoring: nil))
    }

    func testReducedTapFrameConsumesOnlyItsOwnBoundaryAndNeverBecomesAPin() throws {
        let preview = try NativePreview(port: 0)
        defer { preview.close() }
        let display = try previewDisplay(backlight: "activeOn"), request = try tapRequest(display)
        let low = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 16))
        let full = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 32))
        let reduced = NativeVideoSnapshot.Frame(image: low, firstPacketAt: 1.010, completedAt: 1.012, timestamp: 1)
        var recovered = NativeVideoSnapshot.Frame(image: full, firstPacketAt: 1.030, completedAt: 1.032, timestamp: 2)
        recovered.lastReducedCompletedAt = reduced.completedAt
        func take(_ frame: NativeVideoSnapshot.Frame, _ last: inout Double) throws -> NativePreview.Candidate? {
            try preview.tapCandidate(frame, display: display, request: request, after: &last, now: 1.050)
        }
        for observed in [true, false] {
            var cursor = request.release
            XCTAssertThrowsError(try take(observed ? reduced : recovered, &cursor)) {
                XCTAssertTrue($0 is PreviewSampleInterruption)
            }
            XCTAssertEqual(cursor, reduced.completedAt)
            XCTAssertNil(try take(reduced, &cursor))
            let next = try XCTUnwrap(take(recovered, &cursor))
            XCTAssertEqual(next.sample.completed, recovered.completedAt)
            XCTAssertEqual(next.sample.nativeWidth, 12)
            XCTAssertEqual(next.sample.nativeHeight, 18)
            XCTAssertNil(try take(recovered, &cursor))
        }
    }

    func testReducedTapFrameWithUnverifiedGeometryStillFailsClosed() throws {
        let preview = try NativePreview(port: 0)
        defer { preview.close() }
        let display = try previewDisplay(backlight: "activeOn")
        let low = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 16))
        // A smaller negotiated canvas is different from a temporary active-rectangle downgrade.
        let scaled = try decodedImage(canvas: (16, 32), native: (6, 9), active: (16, 16))
        let malformed = try decodedImage(canvas: (16, 32), native: (12, 18), active: (15, 16))
        for (image, tag, rotation) in [(low, "rot180", "rot0"), (low, "rot0", "rot180"),
                                       (scaled, "rot0", "rot0"), (malformed, "rot0", "rot0")] {
            let frame = NativeVideoSnapshot.Frame(image: image, firstPacketAt: 1.010, completedAt: 1.012,
                                                  timestamp: 1, displayRotation: tag)
            var cursor = 1.0
            XCTAssertThrowsError(try preview.tapCandidate(frame, display: display, request: tapRequest(display,
                rotation: rotation), after: &cursor, now: 1.020)) { XCTAssertFalse($0 is PreviewSampleInterruption) }
            XCTAssertEqual(cursor, 1)
        }
    }

    func testPostSelectionRefreshRejectsReducedFrameAndItsFullSizeSuccessor() throws {
        let preview = try NativePreview(port: 0)
        defer { preview.close() }
        let full = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 32))
        let low = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 16))
        let decoder: (NativeVideoAccessUnit) -> NativeDecodedVideoFrame = { $0.timestamp == 2 ? low : full }
        try withPreviewReceiver(decode: decoder) { receiver, send in
            let display = try previewDisplay(backlight: "activeOn")
            preview.queue.sync { preview.display = display; preview.receiver = receiver }
            func decode(_ sequence: UInt8) throws -> NativeVideoSnapshot.Frame {
                send(sequence)
                let limit = ProcessInfo.processInfo.systemUptime + 2
                while ProcessInfo.processInfo.systemUptime < limit {
                    if let frame = receiver.snapshots?.previewFrame(includeReducedResolution: true),
                        frame.timestamp == UInt32(sequence) { return frame }
                    Thread.sleep(forTimeInterval: 0.002)
                }
                throw PreviewSampleClient.unavailable
            }
            let first = try decode(1)
            let (selection, _) = try installRefreshReference(preview, display: display, earlier: first)
            let refresh = try XCTUnwrap(URL(string: preview.url + "tap-refresh?generation=" + preview.generation
                + "&after=" + selection.sample.pin.uuidString))
            for sequence: UInt8 in [2, 3] {
                _ = try decode(sequence)
                XCTAssertEqual(try get(refresh).0, 409)
            }
        }
    }
}
