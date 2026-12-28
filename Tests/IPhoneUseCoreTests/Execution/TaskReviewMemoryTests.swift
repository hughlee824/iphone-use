import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskReviewMemoryTests: XCTestCase {
    private let progress = TaskReviewMemory.Progress(completed: 0, edits: [], issued: [], evidence: [], readOnly: false)

    private func duplicate(_ source: TaskFrame, on host: TaskHarness, elements: [TaskElement]) throws -> TaskFrame {
        let next = TaskFrame(observation: "o2", screen: source.screen, display: source.display,
                             bundle: source.bundle, digest: source.digest, elements: elements)
        try Data([1]).write(to: host.folder.appendingPathComponent(next.observation))
        return next
    }

    private func page(_ frame: TaskFrame, on host: TaskHarness, controller: TaskController) throws -> TaskPage {
        let result = try XCTUnwrap(host.reply(frame)["result"] as? TaskReply)
        return TaskPage(frame, result: result, controller: controller) { bytes, _ in
            host.reads += 1
            return try XCTUnwrap(host.images[bytes])
        }
    }

    func testSamePixelsReuseOnlyRecognitionAndImageNotTheOldTarget() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read"])
        let original = host.frame(1, [TaskHarness.row("Books", 210)])
        let renamed = TaskHarness.row("Books", 210, ref: "e64")
        let next = try duplicate(original, on: host, elements: [renamed, renamed])
        let first = try page(original, on: host, controller: controller)
        let second = try page(next, on: host, controller: controller)
        first.prefetch()
        _ = try second.vision()
        _ = try first.vision()
        XCTAssertEqual(host.reads, 1)
        var initial: TaskReply = [:], repeated: TaskReply = [:]
        XCTAssertEqual(try controller.reviewImages(first, context: &initial).map(\.encoded.data), [Data([1])])
        XCTAssertTrue(try controller.reviewImages(second, context: &repeated).isEmpty)
        XCTAssertEqual(repeated["sameImageAs"] as? [String: String], ["o2": "o1"])
        XCTAssertEqual(repeated["currentImage"] as? String, "o2")
        XCTAssertEqual(controller.delivered, ["o1", "o2"])
        XCTAssertTrue(controller.reviews.register(first, progress: progress))
        XCTAssertFalse(controller.reviews.register(second, progress: progress))
        let later = TaskReviewMemory.Progress(completed: 1, edits: [], issued: [], evidence: [], readOnly: false)
        XCTAssertTrue(controller.reviews.register(second, progress: later))
        let other = try TaskController(entry: .delegated, fields: ["goal": "Another task"])
        _ = try page(next, on: host, controller: other).vision()
        XCTAssertEqual(host.reads, 2)
    }

    func testLiveResultWithKeyboardKeepsTheQueryAndImageAcrossPagesButNotDrafts() throws {
        let host = try TaskHarness()
        let ctl = try TaskController(entry: .delegated, fields: ["goal": "Compare views"])
        var editor = host.frame(1)
        editor.keyboard = true
        let first = try page(editor, on: host, controller: ctl)
        ctl.preserve(first)
        ctl.preserveQuery("draft", on: first, live: false)
        XCTAssertTrue(ctl.pictures.isEmpty)
        ctl.preserveQuery("blue", on: first, live: true)
        let current = try page(host.frame(2), on: host, controller: ctl)
        ctl.preserveQuery("red", on: current, live: false)
        var context: TaskReply = [:]
        let images = try ctl.reviewImages(current, context: &context)
        XCTAssertEqual(images.map(\.encoded.data), [Data([1]), Data([2])])
        XCTAssertEqual(context["queryViews"] as? [[String: String]],
                       [["query": "blue", "observation": "o1"], ["query": "red", "observation": "o2"]])
    }

    func testComparisonSurvivesIntermediateReadsAndReleasesDeliveredImages() throws {
        let host = try TaskHarness()
        let ctl = try TaskController(entry: .delegated, fields: ["goal": "Compare the displayed prices"])
        for index in 1...4 {
            ctl.preserveQuery("term \(index)", on: try page(host.frame(index), on: host, controller: ctl), live: false)
        }
        for index in 5...6 {
            ctl.preserve(try page(host.frame(index), on: host, controller: ctl))
        }
        let current = try page(host.frame(7), on: host, controller: ctl)
        ctl.preserve(current, anchor: true)
        var context: TaskReply = [:]
        let sent = try ctl.reviewImages(current, context: &context)
        XCTAssertEqual(sent.map(\.encoded.data), [1, 2, 3, 4, 7].map { Data([$0]) })
        XCTAssertEqual(context["earlierImages"] as? [String], ["o1", "o2", "o3", "o4"])
        XCTAssertEqual(context["currentImage"] as? String, "o7")
        XCTAssertTrue(ctl.pictures.isEmpty)
        ctl.preserve(current, anchor: true)
        XCTAssertTrue(ctl.pictures.isEmpty)
        XCTAssertEqual(host.calls, [])
    }

    func testFourSearchesRetainEachResultEvenWithMultipleEmptyEditorsAndDetail() throws {
        let host = try TaskHarness()
        let ctl = try TaskController(entry: .delegated, fields: ["goal": "Compare four results"])
        var options: TaskReply = ["literalInput": true]
        ctl.criteria = try TaskCriteria(removing: &options, goal: ctl.plan.goal, bounds: nil)
        for index in 1...4 {
            ctl.preserveSearchOrigin(try page(host.frame(2 * index - 1), on: host, controller: ctl))
            let result = try page(host.frame(2 * index, body: 111), on: host, controller: ctl)
            ctl.preserveQuery(String(index), on: result, live: false)
        }
        let current = try page(host.frame(9, body: 150), on: host, controller: ctl)
        ctl.preserve(current)
        var context: TaskReply = [:]
        let images = try ctl.reviewImages(current, context: &context)
        let earlier = try XCTUnwrap(context["earlierImages"] as? [String])
        XCTAssertTrue(Set(["o2", "o4", "o6", "o8"]).isSubset(of: earlier))
        XCTAssertLessThanOrEqual(images.count, 6)
        XCTAssertEqual(images.last?.encoded.data, Data([9]))
    }

    func testUnsentIdenticalFramesTakeOneSlotAndCurrentImageIsLast() throws {
        let host = try TaskHarness()
        let ctl = try TaskController(entry: .delegated, fields: ["goal": "Read the latest"])
        let frame = host.frame(1)
        let first = try page(frame, on: host, controller: ctl)
        let same = try page(duplicate(frame, on: host, elements: []), on: host, controller: ctl)
        let other = try page(host.frame(3), on: host, controller: ctl)
        ctl.preserve(first)
        ctl.preserve(same, anchor: true)
        ctl.preserve(other)
        XCTAssertEqual(ctl.pictures.count, 2)
        var context: TaskReply = [:]
        let sent = try ctl.reviewImages(same, context: &context)
        XCTAssertEqual(sent.map(\.encoded.data), [Data([3]), Data([1])])
        XCTAssertEqual(context["earlierImages"] as? [String], ["o3"])
        XCTAssertEqual(context["sameImageAs"] as? [String: String], ["o1": "o2"])
        XCTAssertEqual(ctl.delivered, ["o1", "o2", "o3"])
    }

    func testRefreshLetsTheThreadInterpretAnUnchangedView() throws {
        for addsControl in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Read library"])
            let first = host.frame(1, [TaskHarness.row("Library", 240)])
            let rows = addsControl ? [TaskHarness.row("Library", 240, value: "Open")] : first.elements
            let updated = try duplicate(first, on: host, elements: rows)
            host.replies = try [host.reply(first), host.reply(updated)]
            let refresh = try TaskStep(["op": "refresh"], continuous: true, selection: true)
            planner.decisions = [TaskDecision(steps: [refresh], note: "", outcome: .act)]
            planner.decisions.append(TaskDecision(steps: [], note: addsControl ? "Open" : "Library",
                                                  outcome: .answer, sources: ["o2"]))
            let result = try host.continuous(controller, planner: planner)
            XCTAssertEqual(host.calls, ["batch-inspect", "observe"])
            XCTAssertEqual(result["plannerTurns"] as? Int, 2)
            XCTAssertEqual(planner.contexts.count, 2)
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(planner.contexts.last?["sameView"] as? Bool, addsControl ? nil : true)
            XCTAssertEqual(planner.contexts.last?["observation"] as? String, "o2")
        }
    }

    func testIdenticalReceiptAllowsADifferentActionButCannotReplayTheTap() throws {
        for repeatTap in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Open a book"])
            let title = repeatTap ? "Books" : "Library"
            controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Books", title]]) })
            let rows = [TaskHarness.row("Books", 156), TaskHarness.row("Library", 264, ref: "e2")]
            let first = host.frame(1, rows)
            let second = try duplicate(first, on: host, elements: rows)
            host.replies = try [
                host.reply(first), host.reply(second, source: "o1", facts: ["contactReleaseQueued": true])
            ]
            let result = host.frame(3, [TaskHarness.row("Map", 390)])
            host.replies.append(try host.reply(result, source: "o2", facts: ["contactReleaseQueued": true]))
            if repeatTap {
                let alternative = try TaskStep(["op": "navigate", "text": "Library"])
                planner.decisions.append(TaskDecision(steps: [alternative], note: "Other route", outcome: .act))
            }
            planner.decisions.append(TaskDecision(steps: [], note: "Map", outcome: .answer, sources: ["o3"]))
            let reply = try host.continuous(controller, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(reply["inputUnresolved"] as? Bool, false)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "tap"])
            XCTAssertEqual(host.fields.last?["y"] as? CGFloat, rows[1].center.y)
            if repeatTap {
                XCTAssertEqual(planner.contexts.first?["obstacleCode"] as? String, "task_navigation_unconfirmed")
                XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, false)
            }
        }
    }

    func testSelectionDoesNotNeedAnotherOCRVoteAndRebindsWhenContentMoves() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read an article"])
        let locator = try TaskLocator(["x": 110, "y": 242], caption: "Local trails")
        let before = host.frame(1)
        let original = try page(before, on: host, controller: control)
        XCTAssertEqual(try locator.locate(on: original, decision: before).point, locator.point)
        let moved = TaskHarness.row("Local, trails guide", 440, role: "text", ref: "e3")
        let oldSlot = TaskHarness.row("Remove", 220, role: "button")
        let next = try page(host.frame(2, [oldSlot, moved]), on: host, controller: control)
        let live = try locator.locate(on: next, decision: before)
        XCTAssertEqual(live.point.y, moved.center.y)
        XCTAssertEqual(host.reads, 0)
        let unsafe = try TaskLocator(["x": 110, "y": 242], caption: "Local trails")
        XCTAssertThrowsError(try unsafe.locate(on: next, decision: next.frame))
        let noTarget = try page(host.frame(3), on: host, controller: control)
        XCTAssertThrowsError(try locator.locate(on: noTarget, decision: before))
    }

    func testDifferentPreviewOwnersDoNotShareJobsAndChangedFilesCannotReusePixels() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read"])
        var original = host.frame(1)
        original.previewOwner = "one"
        var next = try duplicate(original, on: host, elements: [])
        next.previewOwner = "two"
        _ = try page(original, on: host, controller: controller).vision()
        _ = try page(next, on: host, controller: controller).vision()
        XCTAssertEqual(host.reads, 2)
        try Data([42]).write(to: host.folder.appendingPathComponent("o2"))
        XCTAssertThrowsError(try page(next, on: host, controller: controller).vision())
        XCTAssertEqual(host.reads, 2)
    }
}
