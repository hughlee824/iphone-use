import Foundation
import IPhoneUseRunnerSupport

extension AppleDeviceBackend {
    func observeStandalone() throws -> CapturedObservation {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        let prepared = tapWarmup?.frameForTap()
        let identity = (device: cli.device, generation: generation)
        return try NativeStandaloneObservation.capture(
            bind: { try prepared?.observationBinding(identity: identity, deadline: deadline) },
            preview: { binding in
                guard let prepared else { throw PreviewSampleClient.unavailable }
                let result = try AXPObservation.capture(
                    device: identity.device, generation: identity.generation,
                    read: self.accessibilityRead(device: identity.device, deadline: deadline),
                    screenshot: { try prepared.observationFrame(binding, deadline: deadline) },
                    checkCancellation: { try self.cancellation.check() })
                try prepared.verifyObservation(binding, frame: result, deadline: deadline)
                guard self.tapWarmup?.frameForTap()?.state === prepared.state else {
                    throw PreviewSampleClient.unavailable
                }
                return result
            }, native: { try self.captureAXP(textOptions: nil, deadline: deadline) },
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
