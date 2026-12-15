import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testKeyboardPreparationUsesDisplayFromLivePreviewBinding() throws {
        try withStandalonePreview { _, prepared, _, _, _ in
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            let binding = try prepared.observationBinding(identity: ("fixture", "session"), deadline: deadline)
            let display = try previewDisplay(backlight: "activeOn")
            let request = try XCTUnwrap(PreviewTapRequest(keyboardAt: ProcessInfo.processInfo.systemUptime,
                                                         binding: binding, ignoring: nil))
            XCTAssertTrue(request.context.matches(display.context))
            XCTAssertEqual(request.rotation, display.rotation)
        }
    }

    func testTextRegionValidationPreservesPreviewEvidenceAndRejectsOverlappingMask() throws {
        let field = ScreenRect(CGRect(x: 20, y: 100, width: 200, height: 40))
        let context = try jsonObject(JSONEncoder().encode(screenTestContext()))
        let png = try screenPNG()
        let image = CapturedObservation(
            nodes: [AXNode(index: 0, parent: nil, role: "text_field", attributes: [:])],
            metadata: ["screenContext": context, "previewGuardLease": "lease"],
            screenshot: png, validatedPixels: try FrameFingerprint(png: png), axComparisonScreenshot: Data([1]))
        let result = try image.validatingTextOptions(.init(field: field, ignoring: nil))
        XCTAssertEqual(result.nodes.first?.role, "text_field")
        XCTAssertEqual(result.metadata["previewGuardLease"] as? String, "lease")
        XCTAssertNotNil(result.metadata["textObservationOptions"])
        XCTAssertEqual(result.screenshot, png)
        XCTAssertEqual(result.validatedPixels?.hash, image.validatedPixels?.hash)
        XCTAssertEqual(result.axComparisonScreenshot, image.axComparisonScreenshot)
        XCTAssertThrowsError(try image.validatingTextOptions(.init(field: field, ignoring: field)))
    }

    func testStandaloneFrameIsNewFullSizeAndCanBeReusedForInput() throws {
        try withStandalonePreview { preview, prepared, receiver, send, detach in
            let identity = ("fixture", "session"), now = ProcessInfo.processInfo.systemUptime
            let binding = try prepared.observationBinding(identity: identity, deadline: now + 2)
            let first = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: now + 2)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            let new = try XCTUnwrap(receiver.snapshots?.previewFrame())
            XCTAssertEqual(first.metadata["captureStartedUptime"] as? Double, new.firstPacketAt)
            XCTAssertEqual(first.metadata["previewFrameSequence"] as? Int, new.sequence)
            XCTAssertEqual(first.validatedPixels?.hash, try FrameFingerprint(png: first.screenshot).hash)
            XCTAssertEqual(first.metadata["screenshotWidth"] as? Int, 12)
            XCTAssertEqual(first.metadata["screenshotHeight"] as? Int, 18)
            try prepared.verifyObservation(binding, frame: first, deadline: now + 2)
            let display = try previewDisplay(backlight: "activeOn")
            let checked = try standaloneRead(preview) {
                try prepared.guardFrame(context: display.context, source: first.metadata,
                                        identity: identity, deadline: now + 2)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 3) }
            XCTAssertEqual(checked.metadata["previewGuardLease"] as? String, binding.lease)
            try prepared.verifyGuardFrame(checked, deadline: now + 2)
            try detach()
            XCTAssertThrowsError(try prepared.verifyObservation(binding, frame: first, deadline: now + 2))
            XCTAssertThrowsError(try prepared.observationBinding(identity: ("wrong", "session"), deadline: now + 2))
        }
    }

    func testStandalonePublicationRequiresFreshCurrentPixelsAndRejectsInterveningDowngrade() throws {
        try withStandalonePreview { preview, prepared, receiver, send, _ in
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            let binding = try prepared.observationBinding(identity: ("fixture", "session"), deadline: deadline)
            let first = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            Thread.sleep(forTimeInterval: 0.55) // Simulate a slow AX response.
            XCTAssertThrowsError(try prepared.verifyObservation(binding, frame: first, deadline: deadline))
            _ = try guardTestFrame(receiver, send: send, sequence: 3)
            try prepared.verifyObservation(binding, frame: first, deadline: deadline)
            XCTAssertThrowsError(try prepared.verifyGuardFrame(first, deadline: deadline))
            _ = try guardTestFrame(receiver, send: send, sequence: 4, includeReduced: true)
            XCTAssertThrowsError(try prepared.verifyObservation(binding, frame: first, deadline: deadline))
            _ = try guardTestFrame(receiver, send: send, sequence: 5)
            XCTAssertThrowsError(try prepared.verifyObservation(binding, frame: first, deadline: deadline))
            XCTAssertThrowsError(try prepared.observationFrame(binding, deadline: deadline))
        }
    }

    func standaloneRead(_ preview: NativePreview, fetch: @escaping () throws -> CapturedObservation,
                        sendNext: () throws -> Void) throws -> CapturedObservation {
        let box = InputRead()
        DispatchQueue.global().async {
            box.result = Result { try fetch() }
            box.done.signal()
        }
        let limit = ProcessInfo.processInfo.systemUptime + 0.4
        while !preview.queue.sync(execute: { preview.selectionPending }), ProcessInfo.processInfo.systemUptime < limit {
            Thread.sleep(forTimeInterval: 0.002)
        }
        XCTAssertTrue(preview.queue.sync { preview.selectionPending })
        try sendNext()
        XCTAssertEqual(box.done.wait(timeout: .now() + 2), .success)
        return try XCTUnwrap(box.result).get()
    }

    func withStandalonePreview(warmup: TapPreviewWarmup? = nil,
                               _ body: (NativePreview, PreparedPreviewFrame, NativeRTPReceiver,
                                        (UInt8) -> Void, () throws -> Void) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = try PreviewService(directory: directory, port: 0)
        try service.start()
        defer { service.stop(); try? FileManager.default.removeItem(at: directory) }
        let preview = try NativePreview(port: 0); defer { preview.close() }
        let owner = UUID().uuidString, device = "fixture"
        func attach() throws -> IPhoneUseCore.PreviewRegistry.Entry {
            try service.registry.attach(device: device, owner: owner, url: preview.url,
                                        now: ProcessInfo.processInfo.systemUptime)
        }
        let entry = try service.queue.sync { try attach() }
        let url = "http://127.0.0.1:\(service.port)/v/\(entry.token)/"
        let full = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 32))
        let low = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 16))
        let decode: (NativeVideoAccessUnit) -> NativeDecodedVideoFrame = { $0.timestamp == 4 ? low : full }
        try withPreviewReceiver(decode: decode) { receiver, send in
            preview.attach(receiver, display: try previewDisplay(backlight: "activeOn"))
            _ = try guardTestFrame(receiver, send: send, sequence: 1)
            preview.queue.sync { preview.jpeg = Data([1]); preview.jpegRotation = "rot0" }
            let status: [String: Any] = ["state": "streaming", "mediaHealthy": true,
                                         "generation": preview.generation, "url": url]
            let prepared = try PreparedPreviewFrame(status: status)
            if let warmup {
                warmup.useExisting(status)
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    warmup.frameForTap() != nil
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 2), .completed)
            }
            try withoutActuallyEscaping(send) { sendNext in
                try body(preview, prepared, receiver, sendNext) {
                    try service.queue.sync { service.registry.detach(device: device, owner: owner); _ = try attach() }
                }
            }
        }
    }
}
