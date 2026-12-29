import Foundation

// The default leaves the staged text on the device. Only opt-in preservation
// reads the previous contents and holds them for a later restorative write.
final class NativeTextPasteboard {
    enum Policy: String {
        case replace, preserve

        static var configured: Self {
            ProcessInfo.processInfo.environment["IPHONE_USE_PRESERVE_CLIPBOARD"] == "1" ? .preserve : .replace
        }
    }
    struct Snapshot: Equatable {
        let changeCount: Int
        let nonce: String
    }
    struct Item: Equatable {
        let types: [String]
        let flavors: [String: Data]
        init(flavors: [String: Data], types: [String]? = nil) {
            self.types = types ?? flavors.keys.sorted(); self.flavors = flavors
        }
    }
    protocol PasteboardAccess: AnyObject {
        func snapshot() throws -> Snapshot
        func read() throws -> [Item]
        func write(_ items: [Item], cleanup: Bool) throws
    }
    private let pasteboardIO: PasteboardAccess
    private let policy: Policy
    private var original: [Item]?
    private var payload: [Item]?
    private var owned: Snapshot?
    private var writeUncertain = false
    private(set) var hasAttemptedWrite = false
    private var closed: [String: Any]?
    private var transactionID: String?
    private var sourceObservationID: String?
    private var confirmationAfter: TimeInterval = 0
    private var preparationPhase = "idle"

    init(pasteboardIO: PasteboardAccess, policy: Policy = .replace) {
        self.pasteboardIO = pasteboardIO
        self.policy = policy
    }

    func nextTransaction() -> NativeTextPasteboard {
        NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: policy)
    }

    var available: Bool { finished || (closed == nil && !writeUncertain) }
    var finished: Bool { closed?["pasteboardRestoreAcknowledged"] as? Bool == true }

    func stagedTransaction(for observation: String) -> String? {
        guard closed == nil, hasAttemptedWrite, !writeUncertain, owned != nil,
              sourceObservationID == observation, preparationPhase == "ready" else { return nil }
        return transactionID
    }

    // The manager outlives a completed transaction. Preserve its status for
    // session diagnostics, but never attach an earlier, acknowledged paste
    // to a later input refusal as if it had written the clipboard.
    var preflightStatus: [String: Any]? {
        finished && !writeUncertain && original == nil && owned == nil ? nil : status
    }

    var status: [String: Any] {
        var result: [String: Any] = [
            "method": "apple-pasteboard-hid-paste", "policy": policy.rawValue, "restorePending": original != nil,
            "writeUncertain": writeUncertain, "ownershipConfirmed": owned != nil,
            "atomicRestore": false, "preparationPhase": preparationPhase
        ]
        result["transactionID"] = transactionID
        result["sourceObservationID"] = sourceObservationID
        return result
    }

    private func readForStage(_ before: Snapshot, resolveAgain: Bool,
                              checkLifetime: () throws -> Void) throws -> [Item] {
        do {
            return try pasteboardIO.read()
        } catch let error as IPhoneUseError where resolveAgain && !hasAttemptedWrite
                && error.diagnostics["unresolvedFlavor"] as? Bool == true {
            // A promised flavor can lag its metadata. Only repeat the read,
            // before any write, and never switch to a different clipboard.
            try checkLifetime()
            guard try pasteboardIO.snapshot() == before else {
                throw IPhoneUseError("native_pasteboard_changed", "Clipboard changed before resolving its contents")
            }
            try checkLifetime()
            return try pasteboardIO.read()
        }
    }

    var readingOriginal: Bool {
        preparationPhase == "read_original" && !hasAttemptedWrite && !writeUncertain && owned == nil && original == nil
    }

    private func backup(resolveAgain: Bool, beforeWrite: () throws -> Void,
                        checkLifetime: () throws -> Void) throws -> Snapshot {
        preparationPhase = "snapshot_before_backup"
        let before = try pasteboardIO.snapshot()
        preparationPhase = owned == nil ? "read_original" : "read_owned_payload"
        let current = try readForStage(before, resolveAgain: resolveAgain, checkLifetime: checkLifetime)
        // Validate the input before the final clipboard identity check. A display read may take
        // long enough for another client to replace the content we just backed up.
        try beforeWrite()
        preparationPhase = "verify_backup_identity"
        guard try pasteboardIO.snapshot() == before else {
            throw IPhoneUseError(
                "native_pasteboard_changed", "Clipboard changed while being read; no write or paste was sent")
        }
        if let owned {
            guard before == owned, current == payload else {
                throw IPhoneUseError(
                    "native_pasteboard_changed",
                    "Another client changed the clipboard; close this session without restoring over their content"
                )
            }
        }
        // Even the final metadata request may stall. This last lifetime check does no I/O.
        try checkLifetime()
        if owned == nil { original = current }
        return before
    }

    func stage(_ text: String, sourceObservationID: String? = nil, resolveAgain: Bool = false,
               beforeWrite: () throws -> Void = {},
               checkLifetime: () throws -> Void = {}) throws {
        guard closed == nil, !writeUncertain else {
            throw IPhoneUseError(
                "native_pasteboard_uncertain",
                "Close this session and inspect the device clipboard before another text action")
        }
        let data = Data(text.utf8)
        let next = [
            Item(flavors: ["public.utf8-plain-text": data, "public.plain-text": data, "public.text": data])
        ]
        let before: Snapshot
        switch policy {
        case .replace:
            // Only the generation is needed to attribute our SET. Never resolve
            // the previous writer's data, even when it has promised formats.
            try beforeWrite()
            preparationPhase = "snapshot_before_write"
            before = try pasteboardIO.snapshot()
            try checkLifetime()
        case .preserve:
            before = try backup(resolveAgain: resolveAgain, beforeWrite: beforeWrite, checkLifetime: checkLifetime)
        }
        // Every explicit text action gets a new identity, even for identical bytes.
        transactionID = UUID().uuidString
        self.sourceObservationID = sourceObservationID
        confirmationAfter = ProcessInfo.processInfo.systemUptime
        if owned == before, payload == next { preparationPhase = "ready"; return }
        // Mark before submission: a failed service reply may follow a device-side write.
        hasAttemptedWrite = true
        writeUncertain = true; owned = nil; payload = next
        preparationPhase = "write_payload"
        try pasteboardIO.write(next, cleanup: false)
        preparationPhase = "verify_payload"
        let after = try pasteboardIO.snapshot()
        guard after.nonce == before.nonce, after.changeCount > before.changeCount,
            try pasteboardIO.read() == next, try pasteboardIO.snapshot() == after
        else {
            throw IPhoneUseError(
                "native_pasteboard_uncertain",
                "Cannot confirm clipboard write ownership; no paste shortcut was sent")
        }
        owned = after; writeUncertain = false
        preparationPhase = "ready"
    }

    func endInputAttempt(awaitingTouch: Bool = false) {
        confirmationAfter = ProcessInfo.processInfo.systemUptime
        // A pending menu tap still needs the staged payload for ownership checks.
        // A keyboard paste needs no further device request in replace mode.
        if policy == .replace, !awaitingTouch, !writeUncertain { _ = close() }
    }

    func finish(transaction: String, observedAt: TimeInterval) throws -> [String: Any] {
        guard transactionID == transaction else {
            throw IPhoneUseError(
                "stale_text_transaction", "Use the pending pasteboard transaction ID from this session")
        }
        guard observedAt.isFinite, observedAt >= confirmationAfter else {
            throw IPhoneUseError(
                "stale_reference",
                "Inspect a current screenshot captured after this text action before finishing it")
        }
        // close is terminal and cached: an uncertain restorative write is never replayed.
        var result = close()
        result["transactionID"] = transaction
        result["textVerification"] = "caller_confirmed"
        result["automaticReplayAllowed"] = false
        return result
    }

    // The clipboard can change while a live editor or the display is being checked.
    func validateForPaste<T>(_ checkTarget: () throws -> T) throws -> T {
        let target = try checkTarget()
        do {
            try checkOwnership()
        } catch let conflict as IPhoneUseError where conflict.code == "native_pasteboard_changed" {
            throw ActionFailure(code: conflict.code, description: conflict.description,
                                possiblyExecuted: false, requiresObservation: true)
        }
        return target
    }

    func checkOwnership() throws {
        guard let owned, !writeUncertain, try pasteboardIO.snapshot() == owned,
            try pasteboardIO.read() == payload, try pasteboardIO.snapshot() == owned
        else {
            throw IPhoneUseError(
                "native_pasteboard_changed", "Clipboard changed before Paste; no shortcut was sent")
        }
    }

    func close() -> [String: Any] {
        if let closed { return closed }
        var result: [String: Any] = [
            "pasteboardRestoreAcknowledged": original == nil && !writeUncertain, "pasteboardRestoreAtomic": false,
            "pasteboardPolicy": policy.rawValue
        ]
        defer { original = nil; payload = nil; owned = nil; closed = result }
        if policy == .replace {
            result["pasteboardRestoreSkipped"] = "not_requested"
            result["writeUncertain"] = writeUncertain
            return result
        }
        guard let original else { return result }
        guard !writeUncertain, let owned else {
            result["pasteboardRestoreError"] = "Write ownership is uncertain; no restorative write attempted"
            return result
        }
        do {
            let current = try pasteboardIO.snapshot()
            guard current == owned else {
                result["pasteboardRestoreSkipped"] = "changed_by_another_client"
                return result
            }
            guard try pasteboardIO.read() == payload, try pasteboardIO.snapshot() == owned else {
                result["pasteboardRestoreSkipped"] = "changed_by_another_client"
                return result
            }
            // This protocol exposes no compare-and-set. Do not claim atomic exclusion
            // of a clipboard writer racing this final check and the restore call.
            try pasteboardIO.write(original, cleanup: true)
            let restored = try pasteboardIO.snapshot()
            result["pasteboardRestoreAcknowledged"] =
                try pasteboardIO.read() == original && pasteboardIO.snapshot() == restored
        } catch { result["pasteboardRestoreError"] = String(describing: error) }
        return result
    }
}

final class AppleTextPasteboardIO: NativeTextPasteboard.PasteboardAccess {
    private let transport: NativeTransport
    private let cancellation: NativeCancellation
    init(transport: NativeTransport, cancellation: NativeCancellation) {
        self.transport = transport; self.cancellation = cancellation
    }

    private func pull(policy: String) throws -> [String: Any] {
        try Self.snapshotReply(
            transport.request(
                [
                    "command": "PULL", "pasteboardName": "general",
                    "dataPolicy": [policy: [:]]
                ], timeout: 8), command: "PULL_REPLY")
    }
    static func snapshotReply(_ reply: [String: Any], command: String) throws -> [String: Any] {
        if let error = reply["error"] as? [String: Any],
            error["domain"] as? String == "com.apple.dt.CoreDeviceError", let code = error["code"] as? Int {
            // Only known domain/code pairs get a fixed explanation. Remote userInfo,
            // localized messages and archived errors may include clipboard contents.
            let reason =
                code == 26006
                ? """
                Apple refused clipboard synchronization because its contents are marked transient,\
                 confidential, or already synchronized by another mechanism.
                """
                : "Apple clipboard service rejected the operation; remote error details were omitted."
            throw IPhoneUseError(
                "native_pasteboard_failed", "\(reason) (com.apple.dt.CoreDeviceError \(code))",
                diagnostics: [
                    "applePasteboardError": [
                        "domain": "com.apple.dt.CoreDeviceError", "code": code, "reason": reason
                    ]
                ])
        }
        guard reply["error"] == nil, reply["command"] as? String == command,
            let snapshot = reply["pasteboard"] as? [String: Any],
            let metadata = snapshot["metadata"] as? [String: Any],
            metadata["pasteboardName"] as? String == "general"
        else {
            // Do not interpolate replies: they can contain private clipboard data.
            throw IPhoneUseError(
                "native_pasteboard_failed",
                "Apple clipboard service did not acknowledge the requested operation")
        }
        return snapshot
    }
    func snapshot() throws -> NativeTextPasteboard.Snapshot {
        // Request identity only. Full reads are for our own text or an explicit backup.
        guard let info = try pull(policy: "allPromised")["metadata"] as? [String: Any],
            let count = info["changeCount"] as? Int, count >= 0,
            let nonce = info["nonce"] as? String, !nonce.isEmpty
        else {
            throw IPhoneUseError("native_pasteboard_unsupported", "Apple clipboard identity is unavailable")
        }
        return .init(changeCount: count, nonce: nonce)
    }
    func read() throws -> [NativeTextPasteboard.Item] { try Self.items(pull(policy: "allResolved")) }

    static func items(_ snapshot: [String: Any]) throws -> [NativeTextPasteboard.Item] {
        guard let items = snapshot["items"] as? [[String: Any]], items.count <= 64 else {
            throw IPhoneUseError("native_pasteboard_unsupported", "Cannot preserve all clipboard items")
        }
        var total = 0
        return try items.map { item in
            guard let types = item["types"] as? [String], !types.isEmpty, types.count <= 64,
                Set(types).count == types.count, let values = item["data"] as? [String: Any],
                Set(values.keys) == Set(types)
            else {
                throw IPhoneUseError(
                    "native_pasteboard_unsupported", "Cannot preserve clipboard flavor metadata")
            }
            var flavors: [String: Data] = [:]
            for type in types {
                guard let value = values[type] as? [String: Any], let data = value["data"] as? Data else {
                    throw IPhoneUseError(
                        "native_pasteboard_unsupported",
                        "Clipboard contains unresolved data; cannot preserve or verify the payload",
                        diagnostics: ["unresolvedFlavor": true])
                }
                total += data.count
                guard total <= 16 * 1024 * 1024 else {
                    throw IPhoneUseError("native_pasteboard_unsupported", "Clipboard backup exceeds 16 MiB")
                }
                flavors[type] = data
            }
            return .init(flavors: flavors, types: types)
        }
    }
    func write(_ items: [NativeTextPasteboard.Item], cleanup: Bool) throws {
        if !cleanup { try cancellation.check() }
        let values: [[String: Any]] = items.map { item in
            ["types": item.types, "data": item.flavors.mapValues { ["data": $0] }]
        }
        let reply = try transport.request(
            ["command": "SET", "pasteboardName": "general", "items": values], timeout: 8)
        // SET_REPLY describes flavors but may omit their data. Only a subsequent
        // allResolved PULL establishes content/ownership (stage and close do this).
        _ = try Self.snapshotReply(reply, command: "SET_REPLY")
    }
}
