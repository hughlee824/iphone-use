import IPhoneUseRunnerSupport
import Foundation

enum PreviewSampleInterruption: Error {
    case reducedResolution
}

// Post-input readiness only. This never authorizes input or replaces its baseline.
// Apple captures are slower than Runner captures, so use a separate total deadline.
enum NativePostActionStability {
    static let timeout: TimeInterval = 15
    static let minimumDuration: TimeInterval = 1.5
    static let stableDuration: TimeInterval = 0.4
    static let requiredFrames = 3

    // Readiness only: permit a tiny bounded animation, without identifying it
    // as a caret or carrying this tolerance into input authorization.
    static let maximumChangedFraction = 0.001
    static let maximumLocalArea = 320.0 // square screen points
    static let maximumLocalDimension = 80.0

    // Only acquisition failures permit fallback. Identity, geometry and cancellation errors propagate.
    private static let lateFrameFailures: Set<String> = [
        "observation_worker_timeout", "observation_service_failed", "observation_connection_failed",
        "observation_worker_closed", "observation_worker_unavailable", "observation_worker_pipe",
        "observation_worker_invalid",
        "native_screenshot_invalid", "capture_failed", "capture_unavailable", "coredevice_failed"
    ]

    private static let captureTimeouts: Set<String> = [
        "capture_timeout", "input_preflight_timeout", "coredevice_timeout"
    ]

    static func permitsFallback(_ code: String) -> Bool {
        captureTimeouts.contains(code) || lateFrameFailures.contains(code)
    }

    static func capture(
        policy: Policy = .conventional, previewGeneration: String? = nil,
        earliestFirstPacket: TimeInterval? = nil, ignoring: ScreenRect? = nil, sourceContext: ScreenContext? = nil,
        persistentRegion: ScreenRect? = nil, now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }, checkCancellation: () throws -> Void,
        sample: (TimeInterval) throws -> CapturedObservation
    ) throws -> CapturedObservation {
        let started = now(), deadline = started + policy.budget
        var state = SamplingState(policy: policy, started: started, deadline: deadline, sourceContext: sourceContext)
        if policy == .previewWindow, ignoring == nil, let screen = sourceContext?.screen, let persistentRegion {
            state.exterior = PreviewExteriorStability(region: persistentRegion, screen: screen)
        }
        while now() < deadline {
            try checkCancellation()
            let began = now()
            guard began < deadline else { break }
            state.attempts += 1
            let frame: CapturedObservation
            do { frame = try sample(deadline) } catch PreviewSampleInterruption.reducedResolution
                where policy == .previewWindow {
                state.interruptForReducedResolution()
                continue
            } catch let error as IPhoneUseError
                where captureTimeouts.contains(error.code)
                    || (policy != .conventional && now() >= deadline && permitsFallback(error.code)) {
                state.lastError = policy != .conventional ? error.code : "capture_deadline_exceeded"
                state.lastCaptureDiagnostics = error.diagnostics
                state.captureSamples.append([
                    "attempt": state.attempts, "elapsedMs": (now() - began) * 1000, "errorCode": error.code
                ])
                break
            } catch let error as IPhoneUseError where error.code == "capture_context_changed" {
                // Rotation during acquisition is not a stable sample. Keep the
                // total deadline and require a new run of consistent frames.
                state.lastError = error.code
                state.lastCaptureDiagnostics = error.diagnostics
                state.captureSamples.append([
                    "attempt": state.attempts, "elapsedMs": (now() - began) * 1000, "errorCode": error.code
                ])
                state.invalidateContext()
                pause(min(0.2, max(0, deadline - now())))
                continue
            }
            try checkCancellation()
            state.captureSamples.append([
                "attempt": state.attempts, "elapsedMs": (now() - began) * 1000,
                "captureTimingsMs": frame.metadata["captureTimingsMs"] ?? [:]
            ])
            try state.record(frame, ignoring: ignoring, previewGeneration: previewGeneration,
                             earliestFirstPacket: earliestFirstPacket, now: now)
            let conventionalLimit = state.geometrySamples >= requiredFrames
                && state.lastSampleAt - started >= minimumDuration
            if state.stable || state.scopedReady || (policy == .conventional && conventionalLimit) { break }
            if policy == .conventional { pause(min(max(0, 0.2 - (now() - began)), max(0, deadline - now()))) }
        }
        try checkCancellation()
        return try state.result(now: now)
    }

}

extension NativePostActionStability {
    private struct SamplingState {
        let policy: Policy
        let started: TimeInterval
        let deadline: TimeInterval
        var anchor: FrameFingerprint?, anchorContext: ScreenContext?, anchorIdentity: Data?
        var latest: CapturedObservation?, latestHash: String?
        var comparison: [String: Any]?
        var decodedClock = DecodedFrameClock()
        var exterior: PreviewExteriorStability?, scopedReady = false
        var stableFor: TimeInterval = 0
        var unchangedSince: TimeInterval
        var lastSampleAt: TimeInterval
        var consecutive = 0, samples = 0, attempts = 0
        var lastError: String?, stable = false
        var geometrySamples = 0
        var sawReducedResolution = false
        var lastCaptureDiagnostics: [String: Any] = [:]
        var captureSamples: [[String: Any]] = []
        var exclusionContext: ScreenContext?
        var exclusionInvalidated = false
        var localBounds: CGRect?
        var localChangeComparisons = 0

        init(policy: Policy, started: TimeInterval, deadline: TimeInterval, sourceContext: ScreenContext?) {
            self.policy = policy
            self.started = started
            self.deadline = deadline
            unchangedSince = started
            lastSampleAt = started
            exclusionContext = sourceContext
        }

        mutating func invalidateContext() {
            resetWindow()
            exclusionInvalidated = true
        }

        mutating func interruptForReducedResolution() {
            sawReducedResolution = true
            captureSamples.append(["attempt": attempts, "errorCode": "preview_reduced_resolution"])
            resetWindow()
            latestHash = nil
            scopedReady = false
            stable = false
            comparison = nil
            localBounds = nil
        }

        private mutating func resetWindow() {
            if policy != .conventional { latest = nil }
            exterior = nil
            decodedClock = DecodedFrameClock()
            anchor = nil
            anchorContext = nil
            anchorIdentity = nil
            consecutive = 0
            geometrySamples = 0
        }

        mutating func record(
            _ frame: CapturedObservation, ignoring: ScreenRect?, previewGeneration: String?,
            earliestFirstPacket: TimeInterval?, now: () -> TimeInterval
        ) throws {
            let context = try decodeContext(frame, previewGeneration: previewGeneration)
            let identity = try identity(of: frame)
            let fingerprint = try frame.fingerprint()
            // Early frames still establish or reset the stable window, but cannot be returned even on timeout.
            let eligible = earliestFirstPacket.map { earliest in
                (frame.metadata["captureStartedUptime"] as? Double ?? -.infinity) >= earliest
            } ?? true
            latest = eligible ? frame : nil
            latestHash = fingerprint.hash
            samples += 1
            let mask = try exclusionMask(frame, context: context, ignoring: ignoring)
            let sameGeometry = anchorContext?.matches(context) == true && anchorIdentity == identity
            geometrySamples = sameGeometry ? geometrySamples + 1 : 1
            let match = anchor.map { reference in
                FrameComparison(reference: reference, current: fingerprint, ignoredCaret: mask, screen: context.screen)
            }
            let toleratedBounds =
                sameGeometry
                ? match.flatMap {
                    localizedChangeBounds($0, frame: fingerprint, screen: context.screen, previous: localBounds)
                } : nil
            let tick = policy == .previewWindow ? try decodedClock.advance(frame, now: now(), span: policy.span) : nil
            let readinessEquivalent = tick?.continuous != false && sameGeometry
                && (match?.equivalent == true || toleratedBounds != nil)
            try recordComparison(match, sameGeometry: sameGeometry, equivalent: readinessEquivalent,
                                 localized: toleratedBounds != nil, mask: mask)
            if let tick {
                recordExterior(fingerprint, time: tick.time, continuous: tick.continuous && sameGeometry, match: match)
            }
            let finished = now()
            lastSampleAt = tick?.time ?? finished
            if readinessEquivalent {
                consecutive += 1
                if let toleratedBounds {
                    localBounds = toleratedBounds
                    localChangeComparisons += 1
                }
            } else {
                // Compare against a fixed anchor: small drift must accumulate.
                anchor = fingerprint
                anchorContext = context
                anchorIdentity = identity
                unchangedSince = lastSampleAt
                consecutive = 1
                localBounds = nil
                localChangeComparisons = 0
            }
            stableFor = max(0, lastSampleAt - unchangedSince)
            stable =
                latest != nil && finished < deadline && consecutive >= policy.frames && stableFor >= policy.span
                && finished - started >= policy.minimum
            scopedReady = latest != nil && finished < deadline && exterior?.ready(for: policy.span) == true
        }

        private func identity(of frame: CapturedObservation) throws -> Data {
            try jsonData(frame.metadata.filter {
                ["deviceID", "sessionGeneration", "displayID", "displayUniqueID", "displayRotation",
                 "nativeRotation", "captureSource", "previewObservationGeometry"].contains($0.key)
            })
        }

        private mutating func recordExterior(
            _ frame: FrameFingerprint, time: Double, continuous: Bool, match: FrameComparison?
        ) {
            if exclusionInvalidated || (samples > 1 && !continuous) { exterior = nil }
            exterior?.record(frame: frame, time: time, wholeAnchorHash: anchor?.hash, wholeComparison: match)
        }

        private mutating func recordComparison(_ match: FrameComparison?, sameGeometry: Bool, equivalent: Bool,
                                               localized: Bool, mask: ScreenRect?) throws {
            comparison = match?.result
            comparison?.removeValue(forKey: "ignoredCaret")
            comparison?["geometryMatches"] = sameGeometry
            comparison?["readinessEquivalent"] = equivalent
            comparison?["localizedChangeTolerated"] = localized
            if let mask { comparison?["ignoredRect"] = try jsonObject(JSONEncoder().encode(mask)) }
        }

        private mutating func exclusionMask(
            _ frame: CapturedObservation, context: ScreenContext, ignoring: ScreenRect?
        ) throws -> ScreenRect? {
            if frame.metadata["orientationResynchronized"] as? Bool == true {
                anchor = nil
                anchorContext = nil
                anchorIdentity = nil
                consecutive = 0
                exclusionInvalidated = true
            }
            if exclusionContext == nil { exclusionContext = context }
            if exclusionContext?.matches(context) != true { exclusionInvalidated = true }
            let mask = exclusionInvalidated ? nil : ignoring
            if let mask, !context.screen.cgRect.contains(mask.cgRect) {
                throw IPhoneUseError("invalid_ignored_region", "Post-action exclusion is outside the screen")
            }
            return mask
        }

        private func decodeContext(_ frame: CapturedObservation, previewGeneration: String?) throws -> ScreenContext {
            let source = frame.metadata["captureSource"] as? String ?? ""
            let allowed = previewGeneration.map {
                source == "preview_decoded_frame" && frame.metadata["previewGeneration"] as? String == $0
            } ?? ["coredevice_screenshot", "instruments_screenshot"].contains(source)
            guard allowed,
                let raw = frame.metadata["screenContext"] as? [String: Any]
            else {
                throw IPhoneUseError(
                    "invalid_action_frame", "Post-action frame source or screen context does not match the sampler")
            }
            let context = try JSONDecoder().decode(ScreenContext.self, from: jsonData(raw))
            guard context.valid else {
                throw IPhoneUseError("invalid_action_frame", "Invalid post-action display context")
            }
            return context
        }

        private func reason(at time: Double) -> String {
            if stable { return "stable" }
            if scopedReady { return "stable_outside_dynamic_region" }
            if policy == .previewWindow && !decodedClock.hasCoverage(at: time, span: policy.span) {
                return "insufficient_capture_evidence"
            }
            if comparison?["readinessEquivalent"] as? Bool == false { return "dynamic_or_transitioning" }
            return consecutive < policy.frames ? "insufficient_stable_samples" : "observation_deadline_exceeded"
        }

        func result(now: () -> TimeInterval) throws -> CapturedObservation {
            guard let latest, !sawReducedResolution || stable || scopedReady else {
                throw IPhoneUseError(
                    "post_action_capture_timeout",
                    "Input was not replayed; no eligible post-action screenshot was available before the deadline",
                    diagnostics: [
                        "reason": policy == .previewWindow ? "insufficient_capture_evidence" : "no_valid_sample",
                        "samples": samples, "attempts": attempts,
                        "elapsedMs": (now() - started) * 1000, "timeoutMs": policy.budget * 1000,
                        "captureSamples": captureSamples, "lastCaptureDiagnostics": lastCaptureDiagnostics
                    ])
            }
            var metadata = latest.metadata
            var status: [String: Any] = [
                "stable": stable, "reason": reason(at: now()), "algorithm": policy.algorithm, "samples": samples,
                "attempts": attempts, "consecutiveFrames": consecutive, "requiredFrames": policy.frames,
                "elapsedMs": (now() - started) * 1000, "timeoutMs": policy.budget * 1000,
                "minimumObservationMs": policy.minimum * 1000, "requiredStableMs": policy.span * 1000,
                "stableForMs": consecutive > 0 ? max(0, lastSampleAt - unchangedSince) * 1000 : 0,
                "frameHash": latestHash as Any? ?? NSNull(), "comparison": comparison as Any? ?? NSNull(),
                "localizedChange": [
                    "comparisons": localChangeComparisons, "maximumChangedFraction": maximumChangedFraction,
                    "maximumAreaPoints": maximumLocalArea, "maximumDimensionPoints": maximumLocalDimension,
                    "boundsPoints": localBounds.map {
                        ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height]
                    } as Any? ?? NSNull()
                ], "lastCaptureError": lastError as Any? ?? NSNull(), "lastCaptureDiagnostics": lastCaptureDiagnostics,
                "captureSamples": captureSamples, "exclusionInvalidated": exclusionInvalidated,
                "automaticReplayAllowed": false
            ]
            if !stable, scopedReady, let exterior {
                status["stableOutsideRegion"] = true
                status["dynamicRegionPoints"] = try jsonObject(JSONEncoder().encode(exterior.region))
                status["stableOutsideForMs"] = exterior.duration * 1000
            }
            metadata["postActionStability"] = status
            return CapturedObservation(nodes: latest.nodes, metadata: metadata, screenshot: latest.screenshot,
            validatedPixels: latest.validatedPixels)
        }
    }
}

extension NativePostActionStability {
    static func localizedChangeBounds(
        _ comparison: FrameComparison, frame: FrameFingerprint, screen: ScreenRect, previous: CGRect?
    ) -> CGRect? {
        guard comparison.dimensionsMatch, let pixels = comparison.changedBounds,
            Double(comparison.changedPixels) / Double(frame.width * frame.height) <= maximumChangedFraction
        else { return nil }
        let scaleX = screen.width / Double(frame.width), scaleY = screen.height / Double(frame.height)
        let points = CGRect(
            x: screen.originX + pixels.minX * scaleX, y: screen.originY + pixels.minY * scaleY,
            width: pixels.width * scaleX, height: pixels.height * scaleY)
        // Accumulate the spatial envelope against the same anchor; do not let
        // a succession of tiny changes move a tolerance window across the UI.
        let bounds = previous.map { $0.union(points) } ?? points
        guard bounds.width <= maximumLocalDimension, bounds.height <= maximumLocalDimension,
            bounds.width * bounds.height <= maximumLocalArea
        else { return nil }
        return bounds
    }

    enum Policy {
        case conventional, adjacentTap, previewWindow

        var budget: TimeInterval { self != .conventional ? 1.5 : timeout }
        var frames: Int { self != .conventional ? 2 : requiredFrames }
        var minimum: TimeInterval { self != .conventional ? 0 : minimumDuration }
        var span: TimeInterval {
            switch self {
            case .conventional: stableDuration
            case .adjacentTap: 0
            case .previewWindow: 0.1
            }
        }
        var algorithm: String {
            switch self {
            case .conventional: "apple-png-yiq-local-readiness-v2"
            case .adjacentTap: "apple-png-adjacent-pair-v1"
            case .previewWindow: "apple-preview-continuous-100ms-v2"
            }
        }
    }
}

private struct DecodedFrameClock {
    var lastSequence: Int?
    var lastTime: Double?
    var continuousSince: Double?

    func hasCoverage(at now: Double, span: Double) -> Bool {
        guard let lastTime, let continuousSince else { return false }
        return lastTime - continuousSince >= span && now - lastTime < span
    }

    mutating func advance(_ frame: CapturedObservation, now: Double, span: Double) throws
        -> (time: Double, continuous: Bool) {
        guard let time = frame.metadata["previewFrameCompletedUptime"] as? Double, time.isFinite, time <= now,
            let sequence = frame.metadata["previewFrameSequence"] as? Int, sequence > 0
        else { throw IPhoneUseError("invalid_action_frame", "Missing decoded frame timing or sequence") }
        let continuous = lastSequence == sequence - 1 && lastTime.map { time > $0 && time - $0 < span } == true
        if !continuous { continuousSince = time }
        lastSequence = sequence
        lastTime = time
        return (time, continuous)
    }
}
