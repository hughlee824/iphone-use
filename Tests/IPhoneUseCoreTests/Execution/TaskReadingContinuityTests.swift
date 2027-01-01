import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class TaskReadingContinuityTests: XCTestCase {
    func testPaintedOpeningAndNeighborReachTheSameReviewWithoutAnotherTree() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Look for the itinerary"])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["target": "Guide", "terms": ["Itinerary"], "section": true, "limit": 5])
        })
        let initial = host.frame(1, [TaskHarness.row("Guide", 300)])
        let panel = TaskElement(ref: "e2", role: "image", label: "Region",
            rect: ScreenRect(CGRect(x: 50, y: 230, width: 290, height: 420)))
        var loading = host.frame(2, [TaskHarness.row("Guide Overview", 70), panel])
        loading.preview = "current"
        loading.stable = false
        let header = Data([32, 32, 32, 255, 255, 255, 120, 120, 120, 123, 119, 120])
        host.images[Data([2])] = TaskVision(lines: [], body: header, header: Data(), height: host.screen.height)
        host.replies = try [host.reply(initial),
                            host.reply(loading, source: "o1", facts: ["contactReleaseQueued": true])]
        for index in 3...8 {
            let word = TaskLine(text: "Area \(index)", box: CGRect(x: 40, y: 200, width: 280, height: 30))
            let next = host.frame(index, body: UInt8(index * 20), lines: [word])
            host.replies.append(try host.reply(next, source: index == 3 ? nil : "o\(index - 1)",
                                               facts: ["contactReleaseQueued": true]))
        }
        host.onRequest = { [unowned host] operation, fields in
            guard operation == "observe" else { return }
            XCTAssertEqual(fields["openingObservation"] as? String, "o2")
            var image = host.replies[0]["taskFrame"] as? TaskReply ?? [:]
            image["visualLease"] = fields["openingReadingLease"]
            image["bundle"] = nil
            image["preview"] = "current"
            host.replies[0]["taskFrame"] = image
        }
        planner.decisions = [TaskDecision(steps: [], note: "Inspected", outcome: .answer, sources: ["o3", "o8"])]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe"] + Array(repeating: "swipe", count: 5))
        XCTAssertEqual(host.fields.dropFirst(3).first?["reference"] as? String, "o3")
        XCTAssertEqual(planner.contexts.count, 1)
        let records = try XCTUnwrap(planner.contexts.first?["reading"] as? [TaskReply])
        XCTAssertEqual(records.first?["fromOpening"] as? String, "o3")
        XCTAssertEqual(records.first?["direction"] as? String, "down")
        XCTAssertEqual(records.first?["termsSatisfied"] as? Bool, false)
        let evidence = try XCTUnwrap(result["evidence"] as? [TaskReply])
        let origin = evidence.first { $0["observation"] as? String == "o2" }
        let body = evidence.first { $0["observation"] as? String == "o3" }
        XCTAssertEqual(origin?["sources"] as? [String], ["ax", "ocr"])
        XCTAssertEqual(body?["visualOnly"] as? Bool, true)
        XCTAssertEqual(body?["sources"] as? [String], ["ocr"])
        let ids = controller.pictures.map(\.id)
        XCTAssertTrue(ids.contains("o3") && ids.contains("o4") && ids.contains("o8"))
        XCTAssertLessThanOrEqual(ids.count, 4)
    }

    func testDelayedBodyKeepsTheHeadingAndFirstPassageInOneReview() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Find the introduction"])
        let step = try TaskStep(["op": "read", "terms": ["Outline"], "section": true, "limit": 9],
                                continuous: true)
        var read = TaskReadingEvidence(step, criteria: TaskCriteria(), fromOpening: true)
        let loading = Data([32, 32, 32, 255, 255, 255, 120, 120, 120, 123, 119, 120])
        var current: TaskPage?
        for index in 1...10 {
            let frame = host.frame(index, body: UInt8(index))
            let result = try XCTUnwrap(host.reply(frame)["result"] as? TaskReply)
            let page = TaskPage(frame, result: result, controller: controller)
            if index == 1 {
                controller.preserveQuery("guide", on: page, live: false)
                continue
            }
            let body = index < 4 ? loading : Data(repeating: UInt8(index), count: 100)
            let view = TaskVision(lines: [], body: body, header: Data(), height: frame.bounds.height)
            read.scan(page, image: view, identities: [], delegated: true)
            controller.preserve(page, anchor: index == 2 || read.adjoinsOpening, opening: read.isOpening)
            current = page
        }
        var context: TaskReply = [:]
        let images = try controller.reviewImages(current, context: &context)
        XCTAssertEqual(read.summary["firstBody"] as? String, "o4")
        XCTAssertEqual(context["earlierImages"] as? [String], ["o1", "o2", "o4"])
        XCTAssertEqual(context["currentImage"] as? String, "o10")
        XCTAssertEqual(images.count, 4)
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testLongHeadingScansShareStrideAndRetainOverlapInBothModes() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the guide"])
        let frame = host.frame(1)
        let delegated = TaskPage(frame, result: [:], controller: controller)
        let ordinary = try TaskController(entry: .local, fields: ["goal": "Read the guide"])
        let local = TaskPage(frame, result: [:], controller: ordinary)
        func path(_ page: TaskPage, limit: Int, heading: Bool, upward: Bool) throws -> TaskScroll {
            let step = try TaskStep(["op": "read", "terms": ["Volume"], "section": heading, "limit": limit,
                                     "direction": upward ? "up" : "down"], continuous: true)
            return try TaskScroll(page, step: step, image: nil, continuous: true)
        }
        for upward in [false, true] {
            let basic = try path(local, limit: 7, heading: true, upward: upward)
            let normal = try path(delegated, limit: 7, heading: false, upward: upward)
            let brief = try path(delegated, limit: 2, heading: true, upward: upward)
            let deep = try path(delegated, limit: 7, heading: true, upward: upward)
            XCTAssertEqual(normal.end, brief.end)
            XCTAssertEqual(deep.start, basic.start)
            XCTAssertEqual(deep.end, basic.end)
            XCTAssertEqual(deep.start, normal.start)
            let delta = deep.end.y - deep.start.y
            XCTAssertEqual(delta > 0, upward)
            XCTAssertGreaterThan(abs(delta), abs(normal.start.y - normal.end.y))
            XCTAssertLessThanOrEqual(abs(delta), 0.561 * host.screen.height)
            XCTAssertTrue(frame.bounds.insetBy(dx: 0, dy: 64).contains(deep.end))
        }
    }

    func testAnOpeningCannotCarryAnOldPreviewOwnerOrBecomeAChoice() throws {
        let host = try TaskHarness()
        var source = host.frame(1)
        source.preview = "stream"
        source.previewOwner = "owner"
        source.geometry = "geometry"
        var raw: TaskReply = ["previewGeneration": "stream", "previewGuardLease": "owner",
                              "previewObservationGeometry": "geometry"]
        XCTAssertTrue(source.canContinueReading(with: raw))
        for key in raw.keys {
            var changed = raw
            changed[key] = "replacement"
            XCTAssertFalse(source.canContinueReading(with: changed))
        }
        raw["captureSource"] = "preview_decoded_frame"
        let bare = CapturedObservation(nodes: [], metadata: raw, screenshot: Data())
        let id = UUID().uuidString
        let opening = AppleDeviceBackend.visualFrame(bare, lease: id, use: .opening)
        XCTAssertEqual(opening.metadata["readingLease"] as? String, id)
        XCTAssertNil(opening.metadata["reviewLease"])
        XCTAssertEqual(opening.stabilityReceipt?["stable"] as? Bool, false)
        XCTAssertTrue(opening.nodes.isEmpty)
    }
}
