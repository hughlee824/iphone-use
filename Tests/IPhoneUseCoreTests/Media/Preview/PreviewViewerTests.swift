import XCTest
@testable import IPhoneUseCore

final class PreviewViewerTests: XCTestCase {
    func testOnlyAcceptCanonicalDevicePage() {
        let token = UUID().uuidString
        let path = "/v/\(token)/"
        let page = "http://127.0.0.1:8765" + path
        XCTAssertEqual(PreviewViewerURL.parse(page)?.absoluteString, page)
        for other in [
            "https://127.0.0.1:8765", "http://localhost:8765", "http://127.0.0.1",
            "http://127.0.0.1:0", "http://127.0.0.1:65536", "http://user@127.0.0.1:8765",
            "http://127.0.0.1:8765@localhost:8765", "http://127.0.0.1:8765/.."
        ] {
            XCTAssertNil(PreviewViewerURL.parse(other + path))
        }
        for invalid in [
            page + "?url=example", page + "#other", page + "\n", String(page.dropLast()),
            page.replacingOccurrences(of: "/v/", with: "/%76/"), "http://127.0.0.1:8765/v/not-a-token/"
        ] {
            XCTAssertNil(PreviewViewerURL.parse(invalid))
        }
    }

    func testViewerFollowsRotationButNeverChangesStream() {
        let id = UUID()
        XCTAssertEqual(PreviewViewerURL.streamID("\(id):0"), id)
        XCTAssertEqual(PreviewViewerURL.streamID("\(id):2"), id)
        XCTAssertNotEqual(PreviewViewerURL.streamID("\(UUID()):2"), id)
        for invalid in ["", "idle", "\(id)", "\(id):", "\(id):-1", "\(id):1:2"] {
            XCTAssertNil(PreviewViewerURL.streamID(invalid))
        }
    }

    func testViewerNeverTakesOverIndependentPreview() {
        let page = "http://127.0.0.1:8765/v/\(UUID().uuidString)/"
        XCTAssertNil(PreviewViewer(status: ["url": page]))
        XCTAssertNil(PreviewViewer(status: ["url": page, "ownsWarmPreview": false]))
        XCTAssertNil(PreviewViewer(status: ["ownsWarmPreview": true]))
    }

    func testDrawRejectsStaleFramesAndReplacementStreams() throws {
        let owner = UUID()
        let binding = try XCTUnwrap(PreviewViewerBinding(stream: owner, generation: "\(owner):1"))
        XCTAssertNil(PreviewViewerBinding(stream: owner, generation: "\(UUID()):1"))
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/"))
        func reply(_ generation: String, number: String = "42", rotation: String = "rot0",
                   mime: String = "image/jpeg", code: Int = 200) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: [
                "Content-Type": mime, "X-Preview-Generation": generation,
                "X-Preview-Sequence": number, "X-Preview-Rotation": rotation
            ]))
        }
        let generation = binding.generation
        XCTAssertEqual(try binding.frame(reply(generation), after: 41)?.sequence, 42)
        XCTAssertEqual(try binding.frame(reply(generation), after: 42)?.sequence, 42)
        for invalid in try [
            reply("\(owner):0"), reply("\(UUID()):1"), reply(generation, number: "40"),
            reply(generation, number: "NaN"), reply(generation, rotation: "other"),
            reply(generation, mime: "text/html"), reply(generation, code: 409)
        ] {
            XCTAssertNil(binding.frame(invalid, after: 41))
        }
    }
}
