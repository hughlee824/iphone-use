import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testInputReadFailurePreservesReasonThroughPreviewService() throws {
        try withStandalonePreview { preview, prepared, receiver, send, _ in
            let identity = ("fixture", "session"), deadline = ProcessInfo.processInfo.systemUptime + 5
            let binding = try prepared.observationBinding(identity: identity, deadline: deadline)
            let first = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            let context = try previewDisplay(backlight: "activeOn").context
            func check(_ expected: PreviewInputFailure, idle: Bool, geometry: String? = nil) {
                var metadata = first.metadata
                if let geometry { metadata["previewObservationGeometry"] = geometry }
                XCTAssertThrowsError(try prepared.guardFrame(context: context, source: metadata,
                                                             identity: identity, deadline: deadline,
                                                             allowIdle: idle)) { error in
                    XCTAssertEqual((error as? IPhoneUseError)?.code, "preview_unavailable")
                    XCTAssertEqual(PreviewInputFailure.reason(for: error), expected.rawValue)
                }
            }
            check(.geometry, idle: false, geometry: "other")
            Thread.sleep(forTimeInterval: 0.55)
            check(.geometry, idle: true, geometry: "other")
            check(.noFreshFrame, idle: false)
            // No sender report has confirmed the last video packet.
            check(.idleUnverified, idle: true)
            XCTAssertThrowsError(try prepared.verifyGuardFrame(first, deadline: deadline)) { error in
                XCTAssertEqual(PreviewInputFailure.reason(for: error), "export_invalidated")
            }
        }
    }

    func testGuardRecheckReportsProxyAndSourceBindingChangesOnlyForInput() throws {
        try withStandalonePreview { preview, prepared, receiver, send, _ in
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            let binding = try prepared.observationBinding(identity: ("fixture", "session"), deadline: deadline)
            let frame = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            try prepared.verifyGuardFrame(frame, deadline: deadline)

            var metadata = frame.metadata
            metadata["deviceID"] = "different-device"
            let wrongDevice = CapturedObservation(nodes: [], metadata: metadata, screenshot: frame.screenshot)
            assertBindingChanged(prepared, frame: wrongDevice, deadline: deadline)
            preview.suspend("source replaced")
            assertBindingChanged(prepared, frame: frame, deadline: deadline)
            XCTAssertThrowsError(try prepared.observationBinding(identity: ("fixture", "session"),
                                                                 deadline: deadline)) { error in
                XCTAssertNil(PreviewInputFailure.reason(for: error))
            }
        }
    }

    func assertBindingChanged(_ prepared: PreparedPreviewFrame, frame: CapturedObservation, deadline: Double,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try prepared.verifyGuardFrame(frame, deadline: deadline), file: file, line: line) {
            XCTAssertEqual(PreviewInputFailure.reason(for: $0), "binding_changed", file: file, line: line)
        }
    }

    func testPreviewFailureIgnoresUnknownAndLegacyReasons() throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1/"))
        func reason(_ headers: [String: String], status: Int = 409) throws -> PreviewInputFailure? {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                         headerFields: headers))
            return PreviewInputFailure.rejection(response, generation: "current")
        }
        XCTAssertNil(try reason([:]))
        XCTAssertNil(try reason([PreviewInputFailure.header: "unrecognized"]))
        XCTAssertNil(try reason([PreviewInputFailure.header: "capture_busy"], status: 200))
        XCTAssertEqual(try reason(["X-Preview-Generation": "previous"]), .binding)
        XCTAssertEqual(try reason([:], status: 503), .unavailable)
        XCTAssertEqual(try reason([PreviewInputFailure.header: "request_timeout"]), .timeout)
        XCTAssertNil(PreviewInputFailure.reason(for: PreviewSampleClient.unavailable))
    }
}
