import Foundation

// Capture identity when the host starts. An installation may be replaced while this process is alive.
struct HostUpgrade {
    private let generation = UUID().uuidString
    private let runtime = UpgradeRuntime.identity

    enum Blocker: String {
        case busy = "upgrade_busy"
        case changed = "upgrade_host_changed"
        case recording = "upgrade_recording"
        case clipboard = "upgrade_clipboard_pending"
        case unknown = "upgrade_state_unknown"
    }

    func matches(_ admission: HostRequest) -> Bool {
        admission.operation == "upgrade-check" || (
            admission.request["hostGeneration"] as? String == generation
                && admission.request["hostVersion"] as? String == runtime
                && admission.request["hostRuntime"] as? String == runtime)
    }

    func reply(_ admission: HostRequest, _ blocker: Blocker?, hardware: String? = nil) {
        var identity: [String: Any] = [
            "hostPid": ProcessInfo.processInfo.processIdentifier, "device": admission.config.device,
            "hostGeneration": generation, "hostVersion": runtime, "hostRuntime": runtime
        ]
        identity["hardwareDevice"] = hardware
        var response: [String: Any] = [
            "id": admission.id, "session": admission.config.session, "ok": blocker == nil, "result": identity
        ]
        if let blocker {
            response["outcome"] = "not_dispatched"
            response["error"] = ["code": blocker.rawValue, "message": "Session cannot disconnect for upgrade"]
        }
        admission.reply(response, {})
    }
}

// Only consult local ownership. A status query can omit another owner's recording
// or contact the device, and an unanswered recording start still needs cleanup.
extension AppleDeviceBackend {
    var upgradeDevice: String? { independentMedia?.device }
    var upgradeBlocker: HostUpgrade.Blocker? {
        if independentMedia?.hasPendingRecording == true { return .recording }
        if let pasteboard, pasteboard.hasAttemptedWrite, !pasteboard.restored { return .clipboard }
        return nil
    }
}

extension XCTestBackend {
    var upgradeDevice: String? { deviceUDID }
    var upgradeBlocker: HostUpgrade.Blocker? {
        recording?.hasPendingRecording == true ? .recording : nil
    }
}
