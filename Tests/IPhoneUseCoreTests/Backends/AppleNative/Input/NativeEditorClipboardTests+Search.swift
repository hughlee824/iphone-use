import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    private enum Delay { case changedEditor, disconnected, manual }

    private func checkSearch(_ delay: Delay) throws -> TaskReply {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let worker = try editorWorker(search: true)
        let changed = try XCTUnwrap(worker.arguments.last) + ".changed"
        let host = try makeHost(worker, clipboard: clipboard, transport: transport)
        let capture = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        let node = try XCTUnwrap(capture.nodes.first { $0.role == "search_field" })
        XCTAssertEqual(node.attributes["textState"] as? String, "empty")
        clipboard.onSnapshot = { [weak transport] count in
            if count == 6 {
                // The clipboard service may take longer than an old AX focus lease.
                Thread.sleep(forTimeInterval: 0.52)
                if delay == .changedEditor {
                    XCTAssertTrue(FileManager.default.createFile(atPath: changed, contents: Data()))
                }
                if delay == .disconnected { transport?.diagnostics = ["errorCode": "native_connection_lost"] }
            }
        }
        let reply = try issue(host, "type-with-method", [
            "reference": ref + ":" + node.ref, "text": "夏", "mode": "insert", "textMethod": "paste",
            "expectedText": "", "includeTaskFrame": true, "taskSearchEdit": delay != .manual
        ])
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertEqual(clipboard.writes, 1)
        if delay != .disconnected {
            XCTAssertEqual(facts["pasteShortcutQueued"] as? Bool, true)
            XCTAssertEqual(transport.reports.count, 3)
            XCTAssertEqual(clipboard.snapshots, 6)
        } else {
            XCTAssertEqual(reply["outcome"] as? String, "not_dispatched")
            XCTAssertTrue(transport.reports.isEmpty)
            XCTAssertNotEqual(facts["pasteShortcutQueued"] as? Bool, true)
            XCTAssertLessThanOrEqual(clipboard.snapshots, 8)
        }
        return reply
    }

    func testSlowClipboardDoesNotTriggerFocusReadsOrBlockAnExplicitPaste() throws {
        for delay in [Delay.changedEditor, .manual, .disconnected] {
            let reply = try checkSearch(delay)
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            if delay != .disconnected {
                XCTAssertEqual(facts["dispatchBasis"] as? String, "direct")
                XCTAssertEqual(facts["preInputCaptures"] as? Int, 0)
            }
        }
    }
}
