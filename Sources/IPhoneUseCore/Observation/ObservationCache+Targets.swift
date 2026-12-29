import IPhoneUseRunnerSupport
import Foundation
import CoreGraphics

extension ObservationCache {

    func resolveTarget(for action: DeviceAction, readingLease: String? = nil) throws -> ObservedTarget {
        let reference = action.reference
        guard let entry = entries.first(where: { $0.inputID == reference.observation }), currentID == entry.id
        else {
            throw IPhoneUseError("stale_reference", "Observe again before using this reference for an action")
        }
        if let lease = entry.capture.metadata["readingLease"] as? String {
            guard lease == readingLease, action.kind == "swipe", action.usesDefaultSwipeMotion else {
                throw IPhoneUseError("task_read_only", "Observe again before using a reading frame outside its plan")
            }
        }
        if action.kind == "home" {
            // Home is bound to this session, with no pixel or element target.
            return ObservedTarget(context: entry.capture.metadata, path: [])
        }
        if entry.capture.metadata["backend"] as? String == "apple-native" {
            guard action.protectedReferences.isEmpty else {
                throw IPhoneUseError("native_action_unsupported", "Standard AX references are for inspect only")
            }
            if action.kind == "type" || (action.kind == "press" && action.reference.node == nil) {
                return try textTarget(action, entry: entry)
            }
            guard ["tap", "double-tap", "long-press", "pinch", "swipe"].contains(action.kind),
                action.coordinate
            else {
                throw IPhoneUseError(
                    "native_action_unsupported",
                    "Use tap or swipe oN with native screenshot screen-point coordinates")
            }
            return try nativeCoordinate(action, capture: entry.capture, reading: readingLease != nil)
        }
        guard let scope = entry.capture.metadata["scope"] as? String,
            ["app", "appAlert", "systemAlert"].contains(scope),
            !entry.capture.nodes.isEmpty
        else { throw IPhoneUseError("target_context_unknown", "Observe a known app or alert before acting") }
        if action.coordinate && ["tap", "double-tap", "long-press", "pinch", "swipe"].contains(action.kind) {
            return try coordinateTarget(for: action, capture: entry.capture)
        }
        return try accessibilityTarget(action, entry: entry)
    }

    private func nativeCoordinate(_ action: DeviceAction, capture: CapturedObservation,
                                  reading: Bool) throws -> ObservedTarget {
        var target = try coordinateTarget(for: action, capture: capture)
        guard action.kind == "swipe", let gesture = target.gesture else { return target }
        let vertical = NativeScrollNoise.eligible(action, gesture)
        target.readingMotion = reading && vertical
        target.delegatedSwipe = reading && action.taskReadingScroll && NativeScrollNoise.defaultSwipe(action, gesture)
        if target.delegatedSwipe { return target }
        target.readingSurface = vertical && NativeScrollNoise.reading(capture, at: gesture.start)
        if reading { target.gallerySurface = NativeGallerySurface(capture, action: action, gesture: gesture) }
        return target
    }

    private func coordinateTarget(for action: DeviceAction, capture: CapturedObservation) throws
        -> ObservedTarget {
        guard let rawContext = capture.metadata["screenContext"] as? [String: Any],
            let context = try? JSONDecoder().decode(ScreenContext.self, from: jsonData(rawContext)),
            context.valid
        else {
            throw ActionFailure(
                code: "target_context_unknown",
                description: "Observe again with a current Runner before using guarded coordinates",
                possiblyExecuted: false, requiresObservation: true)
        }
        let (start, end) = try gesturePoints(action, context: context)
        guard context.scope.cgRect.contains(start), end.map({ context.scope.cgRect.contains($0) }) ?? true
        else {
            throw IPhoneUseError(
                "invalid_screen_point", "Gesture coordinates must stay inside the observed app or alert")
        }
        if let pinch = action.pinchMotion {
            guard
                (pinch.points(center: start, ending: false) + pinch.points(center: start, ending: true))
                    .allSatisfy({ $0.x.isFinite && $0.y.isFinite && context.scope.cgRect.contains($0) })
            else {
                throw IPhoneUseError(
                    "invalid_screen_point", "Both pinch paths must stay inside the observed scope")
            }
        }
        var rects =
            action.pinchMotion?.regions(center: start, screen: context.screen.cgRect)
            ?? CoordinateGesture.actionRegions(start: start, end: end, screen: context.screen.cgRect)
        rects += try action.protectedReferences.map { ScreenRect(try visibleRect($0, context: context)) }
        let guardValue = try gestureGuard(action, capture: capture, context: context, rects: rects)
        var motion = action.swipeMotion
        if action.usesDefaultSwipeMotion, capture.metadata["backend"] as? String == "apple-native", let end {
            motion = NativeSwipePlan.defaultMotion(from: start, to: end, screenGuard: guardValue)
        }
        let gesture = CoordinateGesture(
            start: start, end: end, screenGuard: guardValue, motion: motion,
            pinch: action.pinchMotion)
        guard gesture.withinMotionBudget else {
            throw IPhoneUseError(
                "swipe_duration_exceeded",
                """
                Estimated swipe motion exceeds 10 seconds; use a shorter distance, faster velocity or shorter holds
                """)
        }
        try gesture.validate(kind: action.kind)
        let nativeTap = action.kind == "tap" && capture.metadata["backend"] as? String == "apple-native"
        return ObservedTarget(context: capture.metadata, path: [], gesture: gesture,
                              tapSource: nativeTap ? capture : nil)
    }
    private func textTarget(_ action: DeviceAction, entry: Entry) throws -> ObservedTarget {
        if action.kind == "type" {
            _ = try NativeTextInput(
                text: validatedValue(action.fields["text"], as: String.self),
                mode: validatedValue(action.fields["mode"], as: String.self),
                method: action.fields["textMethod"] as? String ?? "auto")
        }
        guard let raw = entry.capture.metadata["screenContext"] as? [String: Any] else {
            throw ScreenGuard.Failure.invalidGuard
        }
        let context = try JSONDecoder().decode(ScreenContext.self, from: jsonData(raw))
        let editor = try textEditor(for: action, entry: entry)
        if action.taskSearchCandidate != nil || action.toolbarSearchText != nil {
            guard let editor, editor == NativeTextResponder(entry.capture) else { throw TaskPlan.invalid }
            try projection(of: entry).bindSearchInput(action, editor: editor)
        }
        let alreadyFocused = editor.map {
            action.reference.node == nil || $0.sameEditor(as: NativeTextResponder(entry.capture))
        } ?? false
        var rect = action.textRegion ?? editor?.field ?? context.screen
        if alreadyFocused, let editor {
            guard let visible = editor.visibleField(on: context.screen) else { throw ScreenGuard.Failure.invalidGuard }
            rect = visible
        }
        // Native capture already checked these pixel dimensions against the display.
        // With an identified, focused editor there is no touch point to compare.
        if alreadyFocused, let editor,
            let width = entry.capture.metadata["screenshotWidth"] as? Int,
            let height = entry.capture.metadata["screenshotHeight"] as? Int {
            guard context.valid else { throw ScreenGuard.Failure.invalidGuard }
            try ScreenImage.validateMapping(width: width, height: height, to: context.screen)
            return ObservedTarget(context: entry.capture.metadata, path: [], textSource: entry.capture,
                                  textEditor: editor, focusedTextContext: context)
        }
        let guardValue = try ScreenGuard(
            png: entry.capture.screenshot, context: context, rects: [rect],
            policy: .init(), ignoring: action.ignoredScreenRect)
        // Unscoped Backspace retains its visual guard when the source has no unique AX responder.
        let needsFieldGuard = action.textRegion != nil || (action.kind == "press" && editor == nil)
        let fieldGuard = needsFieldGuard ? try NativeTextFieldGuard(
            png: entry.capture.screenshot, context: context, field: action.textRegion ?? context.screen) : nil
        let caret = try action.caretRegion.map {
            guard let fieldGuard else { throw ScreenGuard.Failure.invalidGuard }
            return try NativeBoundCaretGuard(field: fieldGuard, caret: $0, observationID: entry.id)
        }
        return ObservedTarget(
            context: entry.capture.metadata, path: [], textGuard: guardValue, textFieldGuard: fieldGuard,
            textCaretGuard: caret, textSource: action.kind == "type" ? entry.capture : nil, textEditor: editor)
    }

    private func textEditor(for action: DeviceAction, entry: Entry) throws -> NativeTextResponder? {
        let capture = entry.capture
        if action.searchSubmission {
            if action.taskSearchReturn, let field = try projection(of: entry).toolbarReturn,
               let editor = NativeTextResponder(capture), editor.role == field.role, editor.field.matches(field.rect),
               let text = action.expectedText, field.value?.utf8.elementsEqual(text.utf8) == true {
                return editor
            }
            guard let editor = NativeTextResponder(capture), editor.role == "search_field",
                  BatchFrame.matchesExpectedText(action.expectedText, in: capture.nodes) else {
                throw IPhoneUseError("task_search_unavailable", "A focused, exact search field is required")
            }
            return editor
        }
        guard action.isKeyboardTextEdit, action.textRegion == nil else { return nil }
        if action.kind == "type", let rotation = capture.metadata["displayRotation"] as? String,
            ["rot90", "rot270"].contains(rotation) {
            throw ActionFailure(
                code: "native_keyboard_focus_unverified",
                description: """
                Landscape AX focus is unavailable. Run text-prepare, observe and confirm the focused field, \
                then use type oN --field-rect x,y,width,height with the full field bounds.
                """, possiblyExecuted: false, requiresObservation: true)
        }
        if action.reference.node != nil {
            let selected = try resolveCurrent(action.reference)
            guard let editor = NativeTextResponder(capture, selecting: selected) else {
                throw IPhoneUseError("native_action_unsupported", "Select a uniquely identified native text editor")
            }
            return editor
        }
        // Only an observation-level, nonempty insert may use a repeated responder.
        // DeviceAction has already validated the text and excluded touch-paste.
        if action.kind == "type", action.fields["mode"] as? String == "insert",
            let editor = NativeTextResponder.focusedInsert(capture) {
            return editor
        }
        let use: NativeTextResponder.Use = action.insertsAtFocus ? .focusedEditor
            : (action.kind == "type" ? .keyboardSetup : .target)
        let editor = NativeTextResponder(capture, use: use)
        // An identified but unusable focus must not downgrade Backspace to a screenshot comparison.
        if editor == nil, capture.nodes.filter({ $0.attributes["keyboardFocus"] as? Bool == true }).count == 1 {
            throw ActionFailure(code: "native_keyboard_focus_unverified",
                                description: "Observe a visible, usable focused editor before keyboard input",
                                possiblyExecuted: false, requiresObservation: true)
        }
        return editor
    }

    private func accessibilityTarget(_ action: DeviceAction, entry: Entry) throws -> ObservedTarget {
        var index = 0
        if !action.coordinate {
            let node = try resolveCurrent(action.reference)
            if ["focus", "clear", "type", "press"].contains(action.kind),
                !["text_field", "secure_text_field", "text_view", "search_field"].contains(node.role) {
                throw IPhoneUseError("not_text_input", "The reference must identify a text input")
            }
            if action.kind == "type", let text = action.fields["text"] as? String {
                if text.unicodeScalars.contains(where: { $0.value == 10 || $0.value == 13 }),
                    node.role != "text_view" {
                    throw IPhoneUseError(
                        "multiline_requires_text_view",
                        "Runner multiline text requires a text_view; use a separate press for Return")
                }
            }
            index = node.index
        }
        var path: [[String: Any]] = []
        while true {
            let node = entry.capture.nodes[index]
            var step = node.attributes
            step.removeValue(forKey: "index"); step.removeValue(forKey: "parent")
            step["childIndex"] =
                node.parent.map { parent in entry.capture.nodes[..<index].filter { $0.parent == parent }.count
                } ?? 0
            path.insert(step, at: 0)
            guard let parent = node.parent else { break }
            index = parent
        }
        return ObservedTarget(context: entry.capture.metadata, path: path)
    }
    private func visibleRect(_ reference: ObservationReference, context: ScreenContext) throws -> CGRect {
        let node = try resolveCurrent(reference)
        guard let raw = node.attributes["frame"] as? [String: Any],
            let rect = try? JSONDecoder().decode(ScreenRect.self, from: jsonData(raw)), rect.valid
        else {
            throw IPhoneUseError("invalid_target_frame", "The captured element has no usable bounds")
        }
        let visible = rect.cgRect.intersection(context.scope.cgRect)
        guard !visible.isNull, visible.width >= 1, visible.height >= 1 else {
            throw IPhoneUseError(
                "target_not_visible",
                "The captured element is outside the observed scope; no automatic scrolling")
        }
        return visible
    }

    private func gesturePoints(_ action: DeviceAction, context: ScreenContext) throws -> (CGPoint, CGPoint?) {
        let start: CGPoint
        var end: CGPoint?
        if action.coordinate {
            if ["tap", "double-tap", "long-press", "pinch"].contains(action.kind) {
                start = CGPoint(
                    x: validatedValue(action.fields["x"], as: Double.self),
                    y: validatedValue(action.fields["y"], as: Double.self))
            } else {
                start = CGPoint(
                    x: validatedValue(action.fields["fromX"], as: Double.self),
                    y: validatedValue(action.fields["fromY"], as: Double.self))
                end = CGPoint(
                    x: validatedValue(action.fields["toX"], as: Double.self),
                    y: validatedValue(action.fields["toY"], as: Double.self))
            }
        } else {
            guard try resolveCurrent(action.reference).enabled == true else {
                throw IPhoneUseError("target_disabled", "The observed element is disabled")
            }
            let rect = try visibleRect(action.reference, context: context)
            if ["tap", "double-tap", "long-press", "pinch"].contains(action.kind) {
                start = CGPoint(x: rect.midX, y: rect.midY)
            } else {
                let direction = validatedValue(action.fields["direction"], as: String.self)
                let vertical = ["up", "down"].contains(direction)
                let low = CGPoint(
                    x: vertical ? rect.midX : rect.minX + rect.width * 0.2,
                    y: vertical ? rect.minY + rect.height * 0.2 : rect.midY)
                let high = CGPoint(
                    x: vertical ? rect.midX : rect.minX + rect.width * 0.8,
                    y: vertical ? rect.minY + rect.height * 0.8 : rect.midY)
                start = ["up", "left"].contains(direction) ? high : low
                end = ["up", "left"].contains(direction) ? low : high
            }
        }
        return (start, end)
    }

    private func gestureGuard(
        _ action: DeviceAction, capture: CapturedObservation,
        context: ScreenContext, rects: [ScreenRect]
    ) throws -> ScreenGuard {
        let guardValue: ScreenGuard
        do {
            guardValue = try ScreenGuard(
                png: capture.screenshot, context: context, rects: rects, policy: action.guardPolicy,
                ignoring: action.ignoredScreenRect, dynamicRects: action.dynamicRects)
        } catch let failure as ScreenGuard.DynamicBaselineFailure {
            throw ActionFailure(
                code: failure.code, description: failure.message,
                possiblyExecuted: false, requiresObservation: true,
                result: ["screenGuardPreparation": failure.diagnostics])
        } catch {
            throw ActionFailure(
                code: (error as? ScreenGuard.Failure)?.rawValue ?? "screen_guard_unavailable",
                description: action.ignoredScreenRect == nil
                    ? "Cannot prepare a screen guard from this observation; observe again"
                    : """
                    Ignored rectangle must be inside this screenshot, cover at most 25%, and not overlap any\
                     protected touch, path or context region
                    """,
                possiblyExecuted: false, requiresObservation: true)
        }
        return guardValue
    }
}
