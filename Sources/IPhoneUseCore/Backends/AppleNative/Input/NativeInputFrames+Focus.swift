import Foundation

extension NativeInputFrames {
    // A failed AX read may retire the lease that identified the editor. Even before a
    // focus tap, the host must invalidate that observation instead of restoring it.
    static func focusPayload(_ read: () throws -> [String: Any],
                             checkCancellation: () throws -> Void) throws -> [String: Any] {
        do {
            return try read()
        } catch {
            try checkCancellation()
            if let error = error as? IPhoneUseError, error.code == "native_cancelled" { throw error }
            if let failure = error as? ActionFailure {
                if failure.requiresObservation { throw failure }
                throw ActionFailure(code: failure.code, description: failure.description,
                                    possiblyExecuted: failure.possiblyExecuted, requiresObservation: true,
                                    result: failure.result)
            }
            throw ActionFailure(code: "native_keyboard_focus_unverified",
                                description: "Could not verify the focused editor. Observe again before input.",
                                possiblyExecuted: false, requiresObservation: true)
        }
    }
}
