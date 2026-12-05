import Foundation
import XCTest
@testable import IPhoneUseCore

final class PendingUpgradeDisconnectTests: XCTestCase {
    private let session = "s" + String(repeating: "a", count: 32)

    private func fixture() throws -> (UpgradeCoordinator, SessionPaths) {
        let root = URL(fileURLWithPath: "/private/tmp/ud-" + UUID().uuidString.prefix(12))
        try SessionPaths.secureDirectory(root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let coordinator = UpgradeCoordinator(version: "0.12.0", root: root, selected: root,
                                             viewers: root.appendingPathComponent("viewers"), notice: { _ in })
        let paths = SessionPaths(directory: root.appendingPathComponent(session))
        try SessionPaths.secureDirectory(paths.directory)
        let config = HostConfiguration(session: session, device: "test", xctestrun: "",
                                       idleTimeoutSeconds: 60, backend: "apple-native")
        try JSONEncoder().encode(config).write(to: paths.config)
        return (coordinator, paths)
    }

    private func serve(_ coordinator: UpgradeCoordinator, paths: SessionPaths, reject: Bool) throws {
        let server = try JSONServer(path: paths.socket)
        addTeardownBlock { server.stopAccepting() }
        let generation = UUID().uuidString
        let session = self.session
        server.onRequest = { request, reply in
            var result: [String: Any] = ["hostPid": ProcessInfo.processInfo.processIdentifier,
                                         "device": "test", "hostGeneration": generation,
                                         "hostVersion": "0.11.0", "hostRuntime": "0.11.0"]
            var response: [String: Any] = ["id": request["id"]!, "session": session, "ok": true]
            if request["op"] as? String == "upgrade-disconnect" {
                let data = try? Data(contentsOf: coordinator.pendingDisconnectURL)
                let pending = data.flatMap { try? JSONDecoder().decode(PendingUpgradeDisconnect.self, from: $0) }
                XCTAssertEqual(pending?.requestID, request["id"] as? String)
                response["ok"] = false
                if reject {
                    response["outcome"] = "not_dispatched"
                    response["error"] = ["code": "upgrade_busy"]
                } else {
                    result["session"] = session
                    result["reason"] = "disconnect"
                    result["requestID"] = request["id"]
                    result["cleanup"] = ["keyboardRemoveAcknowledged": false, "shutdownAcknowledged": false]
                    do {
                        try saveJSON(result, to: paths.exit)
                        try FileManager.default.removeItem(atPath: paths.socket)
                    } catch { XCTFail(String(describing: error)) }
                }
            }
            response["result"] = result
            reply(response, {})
        }
        let ready = DispatchSemaphore(value: 0)
        server.start { ready.signal() }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
    }

    func testFailedCleanupStillBlocksRetryAfterSocketIsGoneEvenWithExistingMarker() throws {
        let (coordinator, paths) = try fixture()
        try coordinator.run(beforeInstall: false)
        try serve(coordinator, paths: paths, reject: false)
        for installing in [true, true, false] {
            XCTAssertThrowsError(try coordinator.run(beforeInstall: installing)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_cleanup_unconfirmed")
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: coordinator.pendingDisconnectURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.socket))
        }
        XCTAssertThrowsError(try coordinator.admit()) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_cleanup_unconfirmed")
        }
    }

    func testRejectedDisconnectDoesNotLeaveAnUnresolvableIntent() throws {
        let (coordinator, paths) = try fixture()
        try serve(coordinator, paths: paths, reject: true)
        XCTAssertThrowsError(try coordinator.run(beforeInstall: true)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_busy")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: coordinator.pendingDisconnectURL.path))
    }

    func testInterruptedUpgradeRequiresExactReceiptAndProcessExit() throws {
        let (coordinator, paths) = try fixture()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["20"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let pending = PendingUpgradeDisconnect(directory: paths.directory.path, pid: child.processIdentifier,
                                               requestID: UUID().uuidString)
        try JSONEncoder().encode(pending).write(to: coordinator.pendingDisconnectURL)
        XCTAssertThrowsError(try coordinator.reconcilePendingDisconnect())
        let cleanup: [String: Any] = ["backendStopped": true, "shutdownAcknowledged": true,
                                      "observationCacheRemoved": true,
                                      "touchPaste": ["pasteboardRestoreAcknowledged": true, "connectionsClosed": true]]
        let receipt: [String: Any] = ["hostPid": pending.pid, "session": session, "reason": "disconnect",
                                      "requestID": pending.requestID, "cleanup": cleanup]
        try saveJSON(receipt, to: paths.exit)
        XCTAssertThrowsError(try coordinator.reconcilePendingDisconnect())
        child.terminate()
        child.waitUntilExit()
        for key in ["hostPid", "session", "reason", "requestID", "cleanup"] {
            var invalid = receipt
            invalid[key] = "other"
            try saveJSON(invalid, to: paths.exit)
            XCTAssertThrowsError(try coordinator.reconcilePendingDisconnect())
        }
        try saveJSON(receipt, to: paths.exit)
        try coordinator.reconcilePendingDisconnect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: coordinator.pendingDisconnectURL.path))
    }
}
