import Foundation

/// A private observation inside an ongoing composition. The lease comes from
/// the worker that answered, never from a cached node or the device payload.
struct AXCandidateRead {
    let snapshot: AXPSnapshot
    let projected: Bool
    let lease: String
    var recovery: [String: Any]?
}

extension AXCandidateRead {
    init(_ value: [String: Any], device: String, scoped: Bool, lease: String) throws {
        snapshot = try AXPSnapshot.decode(value, device: device, keyboard: scoped)
        projected = value["keyboardProjection"] as? Bool == true
        self.lease = lease
    }

    static func canRecover(_ error: Error) -> Bool {
        if let failure = error as? IPhoneUseError {
            switch failure.code {
            case "observation_service_failed", "observation_connection_failed", "observation_worker_closed",
                 "observation_worker_invalid", "axp_invalid_snapshot": return true
            default: return false
            }
        }
        // The worker can close while idle, before the command reaches its pipe.
        let failure = error as NSError
        let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
        return cause.domain == NSPOSIXErrorDomain && cause.code == Int(EPIPE)
    }
}
