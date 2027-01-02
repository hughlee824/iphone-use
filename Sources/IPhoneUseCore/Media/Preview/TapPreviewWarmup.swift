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
    private var failureCode: String?
    private var discovery: UUID?
    private var discoveryDelay = 0.25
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
            guard Self.streaming(status) else { return }
            if phase == "ready", let id = status["generation"] as? String, prepared?.state.generation != id {
                prepared = nil
                phase = "unavailable"
            }
            guard ["passive", "unavailable"].contains(phase) else { return }
            refresh(status)
        }
    }

    // A transient outage or a new display binding can recover on a later tap.
    // Refresh only an existing stream. An explicit stop must never restart capture.
    func frameForTap() -> PreparedPreviewFrame? {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if ["passive", "unavailable"].contains(phase), now >= nextDiscovery, discovery == nil {
                discover(after: 0)
            }
            return prepared
        }
    }

    private static func streaming(_ status: [String: Any]) -> Bool {
        status["state"] as? String == "streaming" && status["mediaHealthy"] as? Bool == true
    }

    // Do not wait for a gesture to start recovery. The media owner can
    // resume independently (e.g. after unlock). Discovery only reads status,
    // never retries an acquisition or creates a capture process.
    private func discover(after delay: Double) {
        let ticket = UUID()
        discovery = ticket
        nextDiscovery = ProcessInfo.processInfo.systemUptime + delay + 1
        worker.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.lock.withLock({ self.discovery == ticket }) else { return }
            let status = self.media.previewStatus
            self.lock.withLock {
                guard self.discovery == ticket else { return }
                self.discovery = nil
                if Self.streaming(status) {
                    self.refresh(status)
                } else if self.prewarm, let state = status["state"] as? String,
                          ["waiting", "transitioning"].contains(state), self.discoveryDelay < 4 {
                    self.discoveryDelay *= 2
                    self.discover(after: self.discoveryDelay)
                }
            }
        }
    }

    // Called under lock. A status lookup alone is not a frame binding.
    private func refresh(_ status: [String: Any]) {
        discovery = nil
        let pending = UUID()
        bindingID = pending
        phase = "refreshing"
        worker.async { self.bind(status: status, expected: "refreshing", id: pending) }
    }

    func invalidate(_ used: PreparedPreviewFrame, rediscover: Bool = false) {
        lock.withLock {
            guard phase == "ready", prepared?.state === used.state else { return }
            prepared = nil
            phase = "unavailable"
            failureCode = "preview_binding_invalidated"
            // Overlap discovery with native fallback instead of losing the next action as well.
            if rediscover, ProcessInfo.processInfo.systemUptime >= nextDiscovery {
                discover(after: 0)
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
            result["failureCode"] = failureCode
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
            case .failure(let error):
                self.lock.withLock {
                    guard self.phase == "starting" else { return }
                    self.phase = "unavailable"
                    self.failureCode = (error as? ActionFailure)?.code ?? (error as? IPhoneUseError)?.code
                        ?? "preview_warmup_failed"
                    if let failure = error as? ActionFailure, PreviewCaptureClient.releasedRejection(failure) {
                        self.discover(after: self.discoveryDelay)
                    }
                }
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
                    failureCode = nil
                    discoveryDelay = 0.25
                    ready = ProcessInfo.processInfo.systemUptime
                    phase = "ready"
                }
                return
            }
            guard expected == "starting", ProcessInfo.processInfo.systemUptime < deadline else { break }
            Thread.sleep(forTimeInterval: 0.05)
            status = media.previewStatus
        }
        lock.withLock {
            guard current() else { return }
            phase = "unavailable"
            failureCode = "preview_frame_unavailable"
            if prewarm, discoveryDelay <= 4 {
                discover(after: discoveryDelay)
                discoveryDelay *= 2
            }
        }
    }

    func stopPreview() throws -> [String: Any] {
        lock.withLock { phase = "stopped"; prepared = nil; discovery = nil }
        return try lease.stopPreview()
    }

    func release(reason: String) throws {
        lock.withLock { phase = reason; prepared = nil; discovery = nil }
        try lease.release()
    }
}
