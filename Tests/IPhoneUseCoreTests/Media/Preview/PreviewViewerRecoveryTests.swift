import XCTest
@testable import IPhoneUseCore

final class PreviewViewerRecoveryTests: XCTestCase {
    func testStartupRequiresHostStillHoldingPipeWhenFirstFrameArrives() throws {
        let pipe = Pipe()
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        XCTAssertTrue(PreviewViewerAccess.hostPresent(descriptor))
        try pipe.fileHandleForWriting.close()
        XCTAssertFalse(PreviewViewerAccess.hostPresent(descriptor))
        try pipe.fileHandleForReading.close()
    }

    func testVideoAndGestureLeaseAndBindingFailuresAreDistinctFromTransientErrors() throws {
        let lease = UUID()
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/frame"))
        func validate(_ status: Int, token: UUID? = nil, binding: String = "current") throws {
            var headers = ["X-Preview-Generation": binding]
            headers["X-Preview-Viewer-Lease"] = token?.uuidString
            let http = try XCTUnwrap(HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil,
                                                   headerFields: headers))
            try PreviewViewerAccess.validate(http, lease: lease, generation: "current")
        }
        try validate(200, token: lease)
        for code in [403, 404, 200] {
            XCTAssertThrowsError(try validate(code)) { XCTAssertEqual($0 as? PreviewViewerAccess, .ended) }
        }
        XCTAssertThrowsError(try validate(200, token: UUID())) { XCTAssertEqual($0 as? PreviewViewerAccess, .ended) }
        for code in [409, 200] {
            XCTAssertThrowsError(try validate(code, token: lease, binding: "old")) {
                XCTAssertEqual($0 as? PreviewViewerAccess, .rebind)
            }
        }
        XCTAssertThrowsError(try validate(503)) { XCTAssertNil($0 as? PreviewViewerAccess) }
    }

    func testRetriesAreBoundedAndOnlyPlaybackResetsTheBudget() {
        var retry = PreviewViewerRecovery()
        for expected in [150, 300, 600, 1200, 1200, 1200, 1200, 1200, 1200] {
            XCTAssertEqual(retry.failed(), .milliseconds(expected))
        }
        XCTAssertNil(retry.failed())
        retry.recovered()
        XCTAssertEqual(retry.failures, 0)
        XCTAssertEqual(retry.failed(), .milliseconds(150))
    }

    private func response(_ status: Int = 200, generation: String = "active") throws -> HTTPURLResponse {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/gestures"))
        return try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [
            "Content-Type": "application/json", "X-Preview-Generation": generation
        ]))
    }

    private func batch(_ sequence: Int, _ events: [Int]) throws -> Data {
        let list: [[String: Any]] = events.map { number in
            ["sequence": number, "kind": "tap", "rotation": "rot0",
             "aspect": 0.46, "paths": [[[0.5, 0.5], [0.5, 0.5]]]]
        }
        return try JSONSerialization.data(withJSONObject: ["sequence": sequence, "events": list])
    }

    func testFreshGestureCursorSkipsHiddenHistoryAndAcceptsNextEvent() throws {
        let reply = try response()
        var cursor = PreviewGestureCursor()
        let history = try batch(9, [7, 8, 9])
        XCTAssertTrue(try cursor.consume(history, response: reply, generation: "active").isEmpty)
        XCTAssertEqual(cursor.sequence, 9)
        XCTAssertThrowsError(try cursor.consume(history, response: reply, generation: "active"))
        let next = try cursor.consume(batch(10, [10]), response: reply, generation: "active")
        XCTAssertEqual(next.map(\.kind), ["tap"])
    }

    func testGestureRecoveryKeepsCursorAndDoesNotReplay() throws {
        var cursor = PreviewGestureCursor()
        let reply = try response()
        XCTAssertTrue(try cursor.consume(batch(3, [3]), response: reply, generation: "active").isEmpty)
        let valid = try batch(4, [4])
        for error in try [response(503), response(generation: "other")] {
            XCTAssertThrowsError(try cursor.consume(valid, response: error, generation: "active"))
        }
        for invalid in try [
            Data("{".utf8), Data(#"{"sequence":true,"events":[]}"#.utf8),
            batch(2, []), batch(4, [3]), batch(4, [5]), batch(5, [5, 4]), batch(4, [4, 4])
        ] {
            XCTAssertThrowsError(try cursor.consume(invalid, response: reply, generation: "active"))
            XCTAssertEqual(cursor.sequence, 3)
        }
        XCTAssertEqual(try cursor.consume(valid, response: reply, generation: "active").map(\.kind), ["tap"])
        XCTAssertEqual(cursor.sequence, 4)
        XCTAssertThrowsError(try cursor.consume(valid, response: reply, generation: "active"))
        XCTAssertTrue(try cursor.consume(batch(4, []), response: reply, generation: "active").isEmpty)
    }
}
