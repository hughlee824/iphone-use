import Foundation

extension BatchExecution {
    /// Resolve a batch address on the current frame using the object from
    /// the caller's observation. Never reinterpret an old eN as a new one.
    private func reference(_ field: String, in source: BatchFrame, current: BatchFrame) throws -> String {
        if current.observation == source.observation { return field }
        guard let identity = source.elements.first(where: { $0.ref == field })?.identity,
              let live = current.elements.first(where: { $0.identity == identity }) else {
            throw IPhoneUseError("batch_field_changed", "The current observation has no address for \(field)")
        }
        return live.ref
    }

    func execute(_ step: BatchPlan.Step, from frame: BatchFrame, origin: BatchFrame) throws -> BatchFrame {
        switch step {
        case let .edit(field, mode, text):
            let ref = try reference(field, in: origin, current: frame)
            let fields: Reply = ["reference": "\(frame.observation):\(ref)", "mode": mode, "text": text]
            let next = try dispatch("type", fields, from: frame)
            guard let paste = steps.last?["pasteboard"] as? Reply else { return next }
            guard let receipt = KeyboardPasteReceipt(paste, source: frame.observation) else {
                throw IPhoneUseError("batch_clipboard_uncertain", "Inspect the clipboard transaction")
            }
            guard let token = receipt.finishTransaction else { return next }
            return try dispatch("text-finish", ["reference": next.observation, "transaction": token], from: next)
        case let .tap(point, until):
            let next = try dispatch("tap", ["reference": frame.observation, "x": point.x, "y": point.y],
                                    from: frame)
            return try until.map { try wait($0, from: next) } ?? next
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
