import Foundation
import Darwin

// Serialized media lifecycle, outside SessionHost and its cancellation/idle
// deadlines. Only this process can acquire the per-device capture lock.
final class PreviewCaptureHost {
    let media: RunnerNativeRecording
    private let generation = UUID().uuidString
    private let runtimeID = UpgradeRuntime.identity
    private var recordingProcess: CaptureSessionProcess?
    private var recordingOwners: [String: (owner: String, attempt: String?)] = [:]
    private var previewLease = UUID().uuidString
    private var lastRequest = ProcessInfo.processInfo.systemUptime
    private var activeRecording: String?
    private struct WarmOwner {
        let id: String
        let process: CaptureSessionProcess
        let viewerLease = UUID()
    }
    private var warmOwner: WarmOwner?
    // An unconfirmed close blocks further media opens on this daemon, even without a recording ID.
    private var failedRecordingOwner: String?
    private var failedWarmCleanup: (owner: String, failure: ActionFailure)?
    private(set) var stoppingForUpgrade = false
    private var upgradeCleanupFailed = false

    init(media: RunnerNativeRecording) { self.media = media }

    private func validateVersion(_ request: [String: Any]) throws {
        if request["version"] as? Int == 2 || request["captureGeneration"] != nil {
            guard request["version"] as? Int == 2, request["captureGeneration"] as? String == generation else {
                throw IPhoneUseError("capture_generation_changed", "The original capture process is unavailable")
            }
        } else if request["version"] as? Int != 1 {
            throw IPhoneUseError("invalid_request", "Unsupported capture protocol")
        }
    }

    func result(_ request: [String: Any]) throws -> [String: Any] {
        try validateVersion(request)
        guard !stoppingForUpgrade else {
            throw IPhoneUseError("upgrade_in_progress", "The capture service is shutting down for an upgrade")
        }
        switch request["op"] as? String {
        case "ping":
            return ["independentPreview": true, "pid": Int(getpid()), "captureGeneration": generation,
                    "runtimeID": runtimeID]
        case "upgrade-check", "upgrade-stop": return try upgrade(request)
        case "status": return status(owner: request["owner"] as? String)
        case "preview-warm": return try warm(request)
        case "release-warm": return try releaseWarm(owner: request["owner"] as? String)
        case "preview-start":
            let result = try media.startPreview(options: NativePreviewOptions(request: request))
            previewLease = UUID().uuidString
            media.preview?.setViewerLease(nil)
            warmOwner = nil // An explicit viewer now owns the stream across disconnects.
            return result
        case "preview-stop":
            let result = try media.stopPreview()
            warmOwner = nil
            return result
        case "gesture": return try decorate(request)
        default: return try consumerResult(request)
        }
    }

    // The ordinary status response intentionally hides another owner's recording.
    // Inspect the real sink on the same serial queue as recording admission, including at stop time.
    private func upgrade(_ request: [String: Any]) throws -> [String: Any] {
        guard request["version"] as? Int == 2 else {
            throw IPhoneUseError("invalid_request", "Upgrade requires a generation-bound capture request")
        }
        guard !media.recording.isActive else {
            throw IPhoneUseError("upgrade_recording_active", "Finish recording before upgrading")
        }
        let uncertain = IPhoneUseError("upgrade_cleanup_unconfirmed",
                                       "Capture cleanup unconfirmed. Stop consumers and allow 10 idle minutes.")
        guard failedRecordingOwner == nil, failedWarmCleanup == nil, !upgradeCleanupFailed,
            media.cleanup.isEmpty ? media.failure == nil : RunnerPreviewRecovery.released(media.cleanup)
        else { throw uncertain }
        let previewActive = media.preview != nil
        let stop = request["op"] as? String == "upgrade-stop"
        if stop {
            // Normal host disconnect can release a warm stream. Only a new acquisition
            // (including explicit takeover in this same process) invalidates the check.
            guard request["previewLease"] as? String == previewLease else {
                throw IPhoneUseError("upgrade_preview_changed", "Preview changed during upgrade. Retry when idle.")
            }
            let connected = media.connection != nil
            upgradeCleanupFailed = true
            do { _ = try media.stopPreview() } catch { throw uncertain }
            guard !media.hasConsumers, media.connection == nil,
                !connected || RunnerPreviewRecovery.released(media.cleanup) else { throw uncertain }
            warmOwner = nil
            upgradeCleanupFailed = false
            stoppingForUpgrade = true
        }
        return ["runtimeID": runtimeID, "captureGeneration": generation, "previewLease": previewLease,
                "previewActive": previewActive, "stopped": stop]
    }

    private func consumerResult(_ request: [String: Any]) throws -> [String: Any] {
        switch request["op"] as? String {
        case "viewer-status":
            guard request["version"] as? Int == 2, let warmOwner, warmOwner.id == request["owner"] as? String else {
                throw IPhoneUseError("viewer_unavailable", "This session does not own the preview")
            }
            var preview = media.previewStatus
            preview["ownsWarmPreview"] = true
            preview["viewerLease"] = warmOwner.viewerLease.uuidString
            return preview
        case "record-start": return try startRecording(request)
        case "record-stop": return try stopRecording(request)
        case "release-recording": return try releaseRecording(owner: request["owner"] as? String)
        default: throw IPhoneUseError("invalid_request", "Unknown capture operation")
        }
    }

    private func warm(_ request: [String: Any]) throws -> [String: Any] {
        guard let owner = request["owner"] as? String, UUID(uuidString: owner) != nil else {
            throw IPhoneUseError("invalid_request", "Expected a session owner for preview prewarm")
        }
        let process = try CaptureSessionProcess(request)
        let options = try NativePreviewOptions(request: request)
        let existing = media.preview != nil
        let opening = !media.hasConsumers && media.connection == nil && media.failure == nil
        do {
            var result = try media.startPreview(options: options)
            previewLease = UUID().uuidString
            if !existing {
                let acquired = WarmOwner(id: owner, process: process)
                warmOwner = acquired
                media.preview?.setViewerLease(acquired.viewerLease)
            }
            if request["version"] as? Int == 2 {
                result["ownsWarmPreview"] = warmOwner?.id == owner
                if warmOwner?.id == owner { result["viewerLease"] = warmOwner?.viewerLease.uuidString }
            }
            return result
        } catch {
            guard opening, media.failure != nil, !media.hasConsumers, media.connection == nil else { throw error }
            // A failed open can already have attempted to tear down its stream. No active
            // owner was registered, but a lost warm reply must not erase that cleanup debt.
            let failure = error as? ActionFailure
            if !RunnerPreviewRecovery.released(media.cleanup),
                !media.cleanup.isEmpty || failure?.possiblyExecuted == true {
                let unconfirmed = ActionFailure(
                    code: failure?.code ?? "preview_cleanup_failed", description: String(describing: error),
                    possiblyExecuted: true, requiresObservation: true, result: ["recordingCleanup": media.cleanup])
                failedWarmCleanup = (owner, unconfirmed)
                throw unconfirmed
            }
            // Another media client rejected our start before dispatch. Permit a later explicit
            // request after proven cleanup; never retry this request or touch the other client.
            if let failure, failure.code == "native_media_busy", !failure.possiblyExecuted,
                let facts = failure.result?["recordingCleanup"] as? [String: Any],
                RunnerPreviewRecovery.released(facts) {
                media.failure = nil
            }
            throw error
        }
    }

    private func releaseWarm(owner: String?) throws -> [String: Any] {
        if let failedWarmCleanup, failedWarmCleanup.owner == owner { throw failedWarmCleanup.failure }
        if let warmOwner, warmOwner.id == owner {
            _ = try media.stopPreview()
            self.warmOwner = nil
            return ["prewarmCleanupAcknowledged": true, "warmPreviewReleased": true]
        }
        return ["prewarmCleanupAcknowledged": true, "warmPreviewReleased": false,
                "remainingPreviewGeneration": media.preview?.generation as Any? ?? NSNull()]
    }

    func reapSessionOwners() {
        if let warmOwner, warmOwner.process.exited {
            _ = try? releaseWarm(owner: warmOwner.id)
        }
        if let identifier = activeRecording, recordingProcess?.exited == true {
            recordingProcess = nil
            if media.recording.isActive { _ = try? media.stop(id: identifier) }
        }
    }

    private func status(owner: String?) -> [String: Any] {
        let recording = media.status()
        let visible = activeRecording.map { recordingOwners[$0]?.owner == owner } ?? false
        let selected: [String: Any] = visible ? recording : ["state": "idle"]
        return ["preview": media.previewStatus, "recording": selected, "runtimeID": runtimeID]
    }
    private func decorate(_ request: [String: Any]) throws -> [String: Any] {
        guard let gesture = NativePreviewGesture(facts: request) else {
            throw IPhoneUseError("invalid_request", "Invalid visual receipt")
        }
        media.showPreviewGesture(gesture)
        return [:]
    }
    private func stopRecording(_ request: [String: Any]) throws -> [String: Any] {
        guard let identifier = request["recordingID"] as? String,
            let owner = request["owner"] as? String, recordingOwners[identifier]?.owner == owner else {
            throw IPhoneUseError("recording_not_owned", "This client does not own the recording")
        }
        var result = try media.stop(id: identifier)
        result["recordingAttempt"] = recordingOwners[identifier]?.attempt
        return result
    }
    private func releaseRecording(owner: String?) throws -> [String: Any] {
        if let identifier = activeRecording, recordingOwners[identifier]?.owner == owner {
            _ = try media.stop(id: identifier)
        }
        return ["recordingCleanupAcknowledged": failedRecordingOwner == nil || failedRecordingOwner != owner,
                "previewRetained": true]
    }

    private func startRecording(_ request: [String: Any]) throws -> [String: Any] {
        guard let owner = request["owner"] as? String, UUID(uuidString: owner) != nil else {
            throw IPhoneUseError("invalid_request", "Expected recording owner")
        }
        // Legacy clients have no recording PID. Keep their explicit release and duration limit.
        let legacy = request["version"] as? Int == 1 && request["hostPID"] == nil
        let process = legacy ? nil : try CaptureSessionProcess(request)
        let duration = try NativeRecordingOptions.duration(request)
        var preparationCleanup: [String: Any]?
        let result: [String: Any]
        do {
            result = try media.start(duration: duration) { preparationCleanup = $0 }
        } catch {
            guard let facts = preparationCleanup else { throw error }
            let action = error as? ActionFailure
            let confirmed = RunnerPreviewRecovery.released(facts)
                && (action.map(PreviewCaptureClient.releasedRejection) ?? (error is IPhoneUseError))
            if !confirmed { failedRecordingOwner = owner }
            guard request["version"] as? Int == 2 else { throw error }
            var details = action?.result ?? [:]
            details["recordingCleanup"] = facts
            throw ActionFailure(
                code: action?.code ?? (error as? IPhoneUseError)?.code ?? "preview_capture_failed",
                description: String(describing: error), possiblyExecuted: !confirmed,
                requiresObservation: true, result: details)
        }
        if let identifier = result["recordingID"] as? String {
            activeRecording = identifier
            recordingOwners[identifier] = (owner, request["recordingAttempt"] as? String)
            recordingProcess = process
        }
        return result
    }

    func expired(at now: TimeInterval) -> Bool {
        !media.hasConsumers && now - lastRequest > 600
    }

    func reply(_ request: [String: Any], now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [String: Any] {
        let operation = request["op"] as? String
        let probe = operation == "ping" && request["upgradeProbe"] as? Bool == true
        if !probe && operation != "upgrade-check" && operation != "upgrade-stop" { lastRequest = now }
        do {
            let result = try result(request)
            return ["id": request["id"] ?? NSNull(), "ok": true, "captureGeneration": generation, "result": result]
        } catch {
            if let failure = error as? ActionFailure {
                return ["id": request["id"] ?? NSNull(), "ok": false, "captureGeneration": generation,
                        "error": ["code": failure.code, "message": failure.description],
                        "possiblyExecuted": failure.possiblyExecuted,
                        "result": failure.result ?? [:]]
            }
            return ["id": request["id"] ?? NSNull(), "ok": false, "captureGeneration": generation,
                    "error": ["code": (error as? IPhoneUseError)?.code ?? "preview_capture_failed",
                              "message": String(describing: error)]]
        }
    }
}

public func runPreviewCapture(device: String) throws {
    umask(0o077)
    let directory = try PreviewCaptureClient(device: device).directory
    let ownership = try DeviceLock(root: directory, device: "capture")
    let cancellation = NativeCancellation()
    let media = RunnerNativeRecording(root: directory.appendingPathComponent("recordings"),
                                     cancellation: cancellation, connect: {
        try RunnerMediaConnection.open(device: device, cancellation: cancellation, previewOnly: true)
    })
    media.previewOwner = PreviewOwner(device: device)
    let host = PreviewCaptureHost(media: media)
    let queue = DispatchQueue(label: "iphone-use.preview.capture")
    let socket = directory.appendingPathComponent("ipc.sock").path
    try? FileManager.default.removeItem(atPath: socket)
    let server = try JSONServer(path: socket)
    let ready = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
    server.onFailure = { _ in ready.signal(); done.signal() }
    server.onRequest = { request, reply in queue.async {
        let response = host.reply(request)
        let stop = host.stoppingForUpgrade && response["ok"] as? Bool == true
        reply(response) { if stop { done.signal() } }
    } }
    server.start { ready.signal() }
    guard ready.wait(timeout: .now() + 4) == .success else {
        throw IPhoneUseError("preview_capture_unavailable", "Capture IPC did not start")
    }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 2, repeating: 2)
    timer.setEventHandler {
        guard !host.stoppingForUpgrade else { return }
        host.reapSessionOwners()
        media.checkDisplay()
        if host.expired(at: ProcessInfo.processInfo.systemUptime) { done.signal() }
    }
    timer.resume()
    let signalQueue = DispatchQueue(label: "iphone-use.preview.capture.signals")
    let signals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: signalQueue)
        source.setEventHandler { cancellation.cancel(); done.signal() }
        source.resume(); return source
    }
    done.wait()
    timer.cancel(); signals.forEach { $0.cancel() }; server.stopAccepting()
    queue.sync { _ = media.close() }
    try? FileManager.default.removeItem(atPath: socket)
    withExtendedLifetime(ownership) {}
}
