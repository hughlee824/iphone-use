import CryptoKit
import XCTest
import ImageIO
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskPlannerTransportTests: XCTestCase {
    private func route(_ changes: TaskReply) throws -> TaskRoute {
        let base: TaskReply = ["flags": ["idle", "literalInput"], "queries": ["river"], "inspectFirst": false,
                               "route": [], "scan": NSNull(), "scope": NSNull(), "selection": NSNull()]
        let body = try jsonData(base.merging(changes) { $1 })
        let string = try XCTUnwrap(String(data: body, encoding: .utf8))
        return try TaskRoute.decode(string, goal: "Search river in Park, open River Guide", bounds: nil)
    }

    func testWireOptionsAndSectionCompileAsBefore() throws {
        let screen = try route([:])
        XCTAssertEqual(screen.reading, .screen)
        XCTAssertTrue(screen.criteria.literalInput)
        XCTAssertTrue(screen.criteria.idle)
        XCTAssertTrue(try XCTUnwrap(screen.compile().first).submit)
        let scope = ["scopeType": "project", "scopeTitle": "Park", "searchLabel": "Search project"]
        let named: TaskReply = ["target": "River Guide", "first": false, "resultKind": "named", "qualifiers": []]
        let scan: TaskReply = ["terms": ["Details"], "section": true, "fields": ["Area"], "disclosure": "Area",
                               "reading": "document", "minimum": 1, "cues": ["km"], "limit": 9]
        let detailed = try route(["flags": ["live"], "scan": scan, "scope": scope, "selection": named])
        XCTAssertEqual(detailed.criteria.scopeTitle, "Park")
        XCTAssertEqual(detailed.criteria.cues, ["km"])
        XCTAssertTrue(detailed.live)
        XCTAssertFalse(detailed.criteria.literalInput)
        XCTAssertEqual(detailed.criteria.headings, ["Details"])
        XCTAssertEqual(detailed.criteria.disclosure, "Area")
        XCTAssertEqual(try detailed.compile().map { $0.kind }, [.query, .choose, .read])
        let fields = try XCTUnwrap(TaskRoute.schema["properties"] as? TaskReply)
        XCTAssertEqual(Set(fields.keys), ["flags", "queries", "route", "scope", "selection", "scan"])
        let flags = try XCTUnwrap(fields["flags"] as? TaskReply)
        let items = try XCTUnwrap(flags["items"] as? TaskReply)
        XCTAssertEqual(items["enum"] as? [String],
                       ["idle", "literalInput", "live", "afterSelection", "lookupIfMissing", "stateDetail"])
    }

    func testCompactIntentOnlyRequestsInspectionForAnExplicitFlag() throws {
        for flagged in [false, true] {
            let flags = flagged ? ["idle", "inspectFirst"] : ["idle"]
            let plan: TaskReply = ["flags": flags, "queries": ["river"], "route": [], "scan": NSNull(),
                                   "scope": NSNull(), "selection": NSNull()]
            let raw = try XCTUnwrap(String(data: jsonData(plan), encoding: .utf8))
            let intent = try TaskRoute.decode(raw, goal: "Search river", bounds: nil)
            XCTAssertEqual(intent.inspectFirst, flagged)
            XCTAssertTrue(intent.criteria.idle)
        }
        XCTAssertTrue(try route(["inspectFirst": true]).inspectFirst)
        XCTAssertTrue(try route(["flags": ["inspectFirst"]]).inspectFirst)
        XCTAssertThrowsError(try route(["inspectFirst": "false"]))
    }

    func testPrivateOptionsDoNotWidenPublicOrDelegatedInput() throws {
        let invalid: [TaskReply] = [
            ["flags": ["idle", "idle"]], ["flags": ["another"]], ["literalInput": false], ["live": true],
            ["scan": ["reading": "document"]], ["scopeType": "project"], ["flags": [1]]
        ]
        for change in invalid { XCTAssertThrowsError(try route(change)) }
        XCTAssertEqual(try route(["queries": ["other"]]).queries, ["other"])
        XCTAssertThrowsError(try TaskRoute(["flags": ["live"]]))
        XCTAssertThrowsError(try TaskRoute(["afterSelection": true]))
    }

    func testNestedNavigationRunsInsideTheNamedSelectionOnly() throws {
        let named: TaskReply = ["target": "River Guide", "first": false, "resultKind": "named", "qualifiers": []]
        let nested = try route(["flags": ["afterSelection"], "route": ["Editions"], "selection": named])
        XCTAssertEqual(try nested.compile().map(\.kind), [.query, .choose, .navigate])
        XCTAssertEqual(try nested.compile().last?.text, "Editions")
        let standard = try route(["route": ["Books"], "selection": named])
        XCTAssertEqual(try standard.compile().map(\.kind), [.navigate, .query, .choose])
        let visual = try route(["flags": ["afterSelection"], "route": ["Editions"]])
        XCTAssertEqual(try visual.compile().map(\.kind), [.query, .navigate])
        XCTAssertEqual(try visual.compile().last?.text, "Editions")
    }

    func testOpeningIntentAndCorrectionKeepPrivateHintsOffThePublicWire() throws {
        let scan: TaskReply = ["terms": [String](), "section": false, "fields": [], "disclosure": NSNull(),
                               "reading": "opening", "minimum": 1, "cues": [], "limit": 7]
        let planned = try route(["scan": scan])
        let step = try XCTUnwrap(planned.compile().last)
        XCTAssertTrue(step.openingPassage)
        XCTAssertEqual(step.kind, .read)
        XCTAssertNil(step.value["opening"])
        XCTAssertThrowsError(try TaskRoute(["reading": "opening"]))
        XCTAssertThrowsError(try TaskStep(["op": "read", "opening": true], continuous: true))
        var options: TaskReply = ["terms": [], "limit": 3, "minimum": 1, "direction": NSNull(), "section": false]
        for flag in [nil, false, true] {
            options["opening"] = flag
            let next: TaskReply = ["op": "read", "text": NSNull(), "values": options]
            let bytes = try jsonData(["steps": [next], "note": "Inspect the wording"])
            let json = try XCTUnwrap(String(data: bytes, encoding: .utf8))
            let review = try CodexDecision.parse(json, selection: true)
            XCTAssertEqual(review.steps.first?.openingPassage, flag == true)
        }
    }

    func testTransportPreservesPixelGridAndKeepsOriginalForSmallOrInvalidCaptures() throws {
        let small = try screenPNG(width: 12, height: 17)
        XCTAssertEqual(PlannerImage(small, compact: true).data, small)
        let invalid = Data(repeating: 0, count: 525_000)
        XCTAssertEqual(PlannerImage(invalid, compact: true).data, invalid)
        let original = try makePNG()
        XCTAssertEqual(PlannerImage(original, compact: false).data, original)
        let copy = PlannerImage(original, compact: true)
        XCTAssertEqual(copy.format, "jpeg")
        XCTAssertLessThan(copy.data.count, original.count)
        let pixels = try ScreenImage(png: copy.data)
        XCTAssertEqual(pixels.image.width, 800)
        XCTAssertEqual(pixels.image.height, 900)
        XCTAssertEqual(try ScreenImage(png: original).image.height, 900)
    }

    private func makePNG(width: Int = 800, height: Int = 900) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height * 3)
        var seed = UInt32(7)
        for index in bytes.indices {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            bytes[index] = 180 + UInt8(seed >> 28)
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                                         bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false,
                                         intent: .defaultIntent))
        let data = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return data as Data
    }
}

extension TaskPlannerTransportTests {
    func testHeldIntentDefersTheRefreshHintToInspection() {
        let progress = PlannerOutput()
        for part in [#"{"flags":["inspe"#, #"ctFirst"],"queries":[]"#, String(repeating: " ", count: 180)] {
            let params = ["threadId": "t", "turnId": "a", "delta": part]
            progress.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
        }
        XCTAssertNotNil(progress.firstDelta)
        XCTAssertFalse(progress.signalled)
    }

    func testReadOnlyOrEmptyTurnNeverRequestsSpeculativeControls() throws {
        let empty = #"{"flags":[],"queries":[],"route":[],"scan":null,"scope":null,"selection":null}"#
        let decoded = try TaskRoute.decode(empty, goal: "Review the initial state", bounds: nil)
        XCTAssertTrue(try decoded.compile().isEmpty)
        for text in [empty, #"{"outcome":"answer"}"#, #"{"outcome":"blocked"}"#] {
            let output = PlannerOutput(review: text != empty, visualChoice: true)
            let params = ["threadId": "t", "turnId": "a", "delta": text]
            output.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
            XCTAssertNotNil(output.firstDelta)
            XCTAssertFalse(output.signalled)
        }
    }

    func testProceedOnlyWakesTheObserverForAPendingProposal() {
        for proposal in [false, true] {
            let output = PlannerOutput(review: true, proposal: proposal)
            for part in [#"{"outcome": "pro"#, #"ceed","sources":["o3"]}"#] {
                let params = ["threadId": "t", "turnId": "a", "delta": part]
                output.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
            }
            XCTAssertEqual(output.signalled, proposal)
        }
    }

    func testOversizedSourceKeepsItsPlaceInTheReviewAndItsOriginalPixelsOnDisk() throws {
        let host = try TaskHarness()
        let ctl = try TaskController(entry: .delegated, fields: ["goal": "Compare two cards"])
        let original = try makePNG(width: 1500, height: 2300)
        XCTAssertGreaterThan(original.count, 4 << 20)
        let first = TaskFrame(observation: "o1", screen: host.screen, display: "one", bundle: "test.reader",
                              digest: Data(SHA256.hash(data: original)), elements: [])
        let url = host.folder.appendingPathComponent("o1")
        try original.write(to: url)
        let previous = TaskPage(first, result: ["screenshot": url.path], controller: ctl)
        let second = TaskPage(host.frame(2), result: ["screenshot": host.folder.appendingPathComponent("o2").path])
        ctl.preserveQuery("first", on: previous, live: false)
        ctl.preserveQuery("second", on: second, live: false)
        var context: TaskReply = [:]
        let batch = try ctl.reviewImages(second, context: &context)
        XCTAssertEqual(context["earlierImages"] as? [String], ["o1"])
        XCTAssertEqual(context["currentImage"] as? String, "o2")
        XCTAssertEqual(batch.map(\.sourceBytes), [original.count, 1])
        XCTAssertEqual(batch.map(\.encoded.format), ["jpeg", "png"])
        let image = try XCTUnwrap(batch.first?.encoded)
        XCTAssertLessThan(image.data.count, original.count)
        let pixels = try ScreenImage(png: image.data)
        XCTAssertEqual(pixels.image.width, 1500)
        XCTAssertEqual(pixels.image.height, 2300)
        XCTAssertEqual(try previous.png(), original)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertTrue(ctl.pictures.isEmpty)
        XCTAssertTrue(try ctl.reviewImages(second, context: &context).isEmpty)
        let local = try TaskController(entry: .local, fields: ["goal": "Compare two cards"])
        local.shareHistory = true
        local.preserve(previous, anchor: true)
        XCTAssertTrue(local.pictures.isEmpty)
    }
}

extension TaskPlannerTransportTests {
    func testReviewOnlyHintsAtAReadForActualStepsFromTheSameTurn() {
        let output = PlannerOutput(review: true)
        func receive(_ chunk: String, turn: String = "a") {
            let params = ["threadId": "t", "turnId": turn, "delta": chunk]
            output.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
        }
        receive(#"{"steps":[{"op":"query""#, turn: "old")
        XCTAssertNil(output.firstDelta)
        receive(#"{"note":"a long answer", "steps":[]}"#)
        receive(#"{"steps":[{"op":"refresh"}]}"#)
        receive(#"{"note":"\"steps\":[{\"op\":\"choose\""}"#)
        XCTAssertNotNil(output.firstDelta)
        XCTAssertFalse(output.signalled)
        receive(#"{"steps": [{"op":"cho"#)
        XCTAssertFalse(output.signalled)
        receive(#"ose", "text":"caption""#)
        XCTAssertTrue(output.signalled)
    }
}
