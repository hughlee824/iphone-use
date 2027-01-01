import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskReadingTests: XCTestCase {
    private func line(_ text: String, _ top: CGFloat) -> TaskLine {
        TaskLine(text: text, box: CGRect(x: 60, y: top, width: 190, height: 21))
    }

    func testBareDocumentGetsOneNewOpeningViewWithoutRepeatingTheNavigation() throws {
        for stillBlank in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the duration"])
            controller.standalone = true
            controller.routeReady = PreparedRoute(stop: {}, prepare: {
                try TaskRoute(["target": "Session", "terms": ["Duration"], "limit": 1])
            })
            let start = host.frame(1, [TaskHarness.row("Session", 310)])
            let top = host.frame(2, [TaskHarness.row("Overview", 70)])
            let facts = [TaskHarness.row("Duration 15 min", 432)]
            let next = host.frame(3, stillBlank ? top.elements : facts)
            let pixels = Data([32, 32, 32, 255, 255, 255, 120, 120, 120, 123, 119, 120])
            let bare = TaskVision(lines: [], body: pixels, header: Data(), height: host.screen.height)
            host.images[Data([2])] = bare
            host.images[Data([3])] = bare
            host.replies = try [
                host.reply(start),
                host.reply(top, source: "o1", facts: ["contactReleaseQueued": true]),
                host.reply(next)
            ]
            if stillBlank {
                let visual = host.frame(4, lines: [line("Duration 15 min", 440)])
                host.replies.append(try host.reply(visual, source: "o3", facts: ["contactReleaseQueued": true]))
            }
            planner.decisions = [TaskDecision(steps: [], note: "15 min", outcome: .answer)]
            let reply = try host.continuous(controller, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe"] + (stillBlank ? ["swipe"] : []))
            XCTAssertEqual(planner.contexts.count, 1)
        }
    }

    func testAnAlreadyLaidOutMediaPanelDoesNotNeedAnotherTreeToLookForAHeading() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the route details"])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["target": "Trail", "terms": ["Details"], "section": true, "limit": 1])
        })
        let start = host.frame(1, [TaskHarness.row("Trail", 310)])
        let box = CGRect(x: 50, y: 230, width: 290, height: 420)
        let panel = TaskElement(ref: "e2", role: "image", label: "Map", rect: ScreenRect(box))
        let opened = host.frame(2, [TaskHarness.row("Overview", 70), panel])
        let pixels = Data([32, 32, 32, 255, 255, 255, 120, 120, 120, 123, 119, 120])
        host.images[Data([2])] = TaskVision(lines: [], body: pixels, header: Data(), height: host.screen.height)
        let destination = host.frame(3, lines: [line("Details", 165), line("Distance 5 km", 220)])
        host.replies = try [
            host.reply(start), host.reply(opened, source: "o1", facts: ["contactReleaseQueued": true]),
            host.reply(destination, source: "o2", facts: ["contactReleaseQueued": true])
        ]
        planner.decisions = [TaskDecision(steps: [], note: "5 km", outcome: .answer)]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "swipe"])
    }

    func testContinuedReadingLooksPastTheCueAlreadyGivenToTheThread() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read the depth"])
        control.standalone = true
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            var plan = try TaskRoute(["terms": ["Depth"], "limit": 1])
            plan.criteria.cues = ["meters"]
            plan.criteria.kind = .article
            return plan
        })
        let first = host.frame(1, lines: [line("Height 8 meters", 410)])
        let detail = host.frame(2, lines: [line("Depth 2 meters", 150)])
        host.replies = try [
            host.reply(first), host.reply(detail, source: "o1", facts: ["contactReleaseQueued": true])
        ]
        let more = try TaskStep(["op": "read", "limit": 1, "terms": ["Depth"]], continuous: true)
        planner.decisions = [TaskDecision(steps: [more], note: "Look for depth", outcome: .act),
                             TaskDecision(steps: [], note: "2 meters", outcome: .answer)]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(control.reading.compactMap { $0["pausedFor"] as? String }, ["evidence_cue", "terms"])
    }

    func testLoadedOrCompletelyFlatSamplesAreNotOpeningPlaceholders() {
        let loaded = Data([33, 33, 33, 210, 210, 210, 238, 238, 238, 8, 8, 8])
        for body in [loaded, Data(), Data(repeating: 15, count: 36)] {
            let image = TaskVision(lines: [], body: body, header: Data(), height: 700)
            XCTAssertFalse(image.headerWithoutBody)
        }
    }

    func testConsecutiveFramesCanSkipTreesWithVerifiedMotionAndOneFinalTree() throws {
        let host = try TaskHarness()
        let origin = host.frame(1, lines: [line("First", 180), line("Bridge", 470)])
        let next = host.frame(2, lines: [line("Bridge", 180), line("Section", 470)])
        let third = host.frame(3, lines: [line("Section", 180), line("Chapter", 470)])
        let last = host.frame(4, lines: [line("Chapter", 180), line("Final", 470)])
        host.replies = try [host.reply(origin), host.reply(next, source: "o1"),
                            host.reply(third, source: "o2"), host.reply(last, source: "o3")]
        let result = try host.run([["op": "read", "limit": 3, "terms": ["First", "Final"]] as TaskReply])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe", "swipe"])
        XCTAssertEqual(host.fields.compactMap { $0["visualReceipt"] as? Bool }, [true, true, false])
        XCTAssertTrue(host.fields.allSatisfy { $0["taskReadingScroll"] == nil })
        XCTAssertEqual(host.fields.compactMap { $0["reference"] as? String }, ["o1", "o1", "o2", "o3"])
        let evidence = try XCTUnwrap(result["evidence"] as? [TaskReply])
        XCTAssertEqual(evidence.compactMap { $0["visualOnly"] as? Bool }, [false, true, true, false])
        XCTAssertEqual(evidence.flatMap { $0["lines"] as? [String] ?? [] },
                       ["First", "Bridge", "Section", "Chapter", "Final"])
        XCTAssertEqual(host.reads, 4)
    }

    func testVisualGoalTriggersSingleReadOnlyRefreshForHandoff() throws {
        let host = try TaskHarness()
        let start = host.frame(1, lines: [line("Bridge", 420)])
        let end = host.frame(2, lines: [line("Bridge", 180), line("End", 430)])
        let full = host.frame(3, [TaskHarness.row("End", 430)])
        host.replies = try [host.reply(start), host.reply(end, source: "o1"), host.reply(full)]
        let result = try host.run([["op": "read", "limit": 4, "terms": ["End"]] as TaskReply])
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe"])
        XCTAssertEqual(result["ok"] as? Bool, true)
        let after = ((result["observation"] as? TaskReply)?["result"] as? TaskReply)
        XCTAssertEqual(after?["observation"] as? String, "o3")
    }

    func testDragUsesTheSameGeometryRegardlessOfControlsUnderIt() throws {
        let host = try TaskHarness()
        let start = TaskHarness.row("Adjust", 590, role: "slider")
        let end = TaskHarness.row("Switch", 225, role: "switch")
        let page = TaskPage(host.frame(1, [start, end]), result: [:])
        let move = try TaskScroll(page, step: TaskStep(["op": "read"]), image: nil)
        XCTAssertTrue(start.box.contains(move.start))
        XCTAssertTrue(end.box.contains(move.end))
        let blocked = TaskPage(host.frame(2, [start, TaskHarness.row("Earlier", 550, role: "switch"),
                                                TaskHarness.row("Later", 640, role: "slider")]), result: [:])
        let another = try TaskScroll(blocked, step: TaskStep(["op": "read"]), image: nil)
        XCTAssertEqual(another.start, move.start)
        XCTAssertEqual(another.end, move.end)
    }

    func testOnlyHeaderOrTimerMovedDoesNotAuthorizeASecondSwipe() throws {
        let host = try TaskHarness()
        let start = host.frame(1, body: 15, lines: [line("Clock 2", 24)])
        let end = host.frame(2, body: 15, lines: [line("Clock 3", 24)])
        host.replies = try [host.reply(start), host.reply(end, source: "o1"), host.reply(host.frame(3))]
        let result = try host.run([["op": "read", "limit": 3]])
        XCTAssertEqual(result["stopReason"] as? String, "task_read_end")
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe"])
        XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
    }

    func testGalleryRequiresPaneAndRejectsUnchangedPageNumber() throws {
        let host = try TaskHarness()
        let first = host.frame(1, lines: [line("2/5", 150)])
        let second = host.frame(2, lines: [line("2/5", 150)])
        host.replies = try [host.reply(first), host.reply(second, source: "o1")]
        let result = try host.run([["op": "gallery", "limit": 2]])
        XCTAssertEqual(result["stopReason"] as? String, "task_gallery_unconfirmed")
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(host.fields.last?["visualReceipt"] as? Bool, false)
    }

    func testSettledVisualReceiptRequiresGuardOwnershipAndCarriesNoAX() throws {
        let lease = UUID().uuidString
        let valid: TaskReply = ["captureSource": "preview_decoded_frame", "previewGuardLease": "p",
                                "postActionStability": ["stable": true]]
        let frame = CapturedObservation(nodes: [], metadata: valid, screenshot: Data())
        let image = try AppleDeviceBackend.readingImage(frame, lease: lease)
        XCTAssertTrue(image.nodes.isEmpty)
        XCTAssertEqual(image.metadata["readingLease"] as? String, lease)
        XCTAssertEqual(image.metadata["axStatus"] as? String, "unavailable")
        XCTAssertEqual((image.metadata["axCollection"] as? TaskReply)?["activeRead"] as? Bool, false)
        for key in valid.keys {
            var changed = valid
            changed[key] = nil
            let rejected = CapturedObservation(nodes: [], metadata: changed, screenshot: Data())
            XCTAssertThrowsError(try AppleDeviceBackend.readingImage(rejected, lease: lease))
        }
    }

    func testActualImageDigestRejectsAReplacedHistoricalCapture() throws {
        let host = try TaskHarness()
        let frame = host.frame(1)
        XCTAssertEqual(try frame.checkedImage(Data([1])), Data([1]))
        XCTAssertThrowsError(try frame.checkedImage(Data([2])))
    }
}
