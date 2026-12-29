import Foundation
import XCTest
@testable import IPhoneUseCore

extension HostTests {
    func testPreviewStartRequiresMatchingHostRuntimeBeforeDispatch() throws {
        let backend = ControlledBackend()
        let running = try host(timeout: 5, backend: backend)
        defer {
            _ = try? call(running.paths, session: running.session, op: "disconnect")
            wait(for: [running.finished], timeout: 3)
        }
        let mismatch = try call(running.paths, session: running.session, op: "preview-start-current",
                                fields: ["hostRuntime": "another-version"])
        XCTAssertEqual((mismatch["error"] as? [String: Any])?["code"] as? String, "upgrade_runtime_conflict")
        XCTAssertTrue(backend.previewStarts.isEmpty)
        _ = try call(running.paths, session: running.session, op: "preview-start-current",
                     fields: ["hostRuntime": UpgradeRuntime.identity])
        XCTAssertEqual(backend.previewStarts.count, 1)
    }

    private func checkUpgrade(_ running: RunningHost) throws -> [String: Any] {
        let response = try call(running.paths, session: running.session, op: "upgrade-check")
        XCTAssertEqual(response["ok"] as? Bool, true)
        let identity = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(Set(identity.keys), ["hostPid", "device", "hostGeneration", "hostRuntime", "hostVersion"])
        XCTAssertEqual(identity["hostPid"] as? Int32, ProcessInfo.processInfo.processIdentifier)
        XCTAssertEqual(identity["device"] as? String, "test")
        XCTAssertEqual(identity["hostRuntime"] as? String, UpgradeRuntime.identity)
        XCTAssertEqual(identity["hostVersion"] as? String, RunnerSetup.releaseVersion)
        XCTAssertNotNil(UUID(uuidString: identity["hostGeneration"] as? String ?? ""))
        return identity
    }

    private func assertBlocked(
        _ running: RunningHost, operation: String, identity: [String: Any], by blocker: HostUpgrade.Blocker
    ) throws {
        let response = try call(running.paths, session: running.session, op: operation, fields: identity)
        XCTAssertEqual(response["ok"] as? Bool, false)
        XCTAssertEqual(response["outcome"] as? String, "not_dispatched")
        XCTAssertEqual((response["error"] as? [String: String])?["code"], blocker.rawValue)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["hostRuntime"] as? String, UpgradeRuntime.identity)
    }

    func testUpgradeBindsDisconnectToTheCheckedHostAndPreservesObservation() throws {
        let backend = ControlledBackend()
        let running = try host(timeout: 5, backend: backend)
        _ = try call(running.paths, session: running.session, op: "observe")
        let identity = try checkUpgrade(running)
        for key in ["hostGeneration", "hostVersion", "hostRuntime"] {
            var stale = identity
            stale[key] = "other"
            try assertBlocked(running, operation: "upgrade-disconnect", identity: stale, by: .changed)
            stale[key] = nil
            try assertBlocked(running, operation: "upgrade-disconnect", identity: stale, by: .changed)
        }
        let inspection = try call(running.paths, session: running.session, op: "inspect",
                                  fields: ["reference": "o1", "offset": 0])
        XCTAssertEqual(inspection["ok"] as? Bool, true)
        XCTAssertEqual(backend.observeCount, 1)
        let closed = try call(running.paths, session: running.session, op: "upgrade-disconnect", fields: identity)
        XCTAssertEqual(closed["ok"] as? Bool, true)
        let result = try XCTUnwrap(closed["result"] as? [String: Any])
        XCTAssertEqual(result["reason"] as? String, "disconnect")
        XCTAssertEqual(result["requestID"] as? String, closed["id"] as? String)
        wait(for: [running.finished], timeout: 2)
        XCTAssertEqual(backend.stopCount, 1)
    }

    func testUpgradeRechecksOwnershipAndNeverRestoresPendingPasteDuringProbe() throws {
        let backend = ControlledBackend(), clipboard = TouchPasteTestIO()
        let paste = TouchPasteSession(policy: .preserve) { .init(pasteboardIO: clipboard, close: { true }) }
        let running = try host(timeout: 5, backend: backend, touchPaste: paste)
        let identity = try checkUpgrade(running)
        backend.upgradeBlocker = .recording
        for operation in ["upgrade-check", "upgrade-disconnect"] {
            try assertBlocked(running, operation: operation, identity: identity, by: .recording)
        }
        backend.upgradeBlocker = nil
        let original = clipboard.items
        _ = try paste.stage("fixture", observation: "o1")
        for operation in ["upgrade-check", "upgrade-disconnect"] {
            try assertBlocked(running, operation: operation, identity: identity, by: .clipboard)
        }
        XCTAssertEqual(backend.stopCount, 0)
        XCTAssertEqual(clipboard.writes, 1)
        XCTAssertTrue(paste.pending)
        _ = try call(running.paths, session: running.session, op: "disconnect")
        wait(for: [running.finished], timeout: 2)
        XCTAssertEqual(clipboard.items, original)
    }

    func testUpgradeNeverQueuesDisconnectBehindAnInFlightCommand() throws {
        let backend = ControlledBackend()
        backend.blockOpen = true
        let running = try host(timeout: 5, backend: backend)
        let identity = try checkUpgrade(running)
        let finished = expectation(description: "open returned")
        DispatchQueue.global().async {
            let response = try? self.call(running.paths, session: running.session, op: "open",
                                          fields: ["bundleId": "fixture"])
            XCTAssertEqual(response?["outcome"] as? String, "completed")
            finished.fulfill()
        }
        XCTAssertEqual(backend.opened.wait(timeout: .now() + 2), .success)
        for operation in ["upgrade-check", "upgrade-disconnect"] {
            try assertBlocked(running, operation: operation, identity: identity, by: .busy)
        }
        XCTAssertEqual(backend.stopCount, 0)
        backend.releaseOpen.signal()
        wait(for: [finished], timeout: 2)
        _ = try call(running.paths, session: running.session, op: "disconnect")
        wait(for: [running.finished], timeout: 2)
        XCTAssertEqual(backend.openCount, 1)
    }

    func testUpgradeCannotInterruptStartup() throws {
        let backend = ControlledBackend()
        backend.blockStart = true
        let running = try host(timeout: 5, backend: backend)
        let check = try call(running.paths, session: running.session, op: "upgrade-check")
        XCTAssertEqual((check["error"] as? [String: String])?["code"], HostUpgrade.Blocker.busy.rawValue)
        let identity = try XCTUnwrap(check["result"] as? [String: Any])
        try assertBlocked(running, operation: "upgrade-disconnect", identity: identity, by: .busy)
        XCTAssertEqual(backend.stopCount, 0)
        _ = try call(running.paths, session: running.session, op: "disconnect")
        wait(for: [running.finished], timeout: 2)
    }

    func testUpgradeNativePasteRequiresAcknowledgedRestoreEvenAfterLostWriteReply() throws {
        let config = HostConfiguration(session: "test", device: "fixture", xctestrun: "/unused",
                                       idleTimeoutSeconds: 10, backend: "apple-native")
        let paths = SessionPaths(directory: FileManager.default.temporaryDirectory)
        let backend = AppleDeviceBackend(config: config, paths: paths, axpReader: nil)
        for uncertain in [false, true] {
            let clipboard = TouchPasteTestIO()
            let board = NativeTextPasteboard(pasteboardIO: clipboard, policy: .preserve)
            backend.pasteboard = board
            XCTAssertNil(backend.upgradeBlocker)
            clipboard.failWrite = uncertain
            if uncertain {
                XCTAssertThrowsError(try board.stage("fixture"))
            } else {
                try board.stage("fixture")
            }
            XCTAssertEqual(backend.upgradeBlocker, .clipboard)
            _ = board.close()
            XCTAssertEqual(backend.upgradeBlocker, uncertain ? .clipboard : nil)
            XCTAssertEqual(clipboard.writes, uncertain ? 1 : 2)
        }
    }

    func testUpgradeCheckDoesNotRenewIdleLease() throws {
        let running = try host(timeout: 0.8, backend: ControlledBackend())
        Thread.sleep(forTimeInterval: 0.35)
        _ = try checkUpgrade(running)
        let status = try call(running.paths, session: running.session, op: "status")
        XCTAssertLessThan(try XCTUnwrap(status["idleRemainingSeconds"] as? Double), 0.6)
        wait(for: [running.finished], timeout: 2)
    }
}
