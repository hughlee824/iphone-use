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
            try dispatch()
        } catch {
            recordFailure(error)
        }
        captureAfterAction()
        if let hid = native?.hid, let hint = hid.clippedEdit {
            let explicitText = operation == "type" && !NativeTextInput.automatic(action?.fields ?? [:])
            if appAction || operation == "home" || explicitText
                || observations.entries.last?.id != observations.currentID
                || observations.entries.last.map({ hint.matches($0.capture) }) != true {
                hid.clippedEdit = nil
            }
        }
        attachBatchFrame()
        attachTaskFrame()
        enrichRecovery()
        host.taskControl.noteLoss(self)
        recordEvent(elapsedMs: (ProcessInfo.processInfo.systemUptime - started) * 1000, guardPNG: guardPNG)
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
