import XCTest
@testable import IPhoneUseCore

extension TaskLocationTests {
    func testPromotedMenuUsesNewToolbarBeforeAnyTap() throws {
        let host = try TaskHarness()
        let start = [TaskHarness.row("Document menu，Compact layout", 700, role: "button"),
                     TaskHarness.row("Compact layout", 700, role: "text", ref: "e2")]
        let tool = TaskHarness.row("Find in document", 124, role: "button")
        host.replies = try [
            host.reply(host.frame(1, start)),
            host.reply(host.frame(2, [tool])),
            host.reply(host.frame(3, bar(phrase, "1 / 1"), lines: [line(body, 310)]), source: "o2", facts: touch)
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, tool.center.y)
        XCTAssertEqual(report["route"] as? [String], ["refresh", "find", "reuse"])
    }

    func testViewChangeCanRevealAnotherMenuAtANewLocation() throws {
        for separateValue in [true, false] {
            let host = try TaskHarness()
            func menu(_ state: String, _ top: CGFloat) -> TaskElement {
                TaskHarness.row(separateValue ? "View options" : "View options, " + state,
                                top, role: "button", value: separateValue ? state : nil)
            }
            let moved = menu("Compact", 610)
            let find = TaskHarness.row("Find", 390, role: "button")
            host.replies = try [
                host.reply(host.frame(1, [menu("Compact available", 720)])),
                host.reply(host.frame(2, [menu("Compact", 700)]), source: "o1", facts: touch),
                host.reply(host.frame(3, [moved])),
                host.reply(host.frame(4, [find]), source: "o3", facts: touch),
                host.reply(host.frame(5, bar(phrase, "1 / 2"), lines: [line(body, 270)]), source: "o4", facts: touch)
            ]
            let report = try runLookup(host)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "tap", "tap"])
            XCTAssertEqual(host.fields.dropFirst(3).first?["reference"] as? String, "o3")
            XCTAssertEqual(host.fields.dropFirst(3).first?["y"] as? CGFloat, moved.center.y)
            XCTAssertEqual(report["route"] as? [String], ["menu", "refresh", "menu", "find", "reuse"])
            XCTAssertEqual(report["pausedFor"] as? String, "passage")
            let states = report["menuStates"] as? [String: String]
            XCTAssertEqual(states?["o1"], "view options, compact available")
            XCTAssertEqual(states?["o3"], "view options, compact")
        }
    }

    func testDelayedChoicesTakePriorityOverLauncherOnStableScreen() throws {
        let host = try TaskHarness()
        let menu = TaskHarness.row("Document menu", 680, role: "button")
        var pending = host.frame(2, [menu])
        pending.stable = true
        host.replies = try [
            host.reply(host.frame(1, [menu])),
            host.reply(pending, source: "o1", facts: touch),
            host.reply(host.frame(3, [menu], lines: [line("Table of Contents", 270)])),
            host.reply(host.frame(4, lines: [line("First topic", 220)]), source: "o3", facts: touch)
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "tap"])
        XCTAssertEqual(report["route"] as? [String], ["menu", "refresh", "outline"])
    }

    func testMenuLandingOnBodyKeepsEvidenceWithoutAnotherAction() throws {
        let host = try TaskHarness()
        let first = TaskHarness.row("View options, Expanded", 680, role: "button")
        let second = TaskHarness.row("View options, Compact", 680, role: "button")
        host.replies = try [
            host.reply(host.frame(1, [first])),
            host.reply(host.frame(2, [second], lines: [line(body, 290)]), source: "o1", facts: touch)
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(report["observed"] as? [String: String], [body: "o2"])
    }

    func testUnchangedMenuOrReturningToPreviousModeYieldsToSamePlanner() throws {
        for changed in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let start = TaskHarness.row("Document menu, Grid", 680, role: "button")
            let second = changed ? TaskHarness.row("Document menu, List", 615, role: "button") : start
            host.replies = try [
                host.reply(host.frame(1, [start])),
                host.reply(host.frame(2, [second]), source: "o1", facts: touch),
                host.reply(host.frame(3, [second]))
            ]
            if changed {
                host.replies += try [
                    host.reply(host.frame(4, [start]), source: "o3", facts: touch),
                    host.reply(host.frame(5, [start]))
                ]
            }
            let report = try runLookup(host, planner: planner)
            XCTAssertEqual(host.calls.filter { $0 == "tap" }.count, changed ? 2 : 1)
            XCTAssertEqual(report["pausedFor"] as? String, "document_menu")
            let history = planner.contexts.last?["reading"] as? [TaskReply]
            XCTAssertEqual(history?.last?["menuStates"] as? [String: String], report["menuStates"] as? [String: String])
            XCTAssertEqual((report["menuStates"] as? [String: String])?[changed ? "o5" : "o3"], "document menu, grid")
        }
    }

    func testMenuStateChangeCannotReplayAnUnresolvedTap() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub(), controller = try control()
        planner.decisions = [answer]
        let start = TaskHarness.row("View options, Compact", 680, role: "button")
        let second = TaskHarness.row("View options, Expanded", 680, role: "button")
        host.replies = try [
            host.reply(host.frame(1, [start])),
            host.reply(host.frame(2, [second]), source: "o1")
        ]
        let response = try host.continuous(controller, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(response["inputUnresolved"] as? Bool, true)
        XCTAssertEqual(response["automaticReplayAllowed"] as? Bool, false)
    }

    func testDisappearingHintDoesNotInventAnotherMode() throws {
        let host = try TaskHarness()
        let first = TaskHarness.row("Document menu, Layout", 680, role: "button")
        let plain = TaskHarness.row("Document menu", 680, role: "button")
        host.replies = try [
            host.reply(host.frame(1, [first])),
            host.reply(host.frame(2, [plain]), source: "o1", facts: touch),
            host.reply(host.frame(3, [plain]))
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe"])
        XCTAssertEqual(report["pausedFor"] as? String, "document_menu")
    }

    func testPersistentToolbarCaptionDoesNotRequireItToDisappear() throws {
        let host = try TaskHarness()
        let item = TaskHarness.row("View options", 720, role: "button", value: "Column layout")
        let caption = line("Column layout", 735)
        host.replies = try [
            host.reply(host.frame(1, [item], lines: [caption])),
            host.reply(host.frame(2, [item], lines: [caption])),
            host.reply(host.frame(3, bar(phrase, "1 / 2"), lines: [line(body, 270)]), source: "o2", facts: touch)
        ]
        let report = try runLookup(host)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "tap"])
        XCTAssertEqual(report["route"] as? [String], ["refresh", "menu", "reuse"])
    }
}
