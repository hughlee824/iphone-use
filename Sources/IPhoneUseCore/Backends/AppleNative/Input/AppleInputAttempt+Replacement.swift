import Foundation
import AppleNativeBridge

extension AppleInputAttempt {
    func replaceValue(_ text: String, anchor: TextInputPlanner.Retype) throws -> Bool {
        guard let editor = keyboardEditor, let ownership = backend.deviceLock,
              let device = backend.cli?.device else { return false }
        let request = NativeTextReplacement(device: device, pid: editor.pid, objectID: editor.objectID,
                                            text: text, offset: anchor.range.location)
        let progress = request.send(ownership: ownership) { backend.cancellation.isCancelled }
        return try NativeTextReplacement.selected(progress)
    }

    func retype(_ anchor: TextInputPlanner.Retype) throws -> [String: Any] {
        do {
            var keys = anchor.character == "\n" ? [NativePressKey.returnKey.usages] :
                try NativeKeyboard.keys(for: String(anchor.character), mode: "insert")
            if anchor.moveToEnd { keys += try NativeKeyboard.editingKeys(mode: "append") }
            var facts = try hid.type(keys, separatorAfter: keyboardSession?.separatorAfter ?? 0) {
                try backend.checkInputCanContinue()
            }
            facts["textInputMethod"] = "ax-retype-hid"
            facts["textMode"] = "replace"
            facts["charactersQueued"] = 1
            facts["axValueSent"] = true
            facts["axSelectionSent"] = true
            facts["moveToEndQueued"] = anchor.moveToEnd
            facts["undoScope"] = "replacement_character"
            return facts
        } catch {
            throw NativeTextReplacement.interrupted(.selectionSent, underlying: error as? ActionFailure)
        }
    }
}

extension NativeTextReplacement {
    static func selected(_ progress: ASAXEditState) throws -> Bool {
        switch progress {
        case .unavailable: return false
        case .selectionSent: return true
        default: throw interrupted(progress)
        }
    }

    static func interrupted(_ progress: ASAXEditState, underlying: ActionFailure? = nil) -> ActionFailure {
        var facts = underlying?.result ?? [:]
        facts["textInputMethod"] = "ax-retype-hid"
        facts["textMode"] = "replace"
        facts["transportStatus"] = "uncertain"
        facts["axValueSent"] = progress == .valueSent || progress == .selectionSent
        facts["axSelectionSent"] = progress == .selectionSent
        facts["writeUncertain"] = true
        return ActionFailure(code: "native_input_uncertain",
                             description: "Replacement may have been delivered. Inspect the editor without replay.",
                             possiblyExecuted: true, requiresObservation: true, result: facts)
    }
}
