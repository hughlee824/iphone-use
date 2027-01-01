import CryptoKit
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class TaskVisualPointTests: XCTestCase {
    private let point = CGPoint(x: 86, y: 238)
    private let title = "Walking trails"
    private var request: TaskReply { ["op": "point", "x": point.x, "y": point.y, "text": title] }

    private func view(_ host: TaskHarness, _ index: Int, control: TaskController, rows: [TaskElement] = [],
                      moved: Bool = false, picture: Bool = false, noise: UInt8 = 0,
                      speck: Bool = false, shift: CGFloat = 0, light: UInt8 = 0) throws -> TaskPage {
        let marker = CGRect(x: 64, y: moved ? 480 : 232 + shift, width: 65, height: 10)
        let clock = CGRect(x: 32, y: 20, width: CGFloat(index * 10), height: 12)
        let stroke = CGRect(x: 85, y: marker.minY, width: 3, height: 10)
        let color: [UInt8] = [32 + light, 50 + light, 65 + light]
        var patches: [(CGRect, [UInt8])] = [(marker, color), (clock, [0, 0, 0]),
                                            (stroke, [32 + noise, 50 + noise, 65 + noise])]
        if speck { patches.append((CGRect(x: 107, y: 257, width: 2, height: 2), [160, 160, 160])) }
        let data = try screenPNG(patches: patches)
        let id = "o\(index)"
        var frame = TaskFrame(observation: id, screen: host.screen, display: "one",
                              bundle: picture ? nil : "test.reader", digest: Data(SHA256.hash(data: data)),
                              elements: rows)
        if picture { frame.visualLease = "reading" }
        let url = host.folder.appendingPathComponent(id)
        try data.write(to: url)
        return TaskPage(frame, result: ["screenshot": url.path], controller: control) { _, _ in
            host.reads += 1
            return TaskVision(lines: [], body: Data([1]), header: Data([1]), height: host.screen.height)
        }
    }

    func testStablePointAcrossDifferentCapturesNeedsNeitherCaptionNorUniqueLabel() throws {
        let host = try TaskHarness()
        let locator = try TaskLocator(request, caption: title)
        let duplicates = [TaskHarness.row(title, 224), TaskHarness.row(title, 444, ref: "e2")]
        for entry in [TaskEntry.local, .delegated] {
            let control = try TaskController(entry: entry, fields: ["goal": "Read a map"])
            let prior = try view(host, 1, control: control, picture: entry == .delegated)
            for rows in [[], duplicates] {
                let current = try view(host, 2, control: control, rows: rows)
                XCTAssertNotEqual(current.frame.digest, prior.frame.digest)
                let target = try locator.locate(on: current, decision: prior)
                XCTAssertEqual(target.point, point)
            }
        }
        XCTAssertEqual(host.reads, 0)
    }

    func testIncidentalControlImageOmittedWithoutLosingNewAXOrReusingAnEvidenceID() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        control.standalone = true
        let run = try host.execution(control.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = control
        let prior = try view(host, 1, control: control, picture: true)
        var context: TaskReply = [:]
        _ = try control.reviewImages(prior, context: &context)
        let row = TaskHarness.row("New accessibility label", 220)
        let current = try view(host, 2, control: control, rows: [row], noise: 5)
        run.current = current
        run.scope = current.frame.bundle
        try run.remember(current, controller: control, requestText: false, reviewed: prior)
        XCTAssertTrue(control.pictures.isEmpty)
        XCTAssertEqual(run.memory.pages.last?["observation"] as? String, "o2")
        XCTAssertEqual(run.memory.pages.last?["lines"] as? [String], [row.label])
        XCTAssertNil(control.history.previousImage(current.frame.digest))
        XCTAssertFalse(control.deliveredImages.contains("o2"))
        let moved = try view(host, 3, control: control, moved: true)
        run.current = moved
        try run.remember(moved, controller: control, requestText: false, reviewed: prior)
        XCTAssertEqual(control.pictures.map(\.id), ["o3"])
        XCTAssertEqual(host.reads, 0)
        XCTAssertTrue(host.calls.isEmpty)
    }

    private func resume() throws -> TaskController {
        let state: TaskReply = ["goal": "Read a map", "display": "one", "bundle": "test.reader",
                                "operations": 1, "revisions": 0, "remaining": [], "completed": [],
                                "pages": [], "truncated": false]
        let options: TaskReply = ["ticket": UUID().uuidString, "steps": [request]]
        return try TaskController(entry: .resume, fields: options) { _ in state }
    }

    func testLocalCorrectionTapsTheReviewedPointWithoutOCR() throws {
        let host = try TaskHarness()
        let control = try resume()
        let initial = host.frame(1)
        let opened = host.frame(2, [TaskHarness.row("Map", 148, role: "heading")])
        host.replies = try [host.reply(initial),
                            host.reply(opened, source: "o1", facts: ["contactReleaseQueued": true])]
        let result = try host.continuous(control)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o1")
        XCTAssertEqual(host.fields.last?["x"] as? CGFloat, point.x)
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, point.y)
        XCTAssertEqual(host.reads, 0)
    }

    func testLocalRefusalResolvesAgainstNewPixelsWithNoSecondTextPass() throws {
        let host = try TaskHarness()
        let control = try resume()
        let initial = try view(host, 1, control: control)
        let live = try view(host, 2, control: control, noise: 18)
        let facts: TaskReply = ["sourceObservationID": "o1", "rejectedObservationID": "o2",
                                "sessionClosing": false, "controlAvailable": true]
        let refusal: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                  "error": ["code": "target_region_changed"]]
        var readsAtTap = [Int]()
        host.onRequest = { [unowned host] operation, _ in
            if operation == "tap" { readsAtTap.append(host.reads) }
        }
        host.replies = try [
            host.reply(initial.frame), refusal, host.reply(live.frame),
            host.reply(host.frame(3), source: "o2", facts: ["contactReleaseQueued": true])
        ]
        let report = try host.continuous(control)
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "batch-inspect", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        XCTAssertEqual(host.fields.last?["x"] as? CGFloat, point.x)
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, point.y)
        XCTAssertEqual(readsAtTap, [0, 0])
        XCTAssertEqual(host.reads, 1, "Read only the new destination with no AX text")
    }

    func testDelegateBindsTheReviewedPictureToTheNewObservationBeforeTapping() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        control.standalone = true
        var initial = try view(host, 1, control: control).frame
        initial.visualReview = true
        let live = try view(host, 2, control: control, noise: 14)
        let next = host.frame(3, [TaskHarness.row("Park", 245)])
        host.replies = try [host.reply(initial), host.reply(live.frame),
                            host.reply(next, source: "o2", facts: ["contactReleaseQueued": true])]
        let step = try TaskStep(request, continuous: true)
        planner.decisions = [TaskDecision(steps: [step], note: "", outcome: .act, sources: ["o1"]),
                             TaskDecision(steps: [], note: "Park", outcome: .answer, sources: ["o3"])]
        let reply = try host.continuous(control, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        XCTAssertEqual(host.fields.last?["x"] as? CGFloat, point.x)
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, point.y)
        XCTAssertEqual(planner.contexts.count, 2)
        XCTAssertEqual(host.reads, 0)
    }
}

extension TaskVisualPointTests {
    func testSmallLayoutShiftDoesNotRedirectThePoint() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a guide"])
        let locator = try TaskLocator(request, caption: title)
        let prior = try view(host, 1, control: control, picture: true)
        for delta: CGFloat in [-9, 12] {
            let live = try view(host, 2, control: control, shift: delta, light: 26)
            let target = try locator.locate(on: live, decision: prior)
            XCTAssertEqual(target.point, point)
        }
        let action = TaskHarness.row("Remove", 249, role: "button")
        let unsafe = try view(host, 3, control: control, rows: [action], shift: 12)
        XCTAssertEqual(try locator.locate(on: unsafe, decision: prior).point, locator.point)
        XCTAssertEqual(host.reads, 0)
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testMovedCaptionDoesNotMoveAnExplicitCoordinate() throws {
        let host = try TaskHarness()
        let locator = try TaskLocator(request, caption: title)
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        let prior = try view(host, 1, control: control, picture: true)
        let destination = TaskHarness.row(title, 468, role: "text")
        let live = try view(host, 2, control: control, rows: [destination], moved: true)
        let hit = try locator.locate(on: live, decision: prior)
        XCTAssertEqual(hit.point, point)
        XCTAssertFalse(destination.box.contains(hit.point))
        let gone = try view(host, 3, control: control, moved: true)
        XCTAssertEqual(try locator.locate(on: gone, decision: prior).point, locator.point)
    }

    func testPlanningCanRefreshWhileThePointIsInFlightWithoutRereadingText() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        control.standalone = true
        let run = try host.execution(control.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = control
        let initial = try view(host, 1, control: control)
        var frame = initial.frame
        frame.visualLease = run.lease
        frame.visualReview = true
        let reviewed = TaskPage(frame, result: initial.result, controller: control)
        run.current = reviewed
        run.scope = frame.bundle
        let fresh = try view(host, 2, control: control, noise: 15)
        host.replies = [try host.reply(fresh.frame)]
        let started = DispatchSemaphore(value: 0)
        host.onRequest = { _, _ in started.signal() }
        let output = PlannerOutput(review: true, visualChoice: true)
        let step = try TaskStep(request, continuous: true)
        let job = PlannerJob<TaskDecision>(stop: { started.signal() }, output: output, prepare: {
            let delta = #"{"outcome":"act","steps":[{"op":"point","text":""#
            let params = ["threadId": "t", "turnId": "a", "delta": delta]
            output.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
            guard started.wait(timeout: .now() + 3) == .success else { throw TaskPlan.invalid }
            return TaskDecision(steps: [step], note: "", outcome: .act, sources: ["o1"])
        })
        let next = try run.joinReview(job, on: reviewed, controller: control, phase: "review", readOnly: false)
        let locator = try XCTUnwrap(next.steps.first?.locator)
        let current = try XCTUnwrap(run.current)
        XCTAssertEqual(current.frame.observation, "o2")
        XCTAssertEqual(try locator.locate(on: current, decision: reviewed).point, point)
        XCTAssertEqual(host.fields.first?["taskPointDecision"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe"])
        XCTAssertEqual(host.reads, 0)
    }

    func testPlainBackgroundDoesNotRequireAPatchMatch() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        let prior = try view(host, 1, control: control, moved: true)
        let live = try view(host, 2, control: control, moved: true)
        let locator = try TaskLocator(request, caption: title)
        XCTAssertEqual(try locator.locate(on: live, decision: prior).point, locator.point)
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testIsolatedCompressionNoiseDoesNotTurnAWrappedPointIntoATextSearch() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        let prior = try view(host, 1, control: control, picture: true)
        let live = try view(host, 2, control: control, speck: true)
        let locator = try TaskLocator(request, caption: "Walking trails from the station")
        XCTAssertEqual(try locator.locate(on: live, decision: prior).point, point)
        XCTAssertEqual(host.reads, 0)
    }

    func testChangedStrokeDoesNotRequireAPixelVote() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        let prior = try view(host, 1, control: control)
        let live = try view(host, 2, control: control, noise: 165)
        let locator = try TaskLocator(request, caption: title)
        XCTAssertEqual(try locator.locate(on: live, decision: prior).point, locator.point)
        let picture = try view(host, 3, control: control, picture: true)
        XCTAssertEqual(try locator.locate(on: live, decision: picture).point, locator.point)
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testAChangingControlIsNotAVetoAndDisplayOwnershipIsStillRequired() throws {
        let host = try TaskHarness()
        let locator = try TaskLocator(request, caption: title)
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a map"])
        let prior = try view(host, 1, control: control)
        for role in ["button", "switch", "key"] {
            let item = TaskHarness.row(role == "button" ? "Remove" : "Item", 220, role: role)
            let fresh = try view(host, 2, control: control, rows: [item])
            XCTAssertEqual(try locator.locate(on: fresh, decision: prior).point, locator.point)
        }
        let frame = TaskFrame(observation: "o3", screen: host.screen, display: "other", bundle: "test.reader",
                              digest: prior.frame.digest, elements: [])
        XCTAssertThrowsError(try locator.locate(on: TaskPage(frame, result: [:]), decision: prior))
        XCTAssertEqual(host.reads, 0)
    }

    func testUncertainPointWithNoAfterImageIsNeverReplayed() throws {
        let host = try TaskHarness()
        let facts: TaskReply = ["sourceObservationID": "o1", "transportStatus": "sent",
                                "writeUncertain": true, "contactReleaseQueued": true]
        let unknown: TaskReply = ["ok": false, "outcome": "unknown", "result": facts,
                                  "error": ["code": "native_input_unacknowledged"]]
        host.replies = [try host.reply(host.frame(1)), unknown]
        let reply = try host.continuous(resume())
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, true)
        XCTAssertFalse(reply["ok"] as? Bool == true)
        XCTAssertNil(reply["ticket"])
        XCTAssertEqual(host.calls.filter { $0 == "tap" }.count, 1)
    }
}
