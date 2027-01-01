import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    private var caret: CGRect { CGRect(x: 35, y: 110, width: 2, height: 21) }

    func testTapInFocusedFieldAcceptsCaretBlinkWithoutAnotherCapture() throws {
        let source = try screenPNG(patches: [(caret, [0, 122, 255])])
        let current = try screenPNG()
        let reader = try editorWorker()
        let transport = KeyboardTransport()
        var image = source, captures = 0
        let host = try makeHost(reader, clipboard: TouchPasteTestIO(), transport: transport) {
            captures += 1
            return image
        }
        let ref = try XCTUnwrap(host.observations.store(host.backend.observe())["observation"] as? String)
        image = current
        captures = 0
        // The host can capture again for the post-action observation.
        transport.onSend = { XCTAssertEqual(captures, 0) }
        let reply = try issue(host, "tap", ["reference": ref, "x": 37, "y": 121])
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertNil(facts["screenGuard"])
        XCTAssertEqual(facts["dispatchBasis"] as? String, "direct")
        XCTAssertEqual(facts["preInputCaptures"] as? Int, 0)
        XCTAssertEqual(transport.destinations, [987, 987])
    }

    func testDefaultTapIsDispatchedAcrossMenuSelectionAndContentChanges() throws {
        let source = try screenPNG(patches: [(caret, [0, 122, 255])])
        for change in [
            CGRect(x: 22, y: 106, width: 120, height: 34), // Menu over the tap.
            CGRect(x: 35, y: 106, width: 8, height: 8), // Selection handle.
            CGRect(x: 20, y: 91, width: 26, height: 7), // In the tap crop but outside the field.
            CGRect(x: 221, y: 114, width: 8, height: 16) // In the field but outside the tap crop.
        ] {
            try checkTap(from: source, to: screenPNG(patches: [(change, [0, 0, 0])]))
        }
        try checkTap(from: source, to: screenPNG(patches: [(caret.offsetBy(dx: 7, dy: 0), [0, 122, 255])]))
    }

    func testOnlyAnExplicitComparisonExaminesFocusArea() throws {
        let source = try screenPNG(patches: [(caret, [0, 122, 255])])
        let blank = try screenPNG()
        try checkTap(from: blank, to: source)
        try checkTap(from: source, to: blank, options: ["maxRegionChange": 0])
        try checkTap(from: source, to: blank, options: ["maxScreenChange": 1])
        try checkTap(from: source, to: blank, options: ["x": 15])
        try checkTap(from: source, to: blank, focused: false)
    }

    private func checkTap(from source: Data, to current: Data, options: TaskReply = [:],
                          focused: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        let reader = try editorWorker(keyboard: focused ? "" : "value.pop('textResponder')")
        let transport = KeyboardTransport()
        var image = source
        let host = try makeHost(reader, clipboard: TouchPasteTestIO(), transport: transport) { image }
        let ref = try XCTUnwrap(host.observations.store(host.backend.observe())["observation"] as? String)
        image = current
        let request: TaskReply = ["reference": ref, "x": 37, "y": 121]
        let reply = try issue(host, "tap", request.merging(options) { _, new in new })
        if options["maxRegionChange"] != nil {
            XCTAssertEqual(reply["outcome"] as? String, "not_dispatched", file: file, line: line)
            XCTAssertNotNil((reply["result"] as? TaskReply)?["screenGuard"], file: file, line: line)
            XCTAssertTrue(transport.reports.isEmpty, file: file, line: line)
        } else {
            XCTAssertEqual(transport.destinations, [987, 987], file: file, line: line)
            XCTAssertEqual((reply["result"] as? TaskReply)?["screenGuard"] != nil,
                           options["maxScreenChange"] != nil, file: file, line: line)
        }
    }
}
