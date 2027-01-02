import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskTextRowTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let body = "A\u{2f00}B \u{65}\u{301} {{o1.r1.f1}}"

    private func list(_ positions: [CGFloat], flags: TaskReply = [:], secret: String = "group") -> [AXNode] {
        var nodes = [AXNode]()
        func add(_ role: String, _ parent: Int?, _ rect: CGRect, _ title: String = "", extra: TaskReply = [:]) {
            let attributes: TaskReply = [
                "label": title, "externalProcessReference": false,
                "frame": ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height],
                "nativeElement": ["pid": 85, "objectID": String(nodes.count + 1)] as TaskReply
            ]
            nodes.append(AXNode(index: nodes.count, parent: parent, role: role,
                                attributes: attributes.merging(extra) { _, new in new }))
        }
        add("application", nil, screen)
        add("window", 0, screen)
        add("table", 1, screen)
        for top in positions {
            let cell = CGRect(x: 0, y: top, width: 390, height: 78)
            add("cell", 2, cell)
            let owner = nodes.count
            add(secret, owner - 1, cell, extra: flags)
            add("text", owner, CGRect(x: 260, y: top + 6, width: 86, height: 18), "Yesterday")
            add("text", owner, CGRect(x: 32, y: top + 8, width: 82, height: 18), "Alice")
            add("text", owner, CGRect(x: 32, y: top + 36, width: 286, height: 24), body)
        }
        return nodes
    }

    private func project(_ nodes: [AXNode]) -> [TaskTextRow] {
        TaskTextRow.project(nodes, layout: AXListContext(nodes, selected: [], screen: screen))?.rows ?? []
    }

    func testProjectedValuesKeepWholeGraphemesAndDistinguishPreviewFromExactText() throws {
        let host = try TaskHarness()
        let term = String(repeating: "a", count: 511) + "🧑🏽‍🚀"
        let whole = try host.projectedEditor(term)
        let longer = try host.projectedEditor(term + "!")
        let fields = try JSONDecoder().decode([TaskElement].self, from: JSONEncoder().encode([whole, longer]))
        XCTAssertEqual(fields.map(\.value), [term, term])
        XCTAssertEqual(fields.map(\.completeValue), [term, nil])
        XCTAssertEqual(fields.map { $0.hasExactValue(term) }, [true, false])
    }

    func testBodyAndPageHeadingShareTheSameSubtreeVisibility() throws {
        for hidden in [false, true] {
            var nodes = Array(list([]).prefix(2))
            let owner: TaskReply = ["pid": 85, "objectID": "9"]
            nodes.append(AXNode(index: 2, parent: 1, role: "group",
                                attributes: ["hidden": hidden, "nativeElement": owner]))
            let attributes: TaskReply = ["label": "North", "externalProcessReference": false,
                                         "nativeElement": ["pid": 85, "objectID": "10"] as TaskReply]
            nodes.append(AXNode(index: 3, parent: 2, role: "heading", attributes: attributes))
            let layout = AXListContext(nodes, selected: [], screen: screen)
            let content = try XCTUnwrap(TaskTextRow.project(nodes, layout: layout))
            XCTAssertEqual(content.titles.map(\.label), hidden ? [] : ["North"])
        }
    }

    private func image(_ positions: [CGFloat]) -> TaskVision {
        let lines = positions.map {
            TaskLine(text: body, box: CGRect(x: 32, y: $0 + 35, width: 237, height: 24))
        }
        return TaskVision(lines: lines, body: Data(), header: Data(), height: 844)
    }

    func testBodySurvivesDuplicatedPathsButNeverBecomesATarget() throws {
        let rows = project(list([180, 180, 180, 300, 300, -90, 880]))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first?.fields.map(\.text), ["Alice", "Yesterday", body])
        let host = try TaskHarness()
        var frame = host.frame(1, [TaskHarness.row("Filter", 50, role: "button")])
        frame.partial = true
        frame.textRows = rows
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read results"])
        let page = TaskPage(frame, result: [:], controller: controller)
        XCTAssertTrue(page.needsBodyText)
        XCTAssertNil(try page.target(TaskStep(["op": "choose", "text": "Alice"]), allowVision: false))
        var memory = TaskEvidence(delegated: true)
        memory.collect(page, vision: nil, terms: [])
        XCTAssertNil(memory.pages.first?["readRows"])
        memory.collect(page, vision: image([300]), terms: [])
        let partial = try XCTUnwrap(memory.pages.first?["readRows"] as? [TaskReply])
        XCTAssertEqual(partial.compactMap { $0["id"] as? String }, ["o1.r2"])
        memory.collect(page, vision: image([180, 300]), terms: [])
        let complete = try XCTUnwrap(memory.pages.first?["readRows"] as? [TaskReply])
        XCTAssertEqual(complete.count, 2)
        XCTAssertTrue(complete.allSatisfy { Set($0.keys) == ["id", "fields", "source"] })
        XCTAssertEqual((complete.first?["fields"] as? [String])?.last.map { Data($0.utf8) }, Data(body.utf8))
        XCTAssertTrue(memory.hits.isEmpty)
        let stamp = CodexTaskPlanner.axReceipts(["evidence": memory.pages])
        XCTAssertNotNil((stamp["axHistory"] as? [TaskReply])?.first?["readRows"])
        XCTAssertFalse(quoted(stamp).contains("Alice"))
    }

    func testClippingForeignAndConcealedSubtreesStayOutOfMemory() {
        for flags: TaskReply in [["visible": false], ["hidden": true], ["structurallyHidden": true],
                                 ["nativeElement": ["pid": 99]], ["externalProcessReference": true]] {
            XCTAssertTrue(project(list([150], flags: flags)).isEmpty)
        }
        for parent in ["secure_text_field", "keyboard", "search_field", "text_view"] {
            XCTAssertTrue(project(list([150], secret: parent)).isEmpty)
        }
        let rows = project(list([140, 340]))
        XCTAssertNil(rows.last?.evidence(id: "o1.r1", vision: image([140]), bottom: 844))
        XCTAssertNil(rows.last?.evidence(id: "o1.r1", vision: image([340]), bottom: 340))
        XCTAssertNil(rows.first?.evidence(id: "o1.r1", vision: nil, bottom: 844))
    }

    func testOnlyDeliveredAndCitedFieldsCanBeCopiedOnceInAnAnswer() throws {
        var history = TaskReviewHistory()
        let field: TaskReply = ["id": "o1.r1", "fields": ["Alice", "Yesterday", body]]
        let page: TaskReply = ["observation": "o1", "readRows": [field]]
        var context: TaskReply = ["evidence": [page]]
        try history.update(&context)
        context["observation"] = "o2"
        try history.update(&context)
        XCTAssertEqual((context["evidence"] as? [TaskReply])?.count, 0)
        let original = "By {{o1.r1.f1}}: {{o1.r1.f3}} / {{o1.r1.f7}}"
        var answer = TaskDecision(steps: [], note: original, outcome: .answer, sources: ["o2"])
        history.expandQuotes(in: &answer)
        XCTAssertEqual(answer.note, original)
        answer.sources = ["o1"]
        answer.outcome = .blocked
        history.expandQuotes(in: &answer)
        XCTAssertEqual(answer.note, original)
        answer.outcome = .answer
        history.expandQuotes(in: &answer)
        XCTAssertEqual(Data(answer.note.utf8), Data("By Alice: \(body) / {{o1.r1.f7}}".utf8))
    }

    func testOptionalRowsCanNeverCrowdOutControls() throws {
        let host = try TaskHarness()
        var frame = host.frame(1, [TaskHarness.row("Read", 85)])
        let bound = try frame.encoded().count
        frame.textRows = project(list([245, 330]))
        frame.navigationTitles = ["Topic"]
        let decoded = try JSONDecoder().decode(TaskFrame.self, from: frame.encoded(limit: bound))
        XCTAssertNil(decoded.textRows)
        XCTAssertEqual(decoded.elements.map(\.label), ["Read"])
    }

    func testLateLargeRowCanDisplaceOlderIntermediateText() throws {
        let host = try TaskHarness()
        var memory = TaskEvidence(delegated: true)
        memory.restore((1...4).map { id in
            ["observation": "o\(id)", "lines": [String(repeating: String(id), count: 1950)]]
        }, truncated: false)
        var frame = host.frame(5)
        let text = String(repeating: "y", count: 2300)
        let field = TaskTextRow.Field(text: text, rect: ScreenRect(screen), visible: true)
        frame.textRows = [TaskTextRow(fields: [field])]
        memory.collect(TaskPage(frame, result: [:]), vision: nil, terms: [])
        XCTAssertEqual(memory.pages.compactMap { $0["observation"] as? String }, ["o1", "o3", "o4", "o5"])
        let rows = try XCTUnwrap(memory.pages.last?["readRows"] as? [TaskReply])
        XCTAssertEqual(rows.first?["fields"] as? [String], [text])
    }
}
