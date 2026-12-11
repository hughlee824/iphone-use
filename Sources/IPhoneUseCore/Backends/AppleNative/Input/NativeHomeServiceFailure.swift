import Foundation

/// A failure opening the Home service, before any button event could be queued.
struct NativeHomeServiceFailure {
    let cause: String
    let recovery: NativeRecovery

    init(_ error: Error) {
        // A broker reply can contain device details. Keep only known bridge codes.
        // Neither socket error distinguishes a temporary outage from a refusal.
        let code = (error as? IPhoneUseError)?.code
            ?? (error as NSError).userInfo["somaCode"] as? String ?? "native_home_unavailable"
        switch code {
        case "native_broker_closed", "native_tunnel_closed", "native_hid_unavailable":
            cause = code
            recovery = .reconnectAndObserve
        case "native_service_socket_unavailable", "native_service_unavailable", "native_service_unsupported",
             "native_connect_failed", "native_socket_failed", "native_connection_failed", "native_endpoint_invalid",
             "native_device_mismatch", "native_protocol_unsupported":
            cause = code
            recovery = .resolveError
        default:
            cause = "native_home_unavailable"
            recovery = .resolveError
        }
    }

    private var message: String {
        "Home service setup failed (\(cause)). Home is unavailable in this session. "
            + "Check the service and connection, then explicitly reconnect and observe before using Home."
    }

    var status: [String: Any] {
        ["servicePrepared": false, "error": message, "errorCode": cause, "recovery": recovery.result]
    }

    func rejection(code: String) -> ActionFailure {
        // Other controls retain their current observation. Home requires a new session.
        ActionFailure(
            code: code, description: message, possiblyExecuted: false, requiresObservation: false,
            result: [
                "phase": "home_service_setup", "homeServiceErrorCode": cause, "inputReportsSent": 0,
                "recovery": recovery.result
            ])
    }
}
