import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    func testCommandDispatchAcrossChangedScreensHasIdenticalHIDPayloadsWithOrWithoutTaskReceipts() throws {
        let white = try screenPNG()
        let black = try screenPNG(patches: [(CGRect(x: 0, y: 0, width: 390, height: 844), [0, 0, 0])])
        var showingSource = true, reads = 0
        let transport = KeyboardTransport()
        let reader = try editorWorker(keyboard: "value.pop('textResponder')")
        let host = try makeHost(reader, clipboard: TouchPasteTestIO(), transport: transport) {
            reads += 1
            return showingSource ? white : black
        }
        let point: TaskReply = ["x": 124.5, "y": 122.0]
        let actions: [(String, TaskReply)] = [
            ("tap", point), ("double-tap", point), ("long-press", point.merging(["duration": 0.5]) { $1 }),
            ("swipe", ["fromX": 85, "fromY": 660, "toX": 210, "toY": 395, "velocity": 4000]),
            ("pinch", ["x": 200, "y": 325, "fromDistance": 80, "toDistance": 160, "duration": 0.2]),
            ("press", ["key": "return"]),
            ("type", ["mode": "insert", "text": "a3", "expectedText": "unrelated"])
        ]
        for task in [false, true] {
            for (operation, fields) in actions {
                showingSource = true
                transport.onSend = nil
                let observation = try host.observations.store(host.backend.observe())
                var request = fields
                let ref = try XCTUnwrap(observation["observation"] as? String)
                request["reference"] = ref
                if task {
                    request["includeTaskFrame"] = true
                    if operation == "tap" { request["taskNavigationReceipt"] = true }
                    if operation == "swipe" { request["taskReadingScroll"] = true }
                }
                showingSource = false
                reads = 0
                transport.onSend = { XCTAssertEqual(reads, 0, operation) }
                let offset = transport.reports.count
                let reply = try issue(host, operation, request)
                let result = try XCTUnwrap(reply["result"] as? TaskReply, operation)
                XCTAssertEqual(result["dispatchBasis"] as? String, "direct", operation)
                XCTAssertEqual(result["preInputCaptures"] as? Int, 0, operation)
                let transaction = result["keyboardTransaction"] as? TaskReply
                if operation == "type" || operation == "press" {
                    let counts = try XCTUnwrap(transaction?["counts"] as? [String: Int], operation)
                    XCTAssertEqual(counts["dispatch"], 1)
                } else {
                    XCTAssertNil(transaction, operation)
                }
                let reports = Array(transport.reports.dropFirst(offset))
                try assertPayload(reports, operation: operation)
            }
        }
    }

    private func assertPayload(_ reports: [Data], operation: String) throws {
        if operation == "press" || operation == "type" {
            let keys: [[UInt8]] = operation == "press" ? [[0x28], []] : [[4], [], [0x20], []]
            XCTAssertEqual(reports.map { Array($0[1..<31]) },
                           keys.map { Array(NativeKeyboard.report($0, timestamp: 0)[1..<31]) })
            return
        }
        let first = try XCTUnwrap(reports.first)
        let last = try XCTUnwrap(reports.last)
        XCTAssertEqual(first[3], 0xc2)
        XCTAssertEqual(last[3], 2)
        func contact(_ horizontal: Double, _ vertical: Double) -> [UInt8] {
            let col = UInt16((horizontal / 390 * 65535).rounded())
            let row = UInt16((vertical / 844 * 65535).rounded())
            return [UInt8(col & 255), UInt8(col >> 8), UInt8(row & 255), UInt8(row >> 8)]
        }
        switch operation {
        case "swipe":
            XCTAssertEqual(Array(first[4...7]), contact(85, 660))
            XCTAssertEqual(Array(last[4...7]), contact(210, 395))
        case "pinch":
            XCTAssertEqual(Array(first[4...7]), contact(160, 325))
            XCTAssertEqual(Array(first[9...12]), contact(240, 325))
            XCTAssertEqual(Array(last[4...7]), contact(120, 325))
            XCTAssertEqual(Array(last[9...12]), contact(280, 325))
        default:
            let downs = operation == "double-tap" ? 2 : 1
            XCTAssertEqual(reports.count, downs * 2, operation)
            for (index, raw) in reports.enumerated() {
                XCTAssertEqual(raw[3], index.isMultiple(of: 2) ? 0xc2 : 2)
                XCTAssertEqual(Array(raw[4...7]), contact(124.5, 122))
            }
        }
    }
}
