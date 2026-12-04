import Foundation
import IPhoneUseRunnerSupport

struct NativeKeyboardAttachment {
    let responder: NativeTextResponder
    let fieldGuard: NativeTextFieldGuard
    private let aboveKeyboard: ScreenGuard?

    init?(source: CapturedObservation, field: ScreenRect?, guard original: ScreenGuard,
          fieldGuard: NativeTextFieldGuard?) throws {
        guard let responder = NativeTextResponder(source),
            original.context.screen.cgRect.contains(responder.field.cgRect) else { return nil }
        // CLI rectangles can be rounded outward to whole screen points.
        if let field {
            let observed = responder.field.cgRect, supplied = field.cgRect
            guard supplied.contains(observed), supplied.width - observed.width < 2,
                supplied.height - observed.height < 2 else { return nil }
        }
        self.responder = responder
        if let field, let fieldGuard, field == original.regions.first?.rect {
            self.fieldGuard = fieldGuard
        } else {
            self.fieldGuard = try NativeTextFieldGuard(png: source.screenshot, context: original.context,
                                                      field: responder.field)
        }
        let screen = original.context.screen.cgRect
        if let keyboard = Self.dockedKeyboard(in: source, screen: screen),
            responder.field.cgRect.maxY <= keyboard.minY, original.ignoredRect == nil {
            let upper = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: keyboard.minY - screen.minY)
            aboveKeyboard = try ScreenGuard(png: source.screenshot, context: original.context,
                                            rects: [ScreenRect(upper)], policy: original.policy)
        } else { aboveKeyboard = nil }
    }

    func confirm(_ frame: CapturedObservation) throws {
        guard NativeTextResponder(frame) == responder else {
            throw ActionFailure(code: "native_keyboard_focus_unverified",
                                description: "Keyboard attachment requires the same focused text field",
                                possiblyExecuted: false, requiresObservation: true, rejectedCapture: frame)
        }
    }

    // Read-only samples share the first preflight deadline. AX may already report the
    // keyboard hidden while the paired screenshot still shows the dismissal animation.
    func settledFrame(original: ScreenGuard, capture: () throws -> CapturedObservation) throws -> CapturedObservation {
        var frame = try capture()
        try confirm(frame)
        guard aboveKeyboard != nil else { return frame }
        for _ in 0..<3 {
            let previous = try ScreenGuard(png: frame.screenshot, context: original.context,
                                           rects: [original.context.screen], policy: original.policy)
            frame = try capture()
            try confirm(frame)
            if try previous.check(image: ScreenImage(png: frame.screenshot), context: original.context).globalAccepted {
                return frame
            }
        }
        throw ActionFailure(code: "screen_changed", description: "Keyboard attachment did not settle before input",
                            possiblyExecuted: false, requiresObservation: true, rejectedCapture: frame)
    }

    func afterRegistration(_ frame: CapturedObservation, original: ScreenGuard) throws -> ScreenGuard {
        // Permit only the disappearance of a previously observed docked software keyboard.
        // The caller still compares the original field pixels, device, display, source and orientation.
        guard let aboveKeyboard, let raw = frame.metadata["screenContext"] as? [String: Any] else { return original }
        let context = try JSONDecoder().decode(ScreenContext.self, from: jsonData(raw))
        guard original.context.matches(context), !frame.nodes.contains(where: {
            $0.role == "keyboard" && (NativeTextResponder.rect($0)?.intersects(context.screen.cgRect) ?? true)
        }) else { return original }
        let image = try ScreenImage(png: frame.screenshot)
        let upper = try aboveKeyboard.check(image: image, context: context)
        guard upper.regionChanges.count == 1, upper.regionChanges[0] <= original.policy.maxScreenChange else {
            return original
        }
        return try ScreenGuard(png: frame.screenshot, context: context, rects: original.regions.map(\.rect),
                               policy: original.policy)
    }

    private static func dockedKeyboard(in source: CapturedObservation, screen: CGRect) -> CGRect? {
        let keyboards = source.nodes.filter { $0.role == "keyboard" }
        guard keyboards.count == 1, let node = keyboards.first, let keys = NativeTextResponder.rect(node),
            screen.contains(keys) else { return nil }
        var parent = node.parent
        while let index = parent, index >= 0, index < node.index, index < source.nodes.count {
            let ancestor = source.nodes[index]
            if let attrs = ancestor.attributes["nativeAttributes"] as? [String: Any],
                attrs["5003"] as? String == "UIInputSetHostView", let host = NativeTextResponder.rect(ancestor),
                host.minX == screen.minX, host.width == screen.width, host.maxY == screen.maxY,
                host.minY >= screen.midY, host.contains(keys) { return host }
            guard let next = ancestor.parent, next < index else { return nil }
            parent = next
        }
        return nil
    }
}

extension AppleInputAttempt {
    func prepareKeyboardForInput() throws {
        if validatesTextResponder {
            _ = try backend.prepareText()
            return
        }
        let screenGuard = try requireVisualGuard()
        try screenGuard.validate()
        guard screenGuard.regions.map(\.rect) == [action.textRegion ?? screenGuard.context.screen] else {
            throw ScreenGuard.Failure.invalidGuard
        }
        // Reuse the selected keyboard, then validate the current field before any key.
        let firstType = textInput != nil && hid.registeredKeyboard != nil && !hid.keyboardReady
        _ = try backend.prepareText()
        if firstType {
            guard let source = target.textSource,
                let binding = try NativeKeyboardAttachment(source: source, field: action.textRegion,
                                                           guard: screenGuard, fieldGuard: target.textFieldGuard)
            else {
                throw ActionFailure(code: "native_keyboard_focus_unverified",
                                    description: "Inspect the focused field after keyboard registration",
                                    possiblyExecuted: false, requiresObservation: true)
            }
            attachment = binding
        }
    }

    func attachmentFrame(stage: String, budget: NativeCaptureBudget) throws -> CapturedObservation? {
        guard let attachment else { return nil }
        let capture = { try self.keyboardFocusFrame(budget) }
        if stage == "after_clipboard" {
            let frame = try capture()
            try attachment.confirm(frame)
            return frame
        }
        let screenGuard = try requireVisualGuard()
        let frame = try attachment.settledFrame(original: screenGuard, capture: capture)
        visualGuard = try attachment.afterRegistration(frame, original: screenGuard)
        return frame
    }
}

extension NativeInputFrames {
    // Lazy keyboard registration releases the host's preview even if an independent viewer remains.
    static func checkKeyboardHandoff(source: String?, keyboardAction: Bool,
                                     registrationWillReleasePreview: Bool) throws {
        guard source == "preview_decoded_frame", keyboardAction, registrationWillReleasePreview else { return }
        throw ActionFailure(code: "stale_observation",
            description: "Run text-prepare, then use its fresh observation before choosing the text action",
            possiblyExecuted: false, requiresObservation: true,
            result: ["keyboardPreparationRequired": true, "focusTapQueued": false, "inputReportsSent": 0])
    }
}
