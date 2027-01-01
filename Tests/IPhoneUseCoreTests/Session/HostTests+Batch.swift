import Foundation
import XCTest
@testable import IPhoneUseCore

extension HostTests {
    private func field(_ value: String = "Placeholder", state: String = "empty", index: Int = 0) -> AXNode {
        AXNode(index: index, parent: nil, role: "text_field", attributes: [
            "attributeSource": "axp-native-snapshot", "keyboardFocus": true, "visible": true,
            "identifier": "name", "enabled": true, "nativeElement": ["pid": 4, "objectID": "17"] as [String: Any],
            "label": "Name", "value": value, "textState": state,
            "frame": ["x": 20, "y": 100, "width": 350, "height": 44]
        ])
    }

    private func snapshot(_ nodes: [AXNode], status: String = "available") throws -> CapturedObservation {
        CapturedObservation(nodes: nodes, metadata: [
            "backend": "apple-native", "axStatus": status, "sourceTruncated": false,
            "axCleanup": ["connectionLease": ["generation": UUID().uuidString]],
            "axApplicationBundleId": "test.app", "displayID": UInt64(1), "displayRotation": "rot0",
            "screenContext": try jsonObject(JSONEncoder().encode(screenTestContext()))
        ], screenshot: try screenPNG())
    }

    func testHostAttachesOnlyTheRequestedCurrentBatchFrame() throws {
        let backend = ControlledBackend()
        backend.captureOverride = try snapshot([field()])
        let running = try host(timeout: 5, backend: backend, native: true)
        defer {
            _ = try? call(running.paths, session: running.session, op: "disconnect")
            wait(for: [running.finished], timeout: 3)
        }
        let plain = try call(running.paths, session: running.session, op: "observe")
        XCTAssertNil(plain["batchFrame"])
        let request = ["includeBatchFrame": true]
        let reply = try call(running.paths, session: running.session, op: "observe", fields: request)
        let raw = try XCTUnwrap(reply["batchFrame"] as? [String: Any])
        let frame = try JSONDecoder().decode(BatchFrame.self, from: jsonData(raw))
        XCTAssertEqual(frame.observation, "o2")
        XCTAssertEqual(frame.elements.first?.value, "")
        XCTAssertEqual(backend.observeCount, 2)
        backend.captureOverride = try snapshot([field()], status: "partial")
        let partial = try call(running.paths, session: running.session, op: "observe", fields: request)
        XCTAssertEqual(partial["ok"] as? Bool, true)
        XCTAssertNotNil(partial["batchFrame"])
        XCTAssertEqual(backend.observeCount, 3)
        XCTAssertEqual(backend.inputCount, 0)
    }

    func testBatchProjectionBindsCurrentCacheWithoutObservationOrInput() throws {
        let backend = ControlledBackend()
        backend.captureOverride = try snapshot([field()])
        let running = try host(timeout: 5, backend: backend, native: true)
        _ = try call(running.paths, session: running.session, op: "observe")
        let request = BatchExecution(session: running.session) { opName, fields in
            try self.call(running.paths, session: running.session, op: opName, fields: fields)
        }
        let result = request.run(try BatchPlan(Data(#"[{"op":"wait","label":"Name"}]"#.utf8)), reference: "o1")
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(request.initial?.elements.first?.value, "")
        XCTAssertNotNil(request.initial?.elements.first?.identity)
        XCTAssertNotNil(result["observation"])
        XCTAssertNil(result["frame"])
        XCTAssertEqual(backend.observeCount, 1)
        _ = try call(running.paths, session: running.session, op: "observe")
        let stale = try call(running.paths, session: running.session, op: "batch-inspect", fields: ["reference": "o1"])
        XCTAssertNil(stale["frame"])
        XCTAssertEqual(stale["ok"] as? Bool, false)
        XCTAssertEqual(backend.inputCount, 0)
        _ = try call(running.paths, session: running.session, op: "disconnect")
        wait(for: [running.finished], timeout: 3)
    }

    func testBatchKeepsPartialFieldsAndIdentifiesAliasesOfOneObject() throws {
        let repeated = try snapshot([field(), field(index: 1)])
        let projected = try BatchFrame.project(repeated, observation: "o1")
        let identity = try XCTUnwrap(projected.elements.first?.identity)
        XCTAssertTrue(projected.elements.allSatisfy { $0.identity == identity && $0.focused })
        let partial = try BatchFrame.project(snapshot([field()], status: "partial"), observation: "o1")
        XCTAssertEqual(partial.elements.first?.value, "")
        let unknown = try BatchFrame.project(snapshot([field(state: "unknown")]), observation: "o2")
        XCTAssertNil(unknown.elements.first?.value)
    }

    func testLiveConfirmationChecksUniqueFocusedValueAndDistinguishesPlaceholder() {
        XCTAssertTrue(BatchFrame.matchesExpectedText(nil, in: []))
        XCTAssertTrue(BatchFrame.matchesExpectedText("", in: [field()]))
        XCTAssertFalse(BatchFrame.matchesExpectedText("Placeholder", in: [field()]))
        XCTAssertFalse(BatchFrame.matchesExpectedText("", in: [field("", state: "unknown")]))
        XCTAssertFalse(BatchFrame.matchesExpectedText("", in: [field(), field(index: 1)]))
        XCTAssertFalse(BatchFrame.matchesExpectedText("", in: [field("Ada", state: "nonempty")]))
        XCTAssertTrue(BatchFrame.matchesExpectedText("Ada", in: [field("Ada", state: "nonempty")]))
        XCTAssertFalse(BatchFrame.matchesExpectedText("Ada", in: [field("ada", state: "nonempty")]))
    }
}
