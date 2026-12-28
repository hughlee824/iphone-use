import IPhoneUseRunnerSupport
import Foundation

// Accessed only while holding SessionHost's serial device work queue.
final class HostRequestExecution {
    let host: SessionHost
    let diagnosticID: String
    let admission: HostRequest
    var response: [String: Any]
    var automaticPreview: PreparedActionPreview?
    var sourceEditor: NativeTextResponder?
    let engine: DeviceExecution
    var effective: Bool
    var textObservationOptions: NativeTextObservationOptions?
    var postActionSourceContext: ScreenContext?

    var request: [String: Any] { admission.request }
    var id: String { admission.id }
    var operation: String { admission.operation }
    var appAction: Bool { admission.appAction }
    var reference: ObservationReference? { admission.reference }
    var action: DeviceAction? { admission.action }
    var previewOptions: NativePreviewOptions { admission.previewOptions }
    var config: HostConfiguration { host.config }
    var backend: SessionBackend { host.backend }
    var observations: ObservationCache { host.observations }
    var touchPaste: TouchPasteSession { host.touchPaste }
    var paths: SessionPaths { host.paths }

    init(host: SessionHost, admission: HostRequest) {
        self.host = host
        self.admission = admission
        engine = DeviceExecution(observations: host.observations)
        diagnosticID = UUID(uuidString: admission.id)?.uuidString ?? UUID().uuidString
        response = ["id": admission.id, "session": host.config.session, "ok": true]
        effective = admission.appAction
        textObservationOptions = admission.textObservationOptions
    }

    func run() {
        let started = ProcessInfo.processInfo.systemUptime
        recordAdmission()
        let native = backend as? AppleDeviceBackend
        var guardPNG: Data?
        if host.diagnostics?.preferences.captureEvidence == true {
            native?.diagnosticGuardFrame = { guardPNG = $0 }
        }
        defer { native?.diagnosticGuardFrame = nil }
        do {
            try host.taskControl.admit(self)
            try checkPendingPaste()
            try dispatch()
        } catch {
            recordFailure(error)
        }
        captureAfterAction()
        attachBatchFrame()
        attachTaskFrame()
        enrichRecovery()
        host.taskControl.noteLoss(self)
        recordEvent(elapsedMs: (ProcessInfo.processInfo.systemUptime - started) * 1000, guardPNG: guardPNG)
    }

    func checkPendingPaste() throws {
        if action?.expectedText != nil, let status = (backend as? AppleDeviceBackend)?.pasteboard?.status,
            status["restorePending"] as? Bool == true || status["writeUncertain"] as? Bool == true {
            throw IPhoneUseError("native_pasteboard_pending", "Resolve the existing clipboard transaction first")
        }
        if touchPaste.pending,
            appAction || operation == "text-prepare" || ["focus", "clear", "type", "press"].contains(operation) {
            throw IPhoneUseError(
                "touch_paste_pending",
                "Inspect the pending touch-paste transaction and text-finish before another text or app action"
            )
        }
        if touchPaste.pending, ["tap", "double-tap", "long-press"].contains(operation) {
            try touchPaste.checkOwnership()
        }
    }
    private func dispatch() throws {
        let handlers: [String: () throws -> Void] = [
            "status": status,
            "apps": apps,
            "open": open,
            "terminate": appLifecycle,
            "relaunch": appLifecycle,
            "observe": observe,
            "inspect": inspect,
            "batch-inspect": inspectBatch,
            "preview-start": preview,
            "preview-stop": preview,
            "viewer-show": viewer,
            "viewer-hide": viewer,
            "record-start": startRecording,
            "record-stop": stopRecording,
            "text-prepare": prepareText,
            "text-finish": finishText,
            "tap": performAction,
            "double-tap": performAction,
            "long-press": performAction,
            "pinch": performAction,
            "swipe": performAction,
            "home": performAction,
            "focus": performAction,
            "clear": performAction,
            "type": performAction,
            "press": performAction
        ]
        try handlers[operation]?()
    }
}
