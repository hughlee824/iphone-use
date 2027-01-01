import XCTest
@testable import IPhoneUseCore

final class ContinuousTaskTests: XCTestCase {
    private typealias Row = TaskHarness

    private func local(_ extra: TaskReply) throws -> TaskController {
        try TaskController(entry: .local, fields: ["goal": "Read the displayed catalog"].merging(extra) { _, value in
            value
        })
    }

    func testRouteCompilationChainsOnlyTheExactPreviousQuery() throws {
        let request = try local(["route": ["Directory", "Guides"], "queries": ["Travel", "Travel tips"],
                                 "target": "Field notes", "qualifiers": ["Lake"], "first": true,
                                 "reading": "document", "terms": ["Price"], "limit": 12])
        let steps = request.plan.steps
        XCTAssertEqual(steps.map(\.kind), [.navigate, .navigate, .query, .query, .choose, .read])
        XCTAssertNil(steps[2].before)
        XCTAssertEqual(steps[3].before, "Travel")
        XCTAssertTrue(steps[4].first)
        XCTAssertEqual(steps.last?.limit, 12)
        XCTAssertFalse(request.plan.mayDelegate)
        XCTAssertEqual(request.plan.provider, .agent)
    }

    func testLocalEntryRejectsModelOptionsAndUnsafeOrAmbiguousShapes() throws {
        let invalid: [TaskReply] = [
            ["model": "custom"], ["provider": "codex"], ["effort": "low"], ["allowCodex": true],
            ["steps": []], ["reading": "send"], ["route": ["x\nx"]], ["before": "old"], ["first": true],
            ["live": true], ["limit": false], ["limit": 0], ["queries": [42]]
        ]
        for args in invalid { XCTAssertThrowsError(try local(args)) }
        let queries = try local(["queries": ["Hello", "hello", "Hello"]]).plan.steps
        XCTAssertEqual(queries.map(\.text), ["Hello", "hello", "Hello"])
        XCTAssertThrowsError(try TaskController(entry: .delegated, fields: ["goal": "Read", "route": ["Buy"]]))
    }

    func testMissingContextStopsBeforeInputOrDelegation() throws {
        let host = try TaskHarness()
        let page = host.frame(1, [Row.row("Public", 220)])
        host.replies = [try host.reply(page)]
        let reply = try host.continuous(local(["require": ["Private"], "route": ["Public"]]))
        XCTAssertEqual(reply["stopReason"] as? String, "task_initial_context")
        XCTAssertEqual(host.calls, ["batch-inspect"])
        XCTAssertNil(reply["ticket"])
    }

    func testKnownRouteAndReadUseOneLocalRequest() throws {
        let host = try TaskHarness()
        let folder = Row.row("Collections, 8 items", 240)
        let topic = Row.row("Resources", 420)
        let pages = [host.frame(1, [folder, Row.row("World", 300)]),
                     host.frame(2, [topic, Row.row("Archive", 500)]),
                     host.frame(3, [Row.row("Resource List", 230), Row.row("Trail fee", 300)])]
        host.replies = try [host.reply(pages[0]), host.reply(pages[1], source: "o1"),
                            host.reply(pages[2], source: "o2")]
        let reply = try host.continuous(local(["route": ["Collections", "Resources"], "terms": ["Trail fee"]]))
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "tap"])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["plannerTurns"] as? Int, 0)
        XCTAssertEqual((reply["completed"] as? [TaskReply])?.count, 3)
        XCTAssertEqual((reply["evidence"] as? [TaskReply])?.count, 3)
        XCTAssertEqual(reply["execution"] as? String, "run-local")
    }

    func testAmbiguityPausesAndOneDecisionKeepsTheOriginalRead() throws {
        let host = try TaskHarness()
        let initial = host.frame(1, [Row.row("Lake", 205), Row.row("Lake", 520, ref: "e2"),
                                     Row.row("North Lake", 420, ref: "e3")])
        let ticket = UUID().uuidString
        host.replies = try [host.reply(initial), ["ok": true, "ticket": ticket]]
        let halted = try host.continuous(local(["route": ["Lake"], "terms": ["Price"]]))
        XCTAssertEqual(halted["next"] as? String, "need_decision")
        XCTAssertEqual(halted["ticket"] as? String, ticket)
        XCTAssertEqual(host.calls, ["batch-inspect", "batch-inspect"])
        let checkpoint = try XCTUnwrap(host.fields.last?["taskCheckpoint"] as? TaskReply)
        let steps = [["op": "navigate", "text": "North Lake"]]
        var tickets: [String] = []
        let controller = try TaskController(entry: .resume, fields: ["ticket": ticket, "steps": steps]) {
            tickets.append($0)
            return checkpoint
        }
        XCTAssertEqual(tickets, [ticket])
        XCTAssertEqual(controller.plan.steps.map(\.kind), [.navigate, .read])
        host.replies = try [host.reply(initial), host.reply(host.frame(2, [Row.row("Price", 290)]), source: "o1")]
        let resumed = try host.continuous(controller)
        XCTAssertEqual(resumed["revision"] as? Int, 1)
        XCTAssertEqual(resumed["ok"] as? Bool, true)
        XCTAssertEqual(host.calls.suffix(2), ["batch-inspect", "tap"])
        XCTAssertEqual((resumed["evidence"] as? [TaskReply])?.count, 2)
    }

    func testResumeStaysOnItsOriginalDisplay() throws {
        let host = try TaskHarness()
        let checkpoint: TaskReply = ["goal": "Explore", "remaining": [], "completed": [], "display": "other",
                                     "bundle": "test.reader", "revisions": 0, "operations": 2,
                                     "pages": [], "truncated": false]
        let steps = [["op": "navigate", "text": "Index"]]
        let fields: TaskReply = ["ticket": UUID().uuidString, "steps": steps]
        let controller = try TaskController(entry: .resume, fields: fields) { _ in checkpoint }
        host.replies = [try host.reply(host.frame(1, [Row.row("Index", 180)]))]
        let reply = try host.continuous(controller)
        XCTAssertEqual(reply["stopReason"] as? String, "task_resume_expired")
        XCTAssertEqual(host.calls, ["batch-inspect"])
    }

    func testUnknownTransportCannotIssueACorrectionTicket() throws {
        let host = try TaskHarness()
        let source = host.frame(1, [Row.row("Map", 360)])
        host.replies = [try host.reply(source), ["ok": false, "outcome": "unknown", "error": ["code": "dropped"]]]
        let result = try host.continuous(local(["route": ["Map", "Park"]]))
        XCTAssertEqual(result["inputUnresolved"] as? Bool, true)
        XCTAssertNil(result["ticket"])
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
    }
}
