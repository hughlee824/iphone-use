import Foundation
import AppleNativeBridge

// Host-owned, shared by both control modes. This connection exposes only the
// clipboard service: staging cannot register a keyboard or synthesize key events.
final class TouchPasteSession {
    struct Connection {
        let pasteboardIO: NativeTextPasteboard.PasteboardAccess
        let close: () -> Bool
    }
    private let connect: () throws -> Connection
    private let policy: NativeTextPasteboard.Policy
    private var connection: Connection?
    private var board: NativeTextPasteboard?

    init(policy: NativeTextPasteboard.Policy = .replace, connect: @escaping () throws -> Connection) {
        self.policy = policy
        self.connect = connect
    }

    convenience init(config: HostConfiguration) {
        self.init(policy: .configured) {
            let details = try CoreDevice.read(["device", "info", "details", "--device", config.device])
            guard let hardware = details["hardwareProperties"] as? [String: Any],
                hardware["reality"] as? String == "physical",
                let udid = hardware["udid"] as? String, udid == config.device,
                let identifier = details["identifier"] as? String
            else {
                throw IPhoneUseError(
                    "touch_paste_unavailable", "A paired physical iPhone is required for clipboard staging")
            }
            let inventory = try NativeEndpointInventory.read(path: config.nativeEndpointInventory)
            let tunnel = try ASPairedTunnel(
                udid: udid, deviceIdentifier: identifier, endpointInventory: inventory)
            do {
                let transport = try AppleServiceTransport(
                    tunnel: tunnel, service: "com.apple.coredevice.pasteboardservice")
                let pasteboardIO = AppleTextPasteboardIO(
                    transport: transport, cancellation: NativeCancellation())
                return Connection(
                    pasteboardIO: pasteboardIO,
                    close: {
                        transport.cancel(); return tunnel.close()
                    })
            } catch {
                let closed = tunnel.close()
                throw ActionFailure(
                    code: "touch_paste_unavailable", description: String(describing: error),
                    possiblyExecuted: false, requiresObservation: false,
                    result: ["inputReportsSent": 0, "touchPasteTunnelClosed": closed])
            }
        }
    }

    // A completed replacement can still await an optional text-finish receipt.
    // Only an outstanding write or saved original needs exclusive clipboard ownership.
    private var awaitingFinish = false
    var pending: Bool { awaitingFinish || (board != nil && board?.finished != true) }
    func owns(_ transaction: String) -> Bool { board?.status["transactionID"] as? String == transaction }
    var status: [String: Any] {
        var value = board?.status ?? ["restorePending": false, "policy": policy.rawValue]
        value["transactionPending"] = pending
        value["method"] = "touch-paste"
        value["inputReportsSent"] = 0
        return value
    }

    func stage(_ text: String, observation: String) throws -> [String: Any] {
        guard board == nil || board?.finished == true else {
            throw IPhoneUseError(
                "touch_paste_pending",
                "Finish the current clipboard transaction before staging more text; input was not replayed")
        }
        if connection == nil { connection = try connect() }
        let next = NativeTextPasteboard(pasteboardIO: connection!.pasteboardIO, policy: policy)
        board = next
        awaitingFinish = false
        do {
            try next.stage(text, sourceObservationID: observation)
            try next.checkOwnership()
            next.endInputAttempt()
            awaitingFinish = true
        } catch {
            // Preserve failure-phase facts before releasing a transaction that never
            // attempted a write. Also discard its transport: a read timeout poisons it.
            var result: [String: Any] = ["pasteboard": status, "inputReportsSent": 0, "textInserted": false]
            if !next.hasAttemptedWrite {
                result["cleanup"] = close()
                board = nil
            }
            if let details = (error as? IPhoneUseError)?.diagnostics["applePasteboardError"] {
                result["applePasteboardError"] = details
            }
            throw ActionFailure(
                code: "touch_paste_stage_failed",
                description: "Clipboard staging failed; no input was sent: \(error)",
                possiblyExecuted: next.status["writeUncertain"] as? Bool == true, requiresObservation: true,
                result: result)
        }
        return [
            "textInputMethod": "touch-paste", "phase": "awaiting_touch_paste", "textInserted": false,
            "inputReportsSent": 0, "automaticReplayAllowed": false, "pasteboard": status,
            "nextStep":
                """
            Inspect the fresh screenshot, long-press the intended input, then observe and tap its visible\
             Paste menu. Verify the text before text-finish; no keyboard shortcuts were sent.
            """
        ]
    }

    func finish(transaction: String, observedAt: TimeInterval) throws -> [String: Any] {
        guard let board else {
            throw IPhoneUseError("invalid_text_transaction", "No touch-paste transaction exists")
        }
        let result = try board.finish(transaction: transaction, observedAt: observedAt)
        awaitingFinish = false
        return result
    }

    func close() -> [String: Any] {
        var result = board?.close() ?? ["pasteboardRestoreAcknowledged": true]
        result["connectionsClosed"] = connection?.close() ?? true
        connection = nil
        awaitingFinish = false
        return result
    }
}
