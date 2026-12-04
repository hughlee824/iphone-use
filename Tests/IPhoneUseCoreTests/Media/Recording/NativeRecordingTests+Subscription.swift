import CoreVideo
import XCTest
@testable import IPhoneUseCore

extension NativeRecordingTests {
    func testMissingDecodedVideoImageInvalidatesAnOtherwisePlayableRecording() throws {
        let dir = try root(), units = try fixture(dir), source = RecordingSource()
        let pixels = try XCTUnwrap(FixtureHEVCDecoder().decode(units[0]))
        let snapshots = NativeVideoSnapshot(decode: { unit in
            guard unit.timestamp != units[1].timestamp else { return nil }
            return NativeDecodedVideoFrame(pixels: pixels, nativeWidth: 64, nativeHeight: 96)
        }, resetDecoder: {})
        source.snapshots = snapshots
        defer { snapshots.close() }
        let recorder = NativeStreamRecording(root: dir)
        defer { _ = recorder.close() }
        let start = try recorder.start(duration: 30, receiver: source, mediaID: "missing", rotation: "rot0")
        packets([units[0]], to: source)
        XCTAssertEqual(recorder.status()["state"] as? String, "recording")
        packets([units[1]], to: source)
        XCTAssertEqual(snapshots.status()["framesWithoutImage"] as? Int, 1)
        let result = try recorder.stop(id: XCTUnwrap(start["recordingID"] as? String))
        XCTAssertEqual(result["writtenFrames"] as? Int, 1)
        XCTAssertEqual(result["state"] as? String, "failed")
        XCTAssertEqual((result["error"] as? [String: Any])?["code"] as? String, "recording_incomplete")
        XCTAssertEqual(result["fileValidated"] as? Bool, false)
        XCTAssertFalse(source.attached)
    }

    func testExpiredCacheAndLateOldPacketsNeverBecomeFirstImage() throws {
        let dir = try root(), units = try fixture(dir)
        for recover in [true, false] {
            let source = RecordingSource(), clock = RecordingTestClock()
            source.receiveTime = clock.now
            clock.set(10)
            packets([units[0]], to: source)
            XCTAssertNotNil(source.snapshots?.previewFrame())
            clock.set(100)
            let recorder = NativeStreamRecording(root: dir, now: clock.now)
            defer { _ = recorder.close() }
            let start = try recorder.start(duration: 120, receiver: source, mediaID: "cold", rotation: "rot0")
            XCTAssertEqual(source.keyframeRequests, 1)
            source.receiveTime = { 99.499 }
            packets([units[1]], to: source)
            XCTAssertEqual(recorder.status()["state"] as? String, "waiting_for_frame")
            clock.set(101)
            recorder.queue.sync { recorder.tick() }
            XCTAssertEqual(source.keyframeRequests, 2)
            if recover {
                source.receiveTime = clock.now
                packets([units[2]], to: source)
                XCTAssertEqual(recorder.status()["state"] as? String, "recording")
            }
            clock.set(108)
            recorder.queue.sync { recorder.tick() }
            let result = try recorder.stop(id: XCTUnwrap(start["recordingID"] as? String))
            XCTAssertEqual(result["fileValidated"] as? Bool, recover)
            XCTAssertEqual(result["writtenFrames"] as? Int, recover ? 1 : 0)
            XCTAssertFalse(source.attached)
            if recover {
                XCTAssertEqual(result["firstFrameDelaySeconds"] as? Double, 1)
                XCTAssertEqual(result["lastFrameDurationSeconds"] as? Double, 7)
            } else {
                XCTAssertEqual(result["stopReason"] as? String, "no_keyframe")
                XCTAssertEqual((result["error"] as? [String: Any])?["code"] as? String, "recording_no_keyframe")
            }
        }
    }

    func testResolutionOmissionsBelongOnlyToSubscribedIntervalsAcrossRefresh() throws {
        let dir = try root(), units = try fixture(dir), clock = RecordingTestClock()
        let old = RecordingSource(), next = RecordingSource()
        let pixels = try XCTUnwrap(FixtureHEVCDecoder().decode(units[0]))
        for source in [old, next] {
            source.receiveTime = clock.now
            source.snapshots = NativeVideoSnapshot(decode: { unit in
                let reduced = [0, 4800, 7200].contains(unit.timestamp)
                return NativeDecodedVideoFrame(
                    pixels: pixels, nativeWidth: 64, nativeHeight: 96,
                    activeWidth: reduced ? 32 : 64, activeHeight: reduced ? 48 : 96)
            }, resetDecoder: {})
        }
        let recorder = NativeStreamRecording(root: dir, now: clock.now)
        defer { _ = recorder.close() }
        packets(Array(units.prefix(2)), to: old)
        let start = try recorder.start(duration: 30, receiver: old, mediaID: "old", rotation: "rot0")
        XCTAssertEqual(recorder.status()["withheldResolutionFrames"] as? Int, 0)
        clock.set(100.5)
        packets(Array(units[2...4]), to: old)
        XCTAssertEqual(recorder.status()["withheldResolutionFrames"] as? Int, 2)
        let ended = try recorder.refreshSharedSource {
            XCTAssertFalse(old.attached)
            clock.set(101)
            packets(Array(units.prefix(2)), to: next)
            return NativeStreamRecording.SharedSource(
                receiver: next, mediaID: "next", rotation: "rot0", geometryChanged: false)
        }
        XCTAssertFalse(ended)
        XCTAssertEqual(recorder.status()["withheldResolutionFrames"] as? Int, 2)
        clock.set(101.5)
        packets(Array(units[2...4]), to: next)
        clock.set(102)
        let result = try recorder.stop(id: XCTUnwrap(start["recordingID"] as? String))
        XCTAssertEqual(result["writtenFrames"] as? Int, 4)
        XCTAssertEqual(result["withheldResolutionFrames"] as? Int, 4)
        XCTAssertEqual(result["fileValidated"] as? Bool, true)
        XCTAssertTrue(try XCTUnwrap(result["verification"] as? String).contains("withheldResolutionFrames"))
        XCTAssertFalse(next.attached)
    }

    func testStopDuringEncoderBackpressureCannotClaimCompletion() throws {
        let clock = RecordingTestClock(), source = RecordingSource()
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let recorder = NativeStreamRecording(root: try root(), now: clock.now, makeWriter: { url, rate, rotation in
            NativeVideoWriter(url: url, timescale: rate, orientation: rotation, beforeEncoderSetup: {
                entered.signal()
                XCTAssertEqual(resume.wait(timeout: .now() + 5), .success)
            })
        })
        defer { _ = recorder.close() }
        let start = try recorder.start(duration: 60, receiver: source, mediaID: "loaded", rotation: "rot0")
        let job = try XCTUnwrap(recorder.queue.sync { recorder.current })
        var raw: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(nil, 1024, 2048, kCVPixelFormatType_32BGRA, nil, &raw), kCVReturnSuccess)
        let image = NativeDecodedVideoFrame(pixels: try XCTUnwrap(raw), nativeWidth: 1024, nativeHeight: 2048)
        for index in 1...12 {
            let stamp = 100 + Double(index) / 60
            let frame = NativeVideoSnapshot.Frame(
                image: image, firstPacketAt: stamp, completedAt: stamp, timestamp: UInt32(index * 400))
            recorder.enqueue(frame, job: job)
            if index == 1 { XCTAssertEqual(entered.wait(timeout: .now() + 3), .success) }
        }
        recorder.pendingLock.lock()
        XCTAssertTrue(recorder.overflow)
        XCTAssertLessThanOrEqual(recorder.pendingBytes, 64 * 1024 * 1024)
        recorder.pendingLock.unlock()
        clock.set(101)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) { resume.signal() }
        let result = try recorder.stop(id: XCTUnwrap(start["recordingID"] as? String))
        XCTAssertEqual(result["fileValidated"] as? Bool, false)
        XCTAssertEqual((result["error"] as? [String: Any])?["code"] as? String, "recording_backpressure")
        XCTAssertFalse(source.attached)
        recorder.queue.sync { XCTAssertEqual(recorder.pendingBytes, 0) }
    }
}
