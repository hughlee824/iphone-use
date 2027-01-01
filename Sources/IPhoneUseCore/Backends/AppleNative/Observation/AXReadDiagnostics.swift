import Foundation

/// Per-read facts only. Retry eligibility remains with NativeObservationWorker.
struct AXReadDiagnostics {
    private static let stages: Set<String> = [
        "ax.service_open", "ax.dtx_open", "ax.api_version", "ax.subscribe", "ax.capture",
        "ax.display_before", "ax.frontmost_before",
        "ax.structure_read", "ax.candidates", "ax.keyboard_visibility", "ax.candidate_visibility",
        "ax.root_after", "ax.frontmost_after", "ax.display_after", "ax.text_responder",
        "ax.editor_confirmation"
    ]
    private var facts: [String: Any] = [:]

    init(prewarmFailure: [String: Any]?) {
        facts["prewarmFailure"] = prewarmFailure
    }

    // Accept only known constants from the native worker. Never copy a reason string,
    // identifier or arbitrary payload into the observation's diagnostic history.
    static func workerFailure(_ event: [String: Any]) -> [String: Any] {
        guard let failure = event["axFailure"] as? [String: String] else { return [:] }
        var fields: [String: Any] = [:]
        if let stage = failure["stage"], stages.contains(stage) { fields["axStage"] = stage }
        switch (event["errorKind"] as? String, failure["reason"]) {
        case ("connection", "dtx_reply_timeout"), ("connection", "semantic_reply_timeout"),
             ("semantic", "request_refused"):
            fields["axReason"] = failure["reason"]
        default: break
        }
        return fields
    }

    static func failure(_ error: Error, stage: String, started: TimeInterval) -> [String: Any] {
        let failure = error as? IPhoneUseError
        let reason: String
        switch failure?.code {
        case "observation_connection_failed": reason = "connection_failed"
        case "observation_service_failed": reason = "service_failed"
        case "observation_worker_timeout": reason = "cancelled_or_expired"
        case "native_cancelled": reason = "closed_or_expired"
        case "observation_worker_closed": reason = "worker_closed"
        case "observation_worker_invalid", "observation_worker_stale", "axp_invalid_snapshot":
            reason = "invalid_response"
        default: reason = "worker_failed"
        }
        return [
            "stage": failure?.diagnostics["axStage"] as? String ?? stage,
            "reason": failure?.diagnostics["axReason"] as? String ?? reason,
            "elapsedMs": elapsed(started)
        ]
    }

    mutating func record(_ failure: [String: Any]) {
        if facts["firstFailure"] == nil {
            facts["firstFailure"] = failure
            facts["reconnect"] = ["outcome": "not_attempted"]
        } else {
            var retry = failure
            retry["outcome"] = "failed"
            facts["reconnect"] = retry
        }
    }

    func completed(started: TimeInterval) -> [String: Any]? {
        guard !facts.isEmpty else { return nil }
        var result = facts
        if facts["firstFailure"] != nil {
            result["reconnect"] = ["outcome": "succeeded", "elapsedMs": Self.elapsed(started)]
        }
        return result
    }

    func reporting(_ error: Error) -> IPhoneUseError {
        let last = error as? IPhoneUseError ?? IPhoneUseError("axp_unavailable", "AXP read failed; use the screenshot")
        var fields = last.diagnostics
        fields["axReadDiagnostics"] = facts
        return IPhoneUseError(last.code, last.description, diagnostics: fields)
    }

    private static func elapsed(_ started: TimeInterval) -> Double {
        (ProcessInfo.processInfo.systemUptime - started) * 1_000
    }
}
