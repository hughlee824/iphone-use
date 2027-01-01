import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskDelegatedInputTests: XCTestCase {
    private func plan(_ changes: TaskReply = [:]) throws -> TaskRoute {
        let base: TaskReply = [
            "inspectFirst": false, "idle": false, "queries": ["maple"], "literalInput": true,
            "reading": "screen", "scope": NSNull(), "selection": NSNull(), "scan": NSNull()
        ]
        let json = try jsonData(base.merging(changes) { _, newer in newer })
        let raw = try XCTUnwrap(String(data: json, encoding: .utf8))
        return try TaskRoute.decode(raw, goal: "Type maple in Trees", bounds: nil)
    }

    func testNullablePlansParseWithoutWideningScopeOrCallerFields() throws {
        let scoped: TaskReply = ["scopeTitle": "Trees", "scopeType": "project", "searchLabel": "Search project"]
        let lookup = try plan(["scope": scoped, "inspectFirst": true])
        XCTAssertTrue(lookup.inspectFirst)
        XCTAssertEqual(lookup.criteria.searchScopes, ["project"])
        XCTAssertTrue(lookup.criteria.literalInput)
        XCTAssertThrowsError(try plan(["scope": scoped, "scopeTitle": "Other"]))
        XCTAssertThrowsError(try plan(["selection": ["queries": ["Other"]]]))
        XCTAssertThrowsError(try plan(["scan": ["terms": ["Another"]]]))
        XCTAssertThrowsError(try plan(["literalInput": 1]))
        XCTAssertThrowsError(try TaskRoute(["queries": ["maple"], "literalInput": true]))
    }

    private func editor(_ value: String, identity: String = "field") -> TaskElement {
        var field = TaskHarness.row("Search", 55, role: "search_field", value: value, focused: true)
        field.identity = identity
        return field
    }

    func testLiteralRequestBypassesEvenAnExactHistoryRow() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Type maple"])
        let route = try plan()
        controller.routeReady = PreparedRoute(stop: {}, prepare: { route })
        let row = TaskHarness.row("maple", 246, role: "text", ref: "e2")
        let keyboard = TaskHarness.row("Search", 668, role: "key", ref: "e3")
        let initial = host.frame(1, [editor(""), row, keyboard])
        let updated = host.frame(2, [editor("maple"), row])
        let searched = TaskHarness.row("Search", 55, role: "search_field", value: "maple")
        let found = TaskHarness.row("maple leaf", 240, ref: "e2")
        host.replies = try [host.reply(initial), host.reply(updated, source: "o1"),
                            host.reply(host.frame(3, [searched, found]), source: "o2")]
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
        XCTAssertEqual(host.fields.dropFirst().first?["expectedText"] as? String, "")
        XCTAssertEqual(host.fields.dropFirst().first?["taskSearchEdit"] as? Bool, true)
    }

    func testReleasedLiveInputDoesNotWaitForAnUpdatedEditorIdentity() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Type maple"])
        let route = try plan(["live": true])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: { route })
        var early = host.frame(2)
        early.stable = false
        host.replies = try [
            host.reply(host.frame(1, [editor("")])),
            host.reply(early, source: "o1", facts: ["keyboardReleaseQueued": true])
        ]
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertTrue(controller.issued.contains("maple"))
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o2")
    }

    func testTerminalLiveFilterSharesEvidenceWithoutReissuingOrForcingAnAnswer() throws {
        for mode in ["late", "unchanged", "ready", "prior", "row", "loading"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Filter for maple"])
            let route = try plan(["live": true])
            controller.standalone = true
            controller.routeReady = PreparedRoute(stop: {}, prepare: { route })
            let empty = TaskHarness.row("No results", 243, role: "static_text", ref: "e2")
            let row = TaskHarness.row("A maple tree", 244, ref: "e3")
            let loading = TaskHarness.row("Loading", 166, role: "progress_indicator", ref: "e4")
            let prior = mode == "prior" ? [empty] : []
            let response = mode == "ready" || mode == "prior" ? [empty] : (mode == "row" ? [row] : [])
            let first = host.frame(1, [editor("")] + prior)
            let current = host.frame(2, [editor("maple")] + response + (mode == "loading" ? [loading] : []))
            let later = host.frame(3, [editor("maple")] + (mode == "unchanged" ? [] : [empty]))
            host.replies = try [host.reply(first), host.reply(current, source: "o1",
                facts: ["keyboardReleaseQueued": true]), host.reply(later)]
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
            let result = try host.continuous(controller, planner: planner)
            let direct = mode == "ready" || mode == "row"
            XCTAssertEqual(result["ok"] as? Bool, true, mode)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"] + (direct ? [] : ["observe"]), mode)
            XCTAssertEqual(planner.contexts.count, 1)
            let context = try XCTUnwrap(planner.contexts.first)
            XCTAssertNil(context["submitted"])
            let evidence = try XCTUnwrap(context["searchEvidence"] as? TaskReply)
            XCTAssertEqual(evidence["observation"] as? String, direct ? "o2" : "o3")
            XCTAssertEqual(evidence["live"] as? Bool, true)
            let hints = ["row": "newTextContainingQuery", "unchanged": "noResponseDetected", "prior": "priorTextOnly"]
            XCTAssertEqual(evidence["hint"] as? String, hints[mode] ?? "newStatus", mode)
        }
    }

    func testPlannerCanInsertAChoiceInFrontOfTheGalleryEvenWithoutPageNumbers() throws {
        for numbered in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Read maple pictures"])
            let route = try plan([
                "live": true, "reading": "gallery",
                "selection": ["resultKind": "images", "target": NSNull(),
                              "qualifiers": [], "first": false] as TaskReply,
                "scan": ["terms": [], "limit": 1, "minimum": 1, "section": false,
                         "fields": [], "disclosure": NSNull()] as TaskReply
            ])
            controller.routeReady = PreparedRoute(stop: {}, prepare: { route })
            let result = TaskHarness.row("maple", 201, ref: "e2")
            let destination = TaskHarness.row("Album", 105, role: "text")
            func number(_ text: String) -> TaskElement {
                TaskElement(ref: "e3", role: "text", label: text,
                            rect: ScreenRect(CGRect(x: 306, y: 138, width: 42, height: 20)), identity: "index")
            }
            let title = TaskHarness.row("Map", 70, role: "text", ref: "e4")
            host.replies = try [
                host.reply(host.frame(1, [editor("")])),
                host.reply(host.frame(2, [editor("maple"), result]), source: "o1"),
                host.reply(host.frame(3, [destination, title] + (numbered ? [number("1/2")] : [])), source: "o2")
            ]
            host.replies.append(try host.reply(host.frame(4, [destination, number("2/2")]), source: "o3",
                                               facts: ["contactReleaseQueued": true]))
            let choose = try TaskStep(["op": "choose", "text": "maple"])
            planner.decisions = [TaskDecision(steps: [choose], note: "", outcome: .act, replace: .insert),
                                     TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
            let response = try host.continuous(controller, planner: planner)
            XCTAssertEqual(response["ok"] as? Bool, true)
            XCTAssertEqual(planner.contexts.first?["selectBeforeRemaining"] as? Bool, true)
            let remaining = try XCTUnwrap(planner.contexts.first?["remaining"] as? [TaskReply])
            XCTAssertEqual(remaining.first?["op"] as? String, "gallery")
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap", "swipe"])
        }
    }
}

extension TaskDelegatedInputTests {
    func testBottomEditorTracksFilteredRowsAboveItAndDisregardsStatusFromSpelling() throws {
        let host = try TaskHarness()
        func bottom(_ word: String) -> TaskElement {
            TaskHarness.row("Search", 700, role: "search_field", value: word, focused: true)
        }
        let empty = TaskHarness.row("No results found", 280, role: "text", ref: "e2")
        let row = TaskHarness.row("Beech grove", 178, ref: "e3")
        let initial = TaskPage(host.frame(1, [bottom("")]), result: [:])
        let marked = TaskPage(host.frame(2, [bottom("Be ech"), empty]), result: [:])
        let pending = TaskPage(host.frame(3, [bottom("Beech"), empty]), result: [:])
        let result = TaskPage(host.frame(4, [bottom("Beech"), row]), result: [:])
        var evidence = TaskSearchEvidence("Beech", live: true, original: marked)
        evidence.include(initial)
        XCTAssertEqual(evidence.signal(on: pending), .priorTextOnly)
        XCTAssertEqual(evidence.signal(on: result), .newTextContainingQuery)
    }
}
