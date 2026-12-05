import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    private func upgradeRequest(_ host: PreviewCaptureHost, stop: Bool = true) throws -> [String: Any] {
        let ping = try host.result(["version": 1, "op": "ping"])
        XCTAssertEqual(ping["runtimeID"] as? String, UpgradeRuntime.identity)
        var request: [String: Any] = ["version": 2, "op": "upgrade-check",
                                      "captureGeneration": try XCTUnwrap(ping["captureGeneration"] as? String)]
        if stop {
            request["previewLease"] = try XCTUnwrap(host.result(request)["previewLease"] as? String)
            request["op"] = "upgrade-stop"
        }
        return request
    }

    func testUpgradeRequiresGenerationAndFencesNewCaptureRequestsAfterStop() throws {
        let connection = RunnerRecordingConnectionStub()
        let host = try recordingHost { connection }
        _ = try host.media.startPreview(options: .init(port: 0))
        XCTAssertThrowsError(try host.result(["version": 1, "op": "upgrade-stop"]))
        XCTAssertThrowsError(try host.result(["version": 2, "op": "upgrade-stop"]))
        XCTAssertThrowsError(try host.result([
            "version": 2, "op": "upgrade-stop", "captureGeneration": UUID().uuidString]))
        let check = try host.result(upgradeRequest(host, stop: false))
        XCTAssertEqual(Set(check.keys), ["runtimeID", "captureGeneration", "previewLease", "previewActive", "stopped"])
        XCTAssertEqual(check["previewActive"] as? Bool, true)
        XCTAssertEqual(check["stopped"] as? Bool, false)
        XCTAssertEqual(connection.closed, 0)
        let result = try host.result(upgradeRequest(host))
        XCTAssertEqual(result["runtimeID"] as? String, UpgradeRuntime.identity)
        XCTAssertEqual(result["captureGeneration"] as? String, check["captureGeneration"] as? String)
        XCTAssertEqual(result["stopped"] as? Bool, true)
        XCTAssertTrue(host.stoppingForUpgrade)
        XCTAssertNil(host.media.preview)
        XCTAssertEqual(connection.closed, 1)
        XCTAssertThrowsError(try host.result([
            "version": 1, "op": "record-start", "owner": UUID().uuidString, "duration": 30])) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_in_progress")
        }
    }

    func testUpgradeRechecksRecordingFromAnotherOwnerAfterPreflight() throws {
        let connection = RunnerRecordingConnectionStub()
        let host = try recordingHost { connection }
        _ = try host.media.startPreview(options: .init(port: 0))
        let check = try upgradeRequest(host, stop: false), stop = try upgradeRequest(host)
        _ = try host.result(check)
        let owner = UUID().uuidString
        _ = try host.result(["version": 1, "op": "record-start", "owner": owner, "duration": 30])
        for request in [check, stop] {
            XCTAssertThrowsError(try host.result(request)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_recording_active")
            }
        }
        XCTAssertTrue(host.media.recording.isActive)
        XCTAssertNotNil(host.media.preview)
        XCTAssertEqual(connection.closed, 0)
        XCTAssertFalse(host.stoppingForUpgrade)
        _ = try host.result(["version": 1, "op": "release-recording", "owner": owner])
        _ = try host.result(stop)
        XCTAssertEqual(connection.closed, 1)
    }

    func testUpgradeCannotAcknowledgeUnconfirmedMediaOrTunnelRelease() throws {
        for media in [true, false] {
            let connection = RunnerRecordingConnectionStub()
            connection.acknowledged = media
            connection.tunnelAcknowledged = !media
            let host = try recordingHost { connection }
            _ = try host.media.startPreview(options: .init(port: 0))
            let stop = try upgradeRequest(host), check = try upgradeRequest(host, stop: false)
            for request in [stop, check, stop] {
                XCTAssertThrowsError(try host.result(request)) {
                    XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_cleanup_unconfirmed")
                }
            }
            XCTAssertFalse(host.stoppingForUpgrade)
            XCTAssertEqual(connection.closed, 1)
        }
    }

    func testUpgradeProbesAndFailedStopsDoNotRenewAnIdleCapture() throws {
        let connection = RunnerRecordingConnectionStub()
        connection.tunnelAcknowledged = false
        let host = try recordingHost { connection }
        _ = try host.media.startPreview(options: .init(port: 0))
        let stop = try upgradeRequest(host), check = try upgradeRequest(host, stop: false)
        _ = host.reply(["op": "ping", "version": 1], now: 10)
        let probe: [String: Any] = ["version": 1, "op": "ping", "upgradeProbe": true]
        for time in [100.0, 300.0, 500.0, 605.0] {
            XCTAssertEqual(host.reply(probe, now: time)["ok"] as? Bool, true)
            _ = host.reply(check, now: time)
            XCTAssertEqual(host.reply(stop, now: time)["ok"] as? Bool, false)
        }
        XCTAssertFalse(host.expired(at: 610))
        XCTAssertTrue(host.expired(at: 611))
        _ = host.reply(["op": "ping", "version": 1], now: 612)
        XCTAssertFalse(host.expired(at: 613))
    }

    func testUpgradeCannotStopNewOrReclaimedPreviewOnSameDaemon() throws {
        for warm in [false, true] {
            let connection = RunnerRecordingConnectionStub()
            let host = try recordingHost { connection }
            let port = try XCTUnwrap(host.media.reservePreview(options: .init(port: 0))["port"] as? Int)
            _ = try host.media.stopPreview()
            let owner = UUID().uuidString
            if warm {
                _ = try host.result(["version": 1, "op": "preview-warm", "port": port,
                                     "owner": owner, "hostPID": getpid()])
            }
            let stop = try upgradeRequest(host)
            _ = try host.result(["version": 1, "op": "preview-start", "port": port])
            XCTAssertThrowsError(try host.result(stop)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "upgrade_preview_changed")
            }
            XCTAssertNotNil(host.media.preview)
            XCTAssertFalse(host.stoppingForUpgrade)
            XCTAssertEqual(connection.closed, 0)
            _ = try host.result(upgradeRequest(host))
            XCTAssertEqual(connection.closed, 1)
        }
    }

    func testNormalHostDisconnectCanReleaseWarmStreamBeforeUpgradeStop() throws {
        let connection = RunnerRecordingConnectionStub()
        let host = try recordingHost { connection }
        let port = try XCTUnwrap(host.media.reservePreview(options: .init(port: 0))["port"] as? Int)
        _ = try host.media.stopPreview()
        let owner = UUID().uuidString
        _ = try host.result(["version": 1, "op": "preview-warm", "port": port,
                             "owner": owner, "hostPID": getpid()])
        let stop = try upgradeRequest(host)
        _ = try host.result(["version": 1, "op": "release-warm", "owner": owner])
        XCTAssertTrue(try host.result(stop)["stopped"] as? Bool == true)
        XCTAssertEqual(connection.closed, 1)
    }

    func testUpgradeIdleCaptureDoesNotOpenMediaAndRequiresKnownCleanup() throws {
        let host = try recordingHost { XCTFail("Unexpected media open"); return RunnerRecordingConnectionStub() }
        let stop = try upgradeRequest(host)
        host.media.failure = "Unknown connection cleanup"
        XCTAssertThrowsError(try host.result(stop))
        XCTAssertFalse(host.stoppingForUpgrade)
        host.media.failure = nil
        let result = try host.result(stop)
        XCTAssertEqual(result["previewActive"] as? Bool, false)
        XCTAssertTrue(host.stoppingForUpgrade)
    }
}
