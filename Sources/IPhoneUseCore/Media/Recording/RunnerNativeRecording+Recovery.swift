import Foundation

extension RunnerNativeRecording {
    func releaseFailedRecordingStart(_ error: Error) -> [String: Any]? {
        let hadConnection = connection != nil
        releaseMedia()
        let ownedCleanup = hadConnection ? cleanup : nil
        let reported = (error as? ActionFailure)?.result?["recordingCleanup"] as? [String: Any]
        // Neither old cleanup nor an optimistic error payload can override this connection's failed close.
        if let ownedCleanup, !RunnerPreviewRecovery.released(ownedCleanup) {
            cleanup = ownedCleanup
        } else {
            cleanup = reported ?? ownedCleanup ?? [:]
        }
        return ownedCleanup
    }

    // A rejected pre-writer request remains a failure for its caller, but must
    // not poison the independent daemon after proven cleanup. Only a later
    // explicit record-start may open new media; this never replays the request.
    func resetReleasedRecordingPreparation(_ error: Error, ownedCleanup: [String: Any]?) {
        guard !closed, !cancellation.isCancelled, connection == nil, preview == nil,
            !recording.isActive else { return }
        if let ownedCleanup, !RunnerPreviewRecovery.released(ownedCleanup) { return }
        let code: String
        if let action = error as? ActionFailure {
            guard !action.possiblyExecuted,
                let facts = action.result?["recordingCleanup"] as? [String: Any],
                RunnerPreviewRecovery.released(facts) else { return }
            code = action.code
        } else if let rejection = error as? IPhoneUseError, ownedCleanup != nil {
            code = rejection.code
        } else { return }
        guard code == "device_locked" || RunnerPreviewRecovery.permits(error) else { return }
        failure = nil
    }

    func close() -> [String: Any] {
        recovery = RunnerPreviewRecovery()
        closed = true; unlockCheck = nil
        preview?.close(); preview = nil
        var result = recording.close()
        releaseMedia()
        result["mediaCleanup"] = cleanup
        result["recordingCleanupAcknowledged"] =
            cleanup.isEmpty
            || (cleanup["mediaStopAcknowledged"] as? Bool == true
                && cleanup["tunnelReleaseAcknowledged"] as? Bool == true)
        return result
    }

    func canDeferPoll(_ error: Error, connection: RunnerRecordingConnection) -> Bool {
        validation == nil && !cancellation.isCancelled
            && NativePreviewPoll.canDefer(error, health: connection.source.health())
    }

    func canWaitForValidation(_ error: Error) -> Bool {
        !cancellation.isCancelled && validation?.canWait(
            error, healthy: connection?.source.health()["healthy"] as? Bool == true, now: now()) == true
    }

    func recoverPreview(_ error: Error) -> Bool {
        guard let preview, !closed, !cancellation.isCancelled, RunnerPreviewRecovery.permits(error) else {
            return false
        }
        validation = nil; unlockCheck = nil
        preview.suspend("Recovering preview: \(error)", transitioning: true)
        recording.endSegment(reason: "preview_media_recovery")
        releaseMedia()
        if let facts = (error as? ActionFailure)?.result?["recordingCleanup"] as? [String: Any] {
            cleanup = facts
        }
        guard failure == nil, RunnerPreviewRecovery.released(cleanup) else { return false }
        recovery.schedule(now: now())
        NativePreviewEvents.append(to: previewEventsURL, event: "recovery_scheduled",
            reason: String(describing: error), source: cleanup)
        return true
    }

    func resumePreview() -> Bool {
        guard recovery.takeAttempt(now: now()) else { return false }
        do {
            try cancellation.check()
            connection = try connect()
            validation = RunnerPreviewValidation(reason: "media_recovery", deadline: now() + 6)
            return try finishPreviewRefresh(connection!)
        } catch {
            if canWaitForValidation(error) { return true }
            if recoverPreview(error) { return true }
            failure = String(describing: error)
            if let facts = (error as? ActionFailure)?.result?["recordingCleanup"] as? [String: Any] {
                cleanup = facts
            }
            NativePreviewEvents.append(to: previewEventsURL, event: "recovery_failed",
                reason: failure!, source: cleanup)
            preview?.suspend(failure!); preview?.close(); preview = nil
            validation = nil
            releaseMedia()
            return true
        }
    }
}
