import Foundation
import IPhoneUseRunnerSupport

extension AppleDeviceBackend {
    func observeStandalone() throws -> CapturedObservation {
        try observeWithPreview { try self.observe() }
    }

    func observeKeyboard(options: NativeTextObservationOptions?, settle: Bool, ignoring: ScreenRect?,
                         sourceContext: ScreenContext?, actionKind: String?) throws -> CapturedObservation {
        try observeWithPreview(options: options, settle: settle, ignoring: ignoring, sourceContext: sourceContext) {
            if settle {
                return try self.observeAfterAction(actionKind: actionKind, textOptions: options,
                                                    ignoring: ignoring, sourceContext: sourceContext)
            }
            return try options.map { try self.observeText($0) } ?? self.observe()
        }
    }

    func observeWithPreview(options: NativeTextObservationOptions? = nil, axFirst: Bool = false,
                            settle: Bool = false, ignoring: ScreenRect? = nil,
                            sourceContext: ScreenContext? = nil,
                            native: () throws -> CapturedObservation) throws -> CapturedObservation {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        // Only keyboard preparation can join a nearly ready warmup. A cold observe stays nonblocking.
        if settle, let tapWarmup {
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
                if settle {
                    guard let request = PreviewTapRequest(keyboardAt: ProcessInfo.processInfo.systemUptime,
                                                          binding: binding, ignoring: ignoring,
                                                          sourceContext: sourceContext) else {
                        throw PreviewSampleClient.unavailable
                    }
                    let selection = try prepared.selectTap(request)
                    result = try self.parallelPreviewObservation(selection, prepared: prepared,
                                                                 context: request.context, device: identity.device)
                } else {
                    result = try AXPObservation.capture(
                        device: identity.device, generation: identity.generation, axFirst: axFirst,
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
            invalidate: { if let prepared { self.tapWarmup?.invalidate(prepared) } })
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
            facts["verifiedPreviewGenerationAfterAX"] = metadata["previewGeneration"]
        }
        metadata["standalonePreview"] = facts
        return CapturedObservation(nodes: image.nodes, metadata: metadata, screenshot: image.screenshot,
                                   validatedPixels: image.validatedPixels,
                                   axComparisonScreenshot: image.axComparisonScreenshot)
    }
}
