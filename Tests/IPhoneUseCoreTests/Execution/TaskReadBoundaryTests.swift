import XCTest
@testable import IPhoneUseCore

final class TaskReadBoundaryTests: XCTestCase {
    // Deterministic nonperiodic lines. Each viewport overlaps the last.
    private let document: [UInt64] = {
        var value: UInt64 = 1
        return (0..<900).map { _ in
            value = value &* 6_364_136_223_846_793_005 &+ 1
            return value
        }
    }()

    private func image(_ offset: Int, thumb: Double? = nil) -> TaskVision {
        let tone = UInt8(truncatingIfNeeded: offset * 11)
        var result = TaskVision(lines: [], body: Data([tone]), header: Data([40, 230]), height: 844)
        result.edges = Array(document[offset..<(offset + 240)])
        if let thumb { result.scrollIndicator = TaskScrollIndicator(top: thumb - 0.14, bottom: thumb, trailing: true) }
        return result
    }

    func testShortTailOnlyPausesAfterDirectionalProgress() {
        var boundary = TaskReadBoundary()
        let first = image(0)
        let next = image(145)
        let near = image(290, thumb: 0.85)
        let tail = image(324, thumb: 0.88)
        XCTAssertNil(boundary.scan(first, next, upward: false))
        XCTAssertNil(boundary.scan(next, near, upward: false))
        XCTAssertNil(boundary.scan(near, near, upward: false))
        XCTAssertNil(boundary.scan(near, tail, upward: true))
        XCTAssertNil(boundary.scan(near, image(324, thumb: 0.53), upward: false))
        XCTAssertEqual(boundary.scan(near, tail, upward: false), "short_scroll_at_edge")
    }

    func testShortMotionAfterLongSwipesCanPauseWithoutRecognizedText() {
        var boundary = TaskReadBoundary()
        XCTAssertNil(boundary.scan(image(0), image(14), upward: false))
        XCTAssertNil(boundary.scan(image(14), image(149), upward: false))
        XCTAssertNil(boundary.scan(image(149), image(300), upward: false))
        var changed = image(318)
        changed.textAvailable = false
        XCTAssertEqual(boundary.scan(image(300), changed, upward: false), "short_scroll")
        changed.textAvailable = true
        XCTAssertEqual(boundary.scan(image(300), changed, upward: false), "short_scroll")
    }

    func testIndicatorNeedsAContinuousStripAndHandlesBothSides() throws {
        for trailing in [true, false] {
            var bytes = Data(repeating: 245, count: 240 * 30)
            XCTAssertNil(TaskScrollIndicator.detect(bytes, rows: 240, trailing: trailing))
            for row in 184..<220 {
                for column in 3...5 {
                    let start = row * 30 + (trailing ? 9 - column : column) * 3
                    for channel in 0..<3 { bytes[start + channel] = 173 }
                }
            }
            let bar = try XCTUnwrap(TaskScrollIndicator.detect(bytes, rows: 240, trailing: trailing))
            XCTAssertEqual(bar.bottom, 219.0 / 240, accuracy: 0.001)
            XCTAssertFalse(bar.nearEnd(after: bar, upward: true))
            XCTAssertNil(TaskScrollIndicator.detect(Data(), rows: 240, trailing: trailing))
        }
    }

    func testCoveredTailDoesNotDispatchProbeOrFetchAnotherTreeToAnswer() throws {
        let host = try TaskHarness()
        let planner = TaskPlannerStub()
        let controller = try reader()
        controller.standalone = true
        for (index, offset) in [0, 145, 290, 304].enumerated() {
            let frame = host.frame(index + 1)
            host.images[Data([UInt8(index + 1)])]?.edges = image(offset).edges
            host.replies.append(try host.reply(frame, source: index == 0 ? nil : "o\(index)"))
        }
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o4"])]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, false)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe", "swipe"])
        let coverage = try XCTUnwrap(planner.contexts.last?["reading"] as? [TaskReply])
        XCTAssertEqual(coverage.last?["pausedFor"] as? String, "short_scroll")
    }

    func testShortScrollReturnsQueuedWorkToPlannerWithoutAnExecutionError() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the catalog"])
        let scan = try TaskStep(["op": "read", "limit": 7], continuous: true)
        let next = try TaskStep(["op": "navigate", "text": "Next"])
        planner.decisions = [TaskDecision(steps: [scan, next], note: "", outcome: .act),
                             TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o4"])]
        for (index, offset) in [0, 145, 290, 304].enumerated() {
            let frame = host.frame(index + 1)
            host.images[Data([UInt8(index + 1)])]?.edges = image(offset).edges
            host.replies.append(try host.reply(frame, source: index == 0 ? nil : "o\(index)"))
        }
        host.replies.append(try host.reply(host.frame(5)))
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        let review = try XCTUnwrap(planner.contexts.last)
        XCTAssertEqual((review["navigationFeedback"] as? TaskReply)?["reason"] as? String, "short_scroll")
        XCTAssertEqual((review["remaining"] as? [TaskReply])?.count, 2)
        XCTAssertNil(review["obstacle"])
        XCTAssertFalse(host.calls.contains("tap"))
    }

    private func reader(limit: Int = 7) throws -> TaskController {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the catalog"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["reading": "document", "terms": ["Missing"], "limit": limit])
        })
        return controller
    }

    func testMovingDocumentDoesNotNeedAStationaryToolbarOrFinalTree() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read two screens"])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["reading": "document", "limit": 2])
        })
        for (index, offset) in [0, 140, 280].enumerated() {
            let frame = host.frame(index + 1)
            let key = Data([UInt8(index + 1)])
            host.images[key] = TaskVision(lines: [], body: Data(repeating: UInt8(index * 45), count: 180),
                                          header: Data(repeating: UInt8(255 - 100 * index), count: 60),
                                          height: 844, edges: image(offset).edges)
            host.replies.append(try host.reply(frame, source: index == 0 ? nil : "o\(index)"))
        }
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o3"])]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe"])
        XCTAssertEqual(planner.contexts.last?["observation"] as? String, "o3")
    }

    func testPixelMotionCanFinishReadingWithoutASecondSource() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read two screens"])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["reading": "document", "limit": 1])
        })
        host.replies = try [host.reply(host.frame(1)), host.reply(host.frame(2), source: "o1")]
        host.images[Data([1])] = image(0)
        host.images[Data([2])] = image(140)
        host.images[Data([2])]?.textAvailable = false
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o2"])]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(host.fields.last?["taskReadingScroll"] as? Bool, true)
        let log = try XCTUnwrap(result["steps"] as? [TaskReply])
        XCTAssertEqual(log.last?["progress"] as? String, "pixel_shift")
        XCTAssertEqual(planner.images, [Data([2])])
    }
}

extension TaskReadBoundaryTests {
    func testQuietViewportCanHandBackAfterProgressButCannotAssertCompletion() {
        var boundary = TaskReadBoundary()
        let first = image(0), next = image(145)
        var body = Data(repeating: 155, count: 1200)
        body[1020] = 30
        body[1090] = 255
        let tail = TaskVision(lines: [], body: body, header: Data([0, 138]), height: 844,
                              edges: image(290).edges)
        XCTAssertNil(boundary.scan(tail, tail, upward: false, reading: true))
        XCTAssertNil(boundary.scan(first, next, upward: false, reading: true))
        XCTAssertNil(boundary.scan(next, tail, upward: false, reading: true))
        body[1094] = 245
        let clock = TaskVision(lines: [], body: body, header: Data([183, 215]), height: 844, edges: tail.edges)
        XCTAssertEqual(boundary.scan(tail, clock, upward: false, reading: true), "stationary_body")
        XCTAssertNil(boundary.scan(tail, clock, upward: false))
        let blank = image(300)
        XCTAssertNil(boundary.scan(blank, blank, upward: false, reading: true))
    }
}

extension TaskReadBoundaryTests {
    func testRefusalCanLandOnTheAnswerWithoutMatchingTheOldHeaderOrBody() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try reader()
        let facts: TaskReply = ["sourceObservationID": "o1", "controlAvailable": true, "sessionClosing": false]
        let refused: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                  "error": ["code": "stale_observation"]]
        let live = host.frame(2, [TaskHarness.row("Missing", 240)])
        host.replies = try [host.reply(host.frame(1)), refused, host.reply(live)]
        host.images[Data([2])] = TaskVision(lines: [], body: Data([4]), header: Data([5]), height: 844,
                                            textAvailable: false)
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o2"])]
        let report = try host.continuous(controller, planner: planner)
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe"])
        XCTAssertEqual(host.reads, 1)
        XCTAssertEqual(controller.reading.last?["termsSatisfied"] as? Bool, true)
    }

    func testRefusalDoesNotResetReadingOrConsumeAnExtraGesture() throws {
        let host = try TaskHarness()
        let planner = TaskPlannerStub()
        let controller = try reader(limit: 2)
        controller.standalone = true
        let facts: TaskReply = ["sourceObservationID": "o2", "controlAvailable": true, "sessionClosing": false]
        let refused: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                  "error": ["code": "target_region_changed"]]
        host.replies = try [
            host.reply(host.frame(1)), host.reply(host.frame(2), source: "o1"), refused,
            host.reply(host.frame(3, body: 64)), host.reply(host.frame(4), source: "o3"),
            host.reply(host.frame(5))
        ]
        for (index, offset) in [0, 140, 140, 283].enumerated() {
            host.images[Data([UInt8(index + 1)])]?.edges = image(offset).edges
        }
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o5"])]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe", "observe", "swipe", "observe"])
        XCTAssertEqual(host.fields.dropFirst(4).first?["reference"] as? String, "o3")
        let log = try XCTUnwrap(controller.reading.first?["observations"] as? [String])
        XCTAssertEqual(log, ["o1", "o2", "o3", "o4"])
    }

    func testFindingAMenuRechecksTheGoalAfterALaterScrollIsRefused() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect Trees"])
        control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Trees"]]) })
        let facts: TaskReply = ["sourceObservationID": "o2", "controlAvailable": true, "sessionClosing": false]
        let refusal: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                  "error": ["code": "screen_changed"]]
        let target = TaskHarness.row("Trees", 240, ref: "e6")
        let body = [TaskHarness.row("Birch", 230), TaskHarness.row("Cedar", 310, ref: "e2")]
        host.replies = try [
            host.reply(host.frame(1)), host.reply(host.frame(2), source: "o1"), refusal,
            host.reply(host.frame(3, [target], body: 64)), host.reply(host.frame(4, body), source: "o3")
        ]
        host.images[Data([1])]?.edges = image(0).edges
        host.images[Data([2])]?.edges = image(144).edges
        planner.decisions = [TaskDecision(steps: [], note: "Cedar", outcome: .answer, sources: ["o4"])]
        let reply = try host.continuous(control, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertNil(planner.contexts.first?["obstacle"])
    }

    func testRefusedTapAfterSeekUsesOnlyTheNewPositionWithoutAnotherScroll() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect Trees"])
        control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Trees"]]) })
        let facts: TaskReply = ["sourceObservationID": "o3", "controlAvailable": true, "sessionClosing": false]
        let refusal: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                  "error": ["code": "target_region_changed"]]
        let body = [TaskHarness.row("Birch", 230), TaskHarness.row("Cedar", 310, ref: "e2")]
        let row = TaskHarness.row("Trees", 240)
        host.replies = try [
            host.reply(host.frame(1)),
            host.reply(host.frame(2, lines: [TaskLine(text: "Trees", box: row.box)]), source: "o1"),
            host.reply(host.frame(3, [row])),
            refusal, host.reply(host.frame(4, [TaskHarness.row("Trees", 418, ref: "e7")])),
            host.reply(host.frame(5, body), source: "o4")
        ]
        host.images[Data([1])]?.edges = image(0).edges
        host.images[Data([2])]?.edges = image(144).edges
        planner.decisions = [TaskDecision(steps: [], note: "Cedar", outcome: .answer, sources: ["o5"])]
        let reply = try host.continuous(control, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe", "tap", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, 440)
        XCTAssertNil(planner.contexts.first?["obstacle"])
    }

    func testAWeakRowCaptionAsksForTheCurrentTargetBeforeAnotherGesture() throws {
        for caption in ["Gardens", "Today's gardens · 27", "Unrelated"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect Gardens"])
            control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Gardens"]]) })
            let hint = TaskLine(text: caption, box: TaskHarness.row(caption, 470).box, confidence: 0.3)
            let row = TaskHarness.row("Gardens", 350)
            let body = [TaskHarness.row("Birch", 230), TaskHarness.row("Cedar", 310, ref: "e2")]
            host.replies = try [
                host.reply(host.frame(1)), host.reply(host.frame(2, lines: [hint]), source: "o1"),
                host.reply(host.frame(3, [row])), host.reply(host.frame(4, body), source: "o3")
            ]
            host.images[Data([1])]?.edges = image(0).edges
            if caption == "Unrelated" {
                host.images[Data([2])] = TaskVision(lines: [hint], body: Data([55]), header: Data([250, 100]),
                                                    height: 844)
            }
            host.images[Data([2])]?.edges = image(144).edges
            planner.decisions = [TaskDecision(steps: [], note: "Cedar", outcome: .answer, sources: ["o4"])]
            let result = try host.continuous(control, planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe", "tap"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
            XCTAssertEqual(host.fields.last?["y"] as? CGFloat, row.box.midY)
        }
    }

    func testUnconfirmedCaptionContinuesFromTheNewestPageWithoutATap() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect Gardens"])
        control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Gardens"]]) })
        let hint = TaskLine(text: "Gardens", box: TaskHarness.row("Gardens", 470).box, confidence: 0.5)
        let seen = TaskHarness.row("Parks", 470, ref: "e2")
        let actual = TaskHarness.row("Gardens", 333)
        host.replies = try [
            host.reply(host.frame(1)), host.reply(host.frame(2, lines: [hint]), source: "o1"),
            host.reply(host.frame(3, [seen], lines: [hint])),
            host.reply(host.frame(4, lines: [hint]), source: "o3"),
            host.reply(host.frame(5, [actual])),
            host.reply(host.frame(6, [TaskHarness.row("Oak", 216), seen]), source: "o5")
        ]
        for (index, offset) in [0, 130, 130, 260].enumerated() {
            host.images[Data([UInt8(index + 1)])]?.edges = image(offset).edges
        }
        planner.decisions = [TaskDecision(steps: [], note: "Oak", outcome: .answer, sources: ["o6"])]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe", "swipe", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o5")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, actual.box.midY)
    }

    func testUnchangedDispatchedSwipeRemainsUnresolvedEvenAfterReadOnlyAnswer() throws {
        let host = try TaskHarness()
        let planner = TaskPlannerStub()
        let controller = try reader()
        controller.standalone = true
        let start = host.frame(1, body: 64)
        host.replies = try [host.reply(start), host.reply(host.frame(2, body: 64), source: "o1"),
                            host.reply(host.frame(3, body: 64))]
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o3"])]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe"])
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, true)
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, true)
    }

    func testReleasedSwipeCanFinishOnIdenticalContentWithoutAMotionVote() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try reader(limit: 1)
        controller.standalone = true
        let lines = [TaskLine(text: "Catalog", box: TaskHarness.row("Catalog", 170).box)]
        let first = host.frame(1, body: 64, lines: lines)
        let next = host.frame(2, body: 64, lines: lines)
        host.replies = try [host.reply(first), host.reply(next, source: "o1", facts: ["contactReleaseQueued": true])]
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o2"])]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(result["inputUnresolved"] as? Bool, false)
        XCTAssertEqual((result["steps"] as? [TaskReply])?.last?["outcome"] as? String, "unknown")
        XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, false)
    }
}
