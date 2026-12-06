import Foundation

protocol ViewerProcess: AnyObject {
    var running: Bool { get }
    func close() -> Bool
}

extension PreviewViewer: ViewerProcess {}

/// Serializes the one automatic launch with explicit host commands. No frame or input path takes this lock.
final class SessionViewer {
    private let lock = NSLock()
    private let launch: ([String: Any]) -> ViewerProcess?
    private var pending: Bool
    private var wanted: Bool
    private var capture: String?
    private var stream: UUID?
    private var child: ViewerProcess?
    private var closing = false

    init(prewarm: Bool, automatic: Bool, launch: @escaping ([String: Any]) -> ViewerProcess? = PreviewViewer.init) {
        pending = prewarm
        wanted = automatic && prewarm
        self.launch = launch
    }

    // A hidden window can still have an outstanding capture request.
    var pendingStatus: [String: String]? {
        lock.withLock { pending ? ["state": wanted ? "pending" : "closed"] : nil }
    }

    // Process state only. The viewer may be covered or still waiting for its first frame.
    var status: [String: String] {
        lock.withLock {
            if pending && wanted { return ["state": "pending"] }
            if child?.running == true { return ["state": closing ? "closing" : "running"] }
            return ["state": pending || capture != nil ? "closed" : "unavailable"]
        }
    }

    func attach(_ preview: [String: Any], capture: String?) {
        lock.withLock {
            guard pending else { return }
            pending = false
            guard preview["ownsWarmPreview"] as? Bool == true, let capture,
                let generation = preview["generation"] as? String,
                let stream = PreviewViewerURL.streamID(generation) else { return }
            self.capture = capture
            self.stream = stream
            if wanted { child = launch(preview) }
        }
    }

    func show(refresh: (String) throws -> [String: Any]) throws {
        try lock.withLock {
            if pending { wanted = true; return }
            if closing && child?.running == true {
                throw IPhoneUseError("viewer_cleanup_pending", "The previous window has not exited")
            }
            let unavailable = IPhoneUseError("viewer_unavailable", "No session-owned preview is available")
            guard let capture, let stream else { throw unavailable }
            let status = try refresh(capture)
            guard status["ownsWarmPreview"] as? Bool == true, let generation = status["generation"] as? String,
                PreviewViewerURL.streamID(generation) == stream else { throw unavailable }
            if child?.running == true { return }
            close()
            child = launch(status)
            guard child != nil else { throw unavailable }
        }
    }

    var cleanupPending: Bool {
        lock.withLock { closing && child?.running == true }
    }

    func confirmClosed(preview: [String: Any]? = nil) throws {
        guard cleanupPending else { return }
        var facts: [String: Any] = ["viewerCleanupAcknowledged": false, "viewer": ["state": "closing"]]
        facts["preview"] = preview
        throw ActionFailure(code: "viewer_cleanup_pending", description: "Window exit was not confirmed",
                            possiblyExecuted: true, requiresObservation: false, result: facts)
    }

    func hide() throws {
        lock.withLock { close() }
        try confirmClosed()
    }

    func release() {
        lock.withLock {
            pending = false
            capture = nil
            stream = nil
            close()
        }
    }

    private func close() {
        wanted = false
        closing = child?.close() == false
        if !closing { child = nil }
    }
}
