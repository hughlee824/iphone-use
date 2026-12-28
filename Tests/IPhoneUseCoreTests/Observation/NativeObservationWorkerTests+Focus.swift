import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeObservationWorkerTests {
    func testTapPointReadsOnlyOnTheExistingDeviceAndAXLease() throws {
        let worker = try worker(behavior: """
            if command['op'] == 'tapPoint':
                assert command['point'] == {'x':12.5, 'y':34}
                assert 'focusFrame' not in command and 'focusPoint' not in command
                emit({'event':'result','id':command['id'],
                      'value':{'deviceID':device,'tapHit':{'objectID':'8'}}})
                continue
            """.replacingOccurrences(of: "\n", with: "\n    "))
        let reader = AXPReader(persistent: worker)
        let point = CGPoint(x: 12.5, y: 34)
        XCTAssertThrowsError(try reader.readTapPoint(device: "test", point: point, cancelled: { false }))
        try worker.prewarm()
        XCTAssertThrowsError(try reader.readTapPoint(device: "other", point: point, cancelled: { false }))
        XCTAssertThrowsError(try reader.readTapPoint(device: "test", point: point, cancelled: { true }))
        XCTAssertThrowsError(try worker.readTapPoint(CGPoint(x: CGFloat.nan, y: 34), cancelled: { false }))
        let hit = try reader.readTapPoint(device: "test", point: point, cancelled: { false })
        XCTAssertEqual((hit["tapHit"] as? [String: String])?["objectID"], "8")
        let tree = try worker.read(cancelled: { false })
        XCTAssertEqual(tree["count"] as? Int, 2)
        let lhs = try XCTUnwrap(hit["connectionLease"] as? [String: String])
        let rhs = try XCTUnwrap(tree["connectionLease"] as? [String: String])
        XCTAssertEqual(lhs["generation"], rhs["generation"])
        XCTAssertNotEqual(lhs["requestID"], rhs["requestID"])
    }

    func testStaleTapPointResponseRetiresLeaseWithoutRetry() throws {
        let worker = try worker(behavior: "if first: command['id']='old-id'")
        try worker.prewarm()
        XCTAssertThrowsError(try worker.readTapPoint(.zero, cancelled: { false }))
        XCTAssertThrowsError(try worker.readTapPoint(.zero, cancelled: { false }))
        XCTAssertEqual(try worker.read(cancelled: { false })["count"] as? Int, 1)
    }

    func testFocusReadWaitsForOneFrameBeforeCheckingResponder() throws {
        let worker = try worker(behavior: """
            if command.get('focusFrame'):
                assert 'confirmEditor' not in command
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

    func testBatchConfirmationStaysOnExistingFocusRequestAndDoesNotLeakToNextRead() throws {
        let worker = try worker(behavior: """
            if command.get('focusFrame'):
                assert command.get('confirmEditor') is True and 'focusPoint' not in command
                emit({'event':'focusFrame','id':command['id']})
                ack = json.loads(sys.stdin.readline())
                assert ack == {'generation':generation,'id':command['id'],'op':'focusReady'}
                emit({'event':'result','id':command['id'],'value':{'deviceID':device,'editorConfirmed':True}})
                continue
            assert 'confirmEditor' not in command
            """.replacingOccurrences(of: "\n", with: "\n    "))
        try worker.prewarm()
        let reader = AXPReader(persistent: worker)
        let reply = try reader.readFocus(device: "test", point: nil, confirmEditor: true,
                                         frame: {}, cancelled: { false })
        XCTAssertEqual(reply["editorConfirmed"] as? Bool, true)
        let next = try worker.read(cancelled: { false })
        XCTAssertNil(next["editorConfirmed"])
        XCTAssertEqual(next["count"] as? Int, 2)
    }

    func testSelectiveFocusPreservesTheFinalEditorConfirmationAndLease() throws {
        let worker = try worker(behavior: """
            if command.get('focusFrame'):
                assert command['confirmEditor'] is True and command['axDemand'] == 'editor'
                emit({'event':'focusFrame','id':command['id']})
                assert json.loads(sys.stdin.readline())['op'] == 'focusReady'
                emit({'event':'result','id':command['id'],'value':{'deviceID':device,'editorConfirmed':True}})
                continue
            assert 'confirmEditor' not in command and 'axDemand' not in command
            """.replacingOccurrences(of: "\n", with: "\n    "))
        try worker.prewarm()
        let first = try worker.read(cancelled: { false })
        let bound = try XCTUnwrap(first["connectionLease"] as? [String: String])
        let lease = try XCTUnwrap(bound["generation"])
        XCTAssertThrowsError(try worker.readFocus(point: nil, confirmEditor: true, editorLease: "other",
                                                  frame: { XCTFail("stale lease") }, cancelled: { false }))
        let response = try worker.readFocus(point: nil, confirmEditor: true, editorLease: lease,
                                             frame: {}, cancelled: { false })
        XCTAssertEqual(response["editorConfirmed"] as? Bool, true)
        let fresh = try worker.read(cancelled: { false })
        XCTAssertEqual(fresh["count"] as? Int, 3)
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
