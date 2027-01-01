import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskChoiceTests: XCTestCase {
    private func choice() throws -> TaskStep {
        try TaskStep(["op": "choose", "text": "The long road", "terms": ["Dana Lee"]])
    }

    private func title(_ ref: String, _ left: CGFloat, _ top: CGFloat, _ value: String) -> TaskElement {
        TaskElement(ref: ref, role: "text", label: value,
                    rect: ScreenRect(CGRect(x: left, y: top, width: 148, height: 30)))
    }

    func testExtraDescriptionNeverVetoesTheOnlyDelegatedTitle() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read a result"])
        let name = title("e1", 20, 300, "The long road home")
        let byline = title("e2", 20, 339, "Dana Lee")
        for elements in [[name], [name, byline]] {
            let frame = host.frame(1, elements)
            let current = TaskPage(frame, result: [:], controller: controller)
            XCTAssertEqual(try current.target(choice())?.point, name.center)
            XCTAssertNil(try TaskPage(frame, result: [:]).target(choice(), allowVision: false))
        }
    }

    func testSeparateBylineDisambiguatesColumnsOrRowsButNeverBecomesTheTapTarget() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read a result"])
        let other = title("e1", 20, 300, "The long road")
        let positions = [CGPoint(x: 215, y: 310), CGPoint(x: 20, y: 480)]
        for (index, box) in positions.enumerated() {
            let name = title("e2", box.x, box.y, "The long road")
            let author = title("e3", box.x, box.y + 36, "Dana Lee")
            let rows = [other, name, author]
            var current = host.frame(1, rows)
            current.partial = true
            let page = TaskPage(current, result: [:], controller: controller)
            XCTAssertEqual(try page.target(choice())?.point, name.center)
            let image = host.frame(2 + index, lines: rows.map { TaskLine(text: $0.label, box: $0.box) })
            let result = try XCTUnwrap(host.reply(image)["result"] as? TaskReply)
            let visual = TaskPage(image, result: result, controller: controller) { bytes, _ in
                host.reads += 1
                return try XCTUnwrap(host.images[bytes])
            }
            XCTAssertEqual(try visual.target(choice())?.point, name.center)
        }
        XCTAssertEqual(host.reads, positions.count)
    }

    private func resultPage(_ host: TaskHarness, _ controller: TaskController, primary: [TaskLine],
                            alternative: [TaskLine], nodes: [TaskElement] = []) throws -> TaskPage {
        let frame = host.frame(1, nodes, lines: primary)
        let result = try XCTUnwrap(host.reply(frame)["result"] as? TaskReply)
        let quick = controller.recognition.job(for: frame, quick: true) {
            TaskRecognition(data: Data([1]), screen: frame.screen, quick: true) { _, _ in
                TaskVision(lines: alternative, body: Data(), header: Data(), height: 844, fastReading: true)
            }
        }
        _ = try quick.value(until: .now() + 2)
        return TaskPage(frame, result: result, controller: controller) { bytes, _ in
            host.reads += 1
            return try XCTUnwrap(host.images[bytes])
        }
    }

    func testExactSecondReadingCanOpenTheNamedRowWithoutAnotherObservation() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Compare trails"])
        let box = CGRect(x: 36, y: 292, width: 120, height: 24)
        let row = TaskLine(text: "The long roac", box: box)
        let quick = TaskLine(text: "The long road", box: box.offsetBy(dx: 3, dy: -1))
        let page = try resultPage(host, controller, primary: [row], alternative: [quick])
        let run = try host.execution(controller.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = controller
        run.current = page
        run.scope = page.frame.bundle
        // Count the source image only. The tap may start reading the destination.
        host.onRequest = { [weak host] _, _ in XCTAssertEqual(host?.reads, 1) }
        host.replies = [try host.reply(host.frame(2), source: "o1", facts: ["contactReleaseQueued": true])]
        let next = try run.navigate(choice(), on: page)
        XCTAssertEqual(next.frame.observation, "o2")
        XCTAssertEqual(host.calls, ["tap"])
        XCTAssertEqual(host.fields.first?["reference"] as? String, "o1")
        XCTAssertEqual(host.fields.first?["x"] as? CGFloat, box.midX)
        XCTAssertEqual(host.fields.first?["y"] as? CGFloat, box.midY)
    }

    func testAlternateReadingIsEvidenceOnlyForTheSameUniqueRowAndExactTitle() throws {
        let host = try TaskHarness()
        let box = CGRect(x: 36, y: 310, width: 130, height: 24)
        let hit = TaskLine(text: "Lake loop 21", box: box)
        let other = TaskLine(text: hit.text, box: box.offsetBy(dx: 180, dy: 0))
        let seen = TaskLine(text: "Lake loof 21", box: box)
        let similar = TaskLine(text: "Lake looo 21", box: other.box)
        let changed = TaskLine(text: "Lake loop 27", box: box)
        let command = try TaskStep(["op": "choose", "text": hit.text])
        let examples: [([TaskLine], [TaskLine])] = [
            ([], [hit]), ([seen], []), ([seen], [seen]), ([seen], [other]),
            ([seen, similar], [hit]), ([seen], [hit, other]), ([changed], [hit]),
            ([TaskLine(text: "Lace logp 21", box: box)], [hit])
        ]
        for (primary, alternative) in examples {
            let control = try TaskController(entry: .delegated, fields: ["goal": "Compare trails"])
            let page = try resultPage(host, control, primary: primary, alternative: alternative)
            XCTAssertNil(try page.target(command, resultsOnly: true))
        }
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testAlternateReadingRespectsDirectMatchesAndCallerSelectedLabels() throws {
        let host = try TaskHarness()
        let title = "East ridge"
        let actual = TaskLine(text: title, box: CGRect(x: 30, y: 260, width: 126, height: 22))
        let other = TaskLine(text: title, box: actual.box.offsetBy(dx: 180, dy: 0))
        let variant = TaskLine(text: "East ridqe", box: other.box)
        let step = try TaskStep(["op": "choose", "text": title])
        func page(_ rows: [TaskLine], _ alternative: TaskLine, nodes: [TaskElement] = []) throws -> TaskPage {
            let control = try TaskController(entry: .delegated, fields: ["goal": "Compare trails"])
            return try resultPage(host, control, primary: rows, alternative: [alternative], nodes: nodes)
        }
        let direct = try page([actual, variant], other)
        XCTAssertEqual(try direct.target(step, resultsOnly: true)?.point.x, actual.box.midX)
        let ambiguous = try page([actual, other], other)
        XCTAssertThrowsError(try ambiguous.target(step, resultsOnly: true))
        let miss = try page([variant], other)
        XCTAssertNil(try miss.target(step))
        XCTAssertNil(try miss.target(step, allowVision: false, resultsOnly: true))
        let covered = try page([variant], other, nodes: [TaskHarness.row("Edit", 250, role: "text_field")])
        XCTAssertNil(try covered.target(step, resultsOnly: true))
        let action = TaskLine(text: "Send notice", box: actual.box)
        let unsafe = try page([TaskLine(text: "Sand notice", box: actual.box)], action)
        let selected = try unsafe.target(TaskStep(["op": "choose", "text": action.text]), resultsOnly: true)
        XCTAssertEqual(selected?.point.x, action.box.midX)
    }
}
