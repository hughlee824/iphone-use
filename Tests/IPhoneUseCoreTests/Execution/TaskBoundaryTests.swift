import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskBoundaryTests: XCTestCase {
    func testExpiredReadingLeaseCannotBecomeTapOrStandaloneSwipe() throws {
        let host = try TaskHarness()
        let lease = UUID().uuidString
        let cache = ObservationCache(directory: host.folder)
        let capture = CapturedObservation(nodes: [], metadata: ["backend": "apple-native", "readingLease": lease],
                                          screenshot: try screenPNG())
        _ = try cache.store(capture)
        let tap = try DeviceAction(operation: "tap", request: ["reference": "o1", "x": 200, "y": 400])
        let swipe = try DeviceAction(operation: "swipe", request: [
            "reference": "o1", "fromX": 180, "fromY": 550, "toX": 180, "toY": 270
        ])
        for action in [tap, swipe] {
            XCTAssertThrowsError(try cache.resolveTarget(for: action)) { error in
                XCTAssertEqual((error as? IPhoneUseError)?.code, "task_read_only")
            }
            XCTAssertThrowsError(try cache.resolveTarget(for: action, readingLease: "another")) { error in
                XCTAssertEqual((error as? IPhoneUseError)?.code, "task_read_only")
            }
        }
        XCTAssertThrowsError(try cache.resolveTarget(for: tap, readingLease: lease))
    }

    func testLiveTreeGapReobservesWithoutTappingAgain() throws {
        let host = try TaskHarness()
        let start = host.frame(1, [TaskHarness.row("Library", 230)])
        var missing = TaskFrame(observation: "o2", screen: host.screen, display: "one", bundle: nil,
                                digest: Data(), elements: [])
        missing.partial = true
        let destination = host.frame(3, [TaskHarness.row("Contents", 210), TaskHarness.row("Chapter", 270)])
        host.replies = try [host.reply(start), host.reply(missing, source: "o1"), host.reply(destination)]
        let reply = try host.run([["op": "navigate", "text": "Library"], ["op": "find", "text": "Chapter"]])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe"])
    }

    func testPersistentTabCanConfirmThroughNextVisibleTarget() throws {
        let host = try TaskHarness()
        let tab = TaskHarness.row("Library", 730, role: "tab")
        let start = host.frame(1, [tab, TaskHarness.row("Start", 140)])
        let next = host.frame(2, [tab, TaskHarness.row("Subject", 160), TaskHarness.row("Detail", 230)])
        host.replies = try [host.reply(start), host.reply(next, source: "o1")]
        let reply = try host.run([["op": "navigate", "text": "Library"], ["op": "find", "text": "Subject"]])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
    }

    func testOwnOneArchiveWithSeparateIntermediateEvidenceAndNoDuplicateFinalCapture() throws {
        let host = try TaskHarness()
        let archive = host.folder.appendingPathComponent("evidence")
        let one = host.frame(1, [TaskHarness.row("Catalog", 160)])
        let two = host.frame(2, [TaskHarness.row("Index", 140), TaskHarness.row("Topic", 220)])
        let three = host.frame(3, [TaskHarness.row("Page", 160), TaskHarness.row("End", 230)])
        host.replies = try [host.reply(one), host.reply(two, source: "o1"), host.reply(three, source: "o2")]
        let raw = try host.run([["op": "navigate", "text": "Catalog"], ["op": "navigate", "text": "Topic"]],
                               evidence: archive)
        let summary = EvidenceArchive.render(raw, directory: archive, agentOutput: true)
        let path = try XCTUnwrap(summary["receipt"] as? String)
        let full = try jsonObject(Data(contentsOf: URL(fileURLWithPath: path)))
        let actions = try XCTUnwrap(full["actionReceipts"] as? [TaskReply])
        XCTAssertEqual(actions.count, 2)
        XCTAssertNil(summary["actionReceipts"])
        XCTAssertNil(actions.last?["artifacts"])
        let image = try XCTUnwrap((actions.first?["artifacts"] as? TaskReply)?["screenshot"] as? String)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: image)), Data([2]))
        let names = try FileManager.default.subpathsOfDirectory(atPath: archive.path)
        XCTAssertEqual(names.filter { $0.hasSuffix("/receipt.json") }.count, 1)
        XCTAssertEqual(names.filter { $0.hasSuffix("/screenshot.png") }.count, 2)
    }

    func testArchiveFailuresAreSeparateFromInputStatus() throws {
        let host = try TaskHarness()
        let blocked = host.folder.appendingPathComponent("ordinary-file")
        try Data([0]).write(to: blocked)
        let one = host.frame(1, [TaskHarness.row("Catalog", 160)])
        let two = host.frame(2, [TaskHarness.row("Index", 140), TaskHarness.row("Topic", 220)])
        let three = host.frame(3, [TaskHarness.row("Page", 160), TaskHarness.row("End", 230)])
        host.replies = try [host.reply(one), host.reply(two, source: "o1"), host.reply(three, source: "o2")]
        let raw = try host.run([["op": "navigate", "text": "Catalog"], ["op": "navigate", "text": "Topic"]],
                               evidence: blocked)
        XCTAssertEqual(raw["ok"] as? Bool, true)
        XCTAssertNotNil(raw["archiveErrors"])
        XCTAssertEqual((raw["actionReceipts"] as? [TaskReply])?.count, 2)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "tap"])
    }

    func testClearCrossRejectsPlainCirclesAndOtherStrokes() {
        func glyph(_ mark: (Int, Int) -> Bool) -> Data {
            var data = Data()
            for row in -16...16 {
                for col in -16...16 {
                    let lit = mark(col, row)
                    data.append(contentsOf: [UInt8](repeating: lit ? 230 : 40, count: 3))
                }
            }
            return data
        }
        XCTAssertTrue(TaskSearchAccessory.hasCross(glyph { abs($0) == abs($1) && abs($0) < 5 }))
        XCTAssertFalse(TaskSearchAccessory.hasCross(glyph { $0 * $0 + $1 * $1 <= 48 }))
        XCTAssertFalse(TaskSearchAccessory.hasCross(glyph { $0 == 0 || $1 == 0 }))
        XCTAssertFalse(TaskSearchAccessory.hasCross(glyph { $0 == $1 }))
        func faint(_ shape: (Int, Int) -> Bool) -> Data {
            Data(glyph(shape).map { $0 == 230 ? 247 : 218 })
        }
        XCTAssertTrue(TaskSearchAccessory.hasCross(faint { abs($0) == abs($1) && abs($0) < 5 }))
        XCTAssertFalse(TaskSearchAccessory.hasCross(faint { $0 * $0 + $1 * $1 <= 48 }))
        XCTAssertFalse(TaskSearchAccessory.hasCross(faint { $0 == 0 || $1 == 0 }))
        XCTAssertFalse(TaskSearchAccessory.hasCross(faint { $0 == $1 }))
        XCTAssertFalse(TaskSearchAccessory.hasCross(Data()))
    }
}
