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
        if separate && route != ["Search folder"] {
            host.replies.append(["ok": true, "ticket": UUID().uuidString])
        } else {
            var focused = host.frame(2, [box])
            focused.keyboard = true
            host.replies += try [host.reply(focused, source: "o1"),
                                 host.reply(host.frame(3, [edited]), source: "o2")]
        }
        let plan = try TaskController(entry: .local, fields: [
            "goal": "Filter the folder", "route": route, "queries": ["trail"], "live": true
        ])
        return (try host.continuous(plan), host)
    }

    func testTwoDistinctSearchScopesReturnToCallerBeforeFirstTap() throws {
        for route in [[], ["Search"]] {
            let (reply, host) = try run(route, separate: true)
            XCTAssertEqual(reply["stopReason"] as? String, "task_search_scope")
            XCTAssertEqual(reply["next"] as? String, "need_decision")
            XCTAssertEqual((reply["searchControls"] as? [TaskReply])?.count, 2)
            XCTAssertEqual(host.calls, ["batch-inspect", "batch-inspect"])
        }
    }

    func testAnExplicitChoiceResumesThePendingSearchExactlyOnce() throws {
        for route in [[], ["Search"]] {
            let (blocked, host) = try run(route, separate: true)
            let checkpoint = try XCTUnwrap(host.fields.last?["taskCheckpoint"] as? TaskReply)
            let token = try XCTUnwrap(blocked["ticket"] as? String)
            let home = landing(host, separate: true)
            let step = ["op": "select", "text": "o1:e2"]
            let plan = try TaskController(entry: .resume, fields: [
                "ticket": token, "steps": [step], "replace": route.isEmpty ? "insert" : "first"
            ]) { _ in checkpoint }
            let field = TaskHarness.row("Search", 65, role: "search_field", value: "", focused: true)
            let result = TaskHarness.row("Search", 65, role: "search_field", value: "trail", focused: true)
            var opened = host.frame(2, [field])
            opened.keyboard = true
            host.replies = try [host.reply(home), host.reply(opened, source: "o1"),
                                host.reply(host.frame(3, [result]), source: "o2")]
            let reply = try host.continuous(plan)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls.suffix(3), ["batch-inspect", "tap", "type"])
            XCTAssertEqual(host.calls.filter { $0 == "type" }.count, 1)
            XCTAssertEqual(host.fields.last?["text"] as? String, "trail")
        }
    }

    func testDelayedSelectionResolvesEquivalentLiveAliasesEvenAfterReconnect() throws {
        let host = try TaskHarness()
        var item = TaskHarness.row("Find trail", 216, role: "button")
        item.identity = "range"
        var other = TaskHarness.row("Find trail", 216, role: "button", ref: "e2")
        other.identity = item.identity
        var old = host.frame(1, [item])
        old.axLease = "lease"
        let step = try TaskStep(["op": "select", "text": "o1:e1"], continuous: true, selection: true)
        var page = host.frame(2, [item, other])
        page.axLease = old.axLease
        XCTAssertNoThrow(try TaskPage(page, result: [:]).selection(step, decision: old))
        page.axLease = "new"
        XCTAssertNoThrow(try TaskPage(page, result: [:]).selection(step, decision: old))
        other.disabled = true
        page = host.frame(3, [item, other])
        page.axLease = old.axLease
        XCTAssertThrowsError(try TaskPage(page, result: [:]).selection(step, decision: old))
    }

    func testExplicitScopeAndSamePhysicalControlNeedNoAdditionalDecision() throws {
        for separate in [false, true] {
            let (reply, host) = try run([separate ? "Search folder" : "Search"], separate: separate)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
        }
    }
}
