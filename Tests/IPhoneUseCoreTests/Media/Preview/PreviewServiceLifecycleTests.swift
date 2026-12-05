import XCTest
@testable import IPhoneUseCore

final class PreviewServiceLifecycleTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pv-" + UUID().uuidString.prefix(8))
        try SessionPaths.secureDirectory(root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testStartupWaitsForLockRelease() throws {
        let root = try directory()
        var held: DeviceLock? = try DeviceLock(root: root, device: "startup")
        let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        var failure: Error?
        DispatchQueue.global().async {
            started.signal()
            do {
                let lock = try PreviewServiceClient.startupLock(directory: root, timeout: 2)
                withExtendedLifetime(lock) {}
            } catch { failure = error }
            finished.signal()
        }
        XCTAssertEqual(started.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(finished.wait(timeout: .now() + 0.1), .timedOut)
        withExtendedLifetime(held) {}
        held = nil
        XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)
        XCTAssertNil(failure)
    }

    func testStartupLockWaitIsBoundedAndDeviceLockRemainsExclusive() throws {
        let root = try directory(), held = try DeviceLock(root: root, device: "startup")
        defer { withExtendedLifetime(held) {} }
        let started = ProcessInfo.processInfo.systemUptime
        XCTAssertThrowsError(try PreviewServiceClient.startupLock(directory: root, timeout: 0.1)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "preview_service_busy")
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 1)
        XCTAssertThrowsError(try DeviceLock(root: root, device: "startup")) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "device_busy")
        }
    }

    func testConcurrentDirectoryCreationHasPrivatePermissionsFromTheStart() throws {
        let root = try directory(), leaf = root.appendingPathComponent("new/previews/8765")
        let lock = NSLock()
        var failures: [Error] = []
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            do { try SessionPaths.secureDirectory(leaf) } catch {
                lock.lock(); failures.append(error); lock.unlock()
            }
        }
        XCTAssertTrue(failures.isEmpty, "\(failures)")
        for suffix in ["new", "new/previews", "new/previews/8765"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(suffix).path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        }
    }

    func testDirectoryCreationStillRejectsUnsafeModesFilesAndSymlinks() throws {
        let root = try directory(), unsafe = root.appendingPathComponent("unsafe")
        try FileManager.default.createDirectory(at: unsafe, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o755])
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let file = root.appendingPathComponent("file")
        try Data().write(to: file)
        for rejected in [unsafe, link, file] {
            XCTAssertThrowsError(try SessionPaths.secureDirectory(rejected)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "unsafe_state_directory")
            }
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: unsafe.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: dangling,
                                                  withDestinationURL: root.appendingPathComponent("missing"))
        XCTAssertThrowsError(try SessionPaths.secureDirectory(dangling.appendingPathComponent("child")))
    }

    func testIdleShutdownFencesRequestsButActivityBeforeDeadlinePreventsIt() throws {
        let service = try PreviewService(directory: directory(), port: 0)
        let auth: [String: Any] = ["authorization": service.registry.authorization, "version": 1]
        service.queue.sync {
            service.lastActivity = 0
            service.stopIfIdle(now: 600)
            XCTAssertFalse(service.isStopping)
            var ping = auth; ping["op"] = "ping"
            XCTAssertEqual(service.control(ping)["ok"] as? Bool, true)
            service.stopIfIdle(now: service.lastActivity + 1)
            XCTAssertFalse(service.isStopping)
            service.stopIfIdle(now: service.lastActivity + 601)
            XCTAssertTrue(service.isStopping)
            let error = service.control(ping)["error"] as? [String: Any]
            XCTAssertEqual(error?["code"] as? String, "preview_service_stopping")
        }
    }

    func testUpgradeStopOnlyAdmitsTheProbedServiceGeneration() throws {
        let service = try PreviewService(directory: directory(), port: 0)
        let stopped = DispatchSemaphore(value: 0)
        service.onStop = { stopped.signal() }
        try service.start()
        defer { service.stop() }
        let client = try PreviewServiceClient(port: service.port, directory: service.directory)
        let ping = try client.call("ping")
        let generation = try XCTUnwrap(ping["serviceGeneration"] as? String)
        XCTAssertNotNil(UUID(uuidString: generation))
        XCTAssertEqual(ping["runtimeID"] as? String, UpgradeRuntime.identity)
        XCTAssertEqual(ping["pid"] as? Int, Int(getpid()))
        XCTAssertThrowsError(try client.call("upgrade-stop"))
        XCTAssertThrowsError(try client.stopAndWait(expectedGeneration: UUID().uuidString)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "preview_service_changed")
        }
        XCTAssertFalse(service.queue.sync { service.isStopping })
        let owner = UUID().uuidString
        let fields = ["device": "test", "owner": owner, "url": "http://127.0.0.1:8765/\(UUID().uuidString)"]
        var mismatched = fields
        mismatched["runtimeID"] = "another-version"
        XCTAssertThrowsError(try client.call("attach-current", fields: mismatched)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_runtime_conflict")
        }
        try client.call("attach", fields: fields)
        XCTAssertThrowsError(try client.stopAndWait(expectedGeneration: generation)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_preview_active")
        }
        try client.call("detach", fields: fields)
        let result = try client.stopAndWait(timeout: 0.02, expectedGeneration: generation)
        XCTAssertEqual(result["stopAccepted"] as? Bool, true)
        XCTAssertEqual(result["exited"] as? Bool, false)
        XCTAssertEqual(stopped.wait(timeout: .now() + 3), .success)
        XCTAssertTrue(service.queue.sync { service.isStopping })
    }

    func testStopAcknowledgmentDoesNotMistakeFreeOwnershipLockForProcessExit() throws {
        // This service runs inside the test process, which intentionally stays alive.
        let service = try PreviewService(directory: directory(), port: 0)
        try service.start()
        defer { service.stop() }
        let client = try PreviewServiceClient(port: service.port, directory: service.directory)
        let result = try client.stopAndWait(timeout: 0.02)
        XCTAssertEqual(result["state"] as? String, "stop_requested")
        XCTAssertEqual(result["stopAccepted"] as? Bool, true)
        XCTAssertEqual(result["exited"] as? Bool, false)
        XCTAssertEqual(result["reason"] as? String, "exit_wait_timeout")
        XCTAssertTrue(service.queue.sync { service.isStopping })
    }

    func testOlderDaemonAcknowledgmentWithoutPIDRemainsUnconfirmed() throws {
        let root = try directory(), client = try PreviewServiceClient(port: 12345, directory: root)
        let server = try JSONServer(path: root.appendingPathComponent("ipc.sock").path)
        let ready = DispatchSemaphore(value: 0)
        server.onRequest = { request, reply in reply(["id": request["id"]!, "ok": true]) {} }
        server.start { ready.signal() }
        defer { server.stopAccepting() }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        let result = try client.stopAndWait(timeout: 0.02)
        XCTAssertEqual(result["state"] as? String, "stop_requested")
        XCTAssertEqual(result["stopAccepted"] as? Bool, true)
        XCTAssertEqual(result["exited"] as? Bool, false)
        XCTAssertEqual(result["reason"] as? String, "exit_observation_unavailable")
        XCTAssertThrowsError(try client.stopAndWait(expectedGeneration: UUID().uuidString)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "preview_service_changed")
        }
    }
}
