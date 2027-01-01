import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class TaskGalleryTests: XCTestCase {
    private func marker(_ label: String) -> TaskElement {
        TaskElement(ref: "e2", role: "text", label: label,
                    rect: ScreenRect(CGRect(x: 306, y: 138, width: 42, height: 20)), identity: "counter")
    }

    private func pixels(shift: UInt8 = 0) -> Data {
        var bytes = Data()
        for index in 0..<120 {
            bytes.append(contentsOf: [UInt8(index.isMultiple(of: 2) ? 64 : 196) + shift, 140 + shift, 67])
        }
        return bytes
    }

    private func page(_ host: TaskHarness, _ index: Int, number: String? = nil,
                      body: Data? = nil, app: String = "reader", display: String = "one",
                      edit: (inout TaskFrame) -> Void = { _ in }) throws -> TaskPage {
        var title = TaskHarness.row("Moon Atlas", 49, role: "text")
        title.identity = "heading"
        let source = host.frame(index, [title] + (number.map { [marker($0)] } ?? []))
        var frame = TaskFrame(observation: source.observation, screen: source.screen, display: display, bundle: app,
                              digest: source.digest, elements: source.elements)
        frame.axLease = "session"
        edit(&frame)
        let picture = body ?? pixels()
        let file = host.folder.appendingPathComponent(frame.observation)
        let page = TaskPage(frame, result: ["screenshot": file.path]) { _, _ in
            TaskVision(lines: [], body: picture, header: Data([0, 140]), height: 844)
        }
        _ = try page.vision()
        return page
    }

    func testDisappearingIndexBindsCurrentContentAndNotTheOldInput() throws {
        let host = try TaskHarness()
        let before = try page(host, 1, number: "2 / 5")
        let now = try page(host, 2, body: pixels(shift: 9)) {
            $0.preview = "generation"
            $0.previewOwner = "owner"
            $0.geometry = "geometry"
        }
        now.galleryReview = TaskGalleryIndex.review(from: before, to: now)
        let info = try XCTUnwrap(TaskGalleryIndex.resolve(now, image: now.vision()))
        XCTAssertEqual(info.page, 2)
        XCTAssertEqual(info.count, 5)
        let move = try TaskScroll(now, step: TaskStep(["op": "gallery", "limit": 1]),
                                  image: now.vision(), continuous: true, gallery: info)
        XCTAssertGreaterThan(move.start.x, move.end.x)
        let advanced = try page(host, 3, number: "3/5")
        XCTAssertTrue(try move.confirmedTurn(on: advanced, before: now.vision(), after: advanced.vision()))
        XCTAssertFalse(try move.confirmedTurn(on: before, before: now.vision(), after: before.vision()))
        let unrelated = try page(host, 4)
        XCTAssertNil(try TaskGalleryIndex.resolve(unrelated, image: unrelated.vision()))
    }

    func testCounterOnlyRebindsOnSameUnobstructedViewAndLease() throws {
        let host = try TaskHarness()
        let before = try page(host, 1, number: "1/3")
        let variations: [(inout TaskFrame) -> Void] = [
            { $0.axLease = nil }, { $0.axLease = "reconnected" }, { $0.partial = true },
            { $0.interrupted = true }, { $0.keyboard = true }, { $0.stable = false },
            { $0.preview = "foreign" }, { $0.visualLease = "revoked" }
        ]
        for variation in variations {
            let now = try page(host, 2, edit: variation)
            now.galleryReview = TaskGalleryIndex.review(from: before, to: now)
            XCTAssertThrowsError(try TaskGalleryIndex.resolve(now, image: now.vision()))
        }
        for replaced in try [page(host, 2, number: "2/3"), page(host, 2, app: "other"),
                             page(host, 2, display: "rotated"), page(host, 1)] {
            replaced.galleryReview = TaskGalleryIndex.review(from: before, to: replaced)
            XCTAssertThrowsError(try TaskGalleryIndex.resolve(replaced, image: replaced.vision()))
        }
    }

    func testChangedContextOrPanelDoesNotInheritAnIndex() throws {
        let host = try TaskHarness()
        let before = try page(host, 1, number: "1/3")
        let changed = try page(host, 2, body: Data(pixels().reversed()))
        changed.galleryReview = TaskGalleryIndex.review(from: before, to: changed)
        XCTAssertThrowsError(try TaskGalleryIndex.resolve(changed, image: changed.vision()))
        let blank = Data(repeating: 120, count: 360)
        XCTAssertFalse(TaskGalleryIndex.samePanel(blank, blank))
        let start = try page(host, 1, number: "1/3") {
            $0.preview = "first"
            $0.geometry = "wide"
            $0.previewOwner = "owner"
        }
        let newOwner = try page(host, 2) {
            $0.preview = "first"
            $0.geometry = "wide"
            $0.previewOwner = "another"
        }
        newOwner.galleryReview = TaskGalleryIndex.review(from: start, to: newOwner)
        XCTAssertThrowsError(try TaskGalleryIndex.resolve(newOwner, image: newOwner.vision()))
    }

    func testConflictingReadingAndVisualIndexAreNotUsedForInput() throws {
        let host = try TaskHarness()
        let first = try page(host, 1, number: "1/3")
        let conflict = TaskLine(text: "2/3", box: CGRect(x: 303, y: 138, width: 52, height: 22))
        let second = TaskVision(lines: [conflict], body: pixels(), header: Data(), height: 844)
        XCTAssertThrowsError(try TaskGalleryIndex.resolve(first, image: second))
        let ambiguous = host.frame(3, [marker("1/3"), marker("2/3")])
        XCTAssertEqual(TaskGalleryIndex.visible(in: ambiguous).count, 2)
    }

    func testNativePageIndexDrivesOneSwipeAndStopsAtLastPage() throws {
        let host = try TaskHarness()
        let start = host.frame(1, [marker("1/2")])
        let end = host.frame(2, [marker("2/2")])
        host.replies = try [host.reply(start), host.reply(end, source: "o1")]
        let control = try TaskController(entry: .local, fields: ["goal": "Read plates", "reading": "gallery"])
        let result = try host.continuous(control)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o1")
    }

    func testExplicitGallerySwipesEvenWithoutPositionOrImage() throws {
        let host = try TaskHarness()
        let start = host.frame(1, [TaskHarness.row("1/2", 540, role: "text")])
        host.replies = try [host.reply(start), host.reply(host.frame(2), source: "o1",
                                                         facts: ["contactReleaseQueued": true])]
        let control = try TaskController(entry: .local, fields: ["goal": "Read", "reading": "gallery", "limit": 1])
        let result = try host.continuous(control)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o1")
    }

    func testSameImageOnAdjacentNumberedPagesNeedsNoSecondMotionProof() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .local, fields: ["goal": "Read plates", "reading": "gallery"])
        host.replies = try [
            host.reply(host.frame(1, [marker("1/3")], body: 18)),
            host.reply(host.frame(2, [marker("2/3")], body: 18), source: "o1"),
            host.reply(host.frame(3, [marker("3/3")], body: 18), source: "o2")
        ]
        let result = try host.continuous(control)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "swipe"])
        XCTAssertEqual(host.fields.compactMap { $0["taskReadingScroll"] as? Bool }, [true, true])
    }

    func testReleasedGalleryGestureKeepsTheActualCounterWithoutPollingForAChange() throws {
        let host = try TaskHarness()
        let task = try TaskController(entry: .local, fields: [
            "goal": "Review images", "reading": "gallery", "limit": 1
        ])
        let first = try page(host, 1, number: "1/3")
        let latest = try page(host, 2, number: "1/3")
        host.replies = try [
            host.reply(first.frame),
            host.reply(latest.frame, source: "o1", facts: ["contactReleaseQueued": true])
        ]
        let result = try host.continuous(task)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual((result["steps"] as? [TaskReply])?.last?["progress"] as? String, "released")
    }

    func testGalleryRecoversOnlyUndispatchedMotionAndReadsDelayedPageNumbers() throws {
        for refused in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Review the two images"])
            controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["reading": "gallery"]) })
            var heading = TaskHarness.row("Moon atlas", 58, role: "text")
            heading.identity = "atlas"
            func sheet(_ page: Int, _ number: String) -> TaskFrame {
                var result = host.frame(page, [heading, marker(number)])
                result.axLease = "current"
                return result
            }
            let denied: TaskReply = [
                "ok": false, "outcome": "not_dispatched", "error": ["code": "target_region_changed"],
                "result": ["sourceObservationID": "o1", "controlAvailable": true, "sessionClosing": false] as TaskReply]
            host.replies = try [host.reply(sheet(1, "1/2"))]
            if refused {
                host.replies += try [denied, host.reply(sheet(2, "1/2")), host.reply(sheet(3, "2/2"), source: "o2")]
            } else {
                host.replies += try [host.reply(sheet(2, "1/2"), source: "o1"), host.reply(sheet(3, "2/2"))]
            }
            planner.decisions = [TaskDecision(steps: [], note: "Read both", outcome: .answer)]
            let result = try host.continuous(controller, planner: planner)
            XCTAssertEqual(host.fields.compactMap { $0["taskReadingScroll"] as? Bool },
                           refused ? [true, true] : [true])
            XCTAssertEqual(result["ok"] as? Bool, true, String(describing: result["stopReason"]))
            XCTAssertEqual(host.calls, ["batch-inspect", "swipe", "observe"] + (refused ? ["swipe"] : []))
            if refused { XCTAssertEqual(host.fields.last?["reference"] as? String, "o2") }
        }
    }

    func testRebindChoosesAStationaryPatchInsideTheLiveImage() throws {
        let host = try TaskHarness()
        let old = Data(repeating: 10, count: 72 * 120 * 3)
        var body = old
        for row in 46..<74 {
            let offset = (row * 72 + 50) * 3
            body.replaceSubrange(offset..<(offset + 48), with: [UInt8](repeating: 100, count: 48))
        }
        let now = try page(host, 1, body: body)
        now.priorGalleryBody = old
        let pane = CGRect(x: 0, y: 152, width: 390, height: 540)
        let (start, end) = try now.galleryPath(in: pane, image: now.vision())
        XCTAssertTrue(pane.contains(start) && pane.contains(end))
        XCTAssertLessThan(end.x, start.x)
        XCTAssertEqual(try now.vision().patchChange(at: start, from: old, screen: now.frame.bounds), 0)
    }
}
