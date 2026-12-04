import CoreImage
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testSelectedPixelsRequireExactLivePinAndPublication() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pin-" + UUID().uuidString.prefix(8))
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
            send(1)
            let healthy = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                receiver.health()["healthy"] as? Bool == true
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [healthy], timeout: 3), .completed)
            let bounds = CGRect(x: 0, y: 0, width: 12, height: 18)
            let image = CIImage(color: .green).cropped(to: bounds)
            let frame = preview.queue.sync {
                let pinned = PreviewPinnedFrame(binding: preview.bindingGeneration, image: image,
                                                completed: ProcessInfo.processInfo.systemUptime)
                preview.receiver = receiver
                preview.pinnedFrame = pinned
                return pinned
            }
            let status: [String: Any] = ["state": "streaming", "mediaHealthy": true, "generation": preview.generation,
                                         "url": "http://127.0.0.1:\(service.port)/v/\(entry.token)/"]
            let client = try PreviewSampleClient(status: status, resource: "selected", mime: "image/png")
            XCTAssertThrowsError(try client.fetch(budget: 1, pin: UUID()))
            let (data, _) = try client.fetch(budget: 1, pin: frame.id)
            let expected = try XCTUnwrap(frame.png())
            XCTAssertEqual(try FrameFingerprint(png: data).hash, try FrameFingerprint(png: expected).hash)
            XCTAssertThrowsError(try client.fetch(budget: 1, pin: frame.id))
            XCTAssertFalse(frame.available(id: frame.id, binding: frame.binding + 1, now: frame.completed))
            XCTAssertFalse(frame.available(id: frame.id, binding: frame.binding, now: frame.completed + 3))
            preview.queue.sync { preview.pinnedFrame = frame }
            try service.queue.sync { try service.registry.revoke(device: "fixture") }
            XCTAssertThrowsError(try client.fetch(budget: 1, pin: frame.id))
        }
    }

    func testDecodedOrientedPixelsMatchSelectedPNG() throws {
        let bounds = CGRect(x: 0, y: 0, width: 17, height: 29)
        let background = CIImage(color: .red).cropped(to: bounds)
        let mark = CIImage(color: .blue).cropped(to: CGRect(x: 2, y: 3, width: 7, height: 5))
        let image = mark.composited(over: background).oriented(.right)
        let selected = PreviewPinnedFrame(binding: 1, image: image, completed: 0)
        let pixels = try XCTUnwrap(CIContext().createCGImage(image, from: image.extent, format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
        let raw = try FrameFingerprint(orientedImage: pixels)
        let exported = try FrameFingerprint(png: XCTUnwrap(selected.png()))
        XCTAssertEqual(raw.width, 29)
        XCTAssertEqual(raw.height, 17)
        XCTAssertEqual(raw.hash, exported.hash)
    }
}
