import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testOrientationChangedWhileAXWasReadingRejectsPublicationOnSameReceiver() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = try PreviewService(directory: root, port: 0)
        try service.start()
        defer { service.stop(); try? FileManager.default.removeItem(at: root) }
        let preview = try NativePreview(port: 0)
        defer { preview.close() }
        let entry = try service.queue.sync {
            try service.registry.attach(device: "fixture", owner: UUID().uuidString, url: preview.url,
                                        now: ProcessInfo.processInfo.systemUptime)
        }
        try withPreviewReceiver(profiles: [1: 0x90, 2: 0x90, 3: 0x93, 4: 0x90]) { receiver, send in
            let portrait = try previewDisplay(backlight: "activeOn")
            let landscape = try NativeDisplay(["displays": [["primary": true, "displayId": 1,
                "bounds": [[0, 0], [12, 18]], "pointScale": 1, "currentOrientation": "rot90",
                "nativeOrientation": "rot0"]]])
            preview.attach(receiver, display: portrait)
            let generation = preview.generation
            func decoded(_ sequence: UInt8) throws -> NativeVideoSnapshot.Frame {
                try waitForFrame(receiver, send: send, sequence: sequence)
            }
            let earlier = try decoded(1)
            let status: [String: Any] = ["state": "streaming", "mediaHealthy": true, "generation": generation,
                                         "url": "http://127.0.0.1:\(service.port)/v/\(entry.token)/"]
            let prepared = try PreparedPreviewFrame(status: status)
            let (selection, context) = try installRefreshReference(preview, display: portrait, earlier: earlier)
            _ = try decoded(2)
            let image = try prepared.exportTap(selection, context: context, identity: ("fixture", "session"))
            // The viewer may still show its last portrait JPEG throughout this operation.
            preview.queue.sync { preview.jpeg = Data([1]); preview.jpegRotation = "rot0" }
            XCTAssertNoThrow(try prepared.verifyPublication(of: image, sample: selection.sample))
            let exported = DispatchSemaphore(value: 0)
            let result = try AXPObservation.captureParallelSelected(device: "fixture", generation: "session",
                                                                    read: { _ in
                guard exported.wait(timeout: .now() + 2) == .success else { throw PreviewSampleClient.unavailable }
                preview.attach(receiver, display: landscape)
                return [:]
            }, export: { exported.signal(); return image }, checkCancellation: {})
            XCTAssertThrowsError(try prepared.verifyPublication(of: result, sample: selection.sample))
            preview.attach(receiver, display: portrait)
            XCTAssertThrowsError(try prepared.verifyPublication(of: result, sample: selection.sample))
            // Decode rotation alone also invalidates a current proof, even if the binding is still portrait.
            let restored = try XCTUnwrap(liveGeometry(preview))
            _ = try decoded(3)
            XCTAssertNil(liveGeometry(preview))
            _ = try decoded(4)
            XCTAssertNotEqual(try XCTUnwrap(liveGeometry(preview)), restored)
            XCTAssertEqual(preview.generation, generation)
            XCTAssertTrue(preview.queue.sync { preview.receiver === receiver })
        }
    }

    private func liveGeometry(_ preview: NativePreview) -> String? {
        preview.queue.sync {
            preview.observationState("/state?observationGeometry=1")["observationGeometry"] as? String
        }
    }

    private func waitForFrame(_ receiver: NativeRTPReceiver, send: (UInt8) -> Void,
                              sequence: UInt8) throws -> NativeVideoSnapshot.Frame {
        send(sequence)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let frame = receiver.snapshots?.previewFrame(), frame.timestamp == UInt32(sequence) { return frame }
            Thread.sleep(forTimeInterval: 0.002)
        }
        throw PreviewSampleClient.unavailable
    }
}
