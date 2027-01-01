import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests: ObservationWorkerFixture {
    private func candidateWorker(_ interruption: String) throws -> NativeObservationWorker {
        var value = payload()
        value["deviceID"] = "test"
        value.removeValue(forKey: "cleanup")
        let fixture = try XCTUnwrap(String(data: jsonData(value), encoding: .utf8))
        return try worker(behavior: """
            result = dict(event='result', id=command['id'], value=json.loads(r'\(fixture)'))
            \(interruption)
            emit(result)
            continue
            """.replacingOccurrences(of: "\n", with: "\n    "))
    }

    private func lease(_ worker: NativeObservationWorker) throws -> String {
        let value = try worker.read(cancelled: { false })
        return try XCTUnwrap((value["connectionLease"] as? [String: String])?["generation"])
    }

    private func starts(_ worker: NativeObservationWorker) throws -> Int {
        let path = try XCTUnwrap(worker.arguments.last) + ".starts"
        return try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").count
    }

    func testCandidateProjectionStaysOnItsDeviceAndDoesNotLeakToOrdinaryReads() throws {
        let worker = try candidateWorker("""
            assert command['op'] == 'capture'
            assert command.get('axDemand') == ('keyboard' if count == 2 else None)
            """)
        let reader = AXPReader(persistent: worker)
        let original = try lease(worker)
        XCTAssertThrowsError(try reader.readCandidates(device: "other", lease: original, scoped: true,
                                                      cancelled: { false }))
        let keys = try reader.readCandidates(device: "test", lease: original, scoped: true, cancelled: { false })
        XCTAssertEqual(keys.lease, original)
        XCTAssertEqual(try lease(worker), original)
        XCTAssertEqual(try starts(worker), 1)
    }

    func testCandidateReadHandlesIdleExitOrConnectionFailureAndExpiresOldLease() throws {
        for idle in [true, false] {
            let reader = try candidateWorker("""
                if first and \(idle ? "count == 1" : "count == 2"):
                    if \(idle ? "True" : "False"): emit(result)
                    emit(dict(event='closed', error='private', errorKind='connection',
                              axFailure=dict(stage='ax.editor_confirmation', reason='dtx_reply_timeout'),
                              cleanup=dict(connectionClosed=True, tunnelClosed=True)))
                    break
                """)
            let original = try lease(reader)
            if idle { Thread.sleep(forTimeInterval: 0.2) }
            let sample = try reader.readCandidates(lease: original, scoped: true, cancelled: { false })
            XCTAssertNotEqual(sample.lease, original)
            let recovery = try XCTUnwrap(sample.recovery)
            if !idle {
                let failure = try XCTUnwrap(recovery["firstFailure"] as? TaskReply)
                XCTAssertEqual(failure["stage"] as? String, "ax.editor_confirmation")
                XCTAssertEqual(failure["reason"] as? String, "dtx_reply_timeout")
            }
            XCTAssertEqual((recovery["reconnect"] as? TaskReply)?["outcome"] as? String, "succeeded")
            XCTAssertThrowsError(try reader.readCandidates(lease: original, scoped: true, cancelled: { false }))
            XCTAssertThrowsError(try reader.readCandidates(lease: original, scoped: false, cancelled: { false }))
            let fresh = try reader.readCandidates(lease: sample.lease, scoped: false, cancelled: { false })
            XCTAssertEqual(fresh.lease, sample.lease)
            XCTAssertNil(fresh.recovery)
            XCTAssertEqual(try starts(reader), 2)
        }
    }

    func testCandidateReadStopsAtOneFailedReconnectAndPreservesBothErrors() throws {
        let reader = try candidateWorker("""
            if not first or count == 2:
                emit(dict(event='closed', error='private', errorKind='failure',
                          axFailure=dict(stage='ax.capture' if first else 'ax.keyboard_visibility'),
                          cleanup=dict(connectionClosed=True, tunnelClosed=True)))
                break
            """)
        let original = try lease(reader)
        do {
            _ = try reader.readCandidates(lease: original, scoped: true, cancelled: { false })
            XCTFail("Both workers closed before returning any candidates")
        } catch let failure as IPhoneUseError {
            let facts = try XCTUnwrap(failure.diagnostics["axReadDiagnostics"] as? TaskReply)
            XCTAssertEqual((facts["firstFailure"] as? TaskReply)?["stage"] as? String, "ax.capture")
            let retry = try XCTUnwrap(facts["reconnect"] as? TaskReply)
            XCTAssertEqual(retry["outcome"] as? String, "failed")
            XCTAssertEqual(retry["stage"] as? String, "ax.keyboard_visibility")
            XCTAssertFalse(String(describing: facts).contains("private"))
        }
        XCTAssertEqual(try starts(reader), 2)
    }

    func testNoCandidateRecoveryAcrossCancellationHomeOrWrongRequest() throws {
        let reader = try candidateWorker("if count == 2: result['id'] = 'old'")
        let original = try lease(reader)
        XCTAssertThrowsError(try reader.readCandidates(lease: original, scoped: true, cancelled: { true }))
        XCTAssertThrowsError(try reader.readCandidates(lease: original, scoped: true, cancelled: { false })) { error in
            XCTAssertEqual((error as? IPhoneUseError)?.code, "observation_worker_stale")
        }
        XCTAssertEqual(try starts(reader), 1)
        let current = try lease(reader)
        _ = try reader.releaseBeforeHome()
        XCTAssertThrowsError(try reader.readCandidates(lease: current, scoped: false, cancelled: { false }))
        XCTAssertEqual(try starts(reader), 2)
    }
}
