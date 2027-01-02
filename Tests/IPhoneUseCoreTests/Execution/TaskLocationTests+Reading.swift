import XCTest
@testable import IPhoneUseCore

extension TaskLocationTests {
    func testCaptionAndAdjacentBodySurviveOneLocalRead() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let caption = line(phrase, 510)
        let adjacent = line("Flowers open at sunset and remain open all night.", 250)
        host.replies = try [
            host.reply(host.frame(1, bar(phrase, "1 of 4"), lines: [caption])),
            host.reply(host.frame(2, lines: [caption]), source: "o1", facts: touch),
            host.reply(host.frame(3, lines: [adjacent]), source: "o2", facts: touch)
        ]
        let result = try runLookup(host, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "swipe"])
        XCTAssertEqual(result["route"] as? [String], ["reuse", "close", "context"])
        XCTAssertEqual(result["pausedFor"] as? String, "context")
        let pages = try XCTUnwrap(planner.contexts.first?["evidence"] as? [TaskReply])
        let kinds = pages.compactMap { $0["document"] as? String }
        XCTAssertTrue(kinds.contains("near_match"))
        XCTAssertTrue(kinds.contains("context"))
    }

    func testDirectOutlineUsesExactFreshRowAndPreservesStructure() throws {
        let host = try TaskHarness()
        let menu = TaskHarness.row("Table of Contents", 110, role: "button")
        host.replies = try [
            host.reply(host.frame(1, [menu])),
            host.reply(host.frame(2, lines: [line("Dawn", 130), line(phrase, 410)]), source: "o1", facts: touch),
            host.reply(host.frame(3, lines: [line(body, 210)]), source: "o2", facts: touch)
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, 421)
        XCTAssertEqual(report["route"] as? [String], ["outline", "heading"])
        XCTAssertEqual(report["headings"] as? [String], ["Dawn", phrase])
    }

    func testScanHandsStructureToThreadInsteadOfPassingItDuringLongRead() throws {
        let host = try TaskHarness()
        let choices = [line("▸ Morning", 210), line("▸ Seasons", 328)]
        host.replies = try [
            host.reply(host.frame(1, lines: [line("Introduction", 140)])),
            host.reply(host.frame(2, lines: choices), source: "o1", facts: touch)
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(report["headings"] as? [String], choices.map(\.text))
        XCTAssertEqual(report["pausedFor"] as? String, "outline")
    }

    func testAmbiguousChoicesStayWithPlannerAndExplicitCommandsAreUntouched() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub(), controller = try control()
        let choose = try TaskReview.decode("""
        {"outcome":"act","replace":"first","sources":[],"note":"",
         "steps":[{"op":"point","text":"my choice","values":{"x":148,"y":420}}]}
        """, delivered: [])
        planner.decisions = [choose, answer]
        let first = TaskHarness.row("Find in document", 50, role: "button")
        let second = TaskHarness.row("Find in document", 400, role: "button", ref: "e2")
        host.replies = try [host.reply(host.frame(1, [first, second])),
                            host.reply(host.frame(2, lines: [line(body, 150)]), source: "o1", facts: touch)]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, 420)
        XCTAssertEqual(planner.contexts.count, 2)
    }

    func testUncertainEditOnlyYieldsEvidenceAndIsNeverReissued() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub(), controller = try control()
        planner.decisions = [answer]
        host.replies = try [
            host.reply(host.frame(1, bar("Find"))),
            host.reply(host.frame(2, bar("Find")), source: "o1")
        ]
        let response = try host.continuous(controller, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(response["inputUnresolved"] as? Bool, true)
        XCTAssertEqual(response["automaticReplayAllowed"] as? Bool, false)
        XCTAssertTrue(planner.contexts.allSatisfy { $0["readOnly"] as? Bool == true })
    }

    func testOrdinaryReadAndFindKeepTheirExistingSemantics() throws {
        let intent = try TaskRoute(["terms": [phrase], "reading": "document"])
        XCTAssertEqual(try intent.compile().map(\.kind), [.read])
        let normal = try TaskStep(["op": "find", "text": "Morning"])
        XCTAssertEqual(normal.kind, .find)
        XCTAssertFalse(normal.locatingPassage)
    }

    func testOnlyDocumentControlsDescribeAScopedLookup() throws {
        let host = try TaskHarness()
        let rows = [TaskHarness.row("Search", 96, role: "search_field", focused: true),
                    TaskHarness.row("Find", 140, role: "button", ref: "e2"),
                    TaskHarness.row("Next result, then close", 230, role: "button", ref: "e3")]
        let ordinary = TaskDocumentControls(TaskPage(host.frame(1, rows), result: [:]))
        XCTAssertNil(ordinary.entry)
        XCTAssertNil(ordinary.bar)
        XCTAssertNil(ordinary.target(.next))
        let editor = TaskHarness.row("在文档中查找", 65, role: "text_field", value: "旧词")
        let inside = TaskDocumentControls(TaskPage(host.frame(2, [editor]), result: [:]))
        XCTAssertEqual(inside.bar?.text, "旧词")
        let single = TaskDocumentControls(TaskPage(host.frame(3, bar(phrase, "1 of 1")), result: [:]))
        XCTAssertEqual(single.bar?.hasOtherResults, false)
    }

    func testTextAndVisualLandmarksSurviveIntermediatePagesAndMerges() throws {
        let host = try TaskHarness()
        var memory = TaskEvidence(delegated: true)
        var pictures = TaskPictures()
        for index in 1...55 {
            let frame = host.frame(index, [TaskHarness.row("view \(index)", 240)], body: 12)
            let file = host.folder.appendingPathComponent(frame.observation)
            let page = TaskPage(frame, result: ["screenshot": file.path])
            memory.collect(page, vision: nil, terms: [])
            let key = index == 2 || index == 3
            if key {
                memory.landmark(frame.observation, kind: index == 2 ? "outline" : "passage")
                memory.collect(page, vision: nil, terms: [])
            }
            let priority: TaskPictures.Priority = key ? (index == 2 ? .navigation : .passage) : .ordinary
            pictures.save(page, priority: priority, delegated: true, prior: nil)
        }
        XCTAssertEqual(memory.pages.compactMap { $0["document"] as? String }, ["outline", "passage"])
        XCTAssertTrue(memory.truncated)
        XCTAssertEqual(pictures.pictures.count, 4)
        XCTAssertTrue(Set(["o2", "o3", "o55"]).isSubset(of: pictures.pictures.map(\.id)))
    }
}
