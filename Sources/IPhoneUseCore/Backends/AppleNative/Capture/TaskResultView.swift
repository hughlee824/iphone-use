import Foundation
import IPhoneUseRunnerSupport

/// Private receipt for an already released search key. The next operation
/// determines whether this view needs any actionable AX data.
enum TaskResultView: Equatable {
    case choice(String)
    case controls

    /// A review only needs pixels. Live controls can be collected later,
    /// once the planner starts describing a step that uses them.
    func capture(pixels: () throws -> CapturedObservation,
                 controls: () throws -> CapturedObservation) throws -> CapturedObservation {
        switch self {
        case let .choice(lease):
            return try AppleDeviceBackend.visualFrame(pixels(), lease: lease, use: .review)
        case .controls:
            return try controls()
        }
    }
}

extension AppleDeviceBackend {
    func observeResult(_ view: TaskResultView, source: ScreenContext?) throws -> CapturedObservation {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        return try resultFrame(view, source: source, device: cli.device)
    }

    private func resultPixels(_ frame: CapturedObservation, source: ScreenContext?,
                              deadline: TimeInterval) throws -> CapturedObservation {
        guard let source, Self.bareResult(frame, on: source) else { return frame }
        // The existing single loading-page refresh is picture-only too.
        // Losing that optional sample cannot erase the first receipt.
        do {
            let later = try capture(textOptions: nil, budget: .init(
                requestDeadline: deadline, purpose: .observation))
            try cancellation.check()
            return later
        } catch {
            try cancellation.check()
            return frame
        }
    }

    private static func bareResult(_ frame: CapturedObservation, on source: ScreenContext) -> Bool {
        guard let image = try? ScreenImage(png: frame.screenshot),
              let body = try? TaskVision.bodySample(image, screen: source.screen) else { return false }
        return TaskVision.unpaintedResult(in: body)
    }

    private func resultFrame(_ view: TaskResultView, source: ScreenContext?, device: String) throws
        -> CapturedObservation {
        let start = ProcessInfo.processInfo.systemUptime
        let deadline = start + 30
        let prepared = tapWarmup?.frameForTap()
        let identity = (device: device, generation: generation)
        return try NativeStandaloneObservation.capture(
            bind: { try prepared?.observationBinding(identity: identity, deadline: deadline) },
            preview: { binding in
                guard let prepared,
                      let request = PreviewTapRequest(keyboardAt: start, binding: binding, ignoring: nil,
                                                      sourceContext: source, resultSurface: true)
                else { throw PreviewSampleClient.unavailable }
                let selection = try prepared.selectTap(request)
                // Export the pinned frame first. Losing a pin before export
                // no longer leaves an expensive tree to drain and discard.
                let image = try prepared.exportSettled(selection, context: request.context, identity: identity)
                try self.cancellation.check()
                let receipt = try view.capture(pixels: {
                    try self.resultPixels(image, source: request.context, deadline: deadline)
                }, controls: {
                    try prepared.verifyObservation(binding, frame: image, deadline: deadline)
                    return try self.captureAXP(selected: image, textOptions: nil, deadline: deadline,
                                               refreshAfterReconnect: true, demand: .navigation)
                })
                // Check ownership after any optional loading-page refresh.
                if receipt.metadata["previewGeneration"] != nil {
                    try prepared.verifyObservation(binding, frame: receipt, deadline: deadline)
                }
                guard self.tapWarmup?.frameForTap()?.state === prepared.state else {
                    throw PreviewSampleClient.unavailable
                }
                return receipt
            }, native: {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let frame = try view.capture(pixels: {
                    // A preview can be unavailable immediately. Schedule its
                    // replacement in the same transition window instead of
                    // sending pre-submit typeahead to the planner.
                    let remaining = PreviewTapRequest.tapFloor - elapsed
                    if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
                    try self.cancellation.check()
                    let image = try self.capture(textOptions: nil,
                        budget: NativeCaptureBudget(requestDeadline: deadline, purpose: .observation))
                    return try self.resultPixels(image, source: source, deadline: deadline)
                }, controls: {
                    try self.captureAXP(textOptions: nil, deadline: deadline, demand: .navigation)
                })
                try self.cancellation.check()
                return TaskNavigationFallback.sample(frame, elapsed: elapsed)
            }, checkCancellation: { try self.cancellation.check() },
            invalidate: {
                if let prepared { self.tapWarmup?.invalidate(prepared, rediscover: self.adaptiveExecution) }
            })
    }
}
