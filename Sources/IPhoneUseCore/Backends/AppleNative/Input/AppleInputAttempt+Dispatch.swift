import Foundation
import CoreGraphics
import AppleNativeBridge

extension AppleInputAttempt {

    func dispatch(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        var result: [String: Any]
        if let textInput {
            result = try dispatchText(textInput)
        } else if pressing {
            guard let name = action.fields["key"] as? String, let key = NativePressKey(rawValue: name) else {
                throw IPhoneUseError("invalid_key", "Unknown native keyboard key")
            }
            result = try hid.press(key) { try backend.checkInputCanContinue() }
        } else if action.kind == "double-tap" {
            let point = try NativeCoordinateMapper.map(
                target.geometry!.start, screen: screenContext.screen, rotation: rotation)
            result = try hid.doubleTap(point, onContact: onInputStarted) {
                try backend.checkInputCanContinue()
            }
        } else if let pinch {
            result = try hid.pinch(pinch, onContact: onInputStarted) { try backend.checkInputCanContinue() }
        } else if let swipe {
            result = try hid.swipe(swipe, onContact: onInputStarted) { try backend.checkInputCanContinue() }
        } else {
            let point = try NativeCoordinateMapper.map(
                target.geometry!.start, screen: screenContext.screen, rotation: rotation)
            result = try hid.tap(
                point, hold: action.fields["duration"] as? Double ?? 0.06, onContact: onInputStarted
            ) {
                try backend.checkInputCanContinue()
            }
        }
        return result
    }

    private func emitText(_ textInput: NativeTextInput) throws -> [String: Any] {
        func health() throws { try backend.checkInputCanContinue() }
        switch textInput {
        case .keyboard(let keys):
            return try hid.type(
                keys, mode: validatedValue(action.fields["mode"], as: String.self),
                composing: action.taskSearchSpelling, checkHealth: health)
        case .extensionInsert(let provider, let text):
            return try provider.insert(text, mode: validatedValue(action.fields["mode"], as: String.self),
                                       checkHealth: health)
        case .retype(let anchor):
            return try retype(anchor)
        case .composition(let plan):
            return try compose(plan)
        case .pasteboard:
            return try hid.paste(
                mode: validatedValue(action.fields["mode"], as: String.self), checkHealth: health)
        case .clear: return try hid.clearText(checkHealth: health)
        }
    }

    private func dispatchText(_ textInput: NativeTextInput) throws -> [String: Any] {
        var result: [String: Any]
        do {
            result = try emitText(textInput)
            switch textInput {
            case .composition, .extensionInsert, .retype: return result
            default: break
            }
            result["textInputMethod"] = textInput.usesPasteboard ? "apple-pasteboard-hid-paste" : "ascii-hid"
            if case .clear = textInput { result["textInputMethod"] = "hid-select-all-delete" }
            if textInput.usesPasteboard { result["pasteboard"] = backend.pasteboard!.status }
        } catch let error as IPhoneUseError
            where textInput.usesPasteboard && error.code == "native_keyboard_unavailable" {
            // The clipboard was staged before the final keyboard readiness check.
            throw ActionFailure(
                code: error.code, description: error.description, possiblyExecuted: false,
                requiresObservation: true,
                result: ["pasteShortcutQueued": false, "pasteboard": backend.pasteboard!.status])
        } catch let failure as ActionFailure {
            var facts = failure.result ?? [:]
            if textInput.usesPasteboard { facts["pasteboard"] = backend.pasteboard!.status }
            throw ActionFailure(
                code: failure.code, description: failure.description,
                possiblyExecuted: failure.possiblyExecuted,
                requiresObservation: failure.requiresObservation, result: facts)
        }
        return result
    }
}
