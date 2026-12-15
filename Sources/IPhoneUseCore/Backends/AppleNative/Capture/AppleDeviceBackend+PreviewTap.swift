import Foundation
import IPhoneUseRunnerSupport

extension AppleDeviceBackend {
    func observePreviewAction(_ prepared: PreparedActionPreview, actionResult: [String: Any]?,
                              context: ScreenContext?, ignoring: ScreenRect?) throws -> CapturedObservation {
        var failure = "preview_unavailable"
        if let context, let device = cli?.device,
            let request = PreviewTapRequest(actionResult: actionResult, rotation: prepared.rotation,
                                            context: context, ignoring: ignoring,
                                            kind: prepared.kind, protectedBounds: prepared.protectedBounds) {
            do {
                let diagnostics = prepared.kind == .home ? NativePostActionDiagnostics.fromEnvironment() : nil
                let selected = try prepared.frame.selectTap(request)
                diagnostics?.stability = selected.stability
                let started = ProcessInfo.processInfo.systemUptime
                let frame = try parallelPreviewObservation(selected, prepared: prepared.frame, context: context,
                                                           device: device)
                guard prepared.kind == .home else { return frame }
                return try Self.finishHomePreview(frame, guardLease: prepared.homeGuardLease,
                    diagnostics: diagnostics, started: started, checkCancellation: cancellation.check)
            } catch {
                try cancellation.check()
                failure = (error as? IPhoneUseError)?.code ?? "preview_sample_failed"
                tapWarmup?.invalidate(prepared.frame)
            }
        } else if prepared.kind == .home, let reason = actionResult?["previewFrameFailureReason"] as? String,
            let baselineFailure = PreviewInputFailure(rawValue: reason) {
            failure = baselineFailure.rawValue
        }
        let native = try observeAfterAction(actionKind: prepared.kind.rawValue, textOptions: nil, ignoring: ignoring,
                                           sourceContext: context)
        return defaultPreviewResult(native, samples: [], failure: failure)
    }

    // A rejected preview leaves no trace. Native fallback owns its own diagnostics.
    static func finishHomePreview(_ frame: CapturedObservation, guardLease: String?,
                                  diagnostics: NativePostActionDiagnostics?, started: TimeInterval,
                                  checkCancellation: () throws -> Void) throws -> CapturedObservation {
        guard let guardLease, !guardLease.isEmpty, frame.metadata["previewGuardLease"] as? String == guardLease
        else { throw PreviewSampleClient.unavailable }
        guard let diagnostics else { return frame }
        diagnostics.record(frame, phase: "finalObservation", started: started)
        let result = diagnostics.complete(frame)
        // The session can close while the optional PNG and manifest are being written.
        try checkCancellation()
        return result
    }

    func parallelPreviewObservation(_ selection: PreviewTapSelection, prepared: PreparedPreviewFrame,
                                    context: ScreenContext, device: String) throws -> CapturedObservation {
        let result = try AXPObservation.captureParallelSelected(device: device, generation: generation,
            read: accessibilityRead(device: device, deadline: selection.decision + 30), export: {
                try prepared.exportTap(selection, context: context, identity: (device, self.generation))
            }, checkCancellation: { try self.cancellation.check() })
        try prepared.verifyPublication(of: result, sample: selection.sample)
        try cancellation.check()
        return defaultPreviewResult(result, samples: selection.completed, decision: selection.decision,
                                    checkedGeneration: prepared.state.generation)
    }

    private func defaultPreviewResult(_ frame: CapturedObservation, samples: [Double],
                                      decision: Double? = nil, checkedGeneration: String? = nil,
                                      failure: String? = nil) -> CapturedObservation {
        var metadata = frame.metadata
        var facts: [String: Any] = ["fallback": failure != nil, "previewSamples": samples.count,
                                    "sampleCompletedUptimes": samples]
        facts["verifiedPreviewGenerationAfterAX"] = checkedGeneration
        if checkedGeneration != nil { facts["previewOwnershipCheckedUptime"] = ProcessInfo.processInfo.systemUptime }
        facts["reason"] = failure
        facts["decisionUptime"] = decision
        metadata["previewTap"] = facts
        return CapturedObservation(nodes: frame.nodes, metadata: metadata, screenshot: frame.screenshot,
            validatedPixels: frame.validatedPixels, axComparisonScreenshot: frame.axComparisonScreenshot)
    }
}
