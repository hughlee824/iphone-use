import XCTest
@testable import IPhoneUseCore

final class TaskSearchScopeTests: XCTestCase {
    private func landing(_ host: TaskHarness, separate: Bool) -> TaskFrame {
        let generic = TaskHarness.row("Search", 165, role: "button")
        let specific = TaskHarness.row("Search folder", separate ? 335 : 165, role: "button", ref: "e2")
        let alias = TaskHarness.row("Search folder", separate ? 335 : 165, role: "button", ref: "e3")
        let decoy = TaskHarness.row("Searching", 445, role: "button", ref: "e4")
        return host.frame(1, [generic, specific, alias, decoy])
    }

    private func run(_ route: [String], separate: Bool) throws -> (TaskReply, TaskHarness) {
        let host = try TaskHarness()
        let home = landing(host, separate: separate)
        let box = TaskHarness.row("Search", 65, role: "search_field", value: "", focused: true)
        let edited = TaskHarness.row("Search", 65, role: "search_field", value: "trail", focused: true)
        host.replies = try [host.reply(home)]
        var focused = host.frame(2, [box])
        focused.keyboard = true
        host.replies += try [host.reply(focused, source: "o1", facts: ["contactReleaseQueued": true]),
                             host.reply(host.frame(3, [edited]), source: "o2")]
        let plan = try TaskController(entry: .local, fields: [
            "goal": "Filter the folder", "route": route, "queries": ["trail"], "live": true
        ])
        return (try host.continuous(plan), host)
    }

    func testExactSearchIsUsedEvenWhenAnotherScopeIsAlsoVisible() throws {
        for route in [[], ["Search"]] {
            let (reply, host) = try run(route, separate: true)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
            XCTAssertEqual(host.fields[1]["y"] as? CGFloat, 187)
        }
    }

    func testCallerSelectsTheSpecificScopeAndKeepsTheRemainingQuery() throws {
        let host = try TaskHarness()
        let home = landing(host, separate: true)
        let state: TaskReply = ["goal": "Filter the folder", "display": "one", "bundle": "test.reader",
                                "operations": 1, "revisions": 0, "pages": [], "completed": [], "truncated": false,
                                "remaining": [["op": "query", "text": "trail", "submit": false] as TaskReply]]
        let plan = try TaskController(entry: .resume, fields: [
            "ticket": UUID().uuidString, "steps": [["op": "select", "text": "o1:e2"]], "replace": "insert"
        ]) { _ in state }
        let field = TaskHarness.row("Search", 65, role: "search_field", value: "", focused: true)
        host.replies = try [
            host.reply(home), host.reply(host.frame(2, [field]), source: "o1", facts: ["contactReleaseQueued": true]),
            host.reply(host.frame(3), source: "o2", facts: ["keyboardReleaseQueued": true])
        ]
        let reply = try host.continuous(plan)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
        XCTAssertEqual(host.fields[1]["reference"] as? String, "o1:e2")
        XCTAssertEqual(host.fields.last?["text"] as? String, "trail")
    }

    func testDelayedSelectionUsesLiveAliasesOnlyWithinTheSameConnection() throws {
        let host = try TaskHarness()
        var item = TaskHarness.row("Find trail", 216, role: "button")
        item.identity = "range"
        var other = TaskHarness.row("Find trail", 216, role: "button", ref: "e2")
        other.identity = item.identity
        var old = host.frame(1, [item])
        old.axLease = "lease"
        let step = try TaskStep(["op": "select", "text": "o1:e1"], continuous: true)
        var page = host.frame(2, [item, other])
        page.axLease = old.axLease
        XCTAssertNoThrow(try TaskPage(page, result: [:]).selection(step, decision: old))
        page.axLease = "new"
        XCTAssertThrowsError(try TaskPage(page, result: [:]).selection(step, decision: old))
        other.disabled = true
        page = host.frame(3, [item, other])
        page.axLease = old.axLease
        XCTAssertNoThrow(try TaskPage(page, result: [:]).selection(step, decision: old))
    }

    func testExplicitScopeAndSamePhysicalControlNeedNoAdditionalDecision() throws {
        for separate in [false, true] {
            let (reply, host) = try run([separate ? "Search folder" : "Search"], separate: separate)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
        }
    }
}
