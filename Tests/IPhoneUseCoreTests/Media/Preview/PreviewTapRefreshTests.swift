import CoreImage
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testTapRefreshWaitsForDistinctPixelsAndBindsChangeToReturnedPNG() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = try PreviewService(directory: directory, port: 0)
        try service.start()
        defer { service.stop(); try? FileManager.default.removeItem(at: directory) }
        let preview = try NativePreview(port: 0)
        defer { preview.close() }
        let entry = try service.queue.sync {
            try service.registry.attach(device: "fixture", owner: UUID().uuidString, url: preview.url,
                                        now: ProcessInfo.processInfo.systemUptime)
        }
        try withPreviewReceiver { receiver, send in
            let display = try previewDisplay(backlight: "activeOn")
            preview.queue.sync { preview.display = display; preview.receiver = receiver }
            send(1)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                receiver.snapshots?.previewFrame() != nil
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 2), .completed)
            let prepared = try PreparedPreviewFrame(status: ["state": "streaming", "mediaHealthy": true,
                "generation": preview.generation, "url": "http://127.0.0.1:\(service.port)/v/\(entry.token)/"])
            let earlier = try XCTUnwrap(receiver.snapshots?.previewFrame())
            let (selection, context) = try installRefreshReference(preview, display: display, earlier: earlier)
            func export() throws -> CapturedObservation {
                try prepared.exportTap(selection, context: context, identity: ("fixture", "session"))
            }
            XCTAssertThrowsError(try export(), "A still-live original frame cannot be returned as its own successor")
            send(2)
            let result = try export()
            let stability = try XCTUnwrap(result.metadata["postActionStability"] as? [String: Any])
            let hash = try FrameFingerprint(png: result.screenshot).hash
            XCTAssertEqual(hash, result.metadata["frameHash"] as? String)
            XCTAssertNil(stability["frameHash"])
            XCTAssertEqual(result.metadata["previewFrameSequence"] as? Int, earlier.sequence + 1)
            let before = try XCTUnwrap(stability["beforeAX"] as? [String: Any])
            XCTAssertEqual(before["frameHash"] as? String, selection.stability["frameHash"] as? String)
            XCTAssertEqual(before["stable"] as? Bool, true)
            XCTAssertEqual(stability["stable"] as? Bool, false)
            let change = try XCTUnwrap(stability["axFrameChange"] as? [String: Any])
            XCTAssertEqual(change["status"] as? String, "changed")
            XCTAssertNotNil(change["changedBoundsPoints"])
            XCTAssertThrowsError(try export(), "The original pin cannot be used again")
        }
    }

    func installRefreshReference(
        _ preview: NativePreview, display: NativeDisplay, earlier: NativeVideoSnapshot.Frame
    ) throws -> (PreviewTapSelection, ScreenContext) {
        let rect = CGRect(x: 0, y: 0, width: 12, height: 18)
        let context = ScreenContext(screen: ScreenRect(rect), scope: ScreenRect(rect), orientation: 0, keyboardCount: 0)
        let check: [String: Any] = ["captureSource": "instruments_screenshot",
                                    "stage": "before_input", "screenGuard": ["accepted": true],
                                    "inTime": true]
        let request = try XCTUnwrap(PreviewTapRequest(actionResult: ["contactReleaseQueued": true,
            "hostCompletedUptime": earlier.firstPacketAt - 0.41, "preInputChecks": [check]],
            rotation: display.rotation, context: context, ignoring: nil))
        var pin = PreviewPinnedFrame(binding: preview.bindingGeneration, image: CIImage(color: .red).cropped(to: rect),
                                     completed: earlier.completedAt)
        let fingerprint = try FrameFingerprint(png: XCTUnwrap(pin.png()))
        let sample = PreviewFrameDescriptor(firstPacket: earlier.firstPacketAt, completed: earlier.completedAt,
            displayID: display.id, nativeWidth: 12, nativeHeight: 18, rotation: display.rotation,
            scale: 1, uniqueID: display.uniqueID, nativeRotation: display.nativeRotation, pin: pin.id,
            sequence: earlier.sequence, observationGeometry: preview.queue.sync {
                preview.observationGeometry(earlier, display: display)
            })
        pin.tapReference = PreviewTapReference(request: request, sample: sample, pixels: fingerprint)
        preview.queue.sync { preview.pinnedFrame = pin }
        return (PreviewTapSelection(sample: sample, stability: ["stable": true, "frameHash": fingerprint.hash],
                                    completed: [sample.completed], decision: sample.completed), context)
    }
}
