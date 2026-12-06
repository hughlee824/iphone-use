import AppKit
import XCTest
@testable import IPhoneUse

// Drive the real player offscreen. Leave gestures pending so the frame response wins the race.
private final class ViewerReply: URLProtocol, @unchecked Sendable {
    @MainActor static var routes: [String: (ViewerReply) -> Void] = [:]

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Task { @MainActor in
            guard let key = request.url?.pathComponents.dropFirst().first else { return }
            Self.routes[key]?(self)
        }
    }

    override func stopLoading() {}

    func send(_ status: Int, lease: UUID, state: [String: Any] = [:]) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                  headerFields: ["X-Preview-Viewer-Lease": lease.uuidString]),
              let data = try? JSONSerialization.data(withJSONObject: state) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ViewerRebindTests: XCTestCase {
    @MainActor
    func testFrameConflictAndUnavailableRecheckBeforeReportingFailure() async throws {
        for code in [409, 503] {
            try await exercise(code, phase: "transitioning", expected: .switching)
        }
    }

    @MainActor
    func testRejectedFrameOnUnchangedHealthyStreamStillReportsFailure() async throws {
        try await exercise(503, phase: "streaming", expected: .unavailable)
    }

    @MainActor
    func testRecheckCannotFollowReplacementOwner() async throws {
        try await exercise(503, phase: "replacement", expected: nil)
    }

    @MainActor
    private func exercise(_ code: Int, phase: String, expected: ViewerHealth?) async throws {
        _ = NSApplication.shared
        let stream = UUID(), lease = UUID()
        let surface = ViewerSurface(frame: NSRect(x: 0, y: 0, width: 385, height: 740))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ViewerReply.self]
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1/\(stream.uuidString)/"))
        let player = ViewerPlayer(url: url, stream: stream, lease: lease, surface: surface, configuration: config)
        var states = 0, frames = 0
        var atRecheck: ViewerHealth?
        ViewerReply.routes[stream.uuidString] = { request in
            switch request.request.url?.lastPathComponent {
            case "state":
                states += 1
                if states == 2 { atRecheck = surface.health }
                let replacement = states > 1 && phase == "replacement"
                let switching = states > 1 && phase == "transitioning"
                let owner = replacement ? UUID() : stream
                request.send(200, lease: lease, state: [
                    "generation": owner.uuidString + (switching ? ":2" : ":1"),
                    "state": switching ? "transitioning" : "streaming",
                    "mediaHealthy": !switching, "frameAgeSeconds": 0.01
                ])
            case "frame":
                frames += 1
                request.send(code, lease: lease)
            default: break
            }
        }
        var exit: String?
        let playback = Task { exit = await player.run() }
        defer {
            playback.cancel()
            player.stop()
            ViewerReply.routes[stream.uuidString] = nil
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if exit != nil || (states >= 2 && surface.health == expected) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(atRecheck, .switching)
        XCTAssertEqual(frames, 1)
        if let expected {
            XCTAssertNil(exit)
            XCTAssertEqual(surface.health, expected)
        } else {
            XCTAssertEqual(exit, "streamEnded")
        }
    }
}
