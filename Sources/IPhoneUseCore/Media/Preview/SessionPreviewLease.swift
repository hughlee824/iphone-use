import Foundation

/// The capture process decides ownership. The session only releases its own acquisition,
/// including when the warm reply was lost. Only the serial worker touches acquisition state.
final class SessionPreviewLease {
    private let worker: DispatchQueue
    private let media: PreviewCaptureClient
    private let cancelled = NativeCancellation()
    let viewer: SessionViewer
    private var generation: String?
    private var stream: UUID?
    private var borrowed = false
    private var cleanupFailure: ActionFailure?
    private var disposition = "unavailable"

    init(media: PreviewCaptureClient, prewarm: Bool = true, showViewer: Bool,
         worker: DispatchQueue = DispatchQueue(label: "iphone-use.preview-lease"),
         launchViewer: @escaping ([String: Any]) -> ViewerProcess? = PreviewViewer.init) {
        self.worker = worker
        self.media = media
        viewer = SessionViewer(prewarm: prewarm, automatic: showViewer, launch: launchViewer)
    }

    func start(port: Int? = nil, waitForURL: Bool = false, cancellation: NativeCancellation? = nil,
               completion: @escaping (Result<[String: Any], Error>) -> Void) {
        let open = DispatchWorkItem {
            do {
                try self.check(cancellation)
                let status = try self.media.warmPreview(port: port) { generation in
                    try self.check(cancellation)
                    self.generation = generation
                }
                self.stream = (status["generation"] as? String).flatMap(PreviewViewerURL.streamID)
                self.borrowed = status["ownsWarmPreview"] as? Bool == false
                self.disposition = "unknown"
                try self.check(cancellation)
                self.viewer.attach(status, capture: self.generation)
                completion(.success(status))
            } catch {
                self.viewer.release()
                self.recordFailure(error)
                completion(.failure(error))
            }
        }
        worker.async(execute: open)
        if waitForURL { open.wait() }
    }

    private func check(_ cancellation: NativeCancellation?) throws {
        try cancelled.check()
        try cancellation?.check()
    }

    private func recordFailure(_ error: Error) {
        if let failure = error as? ActionFailure, failure.possiblyExecuted,
            !RunnerPreviewRecovery.released(failure.result?["recordingCleanup"] as? [String: Any] ?? [:]) {
            cleanupFailure = failure
        }
        if let failure = error as? ActionFailure, PreviewCaptureClient.releasedRejection(failure) {
            generation = nil
        }
        if (error as? IPhoneUseError)?.code == "invalid_request" { generation = nil }
    }

    func showViewer() throws {
        try viewer.show { generation in
            try media.call("viewer-status", fields: ["captureGeneration": generation])
        }
    }

    // An explicit stop targets the current preview once. Joining startup must not first issue
    // release-warm: an independent start could otherwise land between two destructive requests.
    func stopPreview() throws -> [String: Any] {
        cancelled.cancel()
        viewer.release()
        let result = try worker.sync {
            if let cleanupFailure { throw cleanupFailure }
            let status = try media.stopPreview(capture: generation)
            if generation != nil { disposition = "released" }
            generation = nil
            return status
        }
        try viewer.confirmClosed(preview: result)
        return result
    }

    // Binding revisions change on rotation/recovery. A replacement has a different stream UUID.
    private func remainingStream(_ current: Any?) -> String {
        guard let stream else { return disposition }
        if current is NSNull { return "ended" }
        guard let value = current as? String, let id = PreviewViewerURL.streamID(value) else { return "unknown" }
        return id == stream ? "preserved" : "ended"
    }

    private func borrowedState(_ generation: String) -> String {
        // Never send a release for a borrowed stream, even if its process has disappeared.
        guard let reply = try? media.call("status", fields: ["captureGeneration": generation]),
            let preview = reply["preview"] as? [String: Any] else { return "unknown" }
        if preview["state"] as? String == "stopped" { return "ended" }
        return remainingStream(preview["generation"])
    }

    @discardableResult
    func release() throws -> String {
        cancelled.cancel()
        viewer.release()
        return try worker.sync {
            guard let generation else { return disposition }
            if borrowed {
                disposition = borrowedState(generation)
                self.generation = nil
                return disposition
            }
            do {
                if let cleanupFailure { throw cleanupFailure }
                let reply = try media.call("release-warm", fields: ["captureGeneration": generation], timeout: 60)
                guard reply["prewarmCleanupAcknowledged"] as? Bool == true else {
                    throw IPhoneUseError("preview_cleanup_failed", "Preview release was not confirmed")
                }
                self.generation = nil
                disposition = reply["warmPreviewReleased"] as? Bool == true
                    ? "released" : remainingStream(reply["remainingPreviewGeneration"])
                return disposition
            } catch let failure as ActionFailure {
                throw IPhoneUseError("preview_cleanup_failed", "Preview cleanup unconfirmed: \(failure)",
                                     diagnostics: failure.result ?? [:])
            }
        }
    }
}
