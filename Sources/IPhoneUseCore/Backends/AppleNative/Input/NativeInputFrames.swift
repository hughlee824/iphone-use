import Foundation
import IPhoneUseRunnerSupport

// One input request keeps the source of the observation that authorized its target.
// A failed preview check must not switch to Apple PNG and continue the same input.
final class NativeInputFrames {
    struct Preview {
        let read: (Double) throws -> CapturedObservation
        let verify: (CapturedObservation, Double) throws -> Void
        var observationBinding: ((Double) throws -> PreviewObservationBinding)?
        var checkDisplay: (NativeCaptureBudget) throws -> Void = { _ in }
    }

    private let preview: Preview?
    private var last: (frame: CapturedObservation, budget: NativeCaptureBudget)?
    private(set) var reads = PreviewReads()

    // Count actual preview read attempts, separately from completed preflight checks.
    // A failed display check before reading pixels and a later lease verification are not frame reads.
    struct PreviewReads {
        var attempts = 0
        var failures = 0
        var idleReads = 0

        func record(in facts: inout [String: Any], since start: Self = .init()) {
            guard attempts > start.attempts else { return }
            facts["previewFrameReads"] = attempts - start.attempts
            facts["previewFrameReadFailures"] = failures - start.failures
            if idleReads > start.idleReads { facts["idlePreviewReused"] = true }
        }
    }

    // Already focused editors never need a coordinate frame or a live preview.
    init() { preview = nil }

    init(source: String?, prepare: () -> Preview?) throws {
        switch source {
        case "preview_decoded_frame":
            guard let prepared = prepare() else { throw Self.stale }
            preview = prepared
        case "instruments_screenshot", "coredevice_screenshot": preview = nil
        default: throw Self.stale
        }
    }

    static var stale: ActionFailure {
        ActionFailure(code: "stale_observation",
                      description: "The original capture source is unavailable; observe again",
                      possiblyExecuted: false, requiresObservation: true)
    }

    func capture(budget: NativeCaptureBudget, native: () throws -> CapturedObservation) throws -> CapturedObservation {
        guard let preview else { return try native() }
        last = nil
        try budget.beginValidation(source: "preview_frame_request")
        let frame: CapturedObservation
        do {
            try preview.checkDisplay(budget)
            reads.attempts += 1
            do { frame = try preview.read(budget.deadline) } catch {
                reads.failures += 1
                throw error
            }
        } catch {
            try budget.check()
            throw unavailable(error)
        }
        try budget.check()
        if frame.metadata["idleTapCheckedAt"] != nil { reads.idleReads += 1 }
        last = (frame, budget)
        return frame
    }

    // The AX worker pauses after collecting the tree and before rechecking the target.
    // The responder check must follow this request's frame acquisition or idle proof.
    func keyboardFocus(budget: NativeCaptureBudget, identity: (String, String),
                       read: (@escaping () throws -> Void) throws -> [String: Any],
                       checkCancellation: @escaping () throws -> Void) throws -> CapturedObservation {
        try checkCancellation()
        try budget.beginValidation(source: "preview_frame_request")
        let started = Date().timeIntervalSince1970
        var image: CapturedObservation?
        let payload = try Self.focusPayload({
            try read {
                try checkCancellation()
                guard image == nil else { throw Self.stale }
                image = try self.capture(budget: budget) { throw Self.stale }
            }
        }, checkCancellation: checkCancellation)
        try checkCancellation()
        guard let image, let cutoff = payload["focusCheckUptime"] as? Double, cutoff.isFinite,
            cutoff <= ProcessInfo.processInfo.systemUptime
        else { throw Self.stale }
        try checkLifetime(budget: budget, focusCutoff: cutoff)
        let reply = AXPParallelRead.Reply(startedAt: started, finishedAt: Date().timeIntervalSince1970,
                                          payload: .success(payload))
        return try AXPObservation.finishSelected(image, reply: reply, identity: identity,
            strategy: "preview_before_focus_check", checkCancellation: checkCancellation)
    }

    func verify(budget: NativeCaptureBudget) throws {
        guard let preview else { return }
        guard let last else { throw Self.stale }
        try budget.check()
        do {
            try preview.checkDisplay(budget)
            try preview.verify(last.frame, budget.deadline)
        } catch {
            try budget.check()
            throw unavailable(error)
        }
        try budget.check()
    }

    // The task resolved this gesture on the active observation. Consult the
    // live touch display and original preview owner without rereading pixels.
    func gestureDisplay(_ source: [String: Any], kind: String, budget: NativeCaptureBudget,
                        native: (NativeCaptureBudget) throws -> Void) throws -> [String: Any] {
        try budget.beginValidation(source: "\(kind)_display")
        if let preview {
            do {
                try preview.checkDisplay(budget)
                guard let current = try preview.observationBinding?(budget.deadline),
                      current.matches(source) else { throw Self.stale }
            } catch {
                try budget.check()
                throw unavailable(error)
            }
        } else {
            try native(budget)
        }
        try budget.check()
        return ["validationScope": "native_\(kind)_display", "accepted": true, "pixelComparison": false]
    }

    func checkLifetime(budget: NativeCaptureBudget) throws {
        try checkLifetime(budget: budget, focusCutoff: nil)
    }

    func checkLifetime(budget: NativeCaptureBudget, focusCutoff: Double?) throws {
        guard preview != nil else { return }
        try budget.check()
        guard let metadata = last?.frame.metadata, let first = metadata["captureStartedUptime"] as? Double,
            let completed = metadata["previewFrameCompletedUptime"] as? Double,
            first > 0, first <= completed
        else { throw Self.stale }
        let now = ProcessInfo.processInfo.systemUptime
        if let checked = metadata["idleTapCheckedAt"] as? Double {
            // Only an AX-bound focus tap can use an idle proof here. Never renew a
            // clipboard guard's age or move the original frame's acquisition time.
            guard let focusCutoff, let start = budget.validationStartedAt,
                completed <= checked, start <= checked, checked <= focusCutoff, checked <= now
            else { throw Self.stale }
            guard PreviewGuardProof.fresh(first: checked, completed: checked, now: now) else {
                throw unavailable(PreviewInputFailure.invalidated.error)
            }
        } else {
            guard completed <= (focusCutoff ?? now),
                PreviewGuardProof.fresh(first: first, completed: completed, now: now)
            else { throw Self.stale }
        }
    }

    // A rejected frame can itself become the next observation. Never publish stale ownership on this path either.
    func checkedRejection(_ failure: ActionFailure) -> ActionFailure {
        guard preview != nil, let rejected = failure.rejectedCapture else { return failure }
        if let last, last.frame.metadata["idleTapCheckedAt"] == nil,
            let id = last.frame.metadata["captureID"] as? String,
            rejected.metadata["captureID"] as? String == id,
            (try? verify(budget: last.budget)) != nil { return failure }
        return ActionFailure(code: failure.code, description: failure.description,
                             possiblyExecuted: failure.possiblyExecuted, requiresObservation: true,
                             result: failure.result)
    }

    private func unavailable(_ error: Error) -> Error {
        if let failure = error as? ActionFailure { return failure }
        if let failure = error as? IPhoneUseError, failure.code == "native_cancelled" { return failure }
        let reason = PreviewInputFailure.reason(for: error)
        return ActionFailure(code: "stale_observation",
                             description: "Preview input frame could not be verified: \(error)",
                             possiblyExecuted: false, requiresObservation: true,
                             result: reason.map { ["previewFrameFailureReason": $0] })
    }

    static func prepare(backend: AppleDeviceBackend, context: ScreenContext, source: [String: Any],
                        allowIdle: Bool = false) throws -> Self {
        try Self(source: source["captureSource"] as? String) {
            guard let cli = backend.cli, let prepared = backend.tapWarmup?.frameForTap(),
                source["previewGeneration"] as? String == prepared.state.generation else { return nil }
            let identity = (cli.device, backend.generation)
            func current() throws {
                try backend.cancellation.check()
                guard backend.cli?.device == identity.0, backend.generation == identity.1,
                    backend.tapWarmup?.frameForTap()?.state === prepared.state else { throw Self.stale }
            }
            let display = displayCheck(backend: backend, context: context, source: source)
            return Preview(read: { deadline in
                try current()
                return try prepared.guardFrame(context: context, source: source, identity: identity,
                                               deadline: deadline, allowIdle: allowIdle)
            }, verify: { frame, deadline in
                try current()
                try prepared.verifyGuardFrame(frame, deadline: deadline)
                try current()
            }, observationBinding: { deadline in
                try current()
                let binding = try prepared.observationBinding(identity: identity, deadline: deadline)
                try current()
                return binding
            }, checkDisplay: { budget in
                try current()
                try display(budget)
                try current()
            })
        }
    }

    // Keyboard focus and visual input share live lock/display validation, independently of frame ownership.
    static func displayCheck(backend: AppleDeviceBackend, context: ScreenContext, source: [String: Any])
        -> (NativeCaptureBudget) throws -> Void {
        let read = liveDisplay(backend: backend, source: source)
        return { budget in
            let live = try read(budget)
            guard Self.displayMatches(live, context: context, source: source) else { throw Self.stale }
        }
    }

    static func liveDisplay(backend: AppleDeviceBackend, source: [String: Any])
        -> (NativeCaptureBudget) throws -> NativeDisplay {
        guard let cli = backend.cli else { return { _ in throw Self.stale } }
        let worker = cli.nativeScreenshot?.worker
        let generation = worker?.inputStateGeneration
        var state = NativeInputState()
        return { budget in
            try backend.cancellation.check()
            guard backend.cli?.device == cli.device, cli.device == source["deviceID"] as? String,
                backend.generation == source["sessionGeneration"] as? String else { throw Self.stale }
            try budget.check()
            let live: NativeDisplay
            if let worker, let generation {
                guard worker.device == cli.device, cli.nativeScreenshot?.worker === worker else { throw Self.stale }
                let result = try worker.readInputState(generation: generation) {
                    backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= budget.deadline
                }
                live = try state.validate(result)
            } else {
                (live, _) = try NativeCaptureChecks.read { try cli.read($0, budget: budget) }
            }
            try budget.check()
            return live
        }
    }

    static func displayMatches(_ live: NativeDisplay, context: ScreenContext, source: [String: Any]) -> Bool {
        // Ask CoreDevice which touch display is active independently of the video stream.
        live.context.matches(context) && live.id == source["displayID"] as? UInt64
            && live.uniqueID == source["displayUniqueID"] as? String
            && live.rotation == source["displayRotation"] as? String
            && live.nativeRotation == source["nativeRotation"] as? String
            && live.scale == source["pointScale"] as? Double
            && live.pixelWidth == (source["screenshotWidth"] as? Int).map(Double.init)
            && live.pixelHeight == (source["screenshotHeight"] as? Int).map(Double.init)
    }

}
