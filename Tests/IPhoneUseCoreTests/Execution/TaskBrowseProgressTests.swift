import XCTest
@testable import IPhoneUseCore

final class TaskBrowseProgressTests: XCTestCase {
    private func lines(_ subject: String, shift: CGFloat = 0, tick: String = "") -> [TaskLine] {
        var lines = [TaskLine]()
        for (index, text) in ["First", "Second", "Third", "Fourth"].enumerated() {
            let box = CGRect(x: 54, y: 210 + CGFloat(index) * 131 + shift, width: 190, height: 22)
            lines.append(TaskLine(text: subject + text, box: box))
        }
        if !tick.isEmpty {
            lines.append(TaskLine(text: tick, box: CGRect(x: 20, y: 290, width: 50, height: 20)))
        }
        return lines
    }

    func testStableRowsIgnoreMovingMediaButRespectTravelAndNewContent() {
        func sample(_ rows: [TaskLine], shade: UInt8) -> TaskBrowseProgress.View {
            let image = TaskVision(lines: rows, body: Data(repeating: shade, count: 240), header: Data(), height: 844)
            return TaskBrowseProgress.View(id: "view", image: image, labels: [])
        }
        let initial = sample(lines("Mesa", tick: "0:07"), shade: 0)
        XCTAssertTrue(sample(lines("Mesa", shift: 2, tick: "0:04"), shade: 255).matches(initial))
        XCTAssertFalse(sample(lines("Mesa", shift: 86), shade: 0).matches(initial))
        XCTAssertFalse(sample(lines("Prairie"), shade: 0).matches(initial))
        XCTAssertFalse(sample([], shade: 0).matches(initial))
        XCTAssertFalse(sample([], shade: 0).matches(sample([], shade: 0)))
    }

    func testOnlyDistributedStableTextureSupportsPartialTextMatches() {
        let body = (0..<240).map { UInt64($0 + 17) }
        var animated = body
        for index in 70..<170 { animated[index] = ~body[index] }
        XCTAssertTrue(TaskMotion.stableRegions(body, animated))
        for index in 0..<70 { animated[index] = ~body[index] }
        XCTAssertFalse(TaskMotion.stableRegions(body, animated))
        let blank = [UInt64](repeating: 0, count: 240)
        XCTAssertFalse(TaskMotion.stableRegions(blank, blank))
        XCTAssertFalse(TaskMotion.stableRegions([], []))
    }

    func testStationaryLookupChangesBandThenOffersDifferentRouteToTheSamePlanner() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Find an itinerary"])
        let lookup = try TaskStep(["op": "find", "text": "Schedule", "direction": "up", "limit": 11],
                                  continuous: true)
        let open = try TaskStep(["op": "navigate", "text": "Timetable"])
        planner.decisions = [TaskDecision(steps: [lookup, open], note: "", outcome: .act),
                             TaskDecision(steps: [open], note: "Use visible entry", outcome: .act),
                             TaskDecision(steps: [], note: "Friday", outcome: .answer, sources: ["o5"])]
        for index in 1...3 {
            let body = lines("Station ", tick: "0:0\(index)")
            let frame = host.frame(index, lines: body)
            host.replies.append(try host.reply(frame, source: index == 1 ? nil : "o\(index - 1)",
                                               facts: ["contactReleaseQueued": true]))
        }
        host.replies.append(try host.reply(host.frame(4, [TaskHarness.row("Timetable", 400)])))
        host.replies.append(try host.reply(host.frame(5, [TaskHarness.row("Friday", 250)]), source: "o4"))
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true, String(describing: result["error"]))
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe", "observe", "tap"])
        let feedback = try XCTUnwrap(planner.contexts.dropFirst().first)
        XCTAssertEqual((feedback["navigationFeedback"] as? TaskReply)?["reason"] as? String, "stationary")
        XCTAssertEqual((feedback["remaining"] as? [TaskReply])?.count, 2)
        XCTAssertEqual((feedback["completed"] as? [TaskReply])?.count, 0)
        XCTAssertEqual(feedback["readOnly"] as? Bool, false)
        let starts = host.fields.compactMap { $0["fromY"] as? CGFloat }
        XCTAssertEqual(Set(starts).count, 2)
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
        XCTAssertNil(result["stopReason"])
    }

    func testRevisitedBodyYieldsWithoutAssumingAbsence() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Review sites"])
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["reading": "document", "limit": 10])
        })
        for (offset, name) in ["A", "B", "A"].enumerated() {
            let frame = host.frame(offset + 1, lines: lines(name))
            host.replies.append(try host.reply(frame, source: offset == 0 ? nil : "o\(offset)",
                                               facts: ["contactReleaseQueued": true]))
        }
        host.replies.append(try host.reply(host.frame(4, [TaskHarness.row("AFirst", 210)])))
        planner.decisions = [TaskDecision(steps: [], note: "AFirst", outcome: .answer, sources: ["o1"])]
        let report = try host.continuous(control, planner: planner)
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe", "observe"])
        let event = try XCTUnwrap((report["navigationEvents"] as? [TaskReply])?.first)
        XCTAssertEqual(event["reason"] as? String, "revisited")
        XCTAssertEqual(event["earlierView"] as? String, "o1")
        XCTAssertEqual(event["observation"] as? String, "o3")
        XCTAssertNil(planner.contexts.first?["obstacle"])
    }
}
