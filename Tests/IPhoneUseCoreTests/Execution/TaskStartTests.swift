import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskStartTests: XCTestCase {
    private func home(_ host: TaskHarness, matched: Bool = true) -> TaskFrame {
        let items = [("Books", 38), ("Weather", 244)].enumerated().map { offset, row in
            TaskElement(ref: "e\(offset + 1)", role: "group", label: row.0,
                        rect: ScreenRect(CGRect(x: row.1, y: 84, width: 78, height: 88)))
        }
        let lines = items.map { TaskLine(text: matched ? $0.label : "Other", box: $0.box) }
        let frame = host.frame(1, items, lines: lines)
        var result = TaskFrame(observation: frame.observation, screen: frame.screen, display: frame.display,
                               bundle: "com.apple.springboard", digest: frame.digest, elements: frame.elements)
        result.homeSource = true
        return result
    }

    private func opened(_ host: TaskHarness, _ frame: TaskFrame) throws -> TaskReply {
        var start = try host.reply(frame, source: "o1", facts: ["bundleId": "test.reader"])
        start["ok"] = true
        start["outcome"] = "completed"
        start["error"] = nil
        return start
    }

    private func controller() throws -> TaskController {
        var fields: TaskReply = ["app": "Reader", "goal": "Read Guides", "route": ["Guides"],
                                 "fromHome": true, "idleSearch": true, "scopeTitle": "Catalog"]
        let start = try TaskStart(removing: &fields)
        let controller = try TaskController(entry: .local, fields: fields)
        controller.start = start
        return controller
    }

    private func ready(_ host: TaskHarness, _ more: [TaskElement] = [], title: String = "Catalog") -> TaskFrame {
        let top = TaskHarness.row("Catalog", 62, role: "button")
        return host.frame(2, [top, TaskHarness.row("Guides", 320, ref: "e3")] + more,
                          lines: [TaskLine(text: title, box: top.box)])
    }

    func testValidatedHomeLaunchAndRouteTakeOneLocalCall() throws {
        let host = try TaskHarness()
        let last = host.frame(3, [TaskHarness.row("Volume", 180), TaskHarness.row("Maps", 330, ref: "e3")])
        host.replies = try [host.reply(home(host)), opened(host, ready(host)), host.reply(last, source: "o2")]
        let result = try host.continuous(controller(), start: nil)
        XCTAssertEqual(host.calls, ["observe", "task-open", "tap"])
        XCTAssertEqual(host.fields[1]["reference"] as? String, "o1")
        XCTAssertEqual(host.fields[2]["reference"] as? String, "o2")
        XCTAssertEqual(result["execution"] as? String, "start-local")
        XCTAssertEqual(result["plannerTurns"] as? Int, 0)
        XCTAssertEqual(result["ok"] as? Bool, true)
        let checked = try XCTUnwrap(result["initialContext"] as? TaskReply)
        XCTAssertEqual(checked["origin"] as? String, "o1")
        XCTAssertEqual(checked["destination"] as? String, "o2")
    }

    func testWrongOriginOrUnusableHomeCannotOpen() throws {
        for condition in 0...6 {
            let host = try TaskHarness()
            var screen = home(host, matched: condition != 0)
            switch condition {
            case 1: screen.interrupted = true
            case 2: screen.partial = true
            case 3: screen.keyboard = true
            case 4: screen.homeSource = nil
            case 5: screen = host.frame(1)
            case 6: screen.stable = false
            default: break
            }
            host.replies = [try host.reply(screen)]
            let result = try host.continuous(controller(), start: nil)
            XCTAssertEqual(host.calls, ["observe"])
            XCTAssertEqual(result["stopReason"] as? String, "task_initial_screen")
            XCTAssertNil(result["ticket"])
        }
    }

    func testScopeMismatchPromptAndActiveSearchCannotAdvance() throws {
        for condition in 0...4 {
            let host = try TaskHarness()
            let field = TaskHarness.row("Search", 162, role: "search_field", ref: "e2",
                                        value: condition == 1 ? "draft" : "", focused: condition == 2)
            var app = ready(host, [field], title: condition == 0 ? "Elsewhere" : "Catalog")
            if condition == 3 { app.interrupted = true }
            if condition == 4 { host.images[Data([2])]?.textAvailable = false }
            host.replies = try [host.reply(home(host)), opened(host, app)]
            let result = try host.continuous(controller(), start: nil)
            XCTAssertEqual(host.calls, ["observe", "task-open"])
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertNil(result["initialContext"])
            XCTAssertNil(result["ticket"])
        }
    }

    func testMissingRequiredTextDoesNotClaimInitialChecksPassed() throws {
        let host = try TaskHarness()
        let entry = try controller()
        entry.gate = ["Second account"]
        host.replies = try [host.reply(home(host)), opened(host, ready(host))]
        let result = try host.continuous(entry, start: nil)
        XCTAssertEqual(result["stopReason"] as? String, "task_initial_context")
        XCTAssertNil(result["initialContext"])
        XCTAssertEqual(host.calls, ["observe", "task-open"])
    }

    func testUnscopedNativeDestinationDoesNotNeedAnOCRReceipt() throws {
        let host = try TaskHarness()
        var fields: TaskReply = ["fromHome": true, "idleSearch": true]
        let start = try TaskStart(removing: &fields)
        let frame = ready(host)
        let result = try XCTUnwrap(try host.reply(frame)["result"] as? TaskReply)
        let page = TaskPage(frame, result: result) { _, _ in
            XCTFail("Reading the visible native destination should not start OCR")
            throw TaskExecution.noFrame
        }
        try start.verifyDestination(page)
        XCTAssertEqual(page.waitMilliseconds, 0)
        let wrong = try XCTUnwrap(try host.reply(home(host))["result"] as? TaskReply)
        XCTAssertThrowsError(try start.verifyDestination(TaskPage(frame, result: wrong))) { error in
            XCTAssertEqual((error as? IPhoneUseError)?.code, "task_image_expired")
        }
    }

    func testUnscopedDestinationStillHonorsPromptsAndExplicitIdleSearch() throws {
        let host = try TaskHarness()
        var fields: TaskReply = ["idleSearch": true]
        let start = try TaskStart(removing: &fields)
        for condition in 0...5 {
            var frame = ready(host)
            let result = try XCTUnwrap(try host.reply(frame)["result"] as? TaskReply)
            let text = TaskLine(text: "Don’t Allow", box: frame.elements[0].box)
            let warning = TaskVision(lines: [text], body: Data(), header: Data(), height: frame.bounds.height)
            switch condition {
            case 0: frame.interrupted = true
            case 1: frame.partial = true
            case 2: frame = ready(host, [TaskHarness.row("Allow", 400, role: "button", ref: "e8")])
            case 3: frame = ready(host, [TaskHarness.row("Search", 155, role: "search_field", ref: "e4",
                                                        value: "draft")])
            case 4: frame = host.frame(2)
            default: break
            }
            let page = TaskPage(frame, result: result) { _, _ in warning }
            if condition == 5 { page.readingSample = warning }
            XCTAssertThrowsError(try start.verifyDestination(page)) { error in
                XCTAssertEqual((error as? IPhoneUseError)?.code, "task_initial_context")
            }
        }
    }

    private func inspection() throws -> TaskController {
        var fields: TaskReply = ["app": "Reader", "goal": "Inspect the screen", "fromHome": true,
                                 "idleSearch": true, "scopeTitle": "Catalog"]
        let start = try TaskStart(removing: &fields)
        let controller = try TaskController(entry: .local, fields: fields)
        controller.start = start
        return controller
    }

    private func editor(_ text: String? = "") -> TaskElement {
        var item = TaskHarness.row("Notes", 390, role: "text_view", ref: "e4", value: text, focused: true)
        item.identity = "field"
        return item
    }

    func testEmptyEditorWithKeyboardIsInspectionOnly() throws {
        for entry in try [inspection(), controller()] {
            let host = try TaskHarness()
            var app = ready(host, [editor(), TaskHarness.row("Space", 630, role: "key", ref: "e5")])
            app.stable = false
            host.replies = try [host.reply(home(host)), opened(host, app)]
            let result = try host.continuous(entry, start: nil)
            XCTAssertEqual(host.calls, ["observe", "task-open"])
            XCTAssertNil(result["ticket"])
            XCTAssertEqual(result["plannerTurns"] as? Int, 0)
            if entry.plan.steps.isEmpty {
                let context = try XCTUnwrap(result["initialContext"] as? TaskReply)
                XCTAssertEqual(context["inspectionOnly"] as? Bool, true)
                XCTAssertEqual(context["keyboardVisible"] as? Bool, true)
                XCTAssertEqual(context["destination"] as? String, "o2")
                XCTAssertEqual(result["ok"] as? Bool, true)
                XCTAssertEqual(result["next"] as? String, "review_evidence")
            } else {
                XCTAssertEqual(result["stopReason"] as? String, "task_initial_context")
            }
        }
    }

    func testInspectionStillRefusesUnknownOrActiveKeyboardContext() throws {
        var unbound = editor()
        unbound.identity = nil
        var search = editor()
        search.identifier = "searchInput"
        let other = TaskHarness.row("Title", 145, role: "text_field", ref: "e5", value: "", focused: true)
        let searchKey = TaskHarness.row("Search", 660, role: "key", ref: "e5")
        let query = TaskHarness.row("Find", 190, role: "search_field", ref: "e5", value: "text")
        let cases: [[TaskElement]] = [[], [editor("draft")], [editor(nil)], [unbound], [search],
                                      [editor(), other], [editor(), searchKey], [editor(), query]]
        for items in cases {
            let host = try TaskHarness()
            var app = ready(host, items)
            app.keyboard = true
            host.replies = try [host.reply(home(host)), opened(host, app)]
            let result = try host.continuous(inspection(), start: nil)
            XCTAssertEqual(host.calls, ["observe", "task-open"])
            XCTAssertEqual(result["stopReason"] as? String, "task_initial_context")
            XCTAssertNil(result["initialContext"])
        }
    }

    func testRejectInvalidStartupPlanBeforeAcquiringDevice() throws {
        let attempts: [TaskReply] = [
            ["goal": "Browse"], ["fromHome": 1, "app": "A", "goal": "Read"],
            ["app": "A", "goal": "Read", "scopeTitle": ""], ["app": "A", "goal": "Read", "provider": "codex"],
            ["app": "A", "goal": "Read", "idleSearch": "yes"], ["app": "A", "goal": "Read", "limit": 90]
        ]
        for fields in attempts {
            XCTAssertThrowsError(try SessionClient.startLocal(data: jsonData(fields), evidence: nil,
                                                              history: false, cancelled: { false }, connect: {
                XCTFail("Connection attempted")
                return "not-created"
            }))
        }
    }
}
