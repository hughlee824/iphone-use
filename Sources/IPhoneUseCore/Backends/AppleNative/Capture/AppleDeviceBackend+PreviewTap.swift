import Foundation
import IPhoneUseRunnerSupport

extension AppleDeviceBackend {
    func observePreviewAction(_ prepared: PreparedActionPreview, actionResult: [String: Any]?,
                              context: ScreenContext?, ignoring: ScreenRect?) throws -> CapturedObservation {
        var failure = "preview_unavailable"
        var samples: [Double] = []
        let began = ProcessInfo.processInfo.systemUptime
        if let context, let device = cli?.device,
            var request = PreviewTapRequest(actionResult: actionResult, rotation: prepared.rotation,
                                            context: context, ignoring: ignoring,
                                            kind: prepared.kind, protectedBounds: prepared.protectedBounds,
                                            reading: adaptiveExecution && prepared.demand == .reading) {
            do {
                let diagnostics = prepared.kind == .home ? NativePostActionDiagnostics.fromEnvironment() : nil
                prepared.configure(&request, adaptive: adaptiveExecution)
                let selected = try prepared.frame.selectTap(request)
                if request.reading == true, selected.needsReadingRecovery(for: prepared.demand) {
                    // Motion alone does not invalidate a healthy preview or its ownership.
                    failure = "reading_in_motion"
                    samples = selected.completed
                } else {
                    diagnostics?.stability = selected.stability
                    let started = ProcessInfo.processInfo.systemUptime
                    let frame = try previewReceipt(selected, plan: prepared, context: context, device: device)
                    guard prepared.kind == .home else { return frame }
                    return try Self.finishHomePreview(frame, guardLease: prepared.homeGuardLease,
                        diagnostics: diagnostics, started: started, checkCancellation: cancellation.check)
                }
            } catch {
                try cancellation.check()
                failure = (error as? IPhoneUseError)?.code ?? "preview_sample_failed"
                tapWarmup?.invalidate(prepared.frame, rediscover: adaptiveExecution)
            }
        } else if prepared.kind == .home, let reason = actionResult?["previewFrameFailureReason"] as? String,
            let baselineFailure = PreviewInputFailure(rawValue: reason) {
            failure = baselineFailure.rawValue
        }
        try cancellation.check()
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        if adaptiveExecution, let demand = prepared.fallbackDemand(after: elapsed, failure: failure) {
            let fallback = try TaskNavigationFallback.capture(elapsed: elapsed) {
                try self.captureAXP(textOptions: nil, deadline: ProcessInfo.processInfo.systemUptime + 30,
                                    demand: demand)
            }
            try cancellation.check()
            if let fallback { return defaultPreviewResult(fallback, samples: [], failure: failure) }
        }
        let native = try observeNativeAction(actionKind: prepared.kind.rawValue, textOptions: nil, ignoring: ignoring,
                                             sourceContext: context, demand: prepared.demand)
        return defaultPreviewResult(native, samples: samples, failure: failure)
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
                                    context: ScreenContext, device: String,
                                    demand: AXDemand = .full) throws -> CapturedObservation {
        let result = try AXPObservation.captureParallelSelected(device: device, generation: generation,
            read: accessibilityRead(device: device, deadline: selection.decision + 30, demand: demand), export: {
                if self.adaptiveExecution, demand != .full, selection.canExportDirectly() {
                    return try prepared.exportSettled(selection, context: context, identity: (device, self.generation))
                }
                return try prepared.exportTap(selection, context: context, identity: (device, self.generation))
            }, checkCancellation: { try self.cancellation.check() })
        try prepared.verifyPublication(of: result, sample: selection.sample)
        guard tapWarmup?.frameForTap()?.state === prepared.state else { throw PreviewSampleClient.unavailable }
        try cancellation.check()
        return defaultPreviewResult(result, samples: selection.completed, decision: selection.decision,
                                    checkedGeneration: prepared.state.generation)
    }

    func defaultPreviewResult(_ frame: CapturedObservation, samples: [Double],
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
