import CoreVideo
import XCTest
@testable import IPhoneUseCore

extension RunnerRecordingTests {
    private func rotatedWhileWaiting(_ connection: RunnerRecordingConnectionStub) throws {
        var pixels: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(nil, 64, 96, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                           attributes, &pixels), kCVReturnSuccess)
        let frame = NativeDecodedVideoFrame(pixels: try XCTUnwrap(pixels), nativeWidth: 64, nativeHeight: 96)
        let stream = NativeVideoSnapshot(decode: { _ in frame }, resetDecoder: {})
        connection.previewVideo = try NativeRTPReceiver(
            deviceAddress: "::1", captureSnapshots: true, makeSnapshots: { stream })
        connection.receiver.clockConfirmed = false
        var sentRotation = false
        var reboundReads = 0
        connection.receiver.onReadConfiguration = { [weak connection] in
            guard let connection else { return }
            if !sentRotation {
                sentRotation = true
                let packet = Data([0x90, 0xe4, 0, 1, 0, 0, 0, 1, 0, 0, 0, 123, 0x93, 1, 0, 1,
                                   0, 0, 0, 0, 40, 1, 1])
                stream.receive(packet, at: ProcessInfo.processInfo.systemUptime)
                return
            }
            // The clock of the original sender is not valid after a rebind.
            if connection.previewRefreshes == 0 {
                connection.receiver.clockConfirmed = stream.previewFrame()?.displayRotation == "rot90"
            } else {
                reboundReads += 1
                connection.receiver.clockConfirmed = reboundReads >= 2
            }
        }
    }

    func testLockDuringClockWaitRejectsOnlyRecordingAndKeepsViewer() throws {
        let connection = RunnerRecordingConnectionStub()
        let owner = RunnerNativeRecording(root: try root(), cancellation: NativeCancellation()) { connection }
        defer { _ = owner.close() }
        _ = try owner.startPreview(options: .init(port: 0))
        let viewer = try XCTUnwrap(owner.preview)
        connection.receiver.clockConfirmed = false
        var reads = 0
        connection.receiver.onReadConfiguration = { [weak connection] in
            reads += 1
            connection?.displayError = IPhoneUseError("device_locked", "Locked while waiting for sender")
            connection?.receiver.clockConfirmed = reads > 1
        }
        XCTAssertThrowsError(try owner.start(duration: 5)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "device_locked")
        }
        XCTAssertEqual(reads, 2)
        XCTAssertTrue(owner.preview === viewer)
        XCTAssertTrue(owner.connection === connection)
        XCTAssertEqual(connection.closed, 0)
        XCTAssertNil(owner.failure)
        XCTAssertNil(owner.recording.current)
        connection.receiver.onReadConfiguration = nil
        connection.displayError = nil
        owner.checkDisplay()
        XCTAssertFalse(connection.receiver.attached)
        XCTAssertNotNil(try owner.start(duration: 5)["recordingID"])
    }

    func testFailedSeedEncoderReportsOwnedCleanupBeforeRecordingID() throws {
        for (released, occupied) in [(false, false), (true, false), (false, true), (true, true)] {
            let connection = RunnerRecordingConnectionStub()
            connection.tunnelAcknowledged = released
            connection.refreshedRotation = "rot90"
            try rotatedWhileWaiting(connection)
            let directory = try root()
            let existing = directory.appendingPathComponent("existing.mp4")
            try Data([1]).write(to: existing)
            let sink = NativeStreamRecording(root: directory, makeWriter: { url, rate, orientation in
                if occupied { return NativeVideoWriter(url: existing, timescale: rate, orientation: orientation) }
                let writer = NativeVideoWriter(url: url, timescale: rate, orientation: orientation)
                writer.cancel() // Force synchronous prepare to throw before subscription.
                return writer
            })
            let media = RunnerNativeRecording(root: directory, cancellation: NativeCancellation(),
                                              recording: sink) { connection }
            defer { _ = media.close() }
            let host = PreviewCaptureHost(media: media)
            let ping = try host.result(["version": 1, "op": "ping"])
            let generation = try XCTUnwrap(ping["captureGeneration"] as? String)
            var request = try CaptureSessionProcess.fields(generation: generation, pid: getpid())
            request["version"] = 2
            request["op"] = "record-start"
            request["duration"] = 5
            request["owner"] = UUID().uuidString
            XCTAssertThrowsError(try host.result(request)) {
                let failure = $0 as? ActionFailure
                XCTAssertEqual(failure?.code, occupied ? "recording_writer_failed" : "recording_writer_closed")
                XCTAssertEqual(failure?.possiblyExecuted, !released)
                let facts = failure?.result?["recordingCleanup"] as? [String: Any]
                XCTAssertEqual(facts?["tunnelReleaseAcknowledged"] as? Bool, released)
            }
            XCTAssertNil(sink.current)
            XCTAssertEqual(try Data(contentsOf: existing), Data([1]))
            XCTAssertFalse(connection.receiver.attached)
            XCTAssertNotNil(media.failure)
            request["op"] = "release-recording"
            XCTAssertEqual(try host.result(request)["recordingCleanupAcknowledged"] as? Bool, released)
            request["owner"] = UUID().uuidString
            XCTAssertEqual(try host.result(request)["recordingCleanupAcknowledged"] as? Bool, true)
            XCTAssertEqual(connection.closed, 1)
        }
    }

    func testRotationDuringClockWaitRejectsUnresolvedConflictWithoutClosingPreview() throws {
        let connection = RunnerRecordingConnectionStub()
        try rotatedWhileWaiting(connection)
        let owner = RunnerNativeRecording(root: try root(), cancellation: NativeCancellation()) { connection }
        defer { _ = owner.close() }
        let preview = try owner.startPreview(options: .init(port: 0))
        XCTAssertThrowsError(try owner.start(duration: 5)) { error in
            XCTAssertEqual((error as? IPhoneUseError)?.code, "native_recording_format_unavailable")
        }
        XCTAssertEqual(connection.previewRefreshes, 1)
        XCTAssertEqual(connection.closed, 0)
        XCTAssertTrue(connection.receiver.clockConfirmed)
        XCTAssertNil(owner.recording.current)
        XCTAssertEqual(owner.previewStatus["url"] as? String, preview["url"] as? String)
        XCTAssertNil(owner.failure)
    }

    func testRotationDuringClockWaitRequiresNewClockBeforeStartingWriter() throws {
        let connection = RunnerRecordingConnectionStub()
        connection.refreshedRotation = "rot90"
        try rotatedWhileWaiting(connection)
        let owner = RunnerNativeRecording(root: try root(), cancellation: NativeCancellation()) { connection }
        defer { _ = owner.close() }
        let started = try owner.start(duration: 5)
        XCTAssertNotNil(started["recordingID"])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(started["clockWaitMs"] as? Double), 90)
        XCTAssertEqual(connection.previewRefreshes, 1)
        XCTAssertTrue(connection.receiver.clockConfirmed)
        XCTAssertEqual(owner.recording.current?.rotation, "rot90")
        XCTAssertTrue(connection.receiver.attached)
        XCTAssertTrue(owner.recording.current?.snapshots === connection.previewReceiver?.snapshots)
        let stopped = try owner.stop(id: XCTUnwrap(started["recordingID"] as? String))
        XCTAssertEqual(stopped["writtenFrames"] as? Int, 1)
        XCTAssertEqual(stopped["fileValidated"] as? Bool, true)
        XCTAssertFalse(connection.receiver.attached)
    }
}
