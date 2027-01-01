import Foundation
import IPhoneUseRunnerSupport

/// Immutable request for evidence following a single action. The plan has no input closure.
/// Standalone reads, target admission and the final verdict remain independent of this plan.
struct ActionObservationPlan {
    let operation: String
    let action: DeviceAction?
    let facts: [String: Any]?
    let preview: PreparedActionPreview?
    let source: ScreenContext?
    let options: NativeTextObservationOptions?
    let standard: Bool
    let editor: NativeTextResponder?

    func capture(using backend: SessionBackend) throws -> CapturedObservation {
        let native = backend as? AppleDeviceBackend
        let ignoring = action?.ignoredScreenRect ?? options?.ignoring
        // Home suspends the AX subscription. Only negotiate on the read side of a confirmed release.
        var warmup: AXPParallelRead?
        if action?.kind == "home", PreviewTapRequest.homeReleased(facts), let native {
            warmup = native.axpReader?.prewarmAfterHome(cancellation: native.cancellation)
        }
        defer { warmup?.cancel(); _ = warmup?.join() }
        if operation == "open", facts?["transportStatus"] as? String == "acknowledged",
           let native, native.adaptiveExecution {
            return try native.observeLaunch(facts?["bundleId"] as? String)
        }
        if let preview, let native {
            return try native.observePreviewAction(preview, actionResult: facts,
                                                    context: source, ignoring: action?.ignoredScreenRect)
        }
        if standard, action?.isKeyboardTextEdit == true, facts?["transportStatus"] as? String == "sent" {
            if let native, native.adaptiveExecution, let editor, canOverlapEdit {
                return try Self.observeInsertion(editor) {
                    try native.observeEdit(self.options, overlapping: $0)
                }
            }
            return try backend.observeAfterTextEdit(options)
        }
        if let native, ["text-prepare", "text-finish", "type", "press"].contains(operation) {
            let policy = keyboardPolicy(adaptive: native.adaptiveExecution)
            if let resultView = action?.resultView, policy == .visualChoice || policy == .searchResult {
                return try native.observeResult(resultView, source: source)
            }
            return try native.observeKeyboard(options: options, policy: policy, ignoring: ignoring,
                                              sourceContext: source, actionKind: action?.kind)
        }
        if operation == "text-finish" || action?.touchPaste == true {
            return try options.map { try backend.observeText($0) } ?? backend.observe()
        }
        return try backend.observeAfterAction(actionKind: action?.kind, textOptions: options,
                                              ignoring: ignoring, sourceContext: source)
    }
}

extension ActionObservationPlan {
    static func matchesExpectedText(_ expected: String?, in nodes: [AXNode]) -> Bool {
        guard let expected else { return true }
        guard let node = AXNode.keyboardFocus(in: nodes) else { return false }
        let state = node.attributes["textState"] as? String
        if expected.isEmpty { return state == "empty" }
        return state == "nonempty" && (node.value as? String)?.utf8.elementsEqual(expected.utf8) == true
    }

    // This is an observation of the whole value, not a HID acknowledgement
    // or proof that an edit was submitted, persisted, or caused by this action.
    func observedRequestedValue(in capture: CapturedObservation) -> Bool {
        guard standard, let action, action.kind == "type", !action.taskSearchSpelling,
              facts?["transportStatus"] as? String == "sent", facts?["keyboardReleaseQueued"] as? Bool == true,
              let editor, editor.sameEditor(as: NativeTextResponder(capture, use: .focusedEditor)),
              let text = action.fields["text"] as? String,
              let mode = action.fields["mode"] as? String, mode == "replace" || mode == "insert" else { return false }
        return Self.matchesExpectedText(text, in: capture.nodes)
    }

    // A committed task search has its own result observer. Composition keys,
    // ordinary Return and unfinished dispatch still use the normal sampling path.
    func keyboardPolicy(adaptive: Bool) -> KeyboardObservationPolicy {
        if operation == "text-finish" || action?.touchPaste == true { return .immediate }
        if standard, adaptive, operation == "press", action?.taskSearchReturn == true,
           options == nil, action?.ignoredScreenRect == nil, facts?["transportStatus"] as? String == "sent",
           facts?["keyboardReleaseQueued"] as? Bool == true {
            return action?.taskVisualChoice == true ? .visualChoice : .searchResult
        }
        return .settled
    }

    private var canOverlapEdit: Bool {
        guard operation == "type", (action?.expectedText ?? "").isEmpty, options == nil,
              facts?["keyboardReleaseQueued"] as? Bool == true,
              let check = facts?["textTargetValidation"] as? [String: Any],
              check["sameTextResponderConfirmed"] as? Bool == true, check["emptyInsertion"] as? Bool == true
        else { return false }
        return check["stage"] as? String == "before_input"
            || (check["stage"] as? String == "after_clipboard" && facts?["pasteShortcutQueued"] as? Bool == true)
    }

    static func observeInsertion(_ source: NativeTextResponder, read: (Bool) throws -> CapturedObservation)
        throws -> CapturedObservation {
        let first = try read(true)
        guard source.sameEditor(as: NativeTextResponder(first)),
              Self.matchesExpectedText("", in: first.nodes) else { return first }
        // A late empty receipt is a reason to read once, not evidence of a missed keystroke.
        let fresh = try read(false)
        var metadata = fresh.metadata
        metadata["editorObservationRefresh"] = "empty_after_release"
        return CapturedObservation(nodes: fresh.nodes, metadata: metadata, screenshot: fresh.screenshot,
                                   validatedPixels: fresh.validatedPixels, decodedInputImage: fresh.decodedInputImage,
                                   axComparisonScreenshot: fresh.axComparisonScreenshot)
    }
}
