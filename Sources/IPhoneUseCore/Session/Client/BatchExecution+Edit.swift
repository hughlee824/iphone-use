import Foundation

extension BatchExecution {
    /// Resolve a batch address on the current frame using the object from
    /// the caller's observation. Never reinterpret an old eN as a new one.
    private func reference(_ target: String, in source: BatchFrame, current: BatchFrame) throws -> String {
        if current.observation == source.observation { return target }
        guard let identity = source.elements.first(where: { $0.ref == target })?.identity,
              let live = current.elements.first(where: { $0.identity == identity }) else {
            throw IPhoneUseError("batch_target_changed", "The current observation has no address for \(target)")
        }
        return live.ref
    }

    private func tapFields(_ touch: BatchPlan.Touch, from frame: BatchFrame, origin: BatchFrame) throws -> Reply {
        switch touch {
        case .element(let target):
            let ref = try reference(target, in: origin, current: frame)
            return ["reference": frame.observation + ":" + ref]
        case .point(let point):
            return ["reference": frame.observation, "x": point.x, "y": point.y]
        }
    }

    func execute(_ step: BatchPlan.Step, next: BatchPlan.Step?,
                 from frame: BatchFrame, origin: BatchFrame) throws -> BatchFrame {
        switch step {
        case .observe: return try refresh(after: frame, explicit: true)
        case let .command(command):
            var fields = command.fields
            fields["reference"] = frame.observation
            let next = try dispatch(command.operation.rawValue, fields, from: frame)
            guard let paste = steps.last?["pasteboard"] as? Reply else { return next }
            guard let receipt = KeyboardPasteReceipt(paste, source: frame.observation) else {
                throw IPhoneUseError("batch_clipboard_uncertain", "Inspect the clipboard transaction")
            }
            guard let token = receipt.finishTransaction else { return next }
            return try dispatch("text-finish", ["reference": next.observation, "transaction": token], from: next)
        case let .tap(touch, until):
            var fields = try tapFields(touch, from: frame, origin: origin)
            // The next keyboard action needs the new observation, never the list of touch targets.
            if until == nil, case .command(let action) = next, action.operation.keyboard {
                fields["batchKeyboardNext"] = true
            }
            let tapped = try dispatch("tap", fields, from: frame)
            return try until.map { try wait($0, from: tapped) } ?? tapped
        case .wait(let label):
            return try wait(label, from: frame)
        case let .find(container, label):
            let ref = try reference(container, in: origin, current: frame)
            var find = BatchFind(container: ref, label: label)
            var current = frame
            while let fields = try find.next(in: current) {
                current = try dispatch("swipe", fields, from: current)
            }
            return current
        }
    }
}
