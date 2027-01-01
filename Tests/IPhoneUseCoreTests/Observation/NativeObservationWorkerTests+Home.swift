import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeObservationWorkerTests {
    func testHomeReleasesOnlyOldAXAndPreparesNewGenerationWithoutCapturing() throws {
        let startup = "assert sys.argv[sys.argv.index('--kind')+1] == ('ax' if first else 'ax-handshake')"
        let close = "emit({'event':'closed','cleanup':{'connectionClosed':True,'tunnelClosed':True,"
            + "'subscriptionStopAcknowledged':not first}}); break"
        let worker = try worker(startup: startup, closeBehavior: close)
        try worker.prewarm()
        let old = try worker.read(cancelled: { false })
        let lease = try XCTUnwrap(old["connectionLease"] as? [String: String])
        let released = try worker.releaseBeforeHome()
        XCTAssertEqual(released["previousGeneration"] as? String, lease["generation"])
        let cleanup = try XCTUnwrap(released["cleanup"] as? [String: Bool])
        XCTAssertEqual(cleanup, ["connectionClosed": true, "tunnelClosed": true,
                                 "processExited": true, "subscriptionStopAcknowledged": false])
        XCTAssertNil(worker.homeReleaseFailure)
        XCTAssertTrue(try worker.releaseBeforeHome().isEmpty)
        let releasedLease = try XCTUnwrap(lease["generation"])
        XCTAssertThrowsError(try worker.readCandidates(lease: releasedLease, scoped: true, cancelled: { false }))
        try worker.prewarm(afterHome: true)
        let fresh = try worker.read(cancelled: { false })
        let next = try XCTUnwrap(fresh["connectionLease"] as? [String: String])
        XCTAssertNotEqual(next["generation"], lease["generation"])
        XCTAssertEqual(fresh["count"] as? Int, 1)
        let second = try worker.releaseBeforeHome()
        XCTAssertEqual(second["previousGeneration"] as? String, next["generation"])
        XCTAssertEqual((second["cleanup"] as? [String: Bool])?["subscriptionStopAcknowledged"], true)
        XCTAssertEqual(worker.close()["subscriptionStopAcknowledged"] as? Bool, false)
    }

    func testHomeRejectsUnconfirmedReleaseEvenAfterReplacement() throws {
        for fields in ["'connectionClosed':False,'tunnelClosed':True", "'connectionClosed':True",
                       "'connectionClosed':1,'tunnelClosed':True", "'connectionClosed':True,'tunnelClosed':False"] {
            let worker = try worker(closeBehavior: "if first: emit({'event':'closed','cleanup':{\(fields)}}); break")
            try worker.prewarm()
            XCTAssertThrowsError(try worker.releaseBeforeHome()) { error in
                XCTAssertEqual((error as? IPhoneUseError)?.code, "ax_release_uncertain")
            }
            XCTAssertThrowsError(try worker.releaseBeforeHome())
            let first = try worker.read(cancelled: { false })
            XCTAssertThrowsError(try worker.releaseBeforeHome())
            let second = try worker.read(cancelled: { false })
            XCTAssertEqual(second["count"] as? Int, 2)
            XCTAssertEqual(first["pid"] as? Int, second["pid"] as? Int)
        }
    }

    func testHomeRejectsClosureForAnotherGeneration() throws {
        let close = "generation='retired'; emit({'event':'closed','cleanup':"
            + "{'connectionClosed':True,'tunnelClosed':True}}); break"
        let worker = try worker(closeBehavior: close)
        try worker.prewarm()
        XCTAssertThrowsError(try worker.releaseBeforeHome())
        XCTAssertEqual(worker.close()["connectionClosed"] as? Bool, false)
    }

    func testDelayedHomeWarmupCannotRetireAConnectionAlreadyOpenedByRead() throws {
        let worker = try worker(startup: "assert sys.argv[sys.argv.index('--kind')+1] == 'ax'")
        try worker.prewarm()
        _ = try worker.releaseBeforeHome()
        let first = try worker.read(cancelled: { false })
        try worker.prewarm(afterHome: true)
        XCTAssertThrowsError(try worker.prewarm(afterHome: true, cancelled: { true }))
        let second = try worker.read(cancelled: { false })
        XCTAssertEqual(first["pid"] as? Int, second["pid"] as? Int)
        XCTAssertEqual(second["count"] as? Int, 2)
        _ = worker.close()
        XCTAssertThrowsError(try worker.prewarm(afterHome: true))
    }

    func testFailedHomeHandshakeLeavesReadOnlyRecoveryAvailable() throws {
        let startup = "if sys.argv[sys.argv.index('--kind')+1] == 'ax-handshake': "
            + "emit({'event':'closed','error':'disconnected','errorKind':'connection',"
            + "'cleanup':{'connectionClosed':True,'tunnelClosed':True}}); sys.exit(1)"
        let worker = try worker(startup: startup)
        try worker.prewarm()
        _ = try worker.releaseBeforeHome()
        XCTAssertThrowsError(try worker.prewarm(afterHome: true))
        let result = try worker.read(cancelled: { false })
        XCTAssertEqual(result["count"] as? Int, 1)
        XCTAssertNotNil((result["axReadDiagnostics"] as? [String: Any])?["prewarmFailure"])
        XCTAssertEqual(worker.close()["connectionClosed"] as? Bool, true)
    }

    func testHomeNeverRetiresScreenshotWorker() throws {
        let worker = try worker(kind: "screenshot")
        try worker.prewarm()
        let lease = try XCTUnwrap(worker.inputStateGeneration)
        XCTAssertThrowsError(try worker.releaseBeforeHome())
        XCTAssertThrowsError(try worker.prewarm(afterHome: true))
        XCTAssertEqual(worker.inputStateGeneration, lease)
    }
}
