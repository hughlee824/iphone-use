import CoreGraphics
import CoreVideo
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension PreviewMotionHistoryTests {
    func testDecodedVideoBoundsSurviveThroughSelectionAndAXOnlyWhileChangesStayInside() throws {
        let display = try display(), context = display.context, queue = DispatchQueue(label: "test.motion.handoff")
        let buffers = try [buffer(value: 80), buffer(value: 170)]
        let history = try XCTUnwrap(PreviewMotionHistory(display: display, queue: queue))
        for index in 0..<12 {
            let time = 1 + Double(index) * 0.055
            history.receive(.init(image: buffers[index % 2], firstPacketAt: time - 0.005, completedAt: time,
                                  timestamp: UInt32(index), sequence: index + 1), now: time)
            queue.sync {}
        }
        let button = ScreenRect(CGRect(x: 100, y: 180, width: 60, height: 16))
        let check: [String: Any] = ["captureSource": "instruments_screenshot",
                                    "stage": "before_input", "inTime": true, "screenGuard": ["accepted": true]]
        let request = try XCTUnwrap(PreviewTapRequest(actionResult: ["hostCompletedUptime": 1.66,
            "hostStartedUptime": 1.61, "contactReleaseQueued": true, "preInputChecks": [check]],
            rotation: "rot0", context: context, ignoring: nil, protectedBounds: [button]))
        let region = try XCTUnwrap(request.regionForObservation {
            history.region(before: $0, rotation: request.rotation, context: request.context, now: request.release)
        })
        let selected = try replayVideo(buffers: buffers, display: display, request: request, region: region)
        let stability = try XCTUnwrap(selected.metadata["postActionStability"] as? [String: Any])
        XCTAssertEqual(stability["stable"] as? Bool, false)
        XCTAssertEqual(stability["stableOutsideRegion"] as? Bool, true)
        let earlier = try selected.fingerprint()
        for buttonChanged in [false, true] {
            let next = try capturePixels(buffer(value: 220, buttonChanged: buttonChanged), display: display)
            let comparison = FrameComparison(reference: earlier, current: next)
            let change = AXPScreenComparison.change(comparison, current: next,
                                                    screen: try jsonObject(JSONEncoder().encode(context.screen)))
            XCTAssertEqual(change["status"] as? String, "changed")
            let receipt = AXPObservation.revalidated(stability, change: change, frameHash: next.hash)
            XCTAssertEqual(receipt["stable"] as? Bool, false)
            XCTAssertEqual(receipt["stableOutsideRegion"] as? Bool, buttonChanged ? nil : true)
            XCTAssertEqual(receipt["reason"] as? String,
                           buttonChanged ? "changed_during_ax_capture" : "stable_outside_dynamic_region")
        }
    }

    private func capturePixels(_ buffer: NativeDecodedVideoFrame, display: NativeDisplay) throws -> FrameFingerprint {
        // This portrait fixture is already in screen coordinates. Wrap the same decoded BGRA rows for
        // the full-resolution comparison; deterministic device-free replay does not require a GPU.
        let pixels = buffer.pixels
        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixels, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let address = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels))
        let stride = CVPixelBufferGetBytesPerRow(pixels), height = CVPixelBufferGetHeight(pixels)
        let data = Data(bytes: address, count: stride * height)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let rendered = try XCTUnwrap(CGImage(width: Int(display.pixelWidth), height: height, bitsPerComponent: 8,
            bitsPerPixel: 32, bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        return try FrameFingerprint(orientedImage: rendered)
    }

    private func replayVideo(buffers: [NativeDecodedVideoFrame], display: NativeDisplay, request: PreviewTapRequest,
                             region: ScreenRect) throws -> CapturedObservation {
        let frames = try buffers.map { try capturePixels($0, display: display) }
        let context = try jsonObject(JSONEncoder().encode(request.context))
        var clock = request.release, count = 0
        return try NativePostActionStability.capture(policy: .previewWindow, previewGeneration: "fixture",
            earliestFirstPacket: request.earliestFirstPacket, sourceContext: request.context, persistentRegion: region,
            now: { clock }, checkCancellation: {}, sample: { _ in
                guard count < 12 else { throw IPhoneUseError("capture_timeout", "End of fixture") }
                count += 1
                clock += 0.04
                let metadata: [String: Any] = ["captureSource": "preview_decoded_frame", "previewGeneration": "fixture",
                    "previewFrameCompletedUptime": clock, "captureStartedUptime": clock - 0.002,
                    "previewFrameSequence": count + 12, "screenContext": context,
                    "displayID": display.id, "displayRotation": display.rotation]
                return CapturedObservation(nodes: [], metadata: metadata, screenshot: Data(),
                                           validatedPixels: frames[count % 2])
            })
    }
}
