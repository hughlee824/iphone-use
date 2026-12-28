import XCTest
@testable import IPhoneUseCore

final class TaskReadingPreviewTests: XCTestCase {
    func testQueryChoiceAndNestedPreviewShareOneReviewAndNeverSwipePastTheFirstEntries() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read two chapters of the guide"])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            var plan = try TaskRoute(["queries": ["guide"], "target": "Field Guide", "route": ["Contents"],
                                      "terms": ["Chapter"], "minimum": 2])
            plan.routeAfterSelection = true
            return plan
        })
        let field = TaskHarness.row("Search", 55, role: "search_field", value: "guide", focused: true)
        let title = TaskHarness.row("Field Guide", 178)
        let entry = TaskHarness.row("Contents", 320)
        let contents = [TaskHarness.row("Chapter list", 85, role: "heading"),
                        TaskHarness.row("Meadows", 190, ref: "e2"), TaskHarness.row("Ponds", 280, ref: "e3")]
        host.replies = try [
            host.reply(host.frame(1, [field])),
            host.reply(host.frame(2, [title]), source: "o1", facts: ["keyboardReleaseQueued": true]),
            host.reply(host.frame(3, [entry]), source: "o2", facts: ["contactReleaseQueued": true]),
            host.reply(host.frame(4, contents), source: "o3", facts: ["contactReleaseQueued": true])
        ]
        planner.decisions = [TaskDecision(steps: [], note: "Meadows and Ponds", outcome: .answer, sources: ["o4"])]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "tap", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertEqual(planner.contexts.count, 1)
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o4")
        XCTAssertEqual(controller.reading.last?["pausedFor"] as? String, "list_preview")
        XCTAssertEqual(controller.reading.last?["termsSatisfied"] as? Bool, false)
    }

    func testWeakHeadingCanPreserveAVisibleEntryButCannotLocateItOrSupplyAField() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Inspect the edition list"])
        let page = TaskPage(host.frame(1), result: [:], controller: controller)
        let caption = TaskLine(text: "Editor’s notes ＞", box: CGRect(x: 34, y: 654, width: 160, height: 22),
                               confidence: 0.30)
        let field = TaskLine(text: "Editions", box: CGRect(x: 33, y: 704, width: 110, height: 20), confidence: 0.3)
        let image = TaskVision(lines: [], headingHints: [caption, field], body: Data(), header: Data(), height: 800)
        let find = try TaskStep(["op": "find", "text": "Editor's notes"])
        XCTAssertTrue(image.suggestsRow(find.text))
        XCTAssertNil(try page.visualFind(find, image: image))
        let step = try TaskStep(["op": "read", "terms": [find.text], "section": true], continuous: true)
        var criteria = TaskCriteria()
        criteria.headings = step.terms
        criteria.fields = ["Editions"]
        var found = TaskReadingEvidence(step, criteria: criteria)
        found.scan(page, image: image, identities: [], delegated: true)
        XCTAssertEqual(found.reason, "section_entry")
        XCTAssertEqual(found.summary["unseen"] as? [String], ["Editions"])
        let nested = try TaskStep(["op": "read", "terms": ["Chapter"], "minimum": 2], continuous: true)
        let next = TaskReadingEvidence(nested, criteria: criteria)
        XCTAssertEqual(next.summary["unseen"] as? [String], [])
        XCTAssertEqual(next.terms, ["Chapter"])
        var fixed = TaskReadingEvidence(step, criteria: criteria)
        fixed.scan(page, image: image, identities: [], delegated: false)
        XCTAssertNil(fixed.reason)
        var memory = TaskEvidence(delegated: true)
        memory.collect(page, vision: image, terms: step.terms)
        XCTAssertEqual(memory.pages.first?["lines"] as? [String], [])
    }

    func testVisibleListCanPauseForReviewWithoutCountingItsTitleAsRows() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read the first two chapters"])
        let step = try TaskStep(["op": "read", "terms": ["Chapter"], "minimum": 2], continuous: true)
        let heading = TaskHarness.row("Chapter index", 72, role: "heading")
        let first = TaskHarness.row("Introducing the park, this chapter is a map", 155, ref: "e2")
        let second = TaskHarness.row("Getting there", 245, ref: "e3")
        let alias = TaskHarness.row("Other alias", 155, ref: "e4")
        for (index, rows) in [[heading, first], [heading, first, alias], [first, second],
                              [heading, first, second]].enumerated() {
            let page = TaskPage(host.frame(index + 1, rows), result: [:], controller: control)
            var found = TaskReadingEvidence(step, criteria: TaskCriteria())
            _ = found.scanAX(page, openingList: true)
            XCTAssertEqual(found.reason, index == 3 ? "list_preview" : nil)
            XCTAssertEqual(found.summary["termsSatisfied"] as? Bool, false)
            var continuing = TaskReadingEvidence(step, criteria: TaskCriteria())
            _ = continuing.scanAX(page)
            XCTAssertNil(continuing.reason)
        }
    }

    func testLiteralRowMatchesCanEndOnAXBeforeOCR() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read the first two matching rows"])
        let step = try TaskStep(["op": "read", "terms": ["Chapter"], "minimum": 2], continuous: true)
        let first = TaskHarness.row("Chapter one", 155, ref: "e2")
        let duplicate = TaskHarness.row("Chapter one", 155, ref: "e3")
        let second = TaskHarness.row("Chapter two", 243, ref: "e4")
        var found = TaskReadingEvidence(step, criteria: TaskCriteria())
        let page = TaskPage(host.frame(1, [first, duplicate]), result: [:], controller: control)
        _ = found.scanAX(page, openingList: true)
        XCTAssertNil(found.reason)
        let extra = TaskLine(text: "Chapter 1", box: first.box)
        let image = TaskVision(lines: [extra], body: Data(), header: Data(), height: host.screen.height)
        found.scan(page, image: image, identities: [], delegated: true)
        XCTAssertNil(found.reason)
        _ = found.scanAX(TaskPage(host.frame(2, [second]), result: [:], controller: control))
        XCTAssertEqual(found.reason, "terms")
        XCTAssertEqual(found.summary["observations"] as? [String], ["o1", "o2"])
    }
}

extension TaskReadingPreviewTests {
    private func line(_ text: String, top: CGFloat, width: CGFloat, left: CGFloat = 19,
                      score: Float = 0.8) -> TaskLine {
        TaskLine(text: text, box: CGRect(x: left, y: top, width: width, height: 17), confidence: score)
    }

    func testOpeningReadUsesExistingPixelsAndReturnsBeforePassingTheLead() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read the opening of the guide"])
        control.standalone = true
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            var route = try TaskRoute(["reading": "document", "limit": 9])
            route.openingPassage = true
            return route
        })
        let cards = [line("The changing coastline", top: 340, width: 155),
                     line("after the last storm", top: 362, width: 162)]
        let body = [line("A small path crosses the dunes and ends", top: 529, width: 341),
                    line("at a lake sheltered by pine trees.", top: 550, width: 276)]
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Dunes", 110)], lines: cards)),
            host.reply(host.frame(2, lines: body), source: "o1", facts: ["contactReleaseQueued": true])
        ]
        planner.decisions = [TaskDecision(steps: [], note: "A small path crosses the dunes", outcome: .answer)]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(planner.contexts.count, 1)
        let scan = try XCTUnwrap(control.reading.last)
        XCTAssertEqual(scan["pausedFor"] as? String, "passage_preview")
        XCTAssertEqual(scan["observations"] as? [String], ["o1", "o2"])
        XCTAssertEqual(scan["termsSatisfied"] as? Bool, false)
        XCTAssertEqual(scan["passageTop"] as? CGFloat, 529)
    }

    func testProseHintsNeverSupplantExplicitSectionsOrTurnCaptionsIntoBodyText() throws {
        let host = try TaskHarness()
        let lead = line("每到春天，孩子们从山脚出发，沿着一条小路", top: 201, width: 329)
        let end = line("走过树林，一直走到山顶。", top: 223, width: 220)
        let image = TaskVision(lines: [lead, end], body: Data(), header: Data(), height: 844)
        XCTAssertNotNil(TaskReadCondition.passage(image, width: 390))
        for lines in [[lead], [lead, line("A different item", top: 270, width: 190)],
                      [lead, line("Another column", top: 223, width: 160, left: 105)],
                      [lead, line("1234567890", top: 223, width: 198)]] {
            let view = TaskVision(lines: lines, body: Data(), header: Data(), height: 844)
            XCTAssertNil(TaskReadCondition.passage(view, width: 390))
        }
        let page = TaskPage(host.frame(1), result: [:])
        for section in [true, false] {
            let step = try TaskStep(["op": "read", "terms": ["Facts"], "section": section], continuous: true)
            var found = TaskReadingEvidence(step, criteria: TaskCriteria())
            found.scan(page, image: image, identities: [], delegated: true)
            XCTAssertNil(found.reason)
            XCTAssertNil(found.summary["passageTop"])
        }
    }
}
