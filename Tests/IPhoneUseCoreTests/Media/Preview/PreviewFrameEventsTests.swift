import XCTest
@testable import IPhoneUseCore

final class PreviewFrameEventsTests: XCTestCase {
    private let events = PreviewFrameEvents()
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func testEventDuringReadCannotBeLostAndEarlierFramesAreCoalesced() {
        var reads = 0
        let selected: Int? = events.wait(until: now + 1) { _ in
            reads += 1
            if reads == 1 {
                events.notify()
                events.notify()
                return nil
            }
            return 3
        }
        XCTAssertEqual(selected, 3)
        XCTAssertEqual(reads, 2)
    }

    func testNoPollingOnQuietStreamAndNoReusingAnEarlierNotification() {
        events.notify()
        var reads = 0
        let selected: Int? = events.wait(until: now + 0.04) { _ in
            reads += 1
            return nil
        }
        XCTAssertNil(selected)
        XCTAssertEqual(reads, 1)
        XCTAssertNil(events.wait(until: now - 1) { _ -> Int? in
            XCTFail("Expired reader ran")
            return 1
        })
    }

    func testIdleBoundaryRechecksTheProofWithoutNeedingAnotherFrame() {
        var reads = 0
        let time = now + 0.01
        let selected: Bool? = events.wait(until: now + 1) { wakeAt in
            reads += 1
            if reads == 1 {
                wakeAt = time
                return nil
            }
            return now >= time
        }
        XCTAssertEqual(selected, true)
        XCTAssertEqual(reads, 2)
    }

    func testReplacementWakesReaderAndRequiresCurrentBinding() {
        var reads = 0
        XCTAssertThrowsError(try events.wait(until: now + 1) { _ -> Int? in
            reads += 1
            guard reads == 1 else { throw PreviewInputFailure.binding }
            let snapshot = NativeVideoSnapshot(decode: { _ in nil }, resetDecoder: {})
            DispatchQueue.global().async { [events] in events.replace(snapshot, with: nil) }
            return nil
        }) { XCTAssertEqual($0 as? PreviewInputFailure, .binding) }
        XCTAssertEqual(reads, 2)
    }
}
