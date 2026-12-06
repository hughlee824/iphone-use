import AppKit
import IPhoneUseCore
import ImageIO

private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// A single outstanding long poll gives the renderer backpressure without a queue of old frames.
@MainActor
final class ViewerPlayer {
    private let url: URL
    private let stream: UUID
    private let surface: ViewerSurface
    private let viewerID = UUID().uuidString
    private let session: URLSession
    private var bezel: NSImage?
    private var gestures: Task<Void, Never>?
    private var failureBudget = PreviewViewerRecovery()
    private var lastBinding: PreviewViewerBinding?
    private var lastSequence = -1
    private let lease: UUID
    private var visible = true
    private var ended = false
    private var video: Task<Void, Error>?
    var onReady: (() -> Void)?

    init(url: URL, stream: UUID, lease: UUID, surface: ViewerSurface) {
        self.lease = lease
        self.url = url
        self.stream = stream
        self.surface = surface
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 3
        config.connectionProxyDictionary = [:]
        session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    }

    private func read(_ path: String, query: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let endpoint = url.appendingPathComponent(path).appending(
            queryItems: [URLQueryItem(name: "viewerLease", value: lease.uuidString)]
                + query.map { URLQueryItem(name: $0.key, value: $0.value) })
        let (data, response) = try await session.data(from: endpoint)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == endpoint, data.count <= 4 * 1024 * 1024
        else { throw URLError(.badServerResponse) }
        try PreviewViewerAccess.validate(http, lease: lease,
            generation: path == "frame" || path == "gestures" ? query["generation"] : nil)
        return (data, http)
    }

    func stop() {
        ended = true
        invalidate()
        session.invalidateAndCancel()
    }

    private func invalidate() {
        video?.cancel()
        gestures?.cancel()
        surface.clear()
    }

    func setVisible(_ showing: Bool) {
        guard showing != visible else { return }
        visible = showing
        // While covered keep both polls live. On reveal fetch the current frame (even on a quiet
        // screen) through a new authenticated request and discard any outstanding hidden decode.
        if showing { invalidate() } else { surface.clear() }
        reportViewerEvent(showing ? "revealed" : "occluded", details: ["sequence": lastSequence])
    }

    func run() async -> String {
        while !Task.isCancelled && !ended {
            do {
                let (data, _) = try await read("state")
                guard
                    let state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let generation = state["generation"] as? String, let phase = state["state"] as? String
                else { throw URLError(.badServerResponse) }
                guard let binding = PreviewViewerBinding(stream: stream, generation: generation),
                    phase != "disconnected", phase != "stopped" else { return "streamEnded" }
                guard phase == "streaming", state["mediaHealthy"] as? Bool == true else {
                    try await Task.sleep(for: .milliseconds(500))
                    continue
                }
                try await prepare(state, binding: binding)
                let poll = Task { try await self.play(binding) }
                video = poll
                let result = await poll.result
                video = nil
                if poll.isCancelled { continue }
                try result.get()
            } catch PreviewViewerAccess.ended {
                return "streamEnded"
            } catch {
                if Task.isCancelled { break }
                invalidate()
                guard let delay = failureBudget.failed() else { return "retryLimit" }
                try? await Task.sleep(for: delay)
            }
        }
        return ended ? "streamEnded" : "cancelled"
    }

    private func prepare(_ state: [String: Any], binding: PreviewViewerBinding) async throws {
        if bezel == nil, state["bezel"] is [String: Any],
            let (image, reply) = try? await read("bezel", query: ["generation": binding.generation]),
            reply.statusCode == 200, reply.mimeType == "image/png" {
            bezel = NSImage(data: image)
        }
        try Task.checkCancellation()
        if lastBinding?.generation != binding.generation { lastSequence = -1 }
        lastBinding = binding
        surface.configure(state: state, bezel: bezel)
        surface.layoutSubtreeIfNeeded()
    }

    private func play(_ binding: PreviewViewerBinding) async throws {
        try Task.checkCancellation()
        var first = true
        startGestures(binding)
        defer {
            gestures?.cancel()
            gestures = nil
        }
        while !Task.isCancelled {
            let (data, reply) = try await read("frame", query: [
                "generation": binding.generation, "after": first ? "-1" : String(lastSequence),
                "viewer": viewerID, "longEdge": String(surface.longEdge)
            ])
            guard let frame = binding.frame(reply, after: lastSequence) else { throw URLError(.badServerResponse) }
            // Quiet screens can repeat. After recovery, redraw even an unchanged current frame.
            if !first, frame.sequence == lastSequence { continue }
            let image = try await Self.decode(data, eagerly: visible)
            try Task.checkCancellation()
            lastSequence = frame.sequence
            if visible { surface.present(image, rotation: frame.rotation) }
            onReady?()
            onReady = nil
            if first {
                reportViewerEvent("frameReady", details: [
                    "sequence": lastSequence, "retries": failureBudget.failures
                ])
                first = false
            }
            failureBudget.recovered()
        }
    }

    private nonisolated static func decode(_ data: Data, eagerly: Bool) async throws -> CGImage {
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                CGImageSourceGetStatus(source) == .statusComplete,
                let image = CGImageSourceCreateImageAtIndex(
                    source, 0, [kCGImageSourceShouldCacheImmediately: eagerly] as CFDictionary),
                CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
            else { throw URLError(.cannotDecodeContentData) }
            return image
        }
    }

    private func startGestures(_ binding: PreviewViewerBinding) {
        gestures?.cancel()
        gestures = Task { await self.pollGestures(binding.generation) }
    }

    private func pollGestures(_ generation: String) async {
        var cursor = PreviewGestureCursor()
        var failures = 0
        while !Task.isCancelled {
            do {
                var query = ["generation": generation]
                if let sequence = cursor.sequence { query["after"] = String(sequence) }
                let (data, response) = try await read("gestures", query: query)
                let events = try cursor.consume(data, response: response, generation: generation)
                for event in events where visible && surface.showGesture(event) {
                    reportViewerEvent("gestureShown")
                }
                failures = 0
            } catch let access as PreviewViewerAccess {
                guard !Task.isCancelled else { return }
                if access == .ended { ended = true }
                invalidate()
                return
            } catch {
                // Transient gesture faults do not interrupt video.
                failures = min(4, failures + 1)
                try? await Task.sleep(for: .milliseconds(125 << failures))
            }
        }
    }
}
