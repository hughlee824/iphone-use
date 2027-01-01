import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    func testLocalAndDelegatedKeysSurviveChangedFocusTextAndGeometry() throws {
        for change in ["moved", "changed", "filled", "manual"] {
            let transport = KeyboardTransport(), clipboard = TouchPasteTestIO()
            let worker = try editorWorker(search: true)
            let host = try makeHost(worker, clipboard: clipboard, transport: transport)
            let source = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(source)["observation"] as? String)
            let editor = try XCTUnwrap(source.nodes.first { $0.role == "search_field" })
            let flag = try XCTUnwrap(worker.arguments.last) + "." + (change == "manual" ? "moved" : change)
            XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data()))
            let response = try issue(host, "type-with-method", [
                "reference": ref + ":" + editor.ref, "mode": "insert", "expectedText": "",
                "text": "az", "textMethod": "keys", "includeTaskFrame": true, "taskSearchEdit": change != "manual"
            ])
            let facts = try XCTUnwrap(response["result"] as? TaskReply)
            let checks = try XCTUnwrap(facts["preInputChecks"] as? [TaskReply])
            XCTAssertTrue(checks.isEmpty, change)
            XCTAssertEqual(clipboard.writes, 0)
            XCTAssertEqual(facts["charactersQueued"] as? Int, 2)
            XCTAssertEqual(facts["keyboardReleaseQueued"] as? Bool, true)
            XCTAssertEqual(transport.reports.count, 4, change)
        }
    }
}
