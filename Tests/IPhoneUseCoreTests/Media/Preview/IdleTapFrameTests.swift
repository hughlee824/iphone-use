import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testIdleTapRequiresLivePeerAndRechecksSameFrameBeforeDispatch() throws {
        try withStandalonePreview { preview, prepared, receiver, send, detach in
            let identity = ("fixture", "session"), deadline = ProcessInfo.processInfo.systemUptime + 5
            let binding = try prepared.observationBinding(identity: identity, deadline: deadline)
            let first = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            let context = try previewDisplay(backlight: "activeOn").context
            func read(_ source: [String: Any]) throws -> CapturedObservation {
                try prepared.guardFrame(context: context, source: source, identity: identity,
                                        deadline: deadline, allowIdle: true)
            }
            Thread.sleep(forTimeInterval: 0.55)
            XCTAssertThrowsError(try read(first.metadata))
            receiver.queue.sync { receiver.lastValidatedReport = receiver.now() }
            XCTAssertThrowsError(try prepared.observationFrame(binding, deadline: deadline))
            XCTAssertThrowsError(try prepared.guardFrame(context: context, source: first.metadata,
                                                         identity: identity, deadline: deadline))
            var mismatch = first.metadata
            mismatch["frameHash"] = "different"
            XCTAssertThrowsError(try read(mismatch))
            let same = try read(first.metadata)
            XCTAssertNotNil(same.metadata["idleTapCheckedAt"])
            XCTAssertEqual(same.metadata["captureStartedUptime"] as? Double,
                           first.metadata["captureStartedUptime"] as? Double)
            try prepared.verifyGuardFrame(same, deadline: deadline)
            let next = try guardTestFrame(receiver, send: send, sequence: 3)
            XCTAssertThrowsError(try prepared.verifyGuardFrame(same, deadline: deadline))
            Thread.sleep(forTimeInterval: 0.55)
            XCTAssertThrowsError(try read(first.metadata))
            receiver.queue.sync { receiver.lastValidatedReport = receiver.now() }
            let newer = try read(first.metadata)
            XCTAssertEqual(newer.metadata["previewFrameSequence"] as? Int, next.sequence)
            try prepared.verifyGuardFrame(newer, deadline: deadline)
            try detach()
            XCTAssertThrowsError(try prepared.verifyGuardFrame(newer, deadline: deadline))
        }
    }

    func testIdleTapRejectsStaleHeartbeatAndIncompletePacket() throws {
        try withStandalonePreview { _, _, receiver, _, _ in
            Thread.sleep(forTimeInterval: 0.55)
            receiver.queue.sync { receiver.lastValidatedReport = receiver.now() - 6 }
            XCTAssertNil(receiver.idleTapFrame())
            receiver.queue.sync { receiver.lastValidatedReport = receiver.now() }
            XCTAssertNotNil(receiver.idleTapFrame())
            let partial = Data([0x80, 100, 0, 2, 0, 0, 0, 2, 0, 0, 0, 123, 40, 1, 1])
            receiver.snapshots?.receive(partial, at: receiver.now())
            XCTAssertNil(receiver.idleTapFrame())
            Thread.sleep(forTimeInterval: 0.05)
            XCTAssertNil(receiver.idleTapFrame())
        }
    }

    private func report(_ sent: UInt32, to receiver: NativeRTPReceiver) {
        var bytes: [UInt8] = [128, 200, 0, 6, 0, 0, 0, 123]
        bytes += [UInt8](repeating: 0, count: 12)
        withUnsafeBytes(of: sent.bigEndian) { bytes.append(contentsOf: $0) }
        bytes += [0, 0, 0, 0]
        receiver.queue.sync { receiver.receiveReport(bytes, count: bytes.count, expectedSSRC: 123) }
    }

    func testIdleTapRejectsMissingSenderPacketsUntilVideoResumes() throws {
        try withStandalonePreview { _, _, receiver, send, _ in
            Thread.sleep(forTimeInterval: 0.55)
            report(1, to: receiver)
            XCTAssertNotNil(receiver.idleTapFrame())
            report(2, to: receiver)
            report(2, to: receiver)
            XCTAssertNil(receiver.idleTapFrame())
            _ = try guardTestFrame(receiver, send: send, sequence: 2)
            Thread.sleep(forTimeInterval: 0.55)
            report(2, to: receiver)
            XCTAssertNotNil(receiver.idleTapFrame())
        }
    }

    func testIdleTapRejectsPartialProgressAndLateTailUntilCaughtUp() throws {
        try withStandalonePreview { _, _, receiver, send, _ in
            report(1, to: receiver)
            _ = try guardTestFrame(receiver, send: send, sequence: 2)
            Thread.sleep(forTimeInterval: 0.55)
            report(3, to: receiver)
            report(3, to: receiver)
            XCTAssertNil(receiver.idleTapFrame())
            _ = try guardTestFrame(receiver, send: send, sequence: 3)
            Thread.sleep(forTimeInterval: 0.55)
            report(4, to: receiver)
            XCTAssertNil(receiver.idleTapFrame(), "Packet 3 does not account for packet 4")
            report(3, to: receiver)
            XCTAssertNil(receiver.idleTapFrame(), "A late report cannot erase the gap")
            send(5) // Packet 4 was lost. The first unit after a sequence gap is discarded.
            _ = try guardTestFrame(receiver, send: send, sequence: 6)
            Thread.sleep(forTimeInterval: 0.55)
            report(6, to: receiver)
            XCTAssertEqual(receiver.idleTapFrame()?.timestamp, 6)
        }
    }

    func testIdleTapIgnoresReorderedSenderCount() throws {
        try withStandalonePreview { _, _, receiver, send, _ in
            report(1, to: receiver)
            _ = try guardTestFrame(receiver, send: send, sequence: 2)
            Thread.sleep(forTimeInterval: 0.55)
            report(2, to: receiver)
            XCTAssertNotNil(receiver.idleTapFrame())
            let heartbeat = receiver.queue.sync { receiver.lastValidatedReport }
            report(1, to: receiver)
            XCTAssertEqual(receiver.queue.sync { receiver.lastValidatedReport }, heartbeat)
            XCTAssertNotNil(receiver.idleTapFrame())
            report(2, to: receiver)
            XCTAssertNotNil(receiver.idleTapFrame())
        }
    }

    func testIdleTapTracksArbitraryStartAndWrappedSenderProgress() {
        var progress = NativeRTPSenderProgress()
        XCTAssertTrue(progress.accept(sent: .max - 1, receivedThrough: 65_535, idle: false))
        XCTAssertTrue(progress.accept(sent: 0, receivedThrough: 65_536, idle: true))
        XCTAssertFalse(progress.confirmIdle(receivedThrough: 65_536))
        XCTAssertFalse(progress.accept(sent: .max, receivedThrough: 65_536, idle: true))
        XCTAssertFalse(progress.confirmIdle(receivedThrough: 65_536))
        XCTAssertTrue(progress.confirmIdle(receivedThrough: 65_537))
        XCTAssertTrue(progress.accept(sent: 1, receivedThrough: 65_539, idle: false))
        XCTAssertTrue(progress.accept(sent: 2, receivedThrough: 65_539, idle: true))
        XCTAssertTrue(progress.confirmIdle(receivedThrough: 65_539))
    }

    func testIdleTapTracksReportsBeforeFirstVideoAndClearsOnlySurplus() {
        var progress = NativeRTPSenderProgress()
        XCTAssertTrue(progress.accept(sent: 10, receivedThrough: 0, idle: false))
        XCTAssertTrue(progress.accept(sent: 12, receivedThrough: 1, idle: true))
        XCTAssertFalse(progress.confirmIdle(receivedThrough: 1))
        XCTAssertTrue(progress.accept(sent: 12, receivedThrough: 3, idle: true))
        XCTAssertTrue(progress.accept(sent: 13, receivedThrough: 3, idle: true))
        XCTAssertFalse(progress.confirmIdle(receivedThrough: 3))
        XCTAssertTrue(progress.confirmIdle(receivedThrough: 5))
        XCTAssertTrue(progress.accept(sent: 14, receivedThrough: 5, idle: false))
        XCTAssertFalse(progress.confirmIdle(receivedThrough: 5))
    }

    func testIdleTapRejectsSenderGapBetweenExportAndDispatch() throws {
        try withStandalonePreview { preview, prepared, receiver, send, _ in
            let identity = ("fixture", "session"), deadline = ProcessInfo.processInfo.systemUptime + 5
            let binding = try prepared.observationBinding(identity: identity, deadline: deadline)
            report(100, to: receiver)
            let source = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            Thread.sleep(forTimeInterval: 0.55)
            report(101, to: receiver)
            let frame = try prepared.guardFrame(context: previewDisplay(backlight: "activeOn").context,
                source: source.metadata, identity: identity, deadline: deadline, allowIdle: true)
            try prepared.verifyGuardFrame(frame, deadline: deadline)
            report(102, to: receiver)
            XCTAssertThrowsError(try prepared.verifyGuardFrame(frame, deadline: deadline))
        }
    }

    func testIdleTapRejectsReducedResolution() throws {
        try withStandalonePreview { _, _, receiver, send, _ in
            _ = try guardTestFrame(receiver, send: send, sequence: 2)
            _ = try guardTestFrame(receiver, send: send, sequence: 3)
            _ = try guardTestFrame(receiver, send: send, sequence: 4, includeReduced: true)
            Thread.sleep(forTimeInterval: 0.55)
            receiver.queue.sync { receiver.lastValidatedReport = receiver.now() }
            XCTAssertNil(receiver.idleTapFrame())
        }
    }
}
