import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class TaskReviewedRegionTests: XCTestCase {
    private func page(_ host: TaskHarness, frame: TaskFrame, control: TaskController) throws -> TaskPage {
        let result = try XCTUnwrap(host.reply(frame)["result"] as? TaskReply)
        return TaskPage(frame, result: result, controller: control) { bytes, _ in
            host.reads += 1
            return try XCTUnwrap(host.images[bytes])
        }
    }

    private func reviewed(_ live: TaskFrame, pixelsOnly: Bool = false) -> TaskFrame {
        var result = TaskFrame(observation: "o1", screen: live.screen, display: live.display,
                               bundle: pixelsOnly ? nil : live.bundle, digest: live.digest, elements: [])
        if pixelsOnly {
            result.visualLease = UUID().uuidString
            result.visualReview = true
        }
        return result
    }

    func testReviewPointRanksCurrentNamesAndNeverCarriesOverToDifferentPixels() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect the tower"])
        let first = TaskHarness.row("Tower", 212, ref: "e1")
        let other = TaskHarness.row("Tower", 468, ref: "e2")
        let live = host.frame(2, [first, other])
        let now = try page(host, frame: live, control: control)
        let hint = try TaskLocator(["x": 65, "y": 480], caption: "Tower")
        for pixels in [false, true] {
            let fresh = try hint.locate(on: now, decision: reviewed(live, pixelsOnly: pixels))
            XCTAssertNotEqual(fresh.point, hint.point)
            XCTAssertEqual(fresh.point.y, other.center.y)
            XCTAssertEqual(fresh.source, "ax")
        }
        XCTAssertThrowsError(try hint.locate(on: now, decision: host.frame(3)))
        XCTAssertTrue(host.calls.isEmpty)
        XCTAssertEqual(host.reads, 0)
    }

    func testReadingPictureBindsTheCaptionOnceOnTheCurrentTree() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a guide"])
        let row = TaskHarness.row("River trail", 432)
        let fresh = host.frame(2, [row])
        let current = try page(host, frame: fresh, control: control)
        let locator = try TaskLocator(["x": 52, "y": 211], caption: "River trail")
        let first = host.frame(1)
        var picture = TaskFrame(observation: first.observation, screen: first.screen, display: first.display,
                                bundle: nil, digest: first.digest, elements: [])
        picture.visualLease = UUID().uuidString
        let selected = try locator.locate(on: current, decision: picture)
        XCTAssertEqual(selected.point.y, row.center.y)
        XCTAssertEqual(selected.source, "ax")
        XCTAssertEqual(host.reads, 0)
        let duplicate = TaskHarness.row("River trail", 188, ref: "e2")
        let ambiguous = try page(host, frame: host.frame(3, [row, duplicate]), control: control)
        XCTAssertThrowsError(try locator.locate(on: ambiguous, decision: picture))
        let otherDisplay = TaskFrame(observation: "o4", screen: first.screen, display: "another",
                                     bundle: fresh.bundle, digest: fresh.digest, elements: [row])
        let replaced = try page(host, frame: otherDisplay, control: control)
        XCTAssertThrowsError(try locator.locate(on: replaced, decision: picture))
        picture.visualLease = nil
        XCTAssertThrowsError(try locator.locate(on: current, decision: picture))
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testCurrentOCRDistinguishesLabelsInsideTheReviewedPicture() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a field guide"])
        let captions = [170, 300, 420].map { top in
            TaskLine(text: "Atlas", box: CGRect(x: 80, y: top, width: 96, height: 24))
        }
        let frame = host.frame(2, lines: captions)
        let current = try page(host, frame: frame, control: control)
        let locator = try TaskLocator(["x": 88, "y": 308], caption: "Atlas")
        let result = try locator.locate(on: current, decision: reviewed(frame))
        XCTAssertEqual(result.point, CGPoint(x: 128, y: 312))
        XCTAssertEqual(result.source, "ocr")
        let other = TaskHarness.row("Atlas", 409, ref: "e7")
        let labelled = TaskFrame(observation: "o2", screen: frame.screen, display: frame.display,
                                 bundle: frame.bundle, digest: frame.digest, elements: [other])
        let partial = try page(host, frame: labelled, control: control)
        let chosen = try locator.locate(on: partial, decision: reviewed(frame))
        XCTAssertEqual(chosen.point, result.point)
        XCTAssertEqual(host.reads, 1)
        XCTAssertThrowsError(try locator.locate(on: current, decision: host.frame(3)))
        XCTAssertEqual(host.reads, 1)
    }

    func testPanelCanBeReadWithoutAnExtraVisibleLabelOrCounter() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read the image sequence"])
        var frame = host.frame(2)
        let pane = CGRect(x: 12, y: 110, width: 360, height: 380)
        frame.galleryPane = ScreenRect(pane)
        let current = try page(host, frame: frame, control: control)
        let locator = try TaskLocator(["x": 110, "y": 156], caption: "Canyon")
        let target = try locator.locate(on: current, decision: reviewed(frame))
        XCTAssertEqual(target.source, "media_pane")
        XCTAssertEqual(target.point, CGPoint(x: pane.midX, y: pane.midY))
        XCTAssertEqual(host.reads, 0)
        XCTAssertTrue(current.hasGalleryToRead)
        let step = try TaskStep(["op": "gallery", "limit": 1])
        let scroll = try TaskScroll(current, step: step, image: current.vision(), continuous: true)
        XCTAssertTrue(scroll.horizontal)
        XCTAssertTrue(pane.contains(scroll.start) && pane.contains(scroll.end))
        XCTAssertLessThan(scroll.end.x, scroll.start.x)
    }

    func testAliasesAtOneTitleDoNotMergeSeparateCards() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a guide"])
        let cell = TaskHarness.row("Dawn", 210)
        let caption = TaskElement(ref: "e4", role: "text", label: "Dawn",
                                  rect: ScreenRect(CGRect(x: 36, y: 216, width: 130, height: 20)))
        let single = try page(host, frame: host.frame(1, [cell, caption]), control: control)
        let step = try TaskStep(["op": "choose", "text": "Dawn"])
        XCTAssertEqual(try single.target(step)?.point, caption.center)
        let other = TaskHarness.row("Dawn", 410, ref: "e5")
        let rows = try page(host, frame: host.frame(2, [cell, caption, other]), control: control)
        XCTAssertThrowsError(try rows.target(step))
    }

    func testOpeningAndDisclosureSurviveSearchAndIntermediateScreens() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read the section"])
        control.criteria.idle = true
        func sample(_ index: Int) throws -> TaskPage {
            try page(host, frame: host.frame(index, body: UInt8(index)), control: control)
        }
        control.preserveSearchOrigin(try sample(1))
        control.preserveQuery("cloud", on: try sample(2), live: false)
        control.preserve(try sample(3), opening: true)
        control.preserve(try sample(4), anchor: true)
        for index in 5...10 { control.preserve(try sample(index)) }
        control.preserve(try sample(11), anchor: true)
        let current = try sample(12)
        control.preserve(current)
        var context: TaskReply = [:]
        let images = try control.reviewImages(current, context: &context)
        XCTAssertEqual(context["earlierImages"] as? [String], ["o2", "o3", "o11"])
        XCTAssertEqual(context["currentImage"] as? String, "o12")
        XCTAssertEqual(images.count, 4)
        XCTAssertTrue(host.calls.isEmpty)
    }
}
