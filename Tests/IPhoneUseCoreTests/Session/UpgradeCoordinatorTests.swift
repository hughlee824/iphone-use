import Foundation
import XCTest
@testable import IPhoneUseCore

final class UpgradeCoordinatorTests: XCTestCase {
    private func fixture() throws -> UpgradeCoordinator {
        let root = URL(fileURLWithPath: "/private/tmp/u-" + UUID().uuidString.prefix(10))
        try SessionPaths.secureDirectory(root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return UpgradeCoordinator(version: "0.11.0", root: root, selected: root,
                                  viewers: root.appendingPathComponent("viewers"), notice: { _ in })
    }

    private func listen(_ directory: URL,
                        handler: @escaping ([String: Any], @escaping JSONServer.Reply) -> Void) throws {
        let server = try JSONServer(path: directory.appendingPathComponent("ipc.sock").path)
        addTeardownBlock { server.stopAccepting() }
        server.onRequest = handler
        let ready = DispatchSemaphore(value: 0)
        server.start { ready.signal() }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
    }

    private func sleeper() throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        addTeardownBlock { if child.isRunning { child.terminate() }; child.waitUntilExit() }
        return child
    }

    private func session(_ coordinator: UpgradeCoordinator, version: String, blocker: String? = nil) throws -> Process {
        let name = "s" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let directory = coordinator.root.appendingPathComponent(name)
        try SessionPaths.secureDirectory(directory)
        let config = HostConfiguration(session: name, device: "test", xctestrun: "", idleTimeoutSeconds: 60)
        try JSONEncoder().encode(config).write(to: SessionPaths(directory: directory).config)
        let child = try sleeper()
        let generation = UUID().uuidString
        try listen(directory) { request, reply in
            var result: [String: Any] = ["hostPid": child.processIdentifier, "hostGeneration": generation,
                                         "hostVersion": version, "hostRuntime": version, "device": "test"]
            var response: [String: Any] = ["id": request["id"]!, "session": name, "ok": blocker == nil]
            if let blocker { response["error"] = ["code": blocker] }
            if request["op"] as? String == "upgrade-disconnect" {
                XCTAssertEqual(request["hostGeneration"] as? String, generation)
                XCTAssertEqual(request["hostRuntime"] as? String, version)
                result["session"] = name
                result["reason"] = "disconnect"
                result["requestID"] = request["id"]
                result["cleanup"] = ["runnerProcessExited": true, "shutdownAcknowledged": true,
                                     "observationCacheRemoved": true,
                                     "touchPaste": ["pasteboardRestoreAcknowledged": true, "connectionsClosed": true]]
                try? FileManager.default.removeItem(atPath: SessionPaths(directory: directory).socket)
                child.terminate()
            }
            response["result"] = result
            reply(response, {})
        }
        return child
    }

    func testStopsOnlyOlderHostAndDoesNotMarkInstallationBeforeLinkSwitch() throws {
        var coordinator = try fixture()
        var notices = [String]()
        coordinator.notice = { notices.append($0) }
        let older = try session(coordinator, version: "0.9.0")
        let current = try session(coordinator, version: "0.11.0", blocker: "upgrade_recording")
        try coordinator.run(beforeInstall: true)
        older.waitUntilExit()
        XCTAssertTrue(current.isRunning)
        XCTAssertEqual(notices.count, 1)
        let marker = coordinator.root.appendingPathComponent("upgrade-runtime.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try coordinator.run(beforeInstall: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(current.isRunning)
    }

    func testPreflightRejectsRecordingWithoutDisconnectingAnyHost() throws {
        let coordinator = try fixture()
        let other = try session(coordinator, version: "0.10.1")
        let recording = try session(coordinator, version: "0.10.1", blocker: "upgrade_recording")
        XCTAssertThrowsError(try coordinator.run(beforeInstall: false)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_recording")
        }
        XCTAssertTrue(recording.isRunning && other.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: coordinator.root.appendingPathComponent(
            "upgrade-runtime.json").path))
    }

    func testLegacyCaptureDoesNotRenewItsIdleTimerOnRetry() throws {
        let coordinator = try fixture()
        let directory = coordinator.root.appendingPathComponent("preview-test")
        try SessionPaths.secureDirectory(directory)
        let lock = try DeviceLock(root: directory, device: "capture")
        defer { withExtendedLifetime(lock) {} }
        let ping = expectation(description: "only one legacy ping")
        ping.assertForOverFulfill = true
        try listen(directory) { request, reply in
            XCTAssertEqual(request["op"] as? String, "ping")
            ping.fulfill()
            reply(["id": request["id"]!, "ok": true, "result": ["independentPreview": true]], {})
        }
        for _ in 0..<2 {
            XCTAssertThrowsError(try coordinator.run(beforeInstall: true)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_legacy_capture")
            }
        }
        wait(for: [ping], timeout: 1)
    }

    func testCaptureIsCheckedBeforeDisconnectAndReleasedBeforeViewerStop() throws {
        let coordinator = try fixture()
        let host = try session(coordinator, version: "0.10.1")
        let capture = try sleeper(), viewer = try sleeper()
        let directory = coordinator.root.appendingPathComponent("preview-test")
        let port = coordinator.viewers.appendingPathComponent("8765")
        try SessionPaths.secureDirectory(directory)
        try SessionPaths.secureDirectory(port)
        var captureLock: DeviceLock? = try DeviceLock(root: directory, device: "capture")
        var viewerLock: DeviceLock? = try DeviceLock(root: port, device: "service")
        let generation = UUID().uuidString, viewerID = UUID().uuidString, lease = UUID().uuidString
        try listen(directory) { request, reply in
            let operation = request["op"] as? String
            let stop = operation == "upgrade-stop"
            if operation != "ping" {
                XCTAssertEqual(request["captureGeneration"] as? String, generation)
                XCTAssertEqual(request["version"] as? Int, 2)
                if stop { host.waitUntilExit() } else { XCTAssertTrue(host.isRunning) }
            }
            let result: [String: Any] = ["captureGeneration": generation, "pid": capture.processIdentifier,
                                         "runtimeID": "0.10.1", "previewLease": lease,
                                         "previewActive": true, "stopped": stop]
            if stop {
                XCTAssertEqual(request["previewLease"] as? String, lease)
                XCTAssertNotNil(captureLock)
                captureLock = nil
                capture.terminate()
            }
            reply(["id": request["id"]!, "captureGeneration": generation, "result": result, "ok": true], {})
        }
        try listen(port) { request, reply in
            var result: [String: Any] = ["id": request["id"]!, "ok": true, "runtimeID": "0.10.1",
                                         "pid": viewer.processIdentifier, "serviceGeneration": viewerID]
            if request["op"] as? String == "upgrade-stop" {
                XCTAssertEqual(request["serviceGeneration"] as? String, viewerID)
                XCTAssertEqual(try? coordinator.owned(directory, by: "capture"), false)
                XCTAssertNotNil(viewerLock)
                viewerLock = nil
                result["state"] = "stop_requested"
                viewer.terminate()
            }
            reply(result, {})
        }
        try coordinator.run(beforeInstall: true)
        XCTAssertFalse(try coordinator.owned(port, by: "service"))
    }

    func testUnknownOwnerBlocksMigrationUntilRelease() throws {
        let coordinator = try fixture()
        do {
            let lock = try DeviceLock(root: coordinator.root, device: "another-root")
            defer { withExtendedLifetime(lock) {} }
            XCTAssertThrowsError(try coordinator.run(beforeInstall: false)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_unknown_owner")
            }
        }
        try coordinator.run(beforeInstall: false)
    }

    func testMigrationCannotOvertakeAnAdmittedButUnpublishedConnection() throws {
        let old = try fixture()
        let next = UpgradeCoordinator(version: "0.12.0", root: old.root, selected: old.selected,
                                      viewers: old.viewers, notice: { _ in })
        do {
            let first = try old.admit()
            let second = try old.admit()
            defer { withExtendedLifetime((first, second)) {} }
            XCTAssertThrowsError(try next.run(beforeInstall: true)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_busy")
            }
            XCTAssertThrowsError(try next.admit())
        }
        let late = try session(next, version: old.version)
        _ = try next.admit()
        late.waitUntilExit()
        let lock = try DeviceLock(root: next.root, device: "upgrade")
        defer { withExtendedLifetime(lock) {} }
        XCTAssertThrowsError(try next.admit()) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_busy")
        }
    }

    func testCachedAdmissionDoesNotSkipAnUnresolvedDisconnect() throws {
        let coordinator = try fixture()
        _ = try coordinator.admit()
        try Data("invalid".utf8).write(to: coordinator.pendingDisconnectURL)
        XCTAssertThrowsError(try coordinator.admit()) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_cleanup_unconfirmed")
        }
    }

    func testRejectsUnknownAndNewerVersions() throws {
        let coordinator = try fixture()
        for value in ["development", "", "0.12.0", "1.0.0"] {
            XCTAssertThrowsError(try coordinator.outdated(value))
        }
        XCTAssertThrowsError(try coordinator.outdated(nil))
        XCTAssertTrue(try coordinator.outdated("0.9.1"))
        XCTAssertFalse(try coordinator.outdated("0.11.0"))
    }
}
