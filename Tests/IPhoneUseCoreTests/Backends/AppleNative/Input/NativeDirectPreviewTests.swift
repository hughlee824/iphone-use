import XCTest
@testable import IPhoneUseCore

// Feed the host's real dispatch result straight to the post-action sampler.
// No synthetic comparison, focus or screen guard is supplied.
extension NativeHIDDisconnectTests {
    func testDirectTapProjectsReleaseIntoPreviewWithoutTakingAComparison() throws {
        try checkPostActionPreview(.tap, fields: ["reference": "o1", "x": 100, "y": 200])
    }

    func testDirectSwipeProjectsReleaseIntoReadingPreviewWithoutTakingAComparison() throws {
        try checkPostActionPreview(.swipe, fields: [
            "reference": "o1", "fromX": 110, "fromY": 540, "toX": 110, "toY": 302
        ])
    }

    private func checkPostActionPreview(_ kind: PreviewActionKind, fields: TaskReply) throws {
        let host = try makeHost()
        let reply = try run(host, kind.rawValue, fields: fields)
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertEqual(facts["dispatchBasis"] as? String, "direct")
        XCTAssertEqual(facts["preInputCaptures"] as? Int, 0)
        XCTAssertEqual((facts["preInputChecks"] as? [TaskReply])?.count, 0)
        XCTAssertEqual(facts["transportStatus"] as? String, "sent")
        XCTAssertEqual(facts["contactReleaseQueued"] as? Bool, true)
        let count = channel.reports.count
        let request = try XCTUnwrap(PreviewTapRequest(actionResult: facts, rotation: "rot0",
            context: screenTestContext(), ignoring: nil, kind: kind, reading: kind == .swipe))
        XCTAssertEqual(request.release, try XCTUnwrap(facts["hostCompletedUptime"] as? Double))
        XCTAssertEqual(request.motionBaselineBefore, facts["hostStartedUptime"] as? Double)
        XCTAssertEqual(request.reading == true, kind == .swipe)
        XCTAssertTrue(request.validFloor)
        XCTAssertEqual(channel.reports.count, count)
    }
}
