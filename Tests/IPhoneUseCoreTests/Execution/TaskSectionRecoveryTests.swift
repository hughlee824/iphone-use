import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskSectionRecoveryTests: XCTestCase {
    func testDelegatedLookupAndNavigationUseTheSameDisplayTypography() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the contents"])
        let row = TaskHarness.row("\u{2066}Traveler’s log\u{2069}\u{00a0}", 330, role: "unknown")
        let frame = host.frame(1, [row])
        let page = TaskPage(frame, result: [:], controller: controller)
        for operation in ["find", "navigate"] {
            let step = try TaskStep(["op": operation, "text": "Traveler's log"])
            XCTAssertEqual(try page.target(step, allowVision: false)?.point.y, row.center.y)
            XCTAssertNil(try TaskPage(frame, result: [:]).target(step, allowVision: false))
        }
        let find = try TaskStep(["op": "find", "text": "Traveler's log"])
        let label = TaskLine(text: "Traveler’s log ›", box: row.box)
        let image = TaskVision(lines: [label], body: Data(), header: Data(), height: 844)
        XCTAssertNotNil(try page.visualFind(find, image: image))
        XCTAssertFalse(page.sameTitle("Traveler’s log > More", "Traveler's log"))
        XCTAssertFalse(page.sameTitle("Traveler’s logs", "Traveler's log"))
        XCTAssertFalse(page.sameTitle("Traveler’s log: archived", "Traveler's log"))
    }

    func testDecoratedHeadingsCanPauseReadingWithoutProvingAnInlineExpansion() throws {
        let host = try TaskHarness()
        let step = try TaskStep(["op": "read", "section": true, "terms": ["Today's summary"]], continuous: true)
        let page = TaskPage(host.frame(1), result: [:])
        for text in ["Today’s summary >", "Today's Summary›", "Today's summary →", "Today's summary ＞"] {
            let line = TaskLine(text: text, box: CGRect(x: 32, y: 244, width: 128, height: 21), confidence: 0.42)
            let image = TaskVision(lines: [line], body: Data([3]), header: Data([4]), height: host.screen.height)
            var delegated = TaskReadingEvidence(step, criteria: TaskCriteria())
            delegated.scan(page, image: image, identities: [], delegated: true)
            XCTAssertEqual(delegated.reason, "section", text)
            XCTAssertFalse(TaskReadingEvidence.label(text, matches: step.terms[0]))
            var fixed = TaskReadingEvidence(step, criteria: TaskCriteria())
            fixed.scan(page, image: image, identities: [], delegated: false)
            XCTAssertNil(fixed.reason)
        }
        XCTAssertFalse(TaskReadCondition.heading("Today's summary > More", matches: step.terms[0]))
        XCTAssertFalse(TaskReadCondition.heading("More about today's summary", matches: step.terms[0]))
    }

    func testExpandedRowWithSameCaptionNeedsNewBoundContent() throws {
        let host = try TaskHarness()
        var row = TaskHarness.row("Dimensions", 270)
        row.identity = "target"
        row.disclosure = ScreenRect(CGRect(x: 310, y: 280, width: 12, height: 8))
        let prior = TaskPage(host.frame(1, [row]), result: [:])
        let target = TaskTarget(point: row.center, source: "inline_disclosure", label: row.label)
        var text = TaskHarness.row("10 metres", 316, role: "static_text", ref: "e4")
        text.parent = "e2"
        let area = ScreenRect(CGRect(x: 20, y: 270, width: 340, height: 100))
        for mode in ["expanded", "empty", "foreign", "short"] {
            let live = TaskElement(ref: "e2", role: row.role, label: row.label,
                                   rect: mode == "short" ? row.rect : area,
                                   identity: mode == "foreign" ? "other" : row.identity)
            let items = mode == "empty" ? [live] : [live, text]
            let next = TaskPage(host.frame(2, items), result: [:])
            XCTAssertEqual(next.expanded(target, from: prior), mode == "expanded")
        }
    }

    func testSupplementNeedsSameBodyHeadingAndKnownAdjacentField() throws {
        let host = try TaskHarness()
        let step = try TaskStep(["op": "read", "section": true, "terms": ["Details"]], continuous: true)
        var criteria = TaskCriteria()
        criteria.fields = ["Origin", "Access"]
        criteria.headings = step.terms
        criteria.disclosure = "Access"
        let visual = TaskVision(lines: [], body: Data([0, 1]), header: Data([0, 160]), height: host.screen.height)
        var original = TaskReadingEvidence(step, criteria: criteria)
        let opening = host.frame(1, [TaskHarness.row("Details", 320), TaskHarness.row("Origin", 510, ref: "e2")])
        original.scan(TaskPage(opening, result: [:]), image: visual, identities: [], delegated: true)
        original.scan(TaskPage(host.frame(2), result: [:]), image: visual, identities: [], delegated: true)
        XCTAssertEqual(original.reason, "section_review")
        let rows = [TaskHarness.row("Origin", 140), TaskHarness.row("Access", 201, ref: "e2")]
        for index in 0...4 {
            var state = original
            var fresh = host.frame(3, index == 1 ? [rows[1]] : rows)
            fresh.partial = index == 2
            let image = TaskVision(lines: [], body: index == 3 ? Data([185, 25]) : visual.body,
                                   header: index == 4 ? Data([155, 10]) : visual.header, height: visual.height)
            XCTAssertEqual(state.supplement(TaskPage(fresh, result: [:]), image: image), index == 0)
            let seen = try XCTUnwrap(state.summary["observed"] as? [String: String])
            XCTAssertEqual(seen["Origin"], "o1")
            XCTAssertEqual(seen["Access"], index == 0 ? "o3" : nil)
            XCTAssertEqual(state.reason, "section_review")
        }
    }

    func testClippedTitleMustBeTheNearestLabelInTheSameList() throws {
        let screen = CGRect(x: 0, y: 0, width: 360, height: 800)
        func node(_ index: Int, role: String, label: String, parent: Int?, top: Int, pid: Int = 2) -> AXNode {
            AXNode(index: index, parent: parent, role: role, attributes: [
                "label": label, "nativeElement": ["pid": pid, "objectID": String(index + 1)] as TaskReply,
                "frame": ["x": 20, "y": top, "width": 320, "height": 34] as TaskReply
            ])
        }
        let list = node(0, role: "list", label: "", parent: nil, top: 0)
        let heading = node(1, role: "text", label: "Details", parent: 0, top: 42)
        let other = node(2, role: "heading", label: "History", parent: 0, top: 130)
        let cell = node(3, role: "cell", label: "", parent: 0, top: 200)
        let row = node(4, role: "unknown", label: "Access", parent: 3, top: 200)
        func title(_ second: AXNode, _ middle: AXNode) -> String? {
            TaskDisclosure.clippedSection(for: row, in: [list, second, middle, cell, row], screen: screen)
        }
        let spacer = node(2, role: "unknown", label: "", parent: 0, top: 140)
        XCTAssertEqual(title(heading, spacer), "Details")
        var attributes = heading.attributes
        for visible in [true, false] {
            attributes["visible"] = visible
            let marked = AXNode(index: 1, parent: 0, role: "text", attributes: attributes)
            XCTAssertEqual(title(marked, spacer), visible ? "Details" : nil)
        }
        XCTAssertNil(title(heading, other))
        XCTAssertNil(title(node(1, role: "text", label: "Details", parent: 0, top: 42, pid: 4), spacer))
        XCTAssertNil(title(node(1, role: "button", label: "Details", parent: 0, top: 42), spacer))
        XCTAssertNil(title(node(1, role: "text", label: "Details", parent: nil, top: 42), spacer))
    }
}
