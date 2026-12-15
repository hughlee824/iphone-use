import Foundation

extension AppleDeviceBackend {
    // A system button has no coordinate or editor target. Keep device ownership and
    // live control checks independent of the age, contents and source of the image.
    func performHome(_ action: DeviceAction, target: ObservedTarget) throws -> [String: Any] {
        let source = target.context
        guard let device = cli?.device, source["deviceID"] as? String == device,
            source["sessionGeneration"] as? String == generation else {
            throw ActionFailure(code: "stale_observation", description: "Observe this device/session again",
                                possiblyExecuted: false, requiresObservation: true)
        }
        let hid = try requireHID()
        if let failure = axpReader?.homeReleaseFailure { throw failure }
        let button = try homeTransport()
        let released = try axpReader?.releaseBeforeHome() ?? [:]
        var facts: [String: Any] = ["sourceObservationID": action.reference.observation,
                                    "preInputCaptures": 0, "preInputChecks": []]
        if !released.isEmpty { facts["axReleaseBeforeHome"] = released }
        do {
            try cancellation.check()
            // Only a post-action transition reference. No new frame or PNG is requested.
            if source["captureSource"] as? String == "preview_decoded_frame",
                let frame = tapWarmup?.frameForTap() {
                do {
                    facts["homeBaselineID"] = try frame.homeBaseline(device: device, source: source).uuidString
                } catch {
                    facts["previewFrameFailureReason"] =
                        PreviewInputFailure.reason(for: error) ?? PreviewInputFailure.unavailable.rawValue
                }
            }
            // Closing the previous AX worker may take seconds. Read lock state only after it exits.
            try checkHomeDisplay(source)
            let result = try hid.home(using: button) { try self.checkInputCanContinue() }
            return facts.merging(result) { _, value in value }
        } catch {
            let failure = error as? ActionFailure
            throw ActionFailure(
                code: failure?.code ?? (error as? IPhoneUseError)?.code ?? "native_home_unavailable",
                description: String(describing: error), possiblyExecuted: failure?.possiblyExecuted == true,
                requiresObservation: failure?.requiresObservation == true,
                result: facts.merging(failure?.result ?? [:]) { _, value in value })
        }
    }

    private func checkHomeDisplay(_ source: [String: Any]) throws {
        let budget = NativeCaptureBudget(requestDeadline: ProcessInfo.processInfo.systemUptime + 8)
        let display: NativeDisplay
        do {
            display = try NativeInputFrames.liveDisplay(backend: self, source: source)(budget)
        } catch let failure as ActionFailure {
            throw failure
        } catch {
            // A failed live read cannot reauthorize the previous observation.
            throw ActionFailure(code: (error as? IPhoneUseError)?.code ?? "native_home_unavailable",
                                description: String(describing: error), possiblyExecuted: false,
                                requiresObservation: !cancellation.isCancelled)
        }
        guard display.id == source["displayID"] as? UInt64,
            display.uniqueID == source["displayUniqueID"] as? String else {
            throw ActionFailure(code: "stale_observation", description: "The active display changed",
                                possiblyExecuted: false, requiresObservation: true)
        }
    }

    private func homeTransport() throws -> NativeTransport {
        if let buttonError { throw buttonError.rejection(code: "native_home_unavailable") }
        if let buttonTransport { return buttonTransport }
        do {
            let transport = try makeButtonTransport(tunnel)
            buttonTransport = transport
            return transport
        } catch {
            let failure = NativeHomeServiceFailure(error)
            buttonError = failure // Never reopen a failed service in this session.
            throw failure.rejection(code: error is IPhoneUseError ? failure.cause : "backend_error")
        }
    }
}
