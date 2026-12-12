import Foundation

// The preview service forwards X-Preview-* headers. Only known codes reach diagnostics.
enum PreviewInputFailure: String, Error {
    case busy = "capture_busy"
    case binding = "binding_changed"
    case geometry = "geometry_mismatch"
    case unavailable = "service_unavailable"
    case noFreshFrame = "no_fresh_frame"
    case idleUnverified = "idle_unverified"
    case timeout = "request_timeout"
    case exportFailed = "export_failed"
    case invalidated = "export_invalidated"
    case proof = "invalid_frame_proof"

    static let header = "X-Preview-Guard-Failure"
    private static let key = "previewFrameFailureReason"

    var error: IPhoneUseError {
        let base = PreviewSampleClient.unavailable
        return IPhoneUseError(base.code, base.description, diagnostics: [Self.key: rawValue])
    }

    static func reason(for error: Error) -> String? {
        guard let value = (error as? IPhoneUseError)?.diagnostics[key] as? String else { return nil }
        return Self(rawValue: value)?.rawValue
    }

    static func rejection(_ response: HTTPURLResponse, generation: String) -> Self? {
        if response.statusCode == 503 { return .unavailable }
        if let current = response.value(forHTTPHeaderField: "X-Preview-Generation"), current != generation {
            return .binding
        }
        guard response.statusCode == 409, let value = response.value(forHTTPHeaderField: header) else { return nil }
        return Self(rawValue: value)
    }
}
