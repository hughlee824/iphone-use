import XCTest
@testable import IPhoneUseCore

final class TaskReadIdentityTests: XCTestCase {
    private func row(_ identifier: String = "PAGE_BORDER", yPos: CGFloat = 218,
                     role: String = "unknown", allowed: Bool = true) -> TaskElement {
        var item = TaskHarness.row("Show Frame", yPos, role: role, value: "0")
        item.identifier = identifier
        item.canReadIdentifier = allowed
        return item
    }

    func testVisibleIdentityPausesOnThisPageAndCarriesLabelAcrossReview() throws {
        let host = try TaskHarness()
        let frame = host.frame(1, [TaskHarness.row("Style", 142), row()])
        let spec: TaskReply = ["goal": "Read the range", "terms": ["Style", "Page Border"]]
        let controller = try TaskController(entry: .local, fields: spec)
        host.replies = [try host.reply(frame)]
        let report = try host.continuous(controller)
        XCTAssertEqual(host.calls, ["batch-inspect"])
        XCTAssertEqual(host.reads, 0)
        XCTAssertEqual(report["ok"] as? Bool, true)
        let page = try XCTUnwrap((report["evidence"] as? [TaskReply])?.first)
        XCTAssertEqual(page["observation"] as? String, "o1")
        XCTAssertEqual(page["matchedIdentifiers"] as? [[String: String]], [
            ["term": "Page Border", "label": "Show Frame", "identifier": "PAGE_BORDER", "value": "0"]
        ])
        XCTAssertEqual(page["matchedTerms"] as? [String], ["Style"])
    }

    func testReadingHintDoesNotAuthorizeASelection() throws {
        let host = try TaskHarness()
        let frame = host.frame(1, [row(role: "cell")])
        let page = TaskPage(frame, result: [:]) { _, _ in throw TaskExecution.noFrame }
        XCTAssertEqual(TaskReadIdentity.matches(page, terms: ["page border"]).count, 1)
        let action = try TaskStep(["op": "navigate", "text": "Page Border"])
        XCTAssertNil(try page.target(action, allowVision: false))
    }

    func testOffscreenHiddenPrivateOrPartialIdentifiersAreNotEvidence() throws {
        let host = try TaskHarness()
        for items in [[row("PAGE_BORDER_MORE")], [row("PAGE")], [row(allowed: false)],
                      [row(yPos: -100)], [row(yPos: 900)], [row(role: "secure_text_field")],
                      [row(role: "text_field")]] {
            let frame = host.frame(1, items)
            let page = TaskPage(frame, result: [:]) { _, _ in throw TaskExecution.noFrame }
            XCTAssertTrue(TaskReadIdentity.matches(page, terms: ["Page Border"]).isEmpty)
        }
    }

    func testReadKeepsVisibleEdgeRowsAndCombinesAliases() throws {
        let host = try TaskHarness()
        for top: CGFloat in [8, 800] {
            let frame = host.frame(1, [row("AB", yPos: top), row("AB", yPos: top, role: "cell")])
            let page = TaskPage(frame, result: [:])
            XCTAssertEqual(TaskReadIdentity.matches(page, terms: ["AB"]).map(\.value), ["0"])
        }
    }

    func testConflictingRowsKeepBothValuesForReviewWithoutSelectingOne() throws {
        let host = try TaskHarness()
        var another = row(yPos: 400)
        another.value = "1"
        let frame = host.frame(1, [row(), another])
        let controller = try TaskController(entry: .local, fields: ["goal": "Read", "terms": ["Page Border"]])
        host.replies = [try host.reply(frame)]
        let report = try host.continuous(controller)
        let page = try XCTUnwrap((report["evidence"] as? [TaskReply])?.first)
        let hints = try XCTUnwrap(page["matchedIdentifiers"] as? [[String: String]])
        XCTAssertEqual(hints.compactMap { $0["value"] }, ["0", "1"])
        XCTAssertEqual(host.calls, ["batch-inspect"])
    }

    func testDelegateReadsSingleNativeSampleWithoutWaitingForOCRorAnotherSwipe() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        var frame = host.frame(1, [TaskHarness.row("Style", 142), row()])
        frame.stable = false
        frame.partial = true
        host.replies = [try host.reply(frame)]
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the range"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["reading": "document", "terms": ["Style", "Page Border"]])
        })
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o1"])]
        let report = try host.continuous(controller, planner: planner)
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect"])
        XCTAssertEqual(host.reads, 0)
        XCTAssertEqual(planner.contexts.count, 1)
        let coverage = try XCTUnwrap(planner.contexts.first?["reading"] as? [TaskReply])
        XCTAssertEqual(coverage.first?["termsSatisfied"] as? Bool, true)
        let page = try XCTUnwrap((report["evidence"] as? [TaskReply])?.first)
        XCTAssertEqual((page["matchedIdentifiers"] as? [[String: String]])?.first?["value"], "0")
    }

    func testInterruptedKeyboardOrVisualFrameGivesNoIdentifierHint() throws {
        let host = try TaskHarness()
        for index in 1...3 {
            var frame = host.frame(index, [row()])
            if index == 1 { frame.interrupted = true }
            if index == 2 { frame.keyboard = true }
            if index == 3 { frame.visualLease = "owned" }
            let page = TaskPage(frame, result: [:]) { _, _ in throw TaskExecution.noFrame }
            XCTAssertTrue(TaskReadIdentity.matches(page, terms: ["PAGE_BORDER"]).isEmpty)
        }
    }

    func testPersistentTabCanRevealRequestedContentWithoutDisappearing() throws {
        let host = try TaskHarness()
        let tab = TaskHarness.row("Catalog", 540, role: "tab", ref: "e2")
        var result = host.frame(2, [tab, row()])
        result.stable = false
        host.replies = try [host.reply(host.frame(1, [tab])), host.reply(result, source: "o1")]
        let fields: TaskReply = ["goal": "Read the catalog", "route": ["Catalog"],
                                 "reading": "document", "terms": ["Page Border"]]
        let report = try host.continuous(TaskController(entry: .local, fields: fields))
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(host.reads, 0)
    }
}
