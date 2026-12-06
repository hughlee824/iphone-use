import Foundation

// The capture process owns media independently of any control session. This
// client holds no device transport and never starts Runner or prepares HID.
final class PreviewCaptureClient {
    let device: String
    let directory: URL
    private let recordingOwner: String
    // Only the session's serial recording commands touch this state. Background preview status stays read-only.
    private struct PendingRecording {
        let generation: String
        let attempt: String
        var id: String?
    }
    private var pendingRecording: PendingRecording?
    var hasPendingRecording: Bool { pendingRecording != nil }
    private var lastStop: (generation: String, receipt: [String: Any])?
    private let events = DispatchQueue(label: "iphone-use.preview.decorations")

    init(device: String, recordingOwner: String = UUID().uuidString, root: URL = SessionPaths.defaultRoot) throws {
        guard device.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else {
            throw IPhoneUseError("invalid_device_id", "Use the exact hardware UDID")
        }
        self.device = device; self.recordingOwner = recordingOwner
        directory = root.appendingPathComponent("preview-\(device)")
        try SessionPaths.secureDirectory(directory)
        guard directory.appendingPathComponent("ipc.sock").path.utf8.count < 104 else {
            throw IPhoneUseError("state_path_too_long", "Preview capture socket path is too long")
        }
    }

    private func ensureRunning() throws -> [String: Any] {
        if let ping = try? call("ping") { return ping }
        let startup = try PreviewServiceClient.startupLock(directory: directory)
        defer { withExtendedLifetime(startup) {} }
        if let ping = try? call("ping") { return ping }
        // A missing socket is not proof that an old capture has released media.
        do {
            let ownership = try DeviceLock(root: directory, device: "capture")
            withExtendedLifetime(ownership) {}
        }
        return try launch()
    }

    private func ownedGeneration() throws -> String {
        let ping = try ensureRunning()
        try UpgradeRuntime.requireCurrent(ping["runtimeID"])
        guard let generation = ping["captureGeneration"] as? String, UUID(uuidString: generation) != nil else {
            throw IPhoneUseError("capture_update_required",
                "The capture service is outdated. Allow its owners to finish recording and close their previews. "
                + "After 10 idle minutes, reconnect with the updated CLI. Do not stop another owner's stream.")
        }
        return generation
    }

    private func launch() throws -> [String: Any] {
        let logURL = directory.appendingPathComponent("capture.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["_preview-capture", "--device", device]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = log; process.standardError = log
        try process.run()
        var ping: [String: Any]?
        guard try PreviewServiceProcess.waitForStartup(process, ready: {
            ping = try? self.call("ping")
            return ping != nil
        }), let ping else {
            throw IPhoneUseError("preview_capture_unavailable", "Cannot start independent capture; see \(logURL.path)")
        }
        return ping
    }

    func call(_ operation: String, fields: [String: Any] = [:], timeout: Double = 3) throws -> [String: Any] {
        var request = fields
        let generation = fields["captureGeneration"] as? String
        request["id"] = UUID().uuidString; request["version"] = generation == nil ? 1 : 2
        request["op"] = operation; request["owner"] = recordingOwner
        let response = try JSONTransport.exchange(
            endpoint: .unix(path: directory.appendingPathComponent("ipc.sock").path),
            request: request, timeout: timeout)
        if let generation, response["captureGeneration"] as? String != generation {
            throw ActionFailure(code: "capture_generation_changed", description: "Unverified capture process reply",
                                possiblyExecuted: true, requiresObservation: true)
        }
        guard response["ok"] as? Bool == true else {
            let error = response["error"] as? [String: Any] ?? [:]
            if let possible = response["possiblyExecuted"] as? Bool {
                throw ActionFailure(code: error["code"] as? String ?? "preview_capture_failed",
                                    description: error["message"] as? String ?? "Capture failed",
                                    possiblyExecuted: possible, requiresObservation: true,
                                    result: response["result"] as? [String: Any])
            }
            throw IPhoneUseError(error["code"] as? String ?? "preview_capture_failed",
                                 error["message"] as? String ?? "Capture rejected request")
        }
        return response["result"] as? [String: Any] ?? [:]
    }

    static func releasedRejection(_ failure: ActionFailure) -> Bool {
        guard !failure.possiblyExecuted,
            let cleanup = failure.result?["recordingCleanup"] as? [String: Any] else { return false }
        return RunnerPreviewRecovery.released(cleanup)
    }

    func startPreview(options: NativePreviewOptions) throws -> [String: Any] {
        let generation = try ownedGeneration()
        return try call("preview-start", fields: [
            "port": Int(options.port), "portExplicit": options.explicitPort, "captureGeneration": generation
        ], timeout: 60)
    }
    func warmPreview(port: Int? = nil, beforeRequest: (String) throws -> Void) throws -> [String: Any] {
        let options = try PreviewConfiguration().startFields(port: port)
        let generation = try ownedGeneration()
        let fields = try CaptureSessionProcess.fields(generation: generation)
        try beforeRequest(generation)
        return try call("preview-warm", fields: options.merging(fields) { _, new in new }, timeout: 60)
    }
    func stopPreview(capture: String? = nil) throws -> [String: Any] {
        let fields = capture.map { ["captureGeneration": $0] } ?? [:]
        return try call("preview-stop", fields: fields, timeout: 60)
    }
    func showPreviewGesture(_ gesture: NativePreviewGesture) {
        // Optional visual receipt. A viewer failure can never delay/fail input.
        events.async { _ = try? self.call("gesture", fields: gesture.facts, timeout: 0.5) }
    }
    var previewStatus: [String: Any] {
        status().preview
    }
    func status() -> (recording: [String: Any], preview: [String: Any]) {
        Self.status(try? call("status"), expected: UpgradeRuntime.identity)
    }
    static func status(_ reply: [String: Any]?, expected: String)
        -> (recording: [String: Any], preview: [String: Any]) {
        // Keep recovery information accessible, but never borrow pixels from an older replacement.
        let recording = reply?["recording"] as? [String: Any] ?? ["state": "idle"]
        do { try UpgradeRuntime.requireCurrent(reply?["runtimeID"], expected: expected) } catch {
            return (recording, ["state": "unavailable"])
        }
        return (recording, reply?["preview"] as? [String: Any] ?? ["state": "unavailable"])
    }
    func start(duration: Double) throws -> [String: Any] {
        let generation = try pendingRecording?.generation ?? ownedGeneration()
        var fields = try CaptureSessionProcess.fields(generation: generation)
        fields["duration"] = duration
        let previous = pendingRecording
        let attempt = UUID().uuidString
        fields["recordingAttempt"] = attempt
        pendingRecording = PendingRecording(generation: generation, attempt: attempt)
        do {
            let result = try call("record-start", fields: fields, timeout: 60)
            pendingRecording?.id = result["recordingID"] as? String
            return result
        } catch let failure as ActionFailure where Self.releasedRejection(failure) {
            pendingRecording = previous
            throw failure
        } catch let error as IPhoneUseError where ["recording_busy", "invalid_request"].contains(error.code) {
            pendingRecording = previous // A rejection before acquisition cannot replace a prior session's debt.
            throw error
        }
    }
    func stop(id: String) throws -> [String: Any] {
        if let lastStop, lastStop.receipt["recordingID"] as? String == id { return lastStop.receipt }
        guard let generation = pendingRecording?.generation ?? lastStop?.generation else {
            throw IPhoneUseError("recording_not_owned", "This client does not own the recording")
        }
        var result = try call("record-stop", fields: ["recordingID": id, "captureGeneration": generation],
                              timeout: 60)
        let attempt = result.removeValue(forKey: "recordingAttempt") as? String
        guard result["recordingID"] as? String == id, result["sinkDetached"] as? Bool == true else {
            throw ActionFailure(code: "recording_cleanup_unconfirmed", description: "Unverified recording stop",
                                possiblyExecuted: true, requiresObservation: true)
        }
        // The start reply may have been lost. A historical receipt for another start by this
        // same owner must not clear the outstanding attempt.
        if let pending = pendingRecording, pending.id == id || (pending.id == nil && pending.attempt == attempt) {
            pendingRecording = nil
            lastStop = (generation, result)
        }
        return result
    }
    // Disconnecting control releases only its recording. Preview has its own
    // explicit stop and remains available across control failures/idle expiry.
    func close() -> [String: Any] {
        guard let recordingGeneration = pendingRecording?.generation else {
            return ["recordingCleanupAcknowledged": true]
        }
        do {
            let reply = try call("release-recording", fields: ["captureGeneration": recordingGeneration], timeout: 60)
            guard reply["recordingCleanupAcknowledged"] as? Bool == true else {
                throw IPhoneUseError("recording_cleanup_unconfirmed", "Recording release was not confirmed")
            }
            return reply
        } catch {
            return ["recordingCleanupAcknowledged": false, "error": String(describing: error)]
        }
    }
}

public func independentPreview(device: String, stop: Bool, port: Int?) throws -> [String: Any] {
    let client = try PreviewCaptureClient(device: device)
    let options = try NativePreviewOptions(request: PreviewConfiguration().startFields(port: port))
    return ["ok": true, "result": try stop ? client.stopPreview() : client.startPreview(options: options)]
}
