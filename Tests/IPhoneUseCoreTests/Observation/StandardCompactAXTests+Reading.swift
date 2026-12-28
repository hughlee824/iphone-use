import XCTest
@testable import IPhoneUseCore

extension StandardCompactAXTests {
    private var passage: String {
        "Trail notes\nAfter the bridge, follow the \"blue\" signs.\nThe last gate closes at dusk."
    }

    private func block(_ item: AXNode, _ fields: [String: Any]) -> AXNode {
        AXNode(index: item.index, parent: item.parent, role: item.role,
               attributes: item.attributes.merging(fields) { _, new in new })
    }

    private var readingList: [AXNode] {
        [
            node(0, nil, ("collection_view", ""), "", (0, 180)),
            node(1, 0, ("cell", ""), "", (0, 140)),
            node(2, 1, ("text", ""), "Map", (8, 20), visible: true),
            node(3, 0, ("cell", ""), "Row summary", (140, 200)),
            node(4, 3, ("group", ""), "", (140, 200)),
            block(node(5, 4, ("group", ""), "Park guide", (150, 190)), ["value": passage, "reportedChildCount": 1]),
            node(6, 5, ("group", ""), "", (150, 190))
        ]
    }

    func testClippedContentWithAnEmptyWrapperReachesPlannerAsTextOnly() throws {
        let source = capture(readingList)
        let harness = try TaskHarness()
        let result = try ObservationCache(directory: harness.folder).store(source)
        let page = TaskPage(harness.frame(1), result: result)
        let text = page.planningText
        XCTAssertTrue(text.contains(#"[e6?] group "Park guide" ax_value="# + quoted(passage)))
        XCTAssertTrue(text.contains("read_only=true @0,150,100,190 clip=0,150,100,30"))
        XCTAssertFalse(text.contains("Row summary"))
        XCTAssertFalse(text.contains("screenshot="))
        XCTAssertEqual(PresentedAX.project(source).indices, [2])
        XCTAssertNil(source.nodes[5].attributes["visible"])
    }

    private func passagePage() throws -> TaskPage {
        let source = capture(readingList)
        var meta = source.metadata
        let bounds = try XCTUnwrap(meta["screenFrame"] as? TaskReply)
        meta["screenContext"] = ["orientation": 1, "keyboardCount": 0, "screen": bounds, "scope": bounds] as TaskReply
        meta["sessionGeneration"] = "generation"
        meta["displayID"] = UInt64(1)
        meta["displayRotation"] = "rot0"
        meta["axScope"] = "application"
        let host = try TaskHarness()
        let cache = ObservationCache(directory: host.folder)
        let result = try cache.store(CapturedObservation(nodes: source.nodes, metadata: meta, screenshot: Data()))
        let projected = try cache.projection(of: XCTUnwrap(cache.entries.last))
        let wire = try JSONDecoder().decode(TaskFrame.self, from: projected.encoded())
        return TaskPage(wire, result: result)
    }

    func testReadOnlyWordsReachLaterReviewWithoutBecomingTargetsOrTermMatches() throws {
        let opening = try passagePage()
        XCTAssertFalse(opening.frame.elements.contains { $0.label == "Park guide" })
        XCTAssertFalse(opening.labels.contains { $0.text.contains("dusk") })
        var memory = TaskEvidence(delegated: true)
        for _ in 0..<2 { memory.collect(opening, vision: nil, terms: ["dusk"]) }
        XCTAssertTrue(memory.hits.isEmpty)
        var history = TaskReviewHistory()
        var context: TaskReply = ["observation": "o2", "ax": "obs=o2 ax=unavailable", "evidence": memory.pages]
        try history.update(&context)
        let evidence = try XCTUnwrap((context["evidence"] as? [TaskReply])?.first)
        XCTAssertEqual(evidence["observation"] as? String, opening.frame.observation)
        XCTAssertEqual(evidence["axPassages"] as? [String], ["Park guide", passage])
        let receipt = CodexTaskPlanner.axReceipts(context)
        let prior = try XCTUnwrap((receipt["axHistory"] as? [TaskReply])?.first)
        XCTAssertEqual(prior["observation"] as? String, opening.frame.observation)
        let parts = try XCTUnwrap(prior["passages"] as? [TaskReply])
        XCTAssertEqual(parts.last?["axBytes"] as? Int, passage.utf8.count)
        let serialized = try XCTUnwrap(String(data: jsonData(receipt), encoding: .utf8))
        XCTAssertFalse(serialized.contains("dusk"))
        var later: TaskReply = ["evidence": memory.pages]
        try history.update(&later)
        XCTAssertTrue(try XCTUnwrap(later["evidence"] as? [TaskReply]).isEmpty)
    }

    func testCurrentCompactBodySentOnceAndTruncatedBodyStillRecoverable() throws {
        let page = try passagePage()
        var memory = TaskEvidence(delegated: true)
        memory.collect(page, vision: nil, terms: [])
        for current in [page.planningText, "obs=o1 output_deferred=true"] {
            var history = TaskReviewHistory()
            var context: TaskReply = ["observation": page.frame.observation, "ax": current, "evidence": memory.pages]
            try history.update(&context)
            let item = try XCTUnwrap((context["evidence"] as? [TaskReply])?.first)
            let extra = item["axPassages"] as? [String]
            XCTAssertEqual(extra, current == page.planningText ? nil : ["Park guide", passage])
            var next: TaskReply = ["observation": "o2", "evidence": memory.pages]
            try history.update(&next)
            XCTAssertTrue(try XCTUnwrap(next["evidence"] as? [TaskReply]).isEmpty)
        }
        var local = TaskEvidence()
        local.collect(page, vision: nil, terms: [])
        XCTAssertNil(local.pages.first?["axPassages"])
    }

    func testOptionalPassageFitsExistingEvidenceAndTransportLimits() throws {
        var frame = try passagePage().frame
        frame.axPassages = nil
        let limit = try frame.encoded().count
        frame.axPassages = [String(repeating: "内容", count: 2_500)]
        let fallback = try JSONDecoder().decode(TaskFrame.self, from: frame.encoded(limit: limit))
        XCTAssertNil(fallback.axPassages)
        XCTAssertEqual(fallback.elements.map(\.ref), frame.elements.map(\.ref))
        var memory = TaskEvidence(delegated: true)
        memory.collect(TaskPage(frame, result: [:]), vision: nil, terms: [])
        let kept = try XCTUnwrap(memory.pages.first?["axPassages"] as? [String])
        XCTAssertLessThanOrEqual(kept.joined().count, 2_000)
        XCTAssertTrue(memory.truncated)
    }

    func testReadingContentSkipsAggregatesAndUnexposedText() {
        var cases: [[AXNode]] = []
        for (index, fields) in [(2, ["visible": false] as [String: Any]), (4, ["structurallyHidden": true]),
                                (5, ["visible": false]), (5, ["reportedChildCount": 2]),
                                (5, ["nativeAttributes": ["2004": 0x1000]]),
                                (4, ["nativeAttributes": ["2004": 0x1000000]]),
                                (5, ["externalProcessReference": true]),
                                (6, ["label": "Separate field"]), (6, ["value": "Other content"])] {
            var items = readingList
            items[index] = block(items[index], fields)
            cases.append(items)
        }
        for replacement in [
            node(3, 0, ("cell", ""), "", (210, 180)),
            node(4, 3, ("keyboard", ""), "", (140, 200)),
            node(4, 3, ("secure_text_field", ""), "", (140, 200)),
            node(4, 3, ("button", ""), "", (140, 200)),
            node(6, 5, ("button", ""), "", (210, 40))
        ] {
            var items = readingList
            items[replacement.index] = replacement
            cases.append(items)
        }
        for items in cases {
            let lines = StandardCompactAX.lines(capture(items), id: "o1")
            XCTAssertFalse(lines.contains { $0.contains("Park guide") || $0.contains("last gate") })
        }
    }

    func testClippedRowValuesAndUnrelatedPanesAreNotPassages() {
        let source = capture([
            node(0, nil, ("table", ""), "", (0, 120), visible: true),
            block(node(1, 0, ("unknown", "UITableViewCellAccessibilityElement"), "Summary", (80, 80)),
                  ["value": passage]),
            node(2, nil, ("scroll_view", ""), "", (120, 80)),
            block(node(3, 2, ("group", ""), "Background", (130, 40)), ["value": passage])
        ])
        let lines = StandardCompactAX.lines(source, id: "o1")
        XCTAssertFalse(lines.contains { $0.contains("last gate") || $0.contains("read_only=true") })
    }

    func testScrollPassagesKeepTheirOwnTextWithoutDuplicatingVisibleContent() {
        let source = capture([
            node(0, nil, ("scroll_view", ""), "", (10, 170)),
            node(1, 0, ("text", ""), "Opening", (15, 20), visible: true),
            node(2, 0, ("group", ""), passage, (35, 145)),
            block(node(3, 0, ("group", ""), "Next", (170, 70)), ["value": "单行正文"]),
            block(node(4, 0, ("group", ""), "Closing", (175, 5), visible: true), ["value": "Visible body"]),
            block(node(5, 0, ("group", ""), "Offscreen", (180, 20)), ["value": "Outside"])
        ])
        let lines = StandardCompactAX.lines(source, id: "o1")
        XCTAssertEqual(lines.filter { $0.contains(quoted(passage)) }.count, 1)
        XCTAssertEqual(lines.filter { $0.contains("单行正文") }.count, 1)
        XCTAssertEqual(lines.filter { $0.contains("Visible body") }.count, 1)
        XCTAssertFalse(lines.contains { $0.contains("Outside") })
        var partial = source.metadata
        partial["axStatus"] = "partial"
        let snapshot = CapturedObservation(nodes: source.nodes, metadata: partial, screenshot: Data())
        XCTAssertFalse(StandardCompactAX.lines(snapshot, id: "o2").contains { $0.contains("read_only=true") })
    }
}
