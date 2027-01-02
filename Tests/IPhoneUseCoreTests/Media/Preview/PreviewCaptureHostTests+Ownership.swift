import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    private func ownedRequest(_ host: PreviewCaptureHost, pid: Int32 = getpid()) throws -> [String: Any] {
        let ping = try host.result(["version": 1, "op": "ping"])
        let generation = try XCTUnwrap(ping["captureGeneration"] as? String)
        var fields = try CaptureSessionProcess.fields(generation: generation, pid: pid)
        fields["version"] = 2
        fields["owner"] = UUID().uuidString
        fields["op"] = "record-start"
        fields["duration"] = 30
        return fields
    }

    func testReplacementRejectsOldGenerationBeforeStartStopAndCleanup() throws {
        let first = try recordingHost { RunnerRecordingConnectionStub() }
        let second = try recordingHost { RunnerRecordingConnectionStub() }
        var stale = try ownedRequest(first)
        var current = try ownedRequest(second)
        current["owner"] = stale["owner"] // Even the same owner cannot authorize the wrong generation.
        let result = try second.result(current)
        stale["recordingID"] = result["recordingID"]
        for operation in ["record-start", "record-stop", "release-recording", "preview-warm", "release-warm",
                          "viewer-status"] {
            stale["op"] = operation
            XCTAssertThrowsError(try second.result(stale)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "capture_generation_changed")
            }
            XCTAssertTrue(second.media.recording.isActive)
        }
        current["op"] = "release-recording"
        _ = try second.result(current)
        XCTAssertFalse(second.media.recording.isActive)
    }

    func testReapingDeadRecordingHostKeepsIndependentPreviewAndNewOwner() throws {
        let connection = RunnerRecordingConnectionStub()
        let host = try recordingHost { connection }
        let preview = try host.media.startPreview(options: .init(port: 0))
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { try? input.fileHandleForWriting.close() }
        var request = try ownedRequest(host, pid: process.processIdentifier)
        _ = try host.result(request)
        host.reapSessionOwners()
        XCTAssertTrue(host.media.recording.isActive)
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        host.reapSessionOwners()
        XCTAssertFalse(host.media.recording.isActive)
        XCTAssertEqual(host.media.previewStatus["url"] as? String, preview["url"] as? String)
        XCTAssertEqual(connection.closed, 0)
        _ = try host.result(ownedRequest(host))
        request["op"] = "release-recording"
        _ = try host.result(request)
        host.reapSessionOwners()
        XCTAssertTrue(host.media.recording.isActive)
    }

    func testBorrowedPreviewClaimsNoCleanupWhenReleased() throws {
        let connection = RunnerRecordingConnectionStub()
        let host = try recordingHost { connection }
        let preview = try host.media.startPreview(options: .init(port: 0))
        var request = try ownedRequest(host)
        request["op"] = "preview-warm"
        request["port"] = preview["port"]
        let result = try host.result(request)
        XCTAssertEqual(result["ownsWarmPreview"] as? Bool, false)
        request["op"] = "viewer-status"
        XCTAssertThrowsError(try host.result(request))
        request["op"] = "release-warm"
        _ = try host.result(request)
        XCTAssertEqual(host.media.previewStatus["url"] as? String, preview["url"] as? String)
        XCTAssertEqual(connection.closed, 0)
    }

    func testMismatchedProcessBirthAndMissingPIDFailBeforeOpeningMedia() throws {
        let host = try recordingHost { XCTFail("Should not start media"); return RunnerRecordingConnectionStub() }
        var request = try ownedRequest(host)
        request["hostBirth"] = "another-process"
        XCTAssertThrowsError(try host.result(request))
        request.removeValue(forKey: "hostPID")
        XCTAssertThrowsError(try host.result(request))
    }

    func fixtureClient(_ handle: @escaping ([String: Any]) -> [String: Any]) throws -> PreviewCaptureClient {
        let client = try PreviewCaptureClient(device: UUID().uuidString)
        let server = try JSONServer(path: client.directory.appendingPathComponent("ipc.sock").path)
        let ready = expectation(description: "Capture fixture started")
        server.onRequest = { request, reply in
            var response = handle(request)
            if response["id"] == nil { response["id"] = request["id"] }
            reply(response) {}
        }
        server.start { ready.fulfill() }
        addTeardownBlock { server.stopAccepting(); try? FileManager.default.removeItem(at: client.directory) }
        wait(for: [ready], timeout: 3)
        return client
    }

    func testLostStartRepliesCannotBeClearedByNewDaemonAcknowledgements() throws {
        let original = UUID().uuidString, replacement = UUID().uuidString
        let client = try fixtureClient { request in
            if request["op"] as? String == "ping" {
                return ["ok": true, "result": ["captureGeneration": original]]
            }
            XCTAssertEqual(request["captureGeneration"] as? String, original)
            XCTAssertEqual(request["version"] as? Int, 2)
            if ["preview-warm", "record-start"].contains(request["op"] as? String ?? "") {
                return ["ok": true, "id": UUID().uuidString] // Broken reply after dispatch.
            }
            return ["ok": true, "captureGeneration": replacement,
                    "result": ["prewarmCleanupAcknowledged": true, "recordingCleanupAcknowledged": true]]
        }
        let warmup = TapPreviewWarmup(media: client)
        warmup.start()
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            warmup.status["state"] as? String == "unavailable"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [failed], timeout: 3), .completed)
        XCTAssertThrowsError(try warmup.release(reason: "closed"))
        XCTAssertThrowsError(try client.start(duration: 30))
        XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, false)
    }

    func testConfirmedStopAllowsIdleDaemonExitAndDoesNotClearNewRecording() throws {
        let first = UUID().uuidString, second = UUID().uuidString
        let oldID = UUID().uuidString, newID = UUID().uuidString
        var generation = first
        let client = try fixtureClient { request in
            let operation = request["op"] as? String
            if operation == "ping" { return ["ok": true, "result": ["captureGeneration": generation]] }
            XCTAssertEqual(request["captureGeneration"] as? String, generation)
            let current = generation
            var result: [String: Any] = ["recordingID": current == first ? oldID : newID]
            switch operation {
            case "record-start": break
            case "record-stop":
                XCTAssertEqual(current, first)
                result["sinkDetached"] = true
                result["state"] = "completed"
                generation = second // The idle service has exited before the next request.
            case "release-recording":
                XCTAssertEqual(current, second)
                result["recordingCleanupAcknowledged"] = false
            default: XCTFail("Unexpected operation")
            }
            return ["ok": true, "captureGeneration": current, "result": result]
        }
        XCTAssertEqual(try client.start(duration: 30)["recordingID"] as? String, oldID)
        XCTAssertEqual(try client.stop(id: oldID)["state"] as? String, "completed")
        XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, true)
        XCTAssertEqual(try client.start(duration: 30)["recordingID"] as? String, newID)
        XCTAssertEqual(try client.stop(id: oldID)["state"] as? String, "completed")
        XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, false)
    }

    private func refusal(_ code: String, generation: String) -> [String: Any] {
        ["ok": false, "captureGeneration": generation, "possiblyExecuted": false,
         "error": ["code": code, "message": "Rejected before dispatch"],
         "result": ["recordingCleanup": ["mediaStopAcknowledged": true, "tunnelReleaseAcknowledged": true]]]
    }

    func testReleasedRejectionsAllowExplicitRecordingAfterDaemonReplacement() throws {
        let original = UUID().uuidString, replacement = UUID().uuidString
        var generation = original
        let client = try fixtureClient { request in
            let operation = request["op"] as? String
            if operation == "ping" { return ["ok": true, "result": ["captureGeneration": generation]] }
            if operation == "status" { return ["ok": true, "result": ["preview": ["state": "stopped"]]] }
            XCTAssertEqual(request["captureGeneration"] as? String, generation)
            if operation == "preview-warm" { return self.refusal("native_media_busy", generation: original) }
            XCTAssertEqual(operation, "record-start", "No acquired resources need a release RPC")
            if generation == original {
                generation = replacement
                return self.refusal("device_locked", generation: original)
            }
            return ["ok": true, "captureGeneration": replacement, "result": ["recordingID": "new-recording"]]
        }
        let warmup = TapPreviewWarmup(media: client)
        warmup.start()
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            warmup.status["state"] as? String == "unavailable"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [failed], timeout: 3), .completed)
        XCTAssertEqual(warmup.status["failureCode"] as? String, "native_media_busy")
        XCTAssertThrowsError(try client.start(duration: 30)) {
            XCTAssertEqual(($0 as? ActionFailure)?.code, "device_locked")
        }
        XCTAssertNoThrow(try warmup.release(reason: "closed"))
        XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, true)
        XCTAssertEqual(try client.start(duration: 30)["recordingID"] as? String, "new-recording")
    }

    func testRejectionCannotClearEarlierRecordingOrProveCleanupAcrossGenerations() throws {
        for existing in [false, true] {
            let generation = UUID().uuidString
            var started = false
            let client = try fixtureClient { request in
                switch request["op"] as? String {
                case "ping": return ["ok": true, "result": ["captureGeneration": generation]]
                case "record-start" where existing && !started:
                    started = true
                    return ["ok": true, "captureGeneration": generation, "result": ["recordingID": "owned"]]
                case "record-start":
                    return self.refusal("device_locked", generation: existing ? generation : UUID().uuidString)
                default:
                    XCTAssertEqual(request["op"] as? String, "release-recording")
                    XCTAssertEqual(request["captureGeneration"] as? String, generation)
                    return ["ok": true, "captureGeneration": generation,
                            "result": ["recordingCleanupAcknowledged": false]]
                }
            }
            if existing { _ = try client.start(duration: 30) }
            XCTAssertThrowsError(try client.start(duration: 30)) {
                XCTAssertEqual(($0 as? ActionFailure)?.code, existing ? "device_locked" : "capture_generation_changed")
            }
            XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, false)
        }
    }

    func testLegacyDaemonCanStopButCannotStartUnboundPreviewOrRecording() throws {
        let client = try fixtureClient { request in
            XCTAssertEqual(request["version"] as? Int, 1)
            XCTAssertTrue(["ping", "preview-stop"].contains(request["op"] as? String ?? ""))
            return ["ok": true, "result": ["independentPreview": true, "state": "streaming"]]
        }
        XCTAssertThrowsError(try client.startPreview(options: .init(port: 0))) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "capture_update_required")
        }
        _ = try client.stopPreview()
        XCTAssertThrowsError(try client.start(duration: 30)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "capture_update_required")
        }
        XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, true)
    }
}

extension PreviewCaptureHostTests {
    func testReleasedClockRejectionAllowsExplicitRecordingOnReplacementDaemon() throws {
        let initial = RunnerRecordingConnectionStub(), fresh = RunnerRecordingConnectionStub()
        initial.receiver.clockConfirmed = false
        let original = try recordingHost { initial }, replacement = try recordingHost { fresh }
        var current = original
        let client = try fixtureClient { request in
            let response = current.reply(request)
            if request["op"] as? String == "record-start" { current = replacement }
            return response
        }
        XCTAssertThrowsError(try client.start(duration: 30)) {
            let failure = $0 as? ActionFailure
            XCTAssertEqual(failure?.code, "native_recording_format_unavailable")
            XCTAssertEqual(failure?.possiblyExecuted, false)
            let cleanup = failure?.result?["recordingCleanup"] as? [String: Any]
            XCTAssertTrue(RunnerPreviewRecovery.released(cleanup ?? [:]))
        }
        XCTAssertEqual(initial.closed, 1)
        XCTAssertFalse(initial.receiver.attached)
        XCTAssertNil(original.media.failure)
        XCTAssertFalse(replacement.media.recording.isActive, "A rejected start must never be replayed")
        XCTAssertNotNil(try client.start(duration: 30)["recordingID"])
        XCTAssertTrue(fresh.receiver.attached)
        XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, true)
        XCTAssertEqual(fresh.closed, 1)
    }

    func testUnconfirmedPreWriterTunnelReleaseStaysWithOriginalRecordingOwner() throws {
        for optimisticFailure in [false, true] {
            let connection = RunnerRecordingConnectionStub()
            connection.tunnelAcknowledged = false
            if optimisticFailure {
                connection.displayError = ActionFailure(
                    code: "device_locked", description: "Locked before writer startup",
                    possiblyExecuted: false, requiresObservation: true,
                    result: ["recordingCleanup": ["mediaStopAcknowledged": true, "tunnelReleaseAcknowledged": true]])
            } else {
                connection.receiver.clockConfirmed = false
            }
            let host = try recordingHost { connection }
            let owner = try fixtureClient { host.reply($0) }
            let other = try fixtureClient { host.reply($0) }
            XCTAssertThrowsError(try owner.start(duration: 30))
            XCTAssertEqual(connection.closed, 1)
            XCTAssertFalse(connection.receiver.attached)
            XCTAssertFalse(host.media.recording.isActive)
            XCTAssertEqual(host.media.cleanup["tunnelReleaseAcknowledged"] as? Bool, false)
            let generation = try XCTUnwrap(try other.call("ping")["captureGeneration"] as? String)
            let release = try other.call("release-recording", fields: ["captureGeneration": generation])
            XCTAssertEqual(release["recordingCleanupAcknowledged"] as? Bool, true)
            XCTAssertEqual(owner.close()["recordingCleanupAcknowledged"] as? Bool, false)
            XCTAssertEqual(connection.closed, 1)
        }
    }
}
