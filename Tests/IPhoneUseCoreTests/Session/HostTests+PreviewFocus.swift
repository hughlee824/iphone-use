import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension HostTests {
    func testBackendCancellationOnTargetedTypingInvalidatesThePreviewWithoutReplaying() throws {
        let backend = ControlledBackend()
        let editor = AXNode(index: 0, parent: nil, role: "text_field", attributes: [
            "attributeSource": "axp-native-snapshot", "visible": true, "keyboardFocus": false,
            "nativeElement": ["pid": 4, "objectID": "17"],
            "frame": ["x": 20, "y": 100, "width": 350, "height": 44]
        ])
        backend.captureOverride = CapturedObservation(nodes: [editor], metadata: [
            "backend": "apple-native", "captureSource": "preview_decoded_frame",
            "axStatus": "available", "axApplicationBundleId": "test.app",
            "screenContext": try jsonObject(JSONEncoder().encode(screenTestContext())),
            "axCleanup": ["connectionLease": ["generation": UUID().uuidString]]
        ], screenshot: try screenPNG())
        let failure = ActionFailure(code: "native_cancelled", description: "Session closed",
                                    possiblyExecuted: false, requiresObservation: true)
        backend.actionFailure = failure
        let running = try host(timeout: 5, backend: backend, native: true)
        defer {
            _ = try? call(running.paths, session: running.session, op: "disconnect")
            wait(for: [running.finished], timeout: 3)
        }
        _ = try call(running.paths, session: running.session, op: "observe")
        let fields = ["reference": "o1:e1", "mode": "insert", "text": "7"]
        let rejected = try call(running.paths, session: running.session, op: "type", fields: fields)
        XCTAssertEqual((rejected["error"] as? [String: Any])?["code"] as? String, failure.code)
        XCTAssertEqual(rejected["outcome"] as? String, "not_dispatched")
        XCTAssertEqual(rejected["requiresObservation"] as? Bool, true)
        let stale = try call(running.paths, session: running.session, op: "type", fields: fields)
        XCTAssertEqual((stale["error"] as? [String: Any])?["code"] as? String, "stale_reference")
        XCTAssertEqual(backend.actionCount, 1)
        XCTAssertEqual(backend.inputCount, 0)
    }
}
