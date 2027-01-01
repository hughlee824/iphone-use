import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class TaskScreenOnlyTests: XCTestCase {
    private func image(_ host: TaskHarness, _ index: Int, lines: [TaskLine] = [],
                       metadata: TaskReply = [:]) throws -> TaskFrame {
        let original = host.frame(index, lines: lines)
        let context = ScreenContext(screen: host.screen, scope: host.screen, orientation: 1, keyboardCount: 0)
        let values: TaskReply = [
            "captureSource": "instruments_screenshot", "backend": "apple-native", "displayRotation": "rot0",
            "displayID": UInt64(1), "sessionGeneration": "session", "scope": "screen",
            "axStatus": "unavailable", "axScope": "application", "axError": "Observation unavailable",
            "screenContext": try jsonObject(JSONEncoder().encode(context))
        ]
        let capture = CapturedObservation(nodes: [], metadata: values.merging(metadata) { _, value in value },
                                          screenshot: Data([UInt8(index)]))
        return try TaskFrame.project(capture, id: original.observation)
    }

    private func grid() -> [TaskLine] {
        [140, 240].flatMap { top in
            [60, 150, 240, 330].map { center in
                TaskLine(text: "Item \(center)", box: CGRect(x: center - 22, y: top, width: 44, height: 10))
            }
        }
    }

    private func opened(_ host: TaskHarness, _ frame: TaskFrame) throws -> TaskReply {
        var start = try host.reply(frame, source: "o1", facts: ["bundleId": "test.reader"])
        start["ok"] = true
        start["outcome"] = "completed"
        start["error"] = nil
        return start
    }

    func testDelegateCanReadTheOpeningImageWithNoTreeOrSyntheticBundle() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let task = try TaskController(entry: .delegated, fields: ["goal": "Read", "app": "Reader"])
        var fields: TaskReply = ["fromHome": true]
        task.start = try TaskStart(removing: &fields)
        let home = try image(host, 1, lines: grid())
        let destination = try image(host, 2)
        XCTAssertNil(destination.bundle)
        XCTAssertTrue(destination.hasScreen())
        host.replies = try [host.reply(home), opened(host, destination)]
        planner.decisions = [TaskDecision(steps: [], note: "Ready", outcome: .answer, sources: ["o2"])]
        let result = try host.continuous(task, planner: planner, start: nil)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe", "task-open"])
        XCTAssertEqual(planner.images, [Data([2])])
        XCTAssertEqual(task.initialContext?["destinationEvidence"] as? String, "screenshot")
    }

    func testCurrentScreenNeedsNoNamedAppOrNativeOwner() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .local, fields: ["goal": "Inspect the page"])
        var fields: TaskReply = ["scopeTitle": "Library", "idleSearch": true]
        controller.start = try TaskStart(removing: &fields)
        let title = TaskLine(text: "Library", box: CGRect(x: 142, y: 56, width: 90, height: 20))
        let entry = TaskLine(text: "O Search books", box: CGRect(x: 62, y: 105, width: 178, height: 20),
                             confidence: 0.5)
        host.replies = [try host.reply(image(host, 1, lines: [title, entry]))]
        let result = try host.continuous(controller, start: nil)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe"])
        XCTAssertEqual(host.reads, 1)
    }

    func testVisibleLauncherDoesNotRequireAXIconMatches() throws {
        for partial in [false, true] {
            let host = try TaskHarness()
            let sample = try image(host, 1, lines: grid())
            var home = TaskFrame(observation: sample.observation, screen: sample.screen, display: sample.display,
                                 bundle: "com.apple.springboard", digest: sample.digest, elements: [])
            home.homeSource = true
            home.partial = partial
            let task = try TaskController(entry: .local, fields: ["goal": "Inspect", "app": "Reader"])
            var options: TaskReply = ["fromHome": true]
            task.start = try TaskStart(removing: &options)
            host.replies = try [host.reply(home), opened(host, image(host, 2))]
            let result = try host.continuous(task, start: nil)
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["observe", "task-open"])
        }
    }

    func testCurrentLauncherImageAvoidsRepeatingAnUnavailableCandidateRead() throws {
        let host = try TaskHarness()
        var home = try image(host, 1, metadata: [
            "axErrorCode": "observation_service_failed",
            "axReadDiagnostics": ["firstFailure": ["stage": "ax.candidates"]],
            "visualHomeScreen": true
        ])
        home.stable = false // The preceding image differed. The launcher is in this one.
        XCTAssertEqual(home.missingTree, .unavailableCandidates)
        let task = try TaskController(entry: .local, fields: ["goal": "Inspect", "app": "Reader"])
        var fields: TaskReply = ["fromHome": true]
        task.start = try TaskStart(removing: &fields)
        host.replies = try [host.reply(home), opened(host, image(host, 2))]
        let result = try host.continuous(task, start: nil)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe", "task-open"])
    }

    func testVisualPlaceholderDoesNotBroadenNativeTitlesOrMatchBodyContent() {
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        let hint = TaskLine(text: "◯ Search catalog", box: CGRect(x: 40, y: 82, width: 156, height: 21))
        XCTAssertTrue(hint.searchPrompt(in: screen, includeHint: true))
        XCTAssertFalse(hint.searchPrompt(in: screen, includeHint: false))
        for line in [TaskLine(text: "Open search settings", box: hint.box),
                     TaskLine(text: "Research", box: hint.box),
                     TaskLine(text: "Search catalog", box: hint.box.offsetBy(dx: 0, dy: 300))] {
            XCTAssertFalse(line.searchPrompt(in: screen, includeHint: true))
        }
    }

    func testHandoffKeepsOptionalRequestedScopeOnTheSameObservation() throws {
        let host = try TaskHarness()
        let task = try TaskController(entry: .local, fields: ["goal": "Read"])
        let page = TaskPage(try image(host, 1), result: ["screenshot": host.folder.appendingPathComponent("o1").path])
        for requested: String? in [nil, "test.reader"] {
            var saved = TaskReply()
            let run = TaskExecution(session: "session", plan: task.plan) { operation, request in
                XCTAssertEqual(operation, "batch-inspect")
                saved = try XCTUnwrap(request["taskCheckpoint"] as? TaskReply)
                return ["ok": true, "ticket": UUID().uuidString]
            }
            run.controller = task
            run.scope = requested
            run.current = page
            _ = try run.suspend(on: page)
            run.scope = nil
            try run.restore(saved, on: page)
            XCTAssertEqual(run.scope, requested)
            XCTAssertNil(page.frame.bundle)
            run.lastInputUnresolved = true
            XCTAssertThrowsError(try run.suspend(on: page))
        }
    }

    func testScreenCannotOverrideKnownOwnerOrBecomeALeasedImage() throws {
        let host = try TaskHarness()
        let frame = try image(host, 1, metadata: ["foregroundBundleId": "different"])
        XCTAssertFalse(frame.hasScreen(for: "test.reader"))
        for override: TaskReply in [["sourceBundleId": "other"], ["axApplicationBundleId": "other"],
                                    ["axScope": "system"], ["axStatus": "available"],
                                    ["reviewLease": UUID().uuidString]] {
            XCTAssertFalse(try image(host, 2, metadata: override).hasScreen())
        }
        let task = try TaskController(entry: .delegated, fields: ["goal": "Read", "app": "Reader"])
        let planner = TaskPlannerStub()
        host.replies = try [host.reply(image(host, 1)), opened(host, frame)]
        let result = try host.continuous(task, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "task-open"])
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertTrue(planner.images.isEmpty)
    }

    func testHomeGridCannotBeReplacedByAListPromptOrExpiredPicture() throws {
        for mode in ["list", "oneRow", "prompt", "changed", "foreground"] {
            let host = try TaskHarness()
            var lines = grid()
            switch mode {
            case "list": lines = lines.filter { $0.box.midX == 60 }
            case "oneRow": lines = Array(lines.prefix(4))
            case "prompt": lines.append(TaskLine(text: "Don’t Allow", box: lines[0].box))
            default: break
            }
            var frame = try image(host, 1, lines: lines)
            if mode == "foreground" { frame.reportedForeground = "other" }
            let task = try TaskController(entry: .local, fields: ["app": "Reader", "goal": "Read"])
            var fields: TaskReply = ["fromHome": true]
            task.start = try TaskStart(removing: &fields)
            host.replies = [try host.reply(frame)]
            if mode == "changed" { try Data([2]).write(to: host.folder.appendingPathComponent("o1")) }
            let result = try host.continuous(task, start: nil)
            XCTAssertEqual(host.calls, ["observe"], mode)
            XCTAssertEqual(result["ok"] as? Bool, false, mode)
        }
    }
}
