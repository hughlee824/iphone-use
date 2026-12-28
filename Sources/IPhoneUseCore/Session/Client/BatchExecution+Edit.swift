import Foundation

extension BatchExecution {
    private struct BoundEdit {
        let identity: String
        let edit: BatchPlan.Edit

        init(_ edit: BatchPlan.Edit, in frame: BatchFrame) throws {
            guard let field = frame.elements.first(where: { $0.ref == edit.field }),
                ["text_field", "search_field", "text_view"].contains(field.role),
                let identity = field.identity else { throw Self.mismatch }
            self.identity = identity
            self.edit = edit
            _ = try target(in: frame)
        }

        static var mismatch: IPhoneUseError {
            IPhoneUseError("batch_field_changed", "Expected the same visible native editor with its original value")
        }

        func target(in frame: BatchFrame) throws -> String {
            let field = try resolve(in: frame)
            // An unfocused field may expose only a placeholder. An empty 'before'
            // always selects insert and requires live, focused textState=empty
            // before a key, selection or paste can be sent.
            guard (!field.focused && edit.before.isEmpty)
                    || field.value?.utf8.elementsEqual(edit.before.utf8) == true else { throw Self.mismatch }
            return "\(frame.observation):\(field.ref)"
        }

        func stillOriginal(in frame: BatchFrame) throws -> Bool {
            let field = try resolve(in: frame)
            return field.focused && field.value?.utf8.elementsEqual(edit.before.utf8) == true
        }

        func verify(in frame: BatchFrame, focused: Bool) throws {
            let field = try resolve(in: frame)
            guard frame.stable, !focused || field.focused, field.value?.utf8.elementsEqual(edit.text.utf8) == true
            else { throw IPhoneUseError("batch_value_unconfirmed", "Verify the field and any pending clipboard") }
        }

        private func resolve(in frame: BatchFrame) throws -> BatchElement {
            let matches = frame.elements.filter { $0.identity == identity }
            guard matches.count == 1, let target = matches.first,
                  let bounds = target.rect, frame.screen.cgRect.contains(bounds.cgRect) else { throw Self.mismatch }
            return target
        }
    }

    func edit(_ edits: [BatchPlan.Edit], in frame: BatchFrame) throws {
        let targets = try edits.map { try BoundEdit($0, in: frame) }
        guard Set(targets.map(\.identity)).count == targets.count else { throw BatchPlan.invalid }
        var current = frame
        for target in targets {
            let fields: Reply = [
                "reference": try target.target(in: current), "mode": target.edit.mode,
                "text": target.edit.text, "expectedText": target.edit.before
            ]
            let source = current.observation
            current = try dispatch("type", fields, from: current)
            // A keyboard release can precede UI publication. Re-read once only when
            // the exact original value is still present. Never replay the edit.
            if let result = receipts.last?["result"] as? Reply,
               result["keyboardReleaseQueued"] as? Bool == true, try target.stillOriginal(in: current) {
                current = try refresh(after: current)
            }
            try target.verify(in: current, focused: true)
            if let paste = steps.last?["pasteboard"] as? Reply {
                guard paste["restorePending"] as? Bool == true, paste["writeUncertain"] as? Bool == false,
                    paste["ownershipConfirmed"] as? Bool == true, paste["sourceObservationID"] as? String == source,
                    let token = paste["transactionID"] as? String, UUID(uuidString: token) != nil else {
                    throw IPhoneUseError("batch_clipboard_uncertain", "Inspect the clipboard transaction")
                }
                current = try dispatch("text-finish", ["reference": current.observation, "transaction": token],
                                       from: current)
                try target.verify(in: current, focused: true)
            }
            for previous in targets.prefix(completed) { try previous.verify(in: current, focused: false) }
            completed += 1
        }
    }
}
