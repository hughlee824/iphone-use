import Foundation
import IPhoneUseRunnerSupport

enum KeyboardObservationPolicy {
    case immediate, settled, searchResult, visualChoice

    var demand: AXDemand {
        switch self {
        case .immediate, .settled: .full
        case .searchResult: .navigation
        case .visualChoice: .visualReview
        }
    }

    func afterPreview(elapsed: TimeInterval, read: () throws -> CapturedObservation) throws -> CapturedObservation? {
        guard demand != .full, elapsed.isFinite, elapsed >= TaskNavigationFallback.firstFrameBudget
        else { return nil }
        return try TaskNavigationFallback.capture(elapsed: elapsed, read: read)
    }
}

extension AppleDeviceBackend {
    func observeStandalone() throws -> CapturedObservation {
        try observeWithPreview { try self.observe() }
    }

    /// A preview packet may expire during a decision or never arrive on
    /// an idle stream. Take one native image in parallel with AX instead.
    func observeForDecision(navigation: Bool = false) throws -> CapturedObservation {
        do {
            if navigation {
                return try captureAXP(textOptions: nil, deadline: ProcessInfo.processInfo.systemUptime + 30,
                                      demand: .navigation)
            }
            return try observe()
        } catch let error as IPhoneUseError where NativePostActionStability.permitsFallback(error.code) {
            try cancellation.check()
            return try observeStandalone()
        }
    }

    func observeKeyboard(options: NativeTextObservationOptions?, policy: KeyboardObservationPolicy,
                         ignoring: ScreenRect?, sourceContext: ScreenContext?, actionKind: String?) throws
        -> CapturedObservation {
        let start = ProcessInfo.processInfo.systemUptime
        return try observeWithPreview(options: options, policy: policy, ignoring: ignoring,
                                      sourceContext: sourceContext) {
            // After a late preview miss use one new image in parallel with AX.
            // The result observer can still read a loading/empty page again.
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let fallback = try policy.afterPreview(elapsed: elapsed) {
                try self.captureAXP(textOptions: nil, deadline: ProcessInfo.processInfo.systemUptime + 30,
                                    demand: policy.demand)
            }
            if let fresh = fallback {
                try self.cancellation.check()
                return fresh
            }
            if policy != .immediate {
                return try self.observeAfterAction(actionKind: actionKind, textOptions: options,
                                                    ignoring: ignoring, sourceContext: sourceContext)
            }
            return try options.map { try self.observeText($0) } ?? self.observe()
        }
    }

    func observeWithPreview(options: NativeTextObservationOptions? = nil, axFirst: Bool = false,
                            overlapEditor: Bool = false, policy: KeyboardObservationPolicy = .immediate,
                            ignoring: ScreenRect? = nil,
                            sourceContext: ScreenContext? = nil,
                            native: () throws -> CapturedObservation) throws -> CapturedObservation {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        // Only post-action reads can join a nearly ready warmup. A cold observe stays nonblocking.
        if policy != .immediate, let tapWarmup {
            let limit = ProcessInfo.processInfo.systemUptime + 0.5
            while tapWarmup.status["state"] as? String == "starting", ProcessInfo.processInfo.systemUptime < limit {
                try cancellation.check()
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        let prepared = tapWarmup?.frameForTap()
        let identity = (device: cli.device, generation: generation)
        return try NativeStandaloneObservation.capture(
            bind: { try prepared?.observationBinding(identity: identity, deadline: deadline) },
            preview: { binding in
                guard let prepared else { throw PreviewSampleClient.unavailable }
                let result: CapturedObservation
                if policy != .immediate {
                    let start = ProcessInfo.processInfo.systemUptime
                    guard var request = PreviewTapRequest(keyboardAt: start,
                                                          binding: binding, ignoring: ignoring,
                                                          sourceContext: sourceContext) else {
                        throw PreviewSampleClient.unavailable
                    }
                    if policy.demand != .full { request.searchReceipt = true }
                    let selection = try prepared.selectTap(request)
                    result = try self.parallelPreviewObservation(selection, prepared: prepared,
                        context: request.context, device: identity.device,
                        demand: policy.demand)
                } else {
                    result = try AXPObservation.capture(
                        device: identity.device, generation: identity.generation, axFirst: axFirst,
                        overlapTransition: overlapEditor,
                        read: self.accessibilityRead(device: identity.device, deadline: deadline),
                        screenshot: { try prepared.observationFrame(binding, deadline: deadline) },
                        checkCancellation: { try self.cancellation.check() })
                }
                let checked = try result.validatingTextOptions(options)
                try prepared.verifyObservation(binding, frame: result, deadline: deadline)
                guard self.tapWarmup?.frameForTap()?.state === prepared.state else {
                    throw PreviewSampleClient.unavailable
                }
                return checked
            }, native: native,
            checkCancellation: { try self.cancellation.check() },
            invalidate: {
                if let prepared { self.tapWarmup?.invalidate(prepared, rediscover: self.adaptiveExecution) }
            })
    }
}

enum NativeStandaloneObservation {
    // A failed preview and its AX read are discarded together. A native fallback obtains both anew.
    static func capture<Binding>(
        bind: () throws -> Binding?, preview: (Binding) throws -> CapturedObservation,
        native: () throws -> CapturedObservation, checkCancellation: () throws -> Void,
        invalidate: () -> Void
    ) throws -> CapturedObservation {
        try checkCancellation()
        let binding: Binding?
        do { binding = try bind() } catch { return try fallback(error) }
        guard let binding else { return marked(try native(), attempted: false, fallback: false) }
        do {
            let result = try preview(binding)
            try checkCancellation()
            return marked(result, attempted: true, fallback: false)
        } catch { return try fallback(error) }

        func fallback(_ error: Error) throws -> CapturedObservation {
            try checkCancellation()
            invalidate()
            return marked(try native(), attempted: true, fallback: true,
                          reason: (error as? IPhoneUseError)?.code ?? "preview_sample_failed")
        }
    }

    private static func marked(_ image: CapturedObservation, attempted: Bool, fallback: Bool,
                               reason: String? = nil) -> CapturedObservation {
        var metadata = image.metadata
        var facts: [String: Any] = ["attempted": attempted, "fallback": fallback]
        facts["reason"] = reason
        if attempted && !fallback {
            let key = metadata["reviewLease"] == nil ? "verifiedPreviewGenerationAfterAX" : "verifiedPreviewGeneration"
            facts[key] = metadata["previewGeneration"]
        }
        metadata["standalonePreview"] = facts
        return CapturedObservation(nodes: image.nodes, metadata: metadata, screenshot: image.screenshot,
                                   validatedPixels: image.validatedPixels,
                                   axComparisonScreenshot: image.axComparisonScreenshot)
    }
}
