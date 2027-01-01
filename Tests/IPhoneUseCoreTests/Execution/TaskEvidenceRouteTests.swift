import XCTest
@testable import IPhoneUseCore

final class TaskEvidenceRouteTests: XCTestCase {
    private func caption(_ title: String, yPos: CGFloat) -> TaskLine {
        TaskLine(text: title, box: CGRect(x: 30, y: yPos, width: 90, height: 20))
    }

    private func page(_ host: TaskHarness, index: Int, words: [TaskLine], elements: [TaskElement] = []) -> TaskPage {
        let frame = host.frame(index, elements, lines: words)
        let file = host.folder.appendingPathComponent(frame.observation)
        return TaskPage(frame, result: ["screenshot": file.path]) { bytes, _ in
            try XCTUnwrap(host.images[bytes])
        }
    }

    func testLongScansKeepBodyOverlapAndLeaveSingleSwipesAlone() throws {
        let host = try TaskHarness()
        let page = page(host, index: 1, words: [])
        for direction in ["up", "down"] {
            let plan: TaskReply = ["op": "read", "direction": direction, "limit": 6]
            let request = try TaskStep(plan)
            let legacy = try TaskScroll(page, step: request, image: nil)
            let scan = try TaskScroll(page, step: request, image: nil, continuous: true)
            XCTAssertEqual(scan.start, legacy.start)
            XCTAssertGreaterThan(abs(scan.end.y - scan.start.y), abs(legacy.end.y - legacy.start.y))
            XCTAssertLessThan(abs(scan.end.y - scan.start.y), page.frame.bounds.height * 0.55)
            XCTAssertTrue(page.frame.bounds.insetBy(dx: 48, dy: 64).contains(scan.end))
            let single = try TaskStep(["op": "read", "direction": direction, "limit": 1])
            XCTAssertEqual(try TaskScroll(page, step: single, image: nil, continuous: true).end, legacy.end)
        }
    }

    func testPointPreservesCoordinatesAcrossCaptionAndControlChanges() throws {
        let host = try TaskHarness()
        let fields: TaskReply = ["op": "point", "text": "Sailing", "x": 72, "y": 240]
        let step = try TaskStep(fields)
        let locator = try XCTUnwrap(step.locator)
        let words = [caption("Sailing", yPos: 220), caption("Sailing", yPos: 500)]
        let first = page(host, index: 1, words: words)
        let hit = try locator.locate(on: first, decision: first)
        XCTAssertEqual(hit.point, locator.point)
        let next = page(host, index: 2, words: [words[1]])
        XCTAssertEqual(try locator.locate(on: next, decision: first).point, locator.point)
        let toggle = TaskHarness.row("Sailing", 218, role: "switch")
        let changed = page(host, index: 3, words: words, elements: [toggle])
        XCTAssertEqual(try locator.locate(on: changed, decision: first).point, locator.point)
        XCTAssertEqual(try locator.locate(on: changed, decision: changed).point, locator.point)
        XCTAssertNoThrow(try TaskStep(fields))
        XCTAssertNoThrow(try TaskStep(fields.merging(["text": "Send"]) { _, val in val }))
        XCTAssertThrowsError(try TaskStep(fields.merging(["x": true]) { _, val in val }))
    }

    func testPointUsesCurrentButtonWithoutRequiringOCRToRepeatItsTitle() throws {
        let host = try TaskHarness()
        let locator = try TaskLocator(["x": 72, "y": 240], caption: "Sailing")
        let label = caption("Sailing", yPos: 220)
        var hit = TaskHarness.row("", 208, role: "button")
        hit.identity = "row"
        let source = page(host, index: 1, words: [label, label], elements: [hit])
        XCTAssertEqual(try locator.locate(on: source, decision: source).point, locator.point)
        hit.identifier = "Send"
        let sensitive = page(host, index: 2, words: [label], elements: [hit])
        XCTAssertEqual(try locator.locate(on: sensitive, decision: sensitive).point, locator.point)
        hit.identifier = ""
        let longer = page(host, index: 3, words: [caption("Sailing event", yPos: 220)], elements: [hit])
        XCTAssertEqual(try locator.locate(on: longer, decision: longer).point, locator.point)
        var icon = TaskHarness.row("", 230, role: "button")
        icon.identity = "icon"
        icon.disabled = true
        let overlaid = page(host, index: 4, words: [label], elements: [hit, icon])
        XCTAssertEqual(try locator.locate(on: overlaid, decision: overlaid).point, locator.point)
    }

    func testAlternateHeadingDoesNotStopAtAMentionInBodyText() throws {
        let route = try TaskRoute(["terms": ["Authors", "Writers"], "section": true])
        let step = try XCTUnwrap(route.compile().last)
        var state = TaskReadCondition(step)
        let host = try TaskHarness()
        let first = page(host, index: 1, words: [caption("Authors appear below the title.", yPos: 330)])
        state.scan(first, image: try first.vision())
        XCTAssertFalse(state.ready)
        // A literal heading can pause reading for review. It cannot authorize a tap.
        var heading = caption("Writers", yPos: 530)
        heading.confidence = 0.5
        let next = page(host, index: 2, words: [heading])
        state.scan(next, image: try next.vision())
        XCTAssertTrue(state.ready)
        XCTAssertThrowsError(try TaskRoute(["terms": ["Authors"], "minimum": 2, "section": true]))
        XCTAssertThrowsError(try TaskStep(step.value))
    }

    func testReadOnlyImageDeliveryPinsMilestonesRespectsCurrentAndDropsUnrelatedScreens() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .local, fields: ["goal": "Read"])
        controller.shareHistory = true
        for index in 1...7 {
            let sample = page(host, index: index, words: [])
            controller.preserve(sample, anchor: [1, 3].contains(index))
        }
        let reply: TaskReply = [
            "observation": ["result": ["observation": "o7"]],
            "evidence": [["observation": "o1"], ["observation": "o3"], ["observation": "o7"]]
        ]
        XCTAssertEqual(controller.images(for: reply).compactMap { $0["observation"] }, ["o1", "o3"])
        XCTAssertTrue(controller.images(for: [:]).isEmpty)
    }

    func testInitialDecisionCanWaitForTheViewWithoutExecutingItsProvisionalQuery() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Check the group, then find Fog"])
        controller.routeReady = PlannerJob(stop: {}, prepare: {
            var pending = try TaskRoute(["queries": ["Fog"]])
            pending.inspectFirst = true
            return pending
        })
        let planner = TaskPlannerStub()
        planner.decisions = [TaskDecision(steps: [], note: "Not in scope", outcome: .blocked)]
        host.replies = [try host.reply(host.frame(1, [TaskHarness.row("Search", 60, role: "search_field")]))]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["plannerTurns"] as? Int, 2)
        XCTAssertEqual(host.calls, ["batch-inspect"])
        XCTAssertEqual(planner.contexts.count, 1)
        XCTAssertTrue(planner.closed)
    }

    func testLiveReceiptAfterVisualReplacementNeedsNoExtraTreeUntilEnd() throws {
        let host = try TaskHarness()
        let titles = [["East", "North", "South"], ["Blue", "Green", "Gold"], ["Novel", "Metal", "End"]]
        let pages = titles.enumerated().map { index, labels in
            host.frame(index + 1, lines: labels.enumerated().map {
                caption($0.element, yPos: CGFloat(200 + 80 * $0.offset))
            })
        }
        host.replies = try [host.reply(pages[0]), host.reply(pages[1], source: "o1"),
                            host.reply(pages[2], source: "o2")]
        let controller = try TaskController(entry: .local, fields: ["goal": "Read", "terms": ["End"], "limit": 2])
        let reply = try host.continuous(controller)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe"])
        XCTAssertEqual((reply["steps"] as? [TaskReply])?.first?["progress"] as? String, "ocr_body")
    }
}
