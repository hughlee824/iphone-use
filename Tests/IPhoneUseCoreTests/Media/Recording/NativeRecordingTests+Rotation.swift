import XCTest
@testable import IPhoneUseCore

extension NativeRecordingTests {
    func testReducedFrameWithNewRotationEndsSegmentWithoutAnotherFullFrame() throws {
        let dir = try root(), units = try fixture(dir), source = RecordingSource()
        let pixels = try XCTUnwrap(FixtureHEVCDecoder().decode(units[0]))
        let snapshots = NativeVideoSnapshot(decode: { unit in
            let reduced = unit.timestamp == units[1].timestamp
            return NativeDecodedVideoFrame(
                pixels: pixels, nativeWidth: 64, nativeHeight: 96,
                activeWidth: reduced ? 32 : 64, activeHeight: reduced ? 48 : 96)
        }, resetDecoder: {})
        source.snapshots = snapshots
        defer { snapshots.close() }
        let recorder = NativeStreamRecording(root: dir)
        defer { _ = recorder.close() }
        let start = try recorder.start(duration: 30, receiver: source, mediaID: "rotating", rotation: "rot0")
        packets([units[0]], to: source, rotationProfiles: [units[0].timestamp: 0x90])
        XCTAssertEqual(recorder.status()["state"] as? String, "recording")
        packets([units[1]], to: source, rotationProfiles: [units[1].timestamp: 0x93])
        XCTAssertFalse(recorder.isActive, "Rotation must end the segment before any full-size frame arrives")
        let result = try recorder.stop(id: XCTUnwrap(start["recordingID"] as? String))
        XCTAssertEqual(result["stopReason"] as? String, "display_changed")
        XCTAssertEqual(result["writtenFrames"] as? Int, 1)
        XCTAssertEqual(result["fileValidated"] as? Bool, true)
        XCTAssertFalse(source.attached)
        XCTAssertEqual(snapshots.previewFrame(includeReducedResolution: true)?.displayRotation, "rot90")
    }

    func testFrameRotationEndsSegmentBeforeWritingChangedAxesAndRetainsPreview() throws {
        let dir = try root(), units = Array(try fixture(dir).prefix(4)), source = RecordingSource()
        let snapshots = try XCTUnwrap(source.snapshots)
        defer { snapshots.close() }
        let recorder = NativeStreamRecording(root: dir)
        defer { _ = recorder.close() }
        let started = try recorder.start(
            duration: 30, receiver: source, mediaID: "unchanged", rotation: "rot0")
        packets(units, to: source, rotationProfiles: [
            units[0].timestamp: 0x90, units[1].timestamp: 0x90,
            units[2].timestamp: 0x93, units[3].timestamp: 0x93
        ])
        let ended = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !recorder.isActive }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ended], timeout: 5), .completed)
        let result = try recorder.stop(id: XCTUnwrap(started["recordingID"] as? String))
        XCTAssertEqual(result["stopReason"] as? String, "display_changed")
        XCTAssertEqual(result["writtenFrames"] as? Int, 2)
        XCTAssertEqual(result["fileValidated"] as? Bool, true)
        XCTAssertFalse(source.attached)
        XCTAssertEqual(snapshots.previewFrame()?.displayRotation, "rot90")
        XCTAssertEqual(snapshots.status()["closed"] as? Bool, false)
    }
}
