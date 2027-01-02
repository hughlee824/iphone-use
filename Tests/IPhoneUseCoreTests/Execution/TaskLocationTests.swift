import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskLocationTests: XCTestCase {
    let key: TaskReply = ["keyboardReleaseQueued": true]
    let touch: TaskReply = ["contactReleaseQueued": true]
    let phrase = "Night garden"
    let body = "Night garden is a collection of small plants growing in a shady valley. " +
        "The flowers open at sunset and stay open throughout the night."
    let answer = TaskDecision(steps: [], note: "Reviewed", outcome: .answer)

    func control(term: String? = nil) throws -> TaskController {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Locate the named passage"])
        controller.standalone = true
        let intent = """
        {"flags":[],"route":[],"queries":[],"scope":null,"selection":null,
        "scan":{"reading":"locate","terms":["\(term ?? phrase)"],"cues":[],"fields":[],"section":false,
        "disclosure":null,"minimum":1,"limit":4}}
        """
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute.decode(intent, goal: "Locate the named passage", bounds: nil)
        })
        return controller
    }

    func runLookup(_ host: TaskHarness, planner: TaskPlannerStub = TaskPlannerStub(),
                   term: String? = nil) throws -> TaskReply {
        let controller = try control(term: term)
        planner.decisions.append(answer)
        let response = try host.continuous(controller, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true, String(describing: response["error"]))
        XCTAssertEqual(planner.contexts.count, 1)
        return try XCTUnwrap(controller.reading.last)
    }

    func bar(_ value: String, _ count: String? = nil) -> [TaskElement] {
        var nodes = [
            TaskHarness.row(value, 80, role: "unknown", value: value),
            TaskHarness.row("Previous Result", 80, role: "button", ref: "e2"),
            TaskHarness.row("Next Result", 80, role: "button", ref: "e3"),
            TaskHarness.row("Close", 80, role: "button", ref: "e4")
        ]
        if let count { nodes.append(TaskHarness.row(count, 80, role: "text", ref: "e5")) }
        return nodes
    }

    func line(_ text: String, _ top: CGFloat) -> TaskLine {
        TaskLine(text: text, box: CGRect(x: 30, y: top, width: 312, height: 22))
    }

    func testDocumentMenuToDelayedPassageUsesOneLiveEditNoReturnOrModelRefresh() throws {
        let host = try TaskHarness()
        let menu = TaskHarness.row("Document Menu, view options", 740, role: "button")
        let item = TaskHarness.row("Find in document", 200, role: "unknown")
        host.replies = try [
            host.reply(host.frame(1, [menu])),
            host.reply(host.frame(2, [item]), source: "o1", facts: touch),
            host.reply(host.frame(3, bar("Find")), source: "o2", facts: touch),
            host.reply(host.frame(4, bar(phrase, "1 of 3"), lines: [line(phrase, 80)]), source: "o3", facts: key),
            host.reply(host.frame(5, bar(phrase, "1 of 3"), lines: [line(body, 340)]))
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "tap", "type", "observe"])
        XCTAssertEqual(host.fields[3]["text"] as? String, phrase)
        XCTAssertEqual(host.fields[3]["mode"] as? String, "insert")
        XCTAssertEqual(report["route"] as? [String], ["menu", "find", "enter", "refresh"])
        XCTAssertEqual(report["observed"] as? [String: String], [body: "o5"])
    }

    func testActiveFilterReusesSameQueryAndOnlyReplacesDifferentText() throws {
        for replace in [false, true] {
            let host = try TaskHarness()
            let start = replace ? bar("Old", "2 / 3") : bar(phrase.lowercased(), "1 / 2")
            host.replies = try [host.reply(host.frame(1, start, lines: replace ? [] : [line(body, 260)]))]
            if replace {
                let hit = host.frame(2, bar(phrase, "1 / 2"), lines: [line(body, 330)])
                host.replies.append(try host.reply(hit, source: "o1", facts: key))
            }
            let report = try runLookup(host)
            XCTAssertEqual(host.calls, replace ? ["batch-inspect", "type"] : ["batch-inspect"])
            if replace { XCTAssertEqual(host.fields.last?["mode"] as? String, "replace") }
            XCTAssertEqual(report["route"] as? [String], replace ? ["replace"] : ["reuse"])
            XCTAssertEqual(report["pausedFor"] as? String, "passage")
        }
    }

    func testDocumentSearchMovesFromDraftToNamedFieldBeforeReplacing() throws {
        let bar = TaskHarness.row("Find on page", 80, role: "search_field", value: "Old")
        let draft = TaskHarness.row("Draft", 340, role: "text_view", ref: "e2", value: "Keep", focused: true)
        for rows in [[bar, draft], [draft, bar]] {
            let host = try TaskHarness()
            var initial = host.frame(1, rows)
            initial.keyboard = true
            let hit = host.frame(3, self.bar(phrase, "1 / 3"), lines: [line(body, 260)])
            host.replies = try [
                host.reply(initial), host.reply(host.frame(2), source: "o1", facts: touch),
                host.reply(hit, source: "o2", facts: key)
            ]
            let report = try runLookup(host)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
            XCTAssertEqual(host.fields.dropFirst().first?["y"] as? CGFloat, bar.center.y)
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
            XCTAssertEqual(host.fields.last?["mode"] as? String, "replace")
            XCTAssertEqual(report["pausedFor"] as? String, "passage")
        }
    }

    func testFindNeverReusesATruncatedValueAsTheWholeTerm() throws {
        let host = try TaskHarness()
        let term = String(repeating: "a", count: 512)
        let field = try host.projectedEditor(term + "-extra", label: "Find on page")
        let hit = host.frame(2, bar(term, "1 of 1"), lines: [line(term + " is here", 250)])
        host.replies = try [host.reply(host.frame(1, [field])), host.reply(hit, source: "o1", facts: key)]
        let report = try runLookup(host, term: term)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["mode"] as? String, "replace")
        XCTAssertEqual(host.fields.last?["text"] as? String, term)
        XCTAssertEqual(report["route"] as? [String], ["replace"])
    }

    func testFindCountsUseTheTotalAndKeepVisiblePassages() throws {
        for count in ["01 of 03", "01 / 03", "0 / 3", "0 共 3", "10 / 12"] {
            let host = try TaskHarness()
            let initial = host.frame(1, bar(phrase, count), lines: [line(body, 330)])
            let controls = TaskDocumentControls(TaskPage(initial, result: [:]))
            XCTAssertEqual(controls.bar?.noResult, false, count)
            XCTAssertEqual(controls.bar?.hasOtherResults, true, count)
            host.replies = [try host.reply(initial)]
            let report = try runLookup(host)
            XCTAssertEqual(report["pausedFor"] as? String, "passage", count)
            XCTAssertEqual(report["observed"] as? [String: String], [body: "o1"])
            XCTAssertEqual(host.calls, ["batch-inspect"])
        }
    }

    func testBodyAlreadyVisibleAndWrappedAcrossLinesNeedsNoNavigation() throws {
        let host = try TaskHarness()
        let rows = ["A long walk through Night", "garden before the flowers close.",
                    "Bright blossoms glow in moonlight", "and attract pollinating insects."]
        let lines = rows.enumerated().map { line($0.element, 180 + CGFloat($0.offset * 26)) }
        let menu = TaskHarness.row("Page options", 740, role: "button")
        host.replies = try [host.reply(host.frame(1, [menu], lines: lines))]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect"])
        XCTAssertEqual(report["pausedFor"] as? String, "passage")
    }

    func testUnknownDocumentSurfaceReturnsChoicesWithoutEnteringGlobalSearch() throws {
        let host = try TaskHarness()
        let menu = TaskHarness.row("Document menu", 640, role: "button")
        var unknown = host.frame(2, [TaskHarness.row("Search", 50, role: "search_field")])
        unknown.stable = true
        host.replies = try [host.reply(host.frame(1, [menu])), host.reply(unknown, source: "o1", facts: touch)]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(report["pausedFor"] as? String, "document_menu")
    }

    func testZeroResultsDisplayNeverClaimsTheQueryEchoAsAPassage() throws {
        let host = try TaskHarness()
        host.replies = try [host.reply(host.frame(1, bar(phrase, "0 / 0"), lines: [line(phrase, 82)]))]
        let report = try runLookup(host)
        XCTAssertEqual(report["pausedFor"] as? String, "no_matches_shown")
        XCTAssertEqual((report["observed"] as? [String: String])?.isEmpty, true)
        XCTAssertEqual(host.calls, ["batch-inspect"])
    }

    func testOneReviewCanDelegateLocalFindFromAnImageOnlyToolbar() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Locate"])
        let choose = try TaskReview.decode("""
        {"outcome":"act","replace":"first","sources":[],"note":"",
         "steps":[{"op":"locate","text":"\(phrase)","values":{"limit":3,"terms":[]}}]}
        """, delivered: [])
        planner.decisions = [choose, answer]
        host.replies = try [
            host.reply(host.frame(1, lines: [line("Find in document", 63)])),
            host.reply(host.frame(2, bar(phrase, "1 of 3"), lines: [line(body, 360)]), source: "o1", facts: touch)
        ]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(planner.contexts.count, 2)
    }
}
