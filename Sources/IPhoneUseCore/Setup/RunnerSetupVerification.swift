import Foundation

struct RunnerSetupProgress {
    let onProgress: (([String: Any]) -> Void)?

    func emit(_ phase: String, _ message: String, session: String? = nil) {
        var event: [String: Any] = [
            "event": "setup_progress", "phase": phase, "message": message, "requiresUserAction": false
        ]
        if let session { event["session"] = session }
        onProgress?(event)
    }
}

// Uses the ordinary session path, including authorization, early video and
// owned-session teardown. Dependencies permit testing without signing or a phone.
struct RunnerSetupVerification {
    struct Preview {
        let port: Int?
        let managed: Bool
        let showViewer: Bool

        var prewarm: Bool { managed || port != nil }
        var browser: Bool { !managed && port != nil }

        func finalState(_ receipt: [String: Any]) -> String? {
            guard prewarm else { return "disabled" }
            guard let result = receipt["result"] as? [String: Any], let cleanup = result["cleanup"] as? [String: Any],
                let warm = cleanup["warmPreview"] as? [String: Any],
                warm["viewerCleanupAcknowledged"] as? Bool == true,
                warm["prewarmCleanupAcknowledged"] as? Bool == true,
                let state = warm["state"] as? String,
                ["released", "preserved", "unavailable", "ended", "unknown"].contains(state)
            else { return nil }
            return state == "released" ? "stopped" : state
        }
    }

    typealias Connect = (String, URL, Preview, (([String: Any]) -> Void)?) throws -> [String: Any]
    var connect: Connect = { device, manifest, preview, progress in
        try SessionClient.connect(
            device: device, xctestrun: manifest, idleTimeout: IdleTimeout("3m"),
            previewPort: preview.port, previewOptional: true, prewarmPreview: preview.prewarm,
            showPreviewViewer: preview.showViewer, managedPreview: preview.managed, onProgress: progress)
    }
    var call: (String, String) throws -> [String: Any] = { session, operation in
        try SessionClient.call(session: session, operation: operation)
    }

    func run(
        device: String, products: URL, previewPort: Int?, showPreviewViewer: Bool = false,
        managedPreview: Bool = false, progress: RunnerSetupProgress
    ) throws -> [String: Any] {
        let plan = Preview(port: previewPort, managed: managedPreview,
                           showViewer: managedPreview && showPreviewViewer)
        progress.emit("verifying", "Starting verification; complete any Enable UI Automation prompt on the iPhone.")
        var previewURL: String?
        var previewError: String?
        let connection = try connect(
            device, products.appendingPathComponent("Runner.xctestrun"), plan
        ) { event in
            var event = event
            if !plan.browser { event.removeValue(forKey: "previewURL") }
            if let url = event["previewURL"] as? String { previewURL = url }
            if let error = event["previewError"] as? String { previewError = error }
            progress.onProgress?(event)
        }
        guard let session = connection["session"] as? String else {
            throw IPhoneUseError("setup_verification_failed", "Connection did not return a session")
        }
        // A fast startup may reach ready between progress-file polls. Preserve
        // the actual preview facts from the final connection status as well.
        if plan.prewarm, let result = connection["result"] as? [String: Any] {
            let preview = result["preview"] as? [String: Any]
            let startup = result["connection"] as? [String: Any]
            previewError = startup?["previewError"] as? String ?? previewError
            if plan.browser, previewError == nil {
                previewURL = startup?["previewURL"] as? String ?? previewURL ?? preview?["url"] as? String
            }
        }
        return try verify(session, preview: plan, url: previewURL, error: previewError, progress: progress)
    }

    private func verify(
        _ session: String, preview: Preview, url: String?, error previewError: String?, progress: RunnerSetupProgress
    ) throws -> [String: Any] {
        progress.emit("observing", "Verifying a fresh Runner observation.", session: session)
        var observationError: Error?
        do {
            let observation = try call(session, "observe")
            if observation["ok"] as? Bool != true {
                throw IPhoneUseError(
                    "setup_verification_failed",
                    "Runner observation failed in session \(session): "
                        + String(describing: observation["error"] ?? "no diagnostic returned"))
            }
        } catch { observationError = error }
        progress.emit("disconnecting", "Closing the verification session.", session: session)
        // Send cleanup once, even after observation failure. An uncertain
        // disconnect must not be replayed or reported as successful setup.
        let cleanup: [String: Any]
        do { cleanup = try call(session, "disconnect") } catch {
            throw cleanupError(session: session, detail: String(describing: error), observationError: observationError)
        }
        guard cleanup["ok"] as? Bool == true, let state = preview.finalState(cleanup) else {
            throw cleanupError(session: session, detail: String(describing: cleanup["error"] ?? "unconfirmed cleanup"),
                               observationError: observationError)
        }
        if let observationError { throw observationError }
        // A failed port-specific start can leave a different independent stream in status.
        let browserURL = ["stopped", "preserved"].contains(state) ? url : nil
        return [
            "verificationSession": session, "verified": ["connection", "observation-capture", "disconnect"],
            "preview": [
                "state": state,
                "url": browserURL as Any? ?? NSNull(), "error": previewError as Any? ?? NSNull()
            ],
            "cleanup": cleanup["result"] as Any? ?? NSNull()
        ]
    }

    private func cleanupError(session: String, detail: String, observationError: Error?) -> IPhoneUseError {
        IPhoneUseError(
            "setup_cleanup_failed",
            "Verification session \(session) did not close cleanly: \(detail)."
                + (observationError.map { " Observation also failed: \($0)" } ?? ""))
    }
}
