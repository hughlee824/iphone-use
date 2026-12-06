import Foundation

/// The host takes a snapshot at tap/swipe admission. Only cleanup joins startup.
final class TapPreviewWarmup {
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "iphone-use.tap-preview-warmup")
    private let prewarm: Bool
    private let media: PreviewCaptureClient
    private var phase: String
    private var nextDiscovery = 0.0
    private var prepared: PreparedPreviewFrame?
    private var started: Double?
    private var ready: Double?
    private var warmGeneration: String? // worker queue only
    let viewer: SessionViewer
    private var cleanupFailure: ActionFailure? // A replacement daemon cannot attest to the failed open.

    init(media: PreviewCaptureClient, prewarm: Bool = true, showViewer: Bool = false,
         launchViewer: @escaping ([String: Any]) -> ViewerProcess? = PreviewViewer.init) {
        viewer = SessionViewer(prewarm: prewarm, automatic: showViewer, launch: launchViewer)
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
            phase = "refreshing"
            worker.async { self.bind(status: status, expected: "refreshing") }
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
                    phase = "refreshing"
                    worker.async { self.bind(status: self.media.previewStatus, expected: "refreshing") }
                }
            }
            return prepared
        }
    }

    func invalidate(_ used: PreparedPreviewFrame) {
        lock.withLock {
            guard phase == "ready", prepared?.state === used.state else { return }
            prepared = nil
            phase = "unavailable"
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
        worker.async {
            do {
                let status = try self.media.warmPreview { generation in
                    guard self.lock.withLock({ self.phase == "starting" }) else {
                        throw PreviewSampleClient.unavailable
                    }
                    self.warmGeneration = generation
                }
                if status["ownsWarmPreview"] as? Bool == false { self.warmGeneration = nil }
                self.viewer.attach(status, capture: self.warmGeneration)
                self.bind(status: status, expected: "starting")
            } catch {
                self.viewer.release()
                if let failure = error as? ActionFailure, failure.possiblyExecuted,
                    !RunnerPreviewRecovery.released(failure.result?["recordingCleanup"] as? [String: Any] ?? [:]) {
                    self.cleanupFailure = failure
                }
                if let failure = error as? ActionFailure, PreviewCaptureClient.releasedRejection(failure) {
                    self.warmGeneration = nil
                }
                if (error as? IPhoneUseError)?.code == "invalid_request" {
                    // The capture host rejected the warm operation before acquiring anything.
                    self.warmGeneration = nil
                }
                self.lock.withLock { if self.phase == "starting" { self.phase = "unavailable" } }
            }
        }
    }

    private func bind(status initial: [String: Any], expected: String) {
        var status = initial
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        while lock.withLock({ phase == expected }) {
            if let frame = try? PreparedPreviewFrame(status: status) {
                lock.withLock {
                    guard phase == expected else { return }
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
        lock.withLock { if phase == expected { phase = "unavailable" } }
    }

    func showViewer() throws {
        try viewer.show { generation in
            try media.call("viewer-status", fields: ["captureGeneration": generation])
        }
    }

    func release(reason: String) throws {
        lock.withLock { phase = reason; prepared = nil }
        viewer.release()
        try worker.sync {
            guard let warmGeneration else { return }
            do {
                if let cleanupFailure { throw cleanupFailure }
                let reply = try media.call("release-warm", fields: ["captureGeneration": warmGeneration], timeout: 60)
                guard reply["prewarmCleanupAcknowledged"] as? Bool == true else {
                    throw IPhoneUseError("preview_cleanup_failed", "Preview release was not confirmed")
                }
                self.warmGeneration = nil
            } catch let failure as ActionFailure {
                throw IPhoneUseError("preview_cleanup_failed", "Preview cleanup unconfirmed: \(failure)",
                                     diagnostics: failure.result ?? [:])
            }
        }
    }
}
