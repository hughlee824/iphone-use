import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    private final class Insertion: NativeTextInsertion {
        var payloads = [String]()
        var interrupted = false

        func supports(mode: String) -> Bool { mode == "insert" }

        func insert(_ text: String, mode: String, checkHealth: () throws -> Void) throws -> [String: Any] {
            try checkHealth()
            payloads.append(text)
            if interrupted {
                throw ActionFailure(code: "interrupted", description: "Lost extension reply",
                                    possiblyExecuted: true, requiresObservation: true)
            }
            return ["textInputMethod": "extension-insert", "transportStatus": "sent", "textMode": mode]
        }
    }

    func testOptionalProviderWorksWithAndWithoutTaskFrames() throws {
        for delegated in [false, true] {
            let clipboard = TouchPasteTestIO(), transport = KeyboardTransport(), provider = Insertion()
            let host = try makeHost(editorWorker(), clipboard: clipboard, transport: transport)
            let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
            XCTAssertNil(backend.textInsertion)
            backend.textInsertion = provider
            let text = "Вода 👨‍👧‍👦"
            for interrupted in [false, true] {
                provider.interrupted = interrupted
                let frame = try host.observations.store(host.backend.observe())
                var request: [String: Any] = [
                    "reference": try XCTUnwrap(frame["observation"] as? String), "text": text, "mode": "insert"
                ]
                if delegated { request["includeTaskFrame"] = true }
                let response = try issue(host, "type", request)
                if interrupted {
                    XCTAssertEqual((response["error"] as? TaskReply)?["code"] as? String, "interrupted")
                    XCTAssertEqual(provider.payloads, [text, text])
                } else {
                    let result = try XCTUnwrap(response["result"] as? TaskReply)
                    XCTAssertEqual(result["textInputMethod"] as? String, "extension-insert")
                    XCTAssertEqual(provider.payloads, [text])
                }
                XCTAssertTrue(transport.reports.isEmpty)
                XCTAssertEqual(clipboard.writes, 0)
            }
        }
    }
}
