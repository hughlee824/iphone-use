import Darwin
import Foundation
import XCTest
@testable import IPhoneUseCore

extension HostTests {
    private func handoffFixture(notify: Bool = false) throws -> (SessionPaths, HostConfiguration) {
        let session = "s" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let directory = URL(fileURLWithPath: "/private/tmp/as-\(UUID().uuidString)")
        let paths = SessionPaths(directory: directory)
        try SessionPaths.secureDirectory(directory)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let config = HostConfiguration(session: session, device: "test", xctestrun: "/unused",
                                       idleTimeoutSeconds: 10, backend: notify ? "apple-native" : nil,
                                       startupHandoff: true, notifyWhenReady: notify ? true : nil)
        try JSONEncoder().encode(config).write(to: paths.config)
        return (paths, config)
    }

    func testStartupHandoffCancelsAbandonedConnectAndSurvivesConfirmedEOF() throws {
        for phase in ["starting", "ready", "confirmed"] {
            let (paths, config) = try handoffFixture()
            let pipe = Pipe(), backend = ControlledBackend()
            backend.blockStart = true
            backend.statusInfo = [:]
            let host = SessionHost(config: config, paths: paths, backend: backend)
            let finished = expectation(description: "host exited")
            DispatchQueue.global().async {
                do { try host.run(startupInput: pipe.fileHandleForReading) } catch { XCTFail("\(error)") }
                finished.fulfill()
            }
            XCTAssertEqual(backend.startEntered.wait(timeout: .now() + 2), .success)
            if phase != "starting" {
                backend.releaseStart.signal()
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                while try call(paths, session: config.session, op: "status")["ok"] as? Bool != true {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("Not ready") }
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
            if phase == "confirmed" {
                try SessionStartupHandoff.confirm(pipe.fileHandleForWriting)
                XCTAssertEqual(backend.stopped.wait(timeout: .now() + 0.1), .timedOut)
                let reply = try call(paths, session: config.session, op: "disconnect")
                XCTAssertEqual(reply["ok"] as? Bool, true)
            } else {
                try pipe.fileHandleForWriting.close()
            }
            wait(for: [finished], timeout: 2)
            let exit = try jsonObject(Data(contentsOf: paths.exit))
            XCTAssertEqual(exit["reason"] as? String, phase == "confirmed" ? "disconnect" : "connect_abandoned")
            XCTAssertEqual(backend.stopCount, 1)
            XCTAssertEqual(backend.inputCount, 0)
        }
    }

    func testStartupHandoffReadyOnlyAfterStartupAndStatusStillNeedsConfirmation() throws {
        for phase in ["starting", "ready", "confirmed"] {
            let (paths, config) = try handoffFixture(notify: true)
            let (client, child) = try SessionStartupHandoff.endpoints()
            defer { try? client.close() }
            let backend = ControlledBackend()
            backend.blockStart = true
            backend.statusInfo = [:]
            let host = SessionHost(config: config, paths: paths, backend: backend)
            let finished = expectation(description: "standard host exited")
            DispatchQueue.global().async {
                do { try host.run(startupInput: child) } catch { XCTFail("\(error)") }
                finished.fulfill()
            }
            XCTAssertEqual(backend.startEntered.wait(timeout: .now() + 2), .success)
            var descriptor = pollfd(fd: client.fileDescriptor, events: Int16(POLLIN), revents: 0)
            XCTAssertEqual(Darwin.poll(&descriptor, 1, 50), 0, "No byte or EOF before backend.start returns")
            if phase != "starting" {
                backend.releaseStart.signal()
                XCTAssertTrue(SessionStartupHandoff.waitForReady(
                    client, deadline: ProcessInfo.processInfo.systemUptime + 2))
                let status = try call(paths, session: config.session, op: "status")
                XCTAssertEqual(status["ok"] as? Bool, true)
                XCTAssertEqual(status["hostPid"] as? Int32, getpid())
            }
            if phase == "confirmed" {
                try SessionStartupHandoff.confirm(client)
                XCTAssertEqual(backend.stopped.wait(timeout: .now() + 0.1), .timedOut)
                let reply = try call(paths, session: config.session, op: "disconnect")
                XCTAssertEqual(reply["ok"] as? Bool, true)
            } else {
                try client.close()
            }
            wait(for: [finished], timeout: 2)
            let exit = try jsonObject(Data(contentsOf: paths.exit))
            XCTAssertEqual(exit["reason"] as? String, phase == "confirmed" ? "disconnect" : "connect_abandoned")
            XCTAssertEqual(backend.stopCount, 1)
            XCTAssertEqual(backend.inputCount, 0)
        }
    }

    func testCancellableStartupLeavesReadyByteUnreadAndStopsWithoutWaitingForHost() throws {
        let (client, host) = try SessionStartupHandoff.endpoints()
        defer { try? client.close(); try? host.close() }
        var calls = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        XCTAssertFalse(SessionStartupHandoff.waitForReady(client, deadline: deadline) {
            calls += 1
            return calls > 1 ? TaskTiming.cancelled : nil
        })
        XCTAssertGreaterThan(calls, 1)
        XCTAssertTrue(SessionStartupHandoff.notify(host, ready: true))
        XCTAssertFalse(SessionStartupHandoff.waitForReady(client, deadline: deadline) { TaskTiming.cancelled })
        XCTAssertTrue(SessionStartupHandoff.waitForReady(client, deadline: deadline))
    }

    func testStartupHandoffFailureByteDeadlineAndClosedPeersDoNotSignalSuccess() throws {
        let (client, child) = try SessionStartupHandoff.endpoints()
        defer { try? client.close(); try? child.close() }
        XCTAssertFalse(SessionStartupHandoff.waitForReady(client, deadline: ProcessInfo.processInfo.systemUptime))
        XCTAssertTrue(SessionStartupHandoff.notify(child, ready: false))
        XCTAssertTrue(SessionStartupHandoff.notify(child, ready: true))
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        XCTAssertFalse(SessionStartupHandoff.waitForReady(client, deadline: deadline))
        XCTAssertTrue(SessionStartupHandoff.waitForReady(client, deadline: deadline))
        try child.close()
        XCTAssertFalse(SessionStartupHandoff.waitForReady(client, deadline: deadline))
        XCTAssertThrowsError(try SessionStartupHandoff.confirm(client))

        let (abandoned, host) = try SessionStartupHandoff.endpoints()
        defer { try? host.close() }
        try abandoned.close()
        XCTAssertFalse(SessionStartupHandoff.notify(host, ready: true))
        XCTAssertFalse(SessionStartupHandoff.notify(host, ready: false))
    }

    func testStartupHandoffRealChildUsesDuplexStandardInputAndSeesEOF() throws {
        let host = Process()
        host.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        host.arguments = ["-I", "-B", "-c", """
            import os, signal
            signal.alarm(4)
            assert os.write(0, bytes([1])) == 1
            assert os.read(0, 1) == bytes([1])
            assert os.read(0, 1) == b''
            """]
        let exited = expectation(description: "child received ACK and EOF")
        host.terminationHandler = { _ in exited.fulfill() }
        let client = try SessionStartupHandoff.launch(host, notifyWhenReady: true)
        defer { try? client.close(); if host.isRunning { host.terminate() } }
        XCTAssertTrue(SessionStartupHandoff.waitForReady(client, deadline: ProcessInfo.processInfo.systemUptime + 3))
        try SessionStartupHandoff.confirm(client)
        wait(for: [exited], timeout: 5)
        guard !host.isRunning else { return XCTFail("Child retained the client endpoint") }
        XCTAssertEqual(host.terminationReason, .exit)
        XCTAssertEqual(host.terminationStatus, 0)
    }

    func testStartupHandoffPipeAndBoundedCleanupVerification() throws {
        let (paths, config) = try handoffFixture()
        let host = Process()
        host.executableURL = URL(fileURLWithPath: "/bin/cat")
        host.standardOutput = FileHandle.nullDevice
        let writer = try SessionStartupHandoff.launch(host)
        defer { try? writer.close(); if host.isRunning { host.terminate() } }
        let failure = IPhoneUseError("connect_timeout", "Timed out")
        let pending = SessionExit.startupFailure(failure, host: host, paths: paths, config: config, timeout: 0)
        XCTAssertEqual(pending.diagnostics["hostExited"] as? Bool, false)
        XCTAssertEqual(pending.diagnostics["cleanupConfirmed"] as? Bool, false)
        try SessionStartupHandoff.confirm(writer)
        for pid in [host.processIdentifier, host.processIdentifier + 1] {
            try saveJSON(["session": config.session, "hostPid": pid, "cleanup": handoffCleanFacts], to: paths.exit)
            let error = SessionExit.startupFailure(failure, host: host, paths: paths, config: config, timeout: 2)
            XCTAssertEqual(error.code, "connect_timeout")
            XCTAssertEqual(error.diagnostics["hostExited"] as? Bool, true)
            XCTAssertEqual(error.diagnostics["cleanupConfirmed"] as? Bool, pid == host.processIdentifier)
        }
    }

    private var handoffCleanFacts: [String: Any] {
        ["shutdownAcknowledged": true, "runnerProcessExited": true, "observationCacheRemoved": true,
         "touchPaste": ["pasteboardRestoreAcknowledged": true, "connectionsClosed": true]]
    }

    func testDisconnectLostReplyRecoversOnlyMatchingReceiptAndNeverReplays() throws {
        try verifyDisconnectRecovery(operation: "disconnect")
        try verifyDisconnectRecovery(operation: "upgrade-disconnect")
    }

    private func verifyDisconnectRecovery(operation: String) throws {
        let (paths, config) = try handoffFixture()
        let server = try JSONServer(path: paths.socket)
        defer { server.stopAccepting() }
        let ready = DispatchSemaphore(value: 0)
        let requests = expectation(description: "one request")
        requests.assertForOverFulfill = true
        let facts = handoffCleanFacts
        server.onRequest = { request, _ in
            requests.fulfill()
            let result: [String: Any] = ["session": config.session, "reason": "disconnect",
                                         "requestID": request["id"]!, "cleanup": facts]
            do { try saveJSON(result, to: paths.exit) } catch { XCTFail("\(error)") }
        }
        server.start { ready.signal() }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        let response = try SessionClient.call(paths: paths, session: config.session, operation: operation,
                                              fields: [:], timeout: 0.2)
        wait(for: [requests], timeout: 1)
        XCTAssertEqual(response["ok"] as? Bool, true)
        let identifier = try XCTUnwrap(response["id"] as? String)
        XCTAssertNil(SessionExit.disconnect(paths: paths, session: config.session, requestID: UUID().uuidString))
        XCTAssertNil(SessionExit.disconnect(paths: paths, session: "other", requestID: identifier))
        var exit = try jsonObject(Data(contentsOf: paths.exit))
        exit["cleanup"] = ["shutdownAcknowledged": true]
        try saveJSON(exit, to: paths.exit)
        let partial = SessionExit.disconnect(paths: paths, session: config.session, requestID: identifier)
        XCTAssertEqual(partial?["ok"] as? Bool, false)
        exit["reason"] = "idle_timeout"
        try saveJSON(exit, to: paths.exit)
        XCTAssertNil(SessionExit.disconnect(paths: paths, session: config.session, requestID: identifier))
    }
}
