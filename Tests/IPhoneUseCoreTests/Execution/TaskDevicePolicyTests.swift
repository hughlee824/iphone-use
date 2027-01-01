import XCTest
@testable import IPhoneUseCore

/// The origin of a plan must not affect device calls for the same live target.
final class TaskDevicePolicyTests: XCTestCase {
    private func exercise(_ route: TaskReply, delegated: Bool, host: TaskHarness) throws -> TaskReply {
        let input: TaskReply = ["goal": "Review a listing"]
        let controller = try TaskController(entry: delegated ? .delegated : .local,
                                            fields: delegated ? input : input.merging(route) { $1 })
        let planner = TaskPlannerStub()
        if delegated {
            controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(route) })
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        }
        let result = try host.continuous(controller, planner: delegated ? planner : nil)
        XCTAssertEqual(result["ok"] as? Bool, true, String(describing: result["stopReason"]))
        XCTAssertEqual(result["automaticReplayAllowed"] as? Bool, false)
        XCTAssertEqual(result["inputUnresolved"] as? Bool, false)
        let actions = try XCTUnwrap(result["steps"] as? [TaskReply])
        XCTAssertFalse(actions.isEmpty)
        let inputs = actions.filter { $0["op"] as? String != "observe" }
        XCTAssertTrue(inputs.allSatisfy { $0["outcome"] as? String == "unknown" })
        return result
    }

    func testFixedBackButtonDoesNotRequireDisappearanceOrAnotherCapture() throws {
        for delegated in [false, true] {
            let host = try TaskHarness()
            let back = TaskHarness.row("Back", 78, role: "button")
            let first = host.frame(1, [back, TaskHarness.row("Details", 275, ref: "e2")])
            let next = host.frame(2, [back, TaskHarness.row("Library", 309, ref: "e2")])
            let detail = host.frame(3, [back, TaskHarness.row("Titles", 186, ref: "e2")])
            let release: TaskReply = ["contactReleaseQueued": true]
            host.replies = try [host.reply(first), host.reply(next, source: "o1", facts: release),
                                host.reply(detail, source: "o2", facts: release)]
            _ = try exercise(["route": ["Back", "Library"]], delegated: delegated, host: host)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "tap"])
            XCTAssertEqual(host.fields.dropFirst().compactMap { $0["taskNavigationReceipt"] as? Bool }, [true, true])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        }
    }

    func testAvailableResultNeedsNeitherQueryEchoNorKeyboardDismissal() throws {
        for delegated in [false, true] {
            let host = try TaskHarness()
            let editor = TaskHarness.row("Search", 68, role: "search_field", value: "maps", focused: true)
            let item = TaskHarness.row("City maps", 308, role: "button")
            var results = host.frame(2, [item])
            results.keyboard = true
            results.partial = true
            host.replies = try [
                host.reply(host.frame(1, [editor])),
                host.reply(results, source: "o1", facts: ["keyboardReleaseQueued": true]),
                host.reply(host.frame(3, [TaskHarness.row("Description", 300)]),
                           source: "o2", facts: ["contactReleaseQueued": true])
            ]
            _ = try exercise(["queries": ["maps"], "target": "City maps"], delegated: delegated, host: host)
            XCTAssertEqual(host.calls, ["batch-inspect", "press", "tap"])
            XCTAssertEqual(host.fields[1]["key"] as? String, "return")
            XCTAssertEqual(host.fields[1]["taskSearchReturn"] as? Bool, true)
            XCTAssertEqual(host.fields[1]["taskResultControls"] as? Bool, true)
            XCTAssertNil(host.fields[1]["taskVisualChoice"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        }
    }

    func testSettledReleaseDoesNotRequireScrollProgressOrAnotherTree() throws {
        for delegated in [false, true] {
            let host = try TaskHarness()
            let body = [TaskHarness.row("Read only", 230, role: "text")]
            host.replies = try [
                host.reply(host.frame(1, body, body: 24)),
                host.reply(host.frame(2, body, body: 24), source: "o1", facts: ["contactReleaseQueued": true])
            ]
            _ = try exercise(["reading": "document", "limit": 1], delegated: delegated, host: host)
            XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
            XCTAssertEqual(host.fields.last?["taskReadingScroll"] as? Bool, true)
            XCTAssertEqual(host.fields.last?["visualReceipt"] as? Bool, false)
        }
    }

    func testUnconditionalReadUsesTheOpeningBodyBeforeItsOnlySwipe() throws {
        for delegated in [false, true] {
            let host = try TaskHarness()
            let opening = host.frame(2, [TaskHarness.row("Title", 70)])
            let pixels = Data([32, 32, 32, 255, 255, 255, 120, 120, 120, 123, 119, 120])
            host.images[Data([2])] = TaskVision(lines: [], body: pixels, header: Data(), height: host.screen.height)
            let release: TaskReply = ["contactReleaseQueued": true]
            host.replies = try [
                host.reply(host.frame(1, [TaskHarness.row("Library", 200)])),
                host.reply(opening, source: "o1", facts: release),
                host.reply(host.frame(3, [TaskHarness.row("Chapter", 280)])),
                host.reply(host.frame(4, [TaskHarness.row("Credits", 390)]), source: "o3", facts: release)
            ]
            _ = try exercise(["route": ["Library"], "reading": "document", "limit": 1],
                             delegated: delegated, host: host)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "swipe"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        }
    }

    func testReleasedSwipeWithTheRequestedAXTextDoesNotStartAnotherOCRPass() throws {
        let host = try TaskHarness()
        let task = try TaskController(entry: .local, fields: [
            "goal": "Read", "reading": "document", "terms": ["Overview"], "limit": 1
        ])
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Index", 285, role: "text")])),
            host.reply(host.frame(2, [TaskHarness.row("Overview", 285, role: "text")]),
                       source: "o1", facts: ["contactReleaseQueued": true])
        ]
        let result = try host.continuous(task)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(host.reads, 1)
        XCTAssertEqual((result["steps"] as? [TaskReply])?.last?["progress"] as? String, "released")
    }

    func testOnlyTheApplicationsOwnSheetIsPartOfContinuousReading() throws {
        for delegated in [false, true] {
            let host = try TaskHarness()
            var sheet = host.frame(2, [TaskHarness.row("Contents", 223)])
            sheet.interrupted = true
            sheet.applicationSheet = true
            let release: TaskReply = ["contactReleaseQueued": true]
            host.replies = try [
                host.reply(host.frame(1, [TaskHarness.row("Library", 170)])),
                host.reply(sheet, source: "o1", facts: release),
                host.reply(host.frame(3), source: "o2", facts: release)
            ]
            _ = try exercise(["route": ["Library", "Contents"]], delegated: delegated, host: host)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "tap"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
            let task = try TaskController(entry: delegated ? .delegated : .local, fields: ["goal": "Read"])
            sheet.applicationSheet = nil
            XCTAssertTrue(TaskPage(sheet, result: [:], controller: task).frame.interrupted)
        }
    }

    func testAgedLocalDecisionUsesOneNewObservationAndCurrentCoordinates() throws {
        let host = try TaskHarness()
        var original = host.frame(1, [TaskHarness.row("Library", 168)])
        original.sampledUptime = ProcessInfo.processInfo.systemUptime - 7
        let moved = TaskHarness.row("Library", 393, ref: "e2")
        host.replies = try [
            host.reply(original), host.reply(host.frame(2, [moved])),
            host.reply(host.frame(3), source: "o2", facts: ["contactReleaseQueued": true])
        ]
        _ = try exercise(["route": ["Library"]], delegated: false, host: host)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, moved.center.y)
    }

    func testResumeUsesTheObservationInTheTicketReply() throws {
        let host = try TaskHarness()
        let source = host.frame(1, [TaskHarness.row("Open", 193, role: "button")])
        let plan = try TaskController(entry: .local, fields: ["goal": "Read", "target": "Unseen"])
        let token = UUID().uuidString
        host.replies = try [host.reply(source), ["ok": true, "ticket": token]]
        XCTAssertEqual(try host.continuous(plan)["ticket"] as? String, token)
        let checkpoint = try XCTUnwrap(host.fields.last?["taskCheckpoint"] as? TaskReply)
        let resume = try TaskController(entry: .resume, fields: [
            "ticket": token, "steps": [["op": "select", "text": "o1:e1"]]
        ]) { _ in checkpoint }
        let run = try host.execution(resume.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = resume
        host.replies = try [host.reply(host.frame(2), source: "o1", facts: ["contactReleaseQueued": true])]
        let result = run.run(reference: "o1", resumed: try host.reply(source))
        XCTAssertEqual(result["ok"] as? Bool, true, String(describing: result["error"]))
        XCTAssertEqual(host.calls, ["batch-inspect", "batch-inspect", "tap"])
        XCTAssertEqual(host.fields.last?["taskNavigationReceipt"] as? Bool, true)
    }
}
