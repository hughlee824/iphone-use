import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeObservationWorkerTests {
    func testFocusReadWaitsForOneFrameBeforeCheckingResponder() throws {
        let worker = try worker(behavior: """
            if command.get('focusFrame'):
                assert command['focusPoint'] == {'x':12, 'y':34}
                emit({'event':'focusFrame','id':command['id']})
                ack = json.loads(sys.stdin.readline())
                assert ack == {'generation':generation,'id':command['id'],'op':'focusReady'}
                emit({'event':'result','id':command['id'],
                      'value':{'deviceID':device,'textResponder':'second'}})
                continue
            """.replacingOccurrences(of: "\n", with: "\n    "))
        try worker.prewarm()
        var samples = 0
        let result = try worker.readFocus(point: CGPoint(x: 12, y: 34), frame: { samples += 1 }, cancelled: { false })
        XCTAssertEqual(samples, 1)
        XCTAssertEqual(result["textResponder"] as? String, "second")
        let next = try worker.read(cancelled: { false })
        XCTAssertEqual(next["count"] as? Int, 2)
    }

    func testMissingOrMismatchedFocusFrameRequestCannotPublishOrRetry() throws {
        for behavior in ["pass", "emit({'event':'focusFrame','id':'wrong'})",
                         "print(json.dumps(dict(event='focusFrame',generation='old',id=command['id'])),flush=True)"] {
            let worker = try worker(behavior: behavior)
            try worker.prewarm()
            XCTAssertThrowsError(try worker.readFocus(point: nil, frame: { XCTFail("Unbound request") },
                                                      cancelled: { false }))
            XCTAssertThrowsError(try worker.readFocus(point: nil, frame: { XCTFail("Retired worker") },
                                                      cancelled: { false }))
        }
    }

    func testFrameFailureAbortsFocusReadAndReleasesWorker() throws {
        let worker = try worker(behavior: """
            emit({'event':'focusFrame','id':command['id']})
            continue
            """.replacingOccurrences(of: "\n", with: "\n    "))
        try worker.prewarm()
        var samples = 0
        XCTAssertThrowsError(try worker.readFocus(point: nil, frame: {
            samples += 1
            throw NativeInputFrames.stale
        }, cancelled: { false }))
        XCTAssertEqual(samples, 1)
        let cleanup = worker.close()
        XCTAssertEqual(cleanup["processExited"] as? Bool, true)
        XCTAssertEqual(cleanup["connectionClosed"] as? Bool, true)
    }
}
