import XCTest
@testable import IPhoneUseCore

final class ObservationWorkerEventTests: XCTestCase {
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func testWorkerWaitRequiresCompleteFrameAndDoesNotConsumeIt() throws {
        let output = ObservationWorkerOutput()
        output.append(Data("{".utf8))
        let deadline = now + 0.01
        output.waitForOutput(until: deadline)
        XCTAssertGreaterThanOrEqual(now, deadline - 0.001)
        XCTAssertNil(try output.next())
        DispatchQueue.global().async { output.append(Data("}\n{}\n".utf8)) }
        output.waitForOutput(until: now + 2)
        XCTAssertNotNil(try output.next())
        output.waitForOutput(until: now + 2)
        XCTAssertNotNil(try output.next())
        XCTAssertNil(try output.next())
    }

    func testWorkerWaitWakesForClosedAndMalformedStreams() {
        for partial in [false, true] {
            let output = ObservationWorkerOutput()
            DispatchQueue.global().async {
                if partial { output.append(Data("{".utf8)) }
                output.finish()
            }
            let deadline = now + 2
            output.waitForOutput(until: deadline)
            XCTAssertLessThan(now, deadline)
            XCTAssertThrowsError(try output.next()) {
                let expected = partial ? "observation_worker_invalid" : "observation_worker_closed"
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, expected)
            }
        }
    }
}
