import Foundation

extension AppleDeviceBackend {
    func controlStatus() -> NativeControlStatus {
        let state = hid?.state ?? .unprepared
        var control = NativeControlStatus.resolve(
            hid: state, media: [:], closing: cancellation.isCancelled,
            startupCode: controlErrorCode, startupError: controlError, requiresMedia: false)
        control.hidState = state
        return control
    }
    func recoveryStatus() throws -> [String: Any] {
        guard !stopped else { throw IPhoneUseError("backend_unavailable", "Native session closed") }
        return recoveryFields(controlStatus())
    }

    func recoveryFields(_ control: NativeControlStatus) -> [String: Any] {
        var facts = control.result
        facts["sessionClosing"] = cancellation.isCancelled
        return facts
    }

    func checkInputAvailability(budget: NativeCaptureBudget? = nil) throws {
        try cancellation.check()
        try budget?.check()
        // Input checks display identity and orientation independently of media health.
    }
    func checkInputCanContinue() throws { try cancellation.check() }
}
