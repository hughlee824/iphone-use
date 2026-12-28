import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    final class InputRead: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var result: Result<CapturedObservation, Error>?
    }

    func guardTestFrame(_ receiver: NativeRTPReceiver, send: (UInt8) -> Void,
                        sequence: UInt8, includeReduced: Bool = false) throws -> NativeVideoSnapshot.Frame {
        send(sequence)
        let limit = ProcessInfo.processInfo.systemUptime + 1
        while ProcessInfo.processInfo.systemUptime < limit {
            if let value = receiver.snapshots?.previewFrame(includeReducedResolution: includeReduced),
                value.timestamp == UInt32(sequence) { return value }
            Thread.sleep(forTimeInterval: 0.002)
        }
        throw PreviewSampleClient.unavailable
    }

    func testInputGuardReadsAfterRequestAndRejectsDetachedLeaseOnSameReceiver() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = try PreviewService(directory: directory, port: 0)
        try service.start()
        defer { service.stop(); try? FileManager.default.removeItem(at: directory) }
        let preview = try NativePreview(port: 0); defer { preview.close() }
        let owner = UUID().uuidString, device = "fixture"
        let entry = try service.queue.sync {
            try service.registry.attach(device: device, owner: owner, url: preview.url,
                                        now: ProcessInfo.processInfo.systemUptime)
        }
        let address = "http://127.0.0.1:\(service.port)/v/\(entry.token)/"
        try withPreviewReceiver { receiver, send in
            let display = try previewDisplay(backlight: "activeOn")
            preview.attach(receiver, display: display)
            let first = try guardTestFrame(receiver, send: send, sequence: 1)
            let prepared = try PreparedPreviewFrame(status: ["state": "streaming", "mediaHealthy": true,
                "generation": preview.generation, "url": address])
            let (selected, _) = try installRefreshReference(preview, display: display, earlier: first)
            _ = try guardTestFrame(receiver, send: send, sequence: 2)
            let baseline = try prepared.exportTap(selected, context: display.context, identity: (device, "session"))
            let context = display.context, box = InputRead(), target = baseline.metadata
            let started = ProcessInfo.processInfo.systemUptime
            DispatchQueue.global().async {
                box.result = Result { try prepared.guardFrame(context: context, source: target,
                    identity: (device, "session"), deadline: started + 1.5) }
                box.done.signal()
            }
            let limit = started + 0.4
            while !preview.queue.sync(execute: { preview.selectionPending }),
                ProcessInfo.processInfo.systemUptime < limit {
                Thread.sleep(forTimeInterval: 0.002)
            }
            let newer = try guardTestFrame(receiver, send: send, sequence: 3)
            XCTAssertEqual(box.done.wait(timeout: .now() + 2), .success)
            let guarded = try XCTUnwrap(box.result).get()
            try checkGuard(guarded, newer: newer, preview: preview, prepared: prepared, started: started)
            service.queue.sync { service.registry.detach(device: device, owner: owner) }
            assertBindingChanged(prepared, frame: guarded, deadline: started + 1.5)
            try service.queue.sync {
                _ = try service.registry.attach(device: device, owner: owner, url: preview.url,
                                                now: ProcessInfo.processInfo.systemUptime)
            }
            assertBindingChanged(prepared, frame: guarded, deadline: started + 1.5)
            XCTAssertThrowsError(try prepared.verifyPublication(of: baseline, sample: selected.sample))
            let wrong = URL(string: address + "input-frame?inputDevice=" + PreviewGuardProof.digest("other"))
            XCTAssertEqual(try get(XCTUnwrap(wrong)).0, 409)
        }
    }
    private func checkGuard(_ guarded: CapturedObservation, newer: NativeVideoSnapshot.Frame,
                            preview: NativePreview, prepared: PreparedPreviewFrame, started: Double) throws {
        XCTAssertEqual(guarded.metadata["captureStartedUptime"] as? Double, newer.firstPacketAt)
        XCTAssertEqual(guarded.validatedPixels?.hash, try FrameFingerprint(png: guarded.screenshot).hash)
        XCTAssertNotNil(guarded.decodedInputImage)
        preview.queue.sync { preview.jpeg = Data([1]); preview.jpegRotation = "rot0" }
        XCTAssertNoThrow(try prepared.verifyGuardFrame(guarded, deadline: started + 1.5))
        XCTAssertThrowsError(try prepared.verifyGuardFrame(guarded, deadline: started))
        var stale = guarded.metadata
        stale["captureStartedUptime"] = started - 1
        let expired = CapturedObservation(nodes: [], metadata: stale, screenshot: guarded.screenshot)
        XCTAssertThrowsError(try prepared.verifyGuardFrame(expired, deadline: started + 1.5))
    }

}
