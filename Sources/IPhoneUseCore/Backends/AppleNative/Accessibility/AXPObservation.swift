import Foundation
import IPhoneUseRunnerSupport

// Read-only AX augments screenshots, including responder checks across keyboard attachment.
enum AXPObservation {
    static func capture(
        device: String, generation: String, previous: CapturedObservation? = nil, axFirst: Bool = false,
        overlapTransition: Bool = false,
        read: @escaping (() -> Bool) throws -> [String: Any], screenshot: () throws -> CapturedObservation,
        checkCancellation: () throws -> Void
    ) throws -> CapturedObservation {
        try checkCancellation()
        let task = AXPParallelRead(read: read)
        defer { task.cancel(); _ = task.join() }
        let parallel = !axFirst || (overlapTransition && !task.waitForTransition())
        if !parallel { _ = task.join() }
        try checkCancellation()
        var imageStarted = Date().timeIntervalSince1970
        var image = try screenshot()
        var imageFinished = Date().timeIntervalSince1970
        try checkCancellation()
        let reply = task.join()
        try checkCancellation()
        if parallel, reply.reconnected {
            // No screenshot started on the old lease may accompany the rebuilt reader's reply.
            imageStarted = Date().timeIntervalSince1970
            image = try screenshot()
            imageFinished = Date().timeIntervalSince1970
            try checkCancellation()
        }
        return try finish(image, reply: reply, identity: (device, generation),
            acquisition: ObservationAcquisition.host(
                strategy: parallel && !reply.reconnected ? "parallel_ax_screenshot" : "ax_then_screenshot",
                screenshot: (imageStarted, imageFinished), accessibility: (reply.startedAt, reply.finishedAt)),
            previous: previous, checkCancellation: checkCancellation)
    }

    static func captureSelected(
        _ image: CapturedObservation, device: String, generation: String,
        refresh: (() throws -> CapturedObservation)? = nil, read: () throws -> [String: Any],
        checkCancellation: () throws -> Void
    ) throws -> CapturedObservation {
        try checkCancellation()
        let started = Date().timeIntervalSince1970
        let payload = Result { try read() }
        let reply = AXPParallelRead.Reply(
            startedAt: started, finishedAt: Date().timeIntervalSince1970, payload: payload)
        try checkCancellation()
        if reply.reconnected, let refresh {
            let start = Date().timeIntervalSince1970
            let current = try refresh()
            let end = Date().timeIntervalSince1970
            try checkCancellation()
            return try finish(current, reply: reply, identity: (device, generation),
                              acquisition: ObservationAcquisition.host(strategy: "ax_then_screenshot",
                                screenshot: (start, end), accessibility: (reply.startedAt, reply.finishedAt)),
                              previous: image, checkCancellation: checkCancellation)
        }
        return try finishSelected(image, reply: reply, identity: (device, generation),
                                  strategy: "selected_frame_then_ax", checkCancellation: checkCancellation)
    }

    static func captureParallelSelected(device: String, generation: String,
                                        read: @escaping (() -> Bool) throws -> [String: Any],
                                        export: () throws -> CapturedObservation,
                                        checkCancellation: () throws -> Void) throws -> CapturedObservation {
        try checkCancellation()
        let task = AXPParallelRead(read: read)
        defer { task.cancel(); _ = task.join() }
        let image = try export()
        let reply = task.join()
        try checkCancellation()
        return try finishSelected(image, reply: reply, identity: (device, generation),
            strategy: "selected_frame_parallel_export_ax", checkCancellation: checkCancellation)
    }

    static func finishSelected(_ image: CapturedObservation, reply: AXPParallelRead.Reply,
                               identity: (String, String), strategy: String,
                               checkCancellation: () throws -> Void) throws -> CapturedObservation {
        // A pin is single-use. A rebuilt AX lease requires a new observation, never a
        // re-export of the retired selection. Input guards cannot cross this boundary.
        guard !reply.reconnected else { throw NativeInputFrames.stale }
        guard let start = image.metadata["captureStartedAt"] as? Double,
            let end = image.metadata["captureCompletedAt"] as? Double else {
            throw IPhoneUseError("invalid_action_frame", "Missing selected screenshot acquisition interval")
        }
        let acquisition = ObservationAcquisition.host(strategy: strategy,
            screenshot: (start, end), accessibility: (reply.startedAt, reply.finishedAt))
        return try finish(image, reply: reply, identity: identity,
            acquisition: acquisition, checkCancellation: checkCancellation)
    }

    private static func finish(
        _ image: CapturedObservation, reply: AXPParallelRead.Reply, identity: (device: String, generation: String),
        acquisition: [String: Any], previous: CapturedObservation? = nil, checkCancellation: () throws -> Void
    ) throws -> CapturedObservation {
        guard image.metadata["deviceID"] as? String == identity.device,
              image.metadata["sessionGeneration"] as? String == identity.generation else {
            throw IPhoneUseError("capture_context_changed", "Observation device or session changed during acquisition")
        }
        var metadata = image.metadata
        metadata.merge([
            "snapshotSource": "axp_native_snapshot_v1", "axScope": "application", "axAtomic": false,
            "axElementActions": false, "axCoverage": "unknown", "sourceTruncated": false,
            "observationAcquisition": acquisition
        ]) { _, new in new }
        let nodes = associate(reply, image: image, device: identity.device, metadata: &metadata)
        try updateReadiness(previous, image: image, metadata: &metadata)
        // An independent Home observation may have no tree. Preserve only
        // positive layout evidence. The screenshot remains usable on any miss.
        let partialHome = metadata["axApplicationBundleId"] as? String == "com.apple.springboard"
            && metadata["sourceTruncated"] as? Bool == true
        if previous == nil, nodes.isEmpty || partialHome, let raw = metadata["screenFrame"] as? TaskReply,
           let rect = AXPSnapshot.rect(raw), !rect.isEmpty, metadata["displayRotation"] as? String == "rot0" {
            let captions = TaskRecognition(data: image.screenshot, screen: ScreenRect(rect), quick: true) {
                try TaskVision.read($0, screen: $1, quick: true)
            }
            if let layout = try? captions.value(until: .now() + 0.45), layout.showsLauncher(width: rect.width) {
                metadata["visualHomeScreen"] = true
            }
        }
        try checkCancellation()
        return CapturedObservation(nodes: nodes, metadata: metadata, screenshot: image.screenshot,
            validatedPixels: image.validatedPixels, decodedInputImage: image.decodedInputImage)
    }

    private static func associate(
        _ reply: AXPParallelRead.Reply, image: CapturedObservation, device: String,
        metadata: inout [String: Any]
    ) -> [AXNode] {
        metadata.removeValue(forKey: "axReadDiagnostics")
        do {
            let payload = try reply.payload.get()
            metadata["axReadDiagnostics"] = payload["axReadDiagnostics"]
            let snapshot = try AXPSnapshot.decode(payload, device: device)
            guard snapshot.collection["visibilityDemand"] as? String != "editor",
                  matches(snapshot, image, interval: reply) else {
                throw IPhoneUseError(
                    "axp_context_changed", "AX display or acquisition time conflicts with this screenshot")
            }
            metadata["axStatus"] = snapshot.hasPartialCandidates ? "partial" : "available"
            metadata["sourceBundleId"] = snapshot.bundle
            metadata["snapshotStartedAt"] = snapshot.started
            metadata["snapshotFinishedAt"] = snapshot.finished
            metadata["axCleanup"] = snapshot.cleanup
            metadata["axCollection"] = snapshot.collection
            if snapshot.hasPartialCandidates
                || (snapshot.collection["omittedSupplementalCandidateCount"] as? Int ?? 0) > 0 {
                metadata["sourceTruncated"] = true
            }
            metadata["axApplicationBundleId"] = snapshot.bundle // Not verified foreground identity.
            metadata.removeValue(forKey: "axError")
            metadata.removeValue(forKey: "axErrorCode")
            return snapshot.nodes
        } catch {
            if let diagnostics = (error as? IPhoneUseError)?.diagnostics["axReadDiagnostics"] {
                metadata["axReadDiagnostics"] = diagnostics
            }
            metadata["axStatus"] = "unavailable"
            metadata["axError"] = (error as? IPhoneUseError)?.description ?? "AXP read failed; use the screenshot"
            metadata["axErrorCode"] = (error as? IPhoneUseError)?.code ?? "axp_unavailable"
            return []
        }
    }

    private static func updateReadiness(
        _ previous: CapturedObservation?, image: CapturedObservation, metadata: inout [String: Any]
    ) throws {
        guard let previous, let stability = previous.metadata["postActionStability"] as? [String: Any] else { return }
        // Post-action sampling is separate from ordinary observe. Its earlier frame
        // must still match the single new image before carrying readiness forward.
        let comparison = try AXPScreenComparison(previous, image)
        metadata["postActionStability"] = revalidated(stability, change: comparison.frameChange,
                                                      frameHash: image.metadata["frameHash"])
    }

    static func revalidated(_ stability: [String: Any], change: [String: Any], frameHash: Any?) -> [String: Any] {
        var confirmed = stability
        confirmed["frameHash"] = frameHash
        confirmed["axScreenRevalidated"] = true
        if change["status"] as? String != "unchanged" && !containedInDynamicRegion(stability, change: change) {
            confirmed = ["stable": false, "reason": "changed_during_ax_capture", "automaticReplayAllowed": false]
        }
        confirmed["beforeAX"] = stability.filter {
            ["stable", "reason", "stableOutsideRegion", "dynamicRegionPoints",
             "samples", "stableForMs", "elapsedMs", "frameHash"].contains($0.key)
        }
        confirmed["axFrameChange"] = change
        return confirmed
    }

    // Only carry the earlier, scoped result forward when the newer image shows no change outside it.
    // Two screenshots cannot certify the intervening AX read or turn scoped evidence into whole-screen stability.
    private static func containedInDynamicRegion(_ stability: [String: Any], change: [String: Any]) -> Bool {
        guard stability["stable"] as? Bool == false, stability["stableOutsideRegion"] as? Bool == true,
            change["status"] as? String == "changed",
            let region = PresentedAX.rect(stability["dynamicRegionPoints"]), !region.isEmpty,
            let bounds = PresentedAX.rect(change["changedBoundsPoints"]), !bounds.isEmpty
        else { return false }
        return region.contains(bounds)
    }

    private static func matches(
        _ snapshot: AXPSnapshot, _ capture: CapturedObservation, interval: AXPParallelRead.Reply
    ) -> Bool {
        guard let frame = capture.metadata["screenFrame"] as? [String: Any],
            AXPSnapshot.rect(frame) == snapshot.screen,
            capture.metadata["displayRotation"] as? String == "rot0",
            (capture.metadata["displayID"] as? NSNumber)?.uint64Value == snapshot.displayID,
            snapshot.displayUniqueID == nil
                || capture.metadata["displayUniqueID"] as? String == snapshot.displayUniqueID,
            snapshot.started >= interval.startedAt - 1, snapshot.finished <= interval.finishedAt + 1
        else { return false }
        return true
    }
}
