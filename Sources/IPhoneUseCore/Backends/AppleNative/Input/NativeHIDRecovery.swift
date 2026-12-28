import Foundation

/// No input reports, removeService calls, or registration on this path. A
/// replacement gets its own empty keyboard state and a fresh touch inventory.
struct NativeHIDRecovery {
    let adapter: NativeHIDAdapter
    let facts: [String: Any]

    static let unavailable = IPhoneUseError(
        "native_hid_recovery_unavailable", "Could not restore the original device control. Do not replay input.")

    static func replace(_ previous: NativeHIDAdapter, display: String?,
                        open: () throws -> NativeTransport) throws -> Self {
        let start = ProcessInfo.processInfo.systemUptime
        guard previous.state == .disconnected, let surface = previous.negotiatedSurface,
              surface.displayUniqueID == nil || surface.displayUniqueID == display,
              let keyboard = previous.registeredKeyboard, previous.keyboardCleanup == nil,
              previous.keyboardReady == keyboard.registrationMayExist,
              previous.keyboardID == keyboard.serviceID,
              previous.keyboardReady == (keyboard.serviceID != nil) else { throw unavailable }
        let registered = keyboard.registrationMayExist
        let diagnostics = previous.transport.diagnostics
        previous.transport.cancel()
        try previous.cancellation.check()
        let channel = try open()
        var adopted = false
        defer { if !adopted { channel.cancel() } }
        guard channel !== previous.transport else { throw unavailable }
        let next = NativeHIDAdapter(transport: channel, cancellation: previous.cancellation)
        let samples = registered ? 2 : 1
        for _ in 0..<samples {
            let list = try next.discoverSurface(displayUniqueID: display, timeout: 2, replacing: true)
            guard next.surface == surface.id, next.surfaceDisplayUniqueID == surface.displayUniqueID,
                  !registered || keyboard.absent(from: list) else { throw unavailable }
        }
        guard next.state == .ready else { throw unavailable }
        next.registeredKeyboard = RegisteredKeyboard(transport: channel)
        var facts: [String: Any] = [
            "replaced": true, "surfaceMatched": true, "inventoryReads": samples,
            "previousKeyboard": registered ? "absent_in_new_inventories" : "not_registered",
            "previousRemoveSent": false, "inputReportsSent": 0, "automaticReplayAllowed": false,
            "elapsedMs": (ProcessInfo.processInfo.systemUptime - start) * 1000
        ]
        facts["terminalEventAgeSeconds"] = diagnostics["terminalEventAgeSeconds"]
        adopted = true
        return Self(adapter: next, facts: facts)
    }
}
