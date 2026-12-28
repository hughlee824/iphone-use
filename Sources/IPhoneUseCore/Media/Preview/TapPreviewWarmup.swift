import Foundation

/// The host takes a snapshot at tap/swipe admission. Only cleanup joins startup.
final class TapPreviewWarmup {
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "iphone-use.tap-preview-warmup")
    private let prewarm: Bool
    private let media: PreviewCaptureClient
    private var phase: String
    private var bindingID = UUID()
    private var nextDiscovery = 0.0
    private var prepared: PreparedPreviewFrame?
    private var started: Double?
    private var ready: Double?
    let lease: SessionPreviewLease
    var viewer: SessionViewer { lease.viewer }

    init(media: PreviewCaptureClient, prewarm: Bool = true, showViewer: Bool = false,
         launchViewer: @escaping ([String: Any]) -> ViewerProcess? = PreviewViewer.init) {
        lease = SessionPreviewLease(media: media, prewarm: prewarm, showViewer: showViewer,
                                    worker: worker, launchViewer: launchViewer)
        self.prewarm = prewarm
        self.media = media
        phase = prewarm ? "idle" : "passive"
    }

    // Borrow only an existing stream. This path never acquires media or a warm owner.
    func useExisting(_ status: [String: Any], explicitlyOpened: Bool = false) {
        lock.withLock {
            if explicitlyOpened, phase == "stopped" { phase = "passive" }
            guard ["passive", "unavailable"].contains(phase), status["state"] as? String == "streaming",
                status["mediaHealthy"] as? Bool == true else { return }
            refresh(status)
        }
    }

    // A transient outage or a new display binding can recover on a later tap.
    // Refresh only an existing stream. An explicit stop must never restart capture.
    func frameForTap() -> PreparedPreviewFrame? {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if ["passive", "unavailable"].contains(phase), now >= nextDiscovery {
                nextDiscovery = now + 1
                // The capture process may have been opened independently after connect.
                if FileManager.default.fileExists(atPath: media.directory.appendingPathComponent("ipc.sock").path) {
                    refresh()
                }
            }
            return prepared
        }
    }

    // Called under lock. Queue a lookup of the existing stream, never acquire a new owner.
    private func refresh(_ status: [String: Any]? = nil) {
        let pending = UUID()
        bindingID = pending
        phase = "refreshing"
        worker.async { self.bind(status: status ?? self.media.previewStatus, expected: "refreshing", id: pending) }
    }

    func invalidate(_ used: PreparedPreviewFrame, rediscover: Bool = false) {
        lock.withLock {
            guard phase == "ready", prepared?.state === used.state else { return }
            prepared = nil
            phase = "unavailable"
            // Overlap discovery with native fallback instead of losing the next action as well.
            if rediscover, ProcessInfo.processInfo.systemUptime >= nextDiscovery {
                nextDiscovery = ProcessInfo.processInfo.systemUptime + 1
                refresh()
            }
        }
    }

    // Do not advertise a preview on a manual connection that has no stream.
    var reportedStatus: [String: Any]? {
        let state = status
        return prewarm || state["state"] as? String == "ready" ? state : nil
    }

    var status: [String: Any] {
        lock.withLock {
            var result: [String: Any] = ["state": phase]
            result["startedUptime"] = started
            result["readyUptime"] = ready
            return result
        }
    }

    func start() {
        lock.lock()
        guard phase == "idle" else { lock.unlock(); return }
        phase = "starting"
        started = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        lease.start { result in
            switch result {
            case .success(let status): self.bind(status: status, expected: "starting")
            case .failure: self.lock.withLock { if self.phase == "starting" { self.phase = "unavailable" } }
            }
        }
    }

    private func bind(status initial: [String: Any], expected: String, id: UUID? = nil) {
        func current() -> Bool { phase == expected && (id == nil || bindingID == id) }
        var status = initial
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        while lock.withLock({ current() }) {
            if let frame = try? PreparedPreviewFrame(status: status) {
                lock.withLock {
                    guard current() else { return }
                    prepared = frame
                    ready = ProcessInfo.processInfo.systemUptime
                    phase = "ready"
                }
                return
            }
            guard expected == "starting", ProcessInfo.processInfo.systemUptime < deadline else { break }
            Thread.sleep(forTimeInterval: 0.05)
            status = media.previewStatus
        }
        lock.withLock { if current() { phase = "unavailable" } }
    }

    func stopPreview() throws -> [String: Any] {
        lock.withLock { phase = "stopped"; prepared = nil }
        return try lease.stopPreview()
    }

    func release(reason: String) throws {
        lock.withLock { phase = reason; prepared = nil }
        try lease.release()
    }
}
