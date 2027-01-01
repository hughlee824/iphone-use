import XCTest
@testable import IPhoneUseCore

final class TaskArrivalTests: XCTestCase {
    private let blank = Data(repeating: 248, count: 72 * 120 * 3)

    func testFlatBarsSuggestLoadingWhileOneLineAndAnUnknownSampleRemainAvailable() {
        var body = blank
        for row in 18..<35 {
            for col in 8..<53 {
                for channel in 0..<3 { body[(row * 72 + col) * 3 + channel] = 180 }
            }
        }
        XCTAssertTrue(TaskArrival.awaitingBody(blank))
        XCTAssertTrue(TaskArrival.awaitingBody(body))
        for col in stride(from: 5, through: 23, by: 2) { body[(71 * 72 + col) * 3] = 0 }
        XCTAssertFalse(TaskArrival.awaitingBody(body))
        XCTAssertFalse(TaskArrival.awaitingBody(Data()))
    }

    func testKnownNoticeOnPlainBackgroundIsNotReplaced() throws {
        let host = try TaskHarness()
        let line = TaskHarness.row("No matches", 286)
        let note = TaskLine(text: line.label, box: line.box)
        for nodes in [[], [line]] {
            let page = TaskPage(host.frame(1, nodes), result: [:])
            page.readingSample = TaskVision(lines: nodes.isEmpty ? [note] : [], body: blank,
                                            header: Data(), height: 844)
            XCTAssertFalse(page.awaitingBody)
        }
    }

    func testKeyboardAppearingMidSampleProducesAReviewInsteadOfASwipeLease() {
        let lease = UUID().uuidString
        for keys in [0, 1] {
            let meta: TaskReply = ["screenContext": ["keyboardCount": keys]]
            let image = CapturedObservation(nodes: [], metadata: meta, screenshot: Data())
            for review in [true, false] {
                let use = TaskVisualUse.arrival(image, review: review)
                let result = AppleDeviceBackend.visualFrame(image, lease: lease, use: use)
                let pictureOnly = review || keys > 0
                XCTAssertEqual(result.metadata["reviewLease"] as? String, pictureOnly ? lease : nil)
                XCTAssertEqual(result.metadata["readingLease"] as? String, pictureOnly ? nil : lease)
            }
        }
    }

    func testCoalesceOnlyUntilNewContentAndNeverWaitOnReadyContent() throws {
        var requests = 0
        for first in [0, 2] {
            let result = try TaskArrival.latest(first, until: ProcessInfo.processInfo.systemUptime + 2,
                                                hint: { $0 < 2 ? .blank : .ready }, check: {}, next: { _ in
                requests += 1
                return requests
            })
            XCTAssertEqual(result, 2)
            XCTAssertEqual(requests, 2)
        }
    }

    func testOptionalReadMissKeepsNewestAndCancellationStillWins() throws {
        let end = ProcessInfo.processInfo.systemUptime + 2
        var samples = 0
        let latest = try TaskArrival.latest(1, until: end, hint: { _ in .blank }, check: {}, next: { _ in
            samples += 1
            if samples == 2 { throw TaskPlan.invalid }
            return 2
        })
        XCTAssertEqual(latest, 2)
        XCTAssertEqual(samples, 2)
        let expired = try TaskArrival.latest(3, until: 0, hint: { _ in .blank }, check: {}, next: { _ in
            XCTFail("The deadline already passed")
            return 4
        })
        XCTAssertEqual(expired, 3)
        var cancelled = false
        XCTAssertThrowsError(try TaskArrival.latest(1, until: end, hint: { _ in .blank }, check: {
            if cancelled { throw CancellationError() }
        }, next: { _ in
            cancelled = true
            throw TaskPlan.invalid
        })) { XCTAssertTrue($0 is CancellationError) }
    }

    func testNewPreviewCanArriveDuringTheNativeFallbackWithoutMoreScreenshots() throws {
        var previews = 0, captures = 0
        for first in [0, 2] {
            let image = try TaskArrival.followNative(first, hint: { $0 < 2 ? .blank : .ready },
                                                     check: {}, preview: { prior in
                previews += 1
                return prior == 1 ? 2 : nil
            }, native: {
                captures += 1
                return 1
            })
            XCTAssertEqual(image, 2)
        }
        XCTAssertEqual(previews, 2)
        XCTAssertEqual(captures, 1)
    }

    func testUnavailablePreviewCannotEraseAReceiptOrHoldAReadyResult() throws {
        var captures = 0
        for available in [true, false] {
            let image = try TaskArrival.followNative(1, hint: { _ in .blank }, check: {}, preview: { _ in
                if available { return 2 }
                throw TaskPlan.invalid
            }, native: {
                captures += 1
                throw TaskPlan.invalid
            })
            XCTAssertEqual(image, available ? 2 : 1)
        }
        XCTAssertEqual(captures, 1)
        var cancelled = false
        XCTAssertThrowsError(try TaskArrival.followNative(0, hint: { _ in .blank }, check: {
            if cancelled { throw CancellationError() }
        }, preview: { _ in
            cancelled = true
            throw TaskPlan.invalid
        }, native: { XCTFail("Cancelled discovery must not request a new capture"); return 1 }))
    }

    func testLoadingEntryGetsOneReadOfTheDisplayAndContinuesWithThatLease() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Compare trails"])
        control.standalone = true
        let run = try host.execution(control.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = control
        var route = try TaskRoute([:])
        route.readEntries = true
        run.memory.items = TaskItems(route, deferred: nil)
        let step = try TaskStep(["op": "choose", "text": "Grove"])
        let receipt = TaskPage(host.frame(2), result: [:], controller: control)
        receipt.readingSample = TaskVision(lines: [], body: blank, header: Data(), height: 844)
        run.memory.items?.transition(step, from: "o1")
        run.completed = [["step": step.value, "observation": "o2"]]
        run.current = receipt
        run.scope = receipt.frame.bundle
        var fresh = host.frame(3)
        fresh.visualLease = run.lease
        fresh.preview = "current"
        host.replies = [try host.reply(fresh)]
        let page = try run.afterNavigation(step, to: receipt, controller: control)
        XCTAssertEqual(host.calls, ["observe"])
        XCTAssertEqual(host.fields.first?["openingObservation"] as? String, "o2")
        XCTAssertEqual(host.fields.first?["openingReadingLease"] as? String, run.lease)
        XCTAssertEqual(run.pending.map(\.kind), [.read])
        XCTAssertTrue(page === run.current)
        XCTAssertTrue(page.bodyUpdated)
        XCTAssertTrue(page.frame.visual)
        XCTAssertEqual(run.completed.last?["observation"] as? String, "o3")
        XCTAssertEqual(run.completed.last?["continuation"] as? String, "entry_read")
        XCTAssertThrowsError(try run.validate(receipt))
    }

    func testRequestedEntryReadIsPreservedAcrossIdenticalScreensExceptAfterUncertainInput() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect an entry"])
        control.standalone = true
        let run = try host.execution(control.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = control
        var route = try TaskRoute([:])
        route.readEntries = true
        run.memory.items = TaskItems(route, deferred: nil)
        let step = try TaskStep(["op": "choose", "text": "Grove"])
        run.memory.items?.transition(step, from: "o1")
        let source = TaskPage(host.frame(1), result: [:], controller: control)
        var sheet = host.frame(2), editor = host.frame(3)
        sheet.applicationSheet = true
        editor.keyboard = true
        for frame in [sheet, editor, source.frame, host.frame(4)] {
            run.pending = []
            run.lastInputUnresolved = frame.observation == "o4"
            let page = TaskPage(frame, result: [:], controller: control)
            let next = try run.afterNavigation(step, to: page, controller: control)
            XCTAssertTrue(next === page)
            XCTAssertEqual(run.pending.map(\.kind), run.lastInputUnresolved ? [] : [.read])
        }
        XCTAssertTrue(host.calls.isEmpty)
    }
}

extension TaskArrivalTests {
    private func lines(at rows: [Int], value: UInt8) -> Data {
        var body = blank
        for row in rows {
            for col in stride(from: 7, through: 27, by: 2) {
                body[(row * TaskArrival.width + col) * 3] = value
            }
        }
        return body
    }

    func testFadedEdgesAndInteriorPlaceholderSuggestOnlyAChoicePreview() {
        for body in [lines(at: [10], value: 226), lines(at: [105], value: 230),
                     lines(at: [32, 82], value: 150)] {
            XCTAssertEqual(TaskArrival.hint(body, choosing: true), .drawing)
            XCTAssertFalse(TaskArrival.awaitingBody(body))
        }
        for body in [lines(at: [62], value: 226), lines(at: [10], value: 0),
                     lines(at: [20, 36, 45], value: 145), lines(at: [30, 90], value: 10),
                     lines(at: [45, 46], value: 180), Data()] {
            XCTAssertEqual(TaskArrival.hint(body, choosing: true), .ready)
        }
        XCTAssertEqual(TaskArrival.hint(blank, choosing: true), .blank)
    }

    func testFadedOpeningCanUpdateBeforeFirstScrollWithoutRequiringAPaintedBody() throws {
        let opening = lines(at: [11, 18, 40], value: 190)
        let ready = lines(at: [11, 18, 40, 93], value: 190)
        let hint: (Data) -> TaskArrival.Hint = { TaskArrival.hint($0, choosing: false) }
        XCTAssertEqual(hint(opening), .drawing)
        XCTAssertFalse(TaskArrival.awaitingBody(opening))
        XCTAssertEqual(hint(ready), .ready)
        XCTAssertEqual(hint(lines(at: [12, 13, 14], value: 190)), .ready)
        XCTAssertEqual(hint(lines(at: [11, 18, 40], value: 0)), .ready)
        let end = ProcessInfo.processInfo.systemUptime + 3
        var samples = 0
        let painted = try TaskArrival.latest(opening, until: end, hint: hint, check: {}, next: { limit in
            XCTAssertLessThan(limit, end)
            samples += 1
            return ready
        })
        XCTAssertEqual(samples, 1)
        XCTAssertEqual(painted, ready)
        XCTAssertEqual(try TaskArrival.latest(opening, until: end, hint: hint, check: {}, next: { _ in
            throw TaskPlan.invalid
        }), opening)
    }

    func testDrawingChoiceWithoutFreshVideoDoesNotRequestAnotherNativeImage() throws {
        let state: (Int) -> TaskArrival.Hint = { $0 == 0 ? .drawing : .ready }
        for available in [false, true] {
            var touched = 0
            let result = try TaskArrival.followNative(0, hint: state, check: {}, preview: { _ in
                touched += 1
                return available ? 1 : nil
            }, native: { XCTFail("Do not add a native read for a partial picture"); return 2 })
            XCTAssertEqual(result, available ? 1 : 0)
            XCTAssertEqual(touched, 1)
        }
    }

    func testPartialAnimationKeepsOneDeadlineAndLatestAvailablePixels() throws {
        let start = ProcessInfo.processInfo.systemUptime
        let end = start + 10
        var limits: [Double] = []
        let label: (Int) -> TaskArrival.Hint = { $0 == 0 ? .blank : .drawing }
        let latest = try TaskArrival.latest(0, until: end, hint: label, check: {}, next: { limit in
            limits.append(limit)
            if limits.count == 3 { throw TaskPlan.invalid }
            return limits.count
        })
        XCTAssertEqual(latest, 2)
        XCTAssertEqual(limits.count, 3)
        XCTAssertEqual(limits.first, end)
        let last = try XCTUnwrap(limits.last)
        XCTAssertLessThan(last, end)
        XCTAssertEqual(Set(limits.dropFirst()), [last])
    }

    func testNewContentAfterPartialVideoReturnsBeforeAnotherObservation() throws {
        let frames = [lines(at: [9], value: 227), lines(at: [20, 92], value: 172), lines(at: [70], value: 220)]
        var pending = frames.dropFirst()
        let pixels = try TaskArrival.latest(frames[0], until: ProcessInfo.processInfo.systemUptime + 3, hint: {
            TaskArrival.hint($0, choosing: true)
        }, check: {}, next: { _ in try XCTUnwrap(pending.popFirst()) })
        XCTAssertEqual(pixels, frames.last)
        XCTAssertTrue(pending.isEmpty)
    }
}
