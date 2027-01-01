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
            if action.kind == "type" || action.kind == "press" {
                return try textTarget(action, entry: entry)
            }
            guard action.isNativeGesture else {
                throw IPhoneUseError("runner_action_required", "Focus and selection clearing require Runner")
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
        var target = try coordinateTarget(for: action, capture: capture, native: true)
        guard action.kind == "swipe", let geometry = target.geometry else { return target }
        target.readingMotion = reading && geometry.isReadingMotion(action)
        return target
    }

    private func coordinateTarget(for action: DeviceAction, capture: CapturedObservation,
                                  native: Bool = false) throws
        -> ObservedTarget {
        guard let rawContext = capture.metadata["screenContext"] as? [String: Any],
            let captured = try? JSONDecoder().decode(ScreenContext.self, from: jsonData(rawContext)),
            captured.valid
        else {
            throw ActionFailure(
                code: "target_context_unknown",
                description: "A current display is needed to address screen coordinates",
                possiblyExecuted: false, requiresObservation: true)
        }
        // On the native backend the HID display is addressable, including
        // system controls outside a reported application or modal rectangle.
        let context = native
            ? ScreenContext(screen: captured.screen, scope: captured.screen,
                            orientation: captured.orientation, keyboardCount: captured.keyboardCount)
            : captured
        let (start, end) = try gesturePoints(action, context: context)
        guard native || (context.scope.cgRect.contains(start) && end.map({ context.scope.cgRect.contains($0) }) ?? true)
        else {
            throw IPhoneUseError(
                "invalid_screen_point", "Gesture coordinates must stay inside the observed app or alert")
        }
        if !native, let pinch = action.pinchMotion {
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
        rects += try action.protectedReferences.map { ScreenRect(try visibleRect($0, in: context.scope.cgRect)) }
        if native && !action.requestsImageComparison {
            let path = try GestureGeometry(action: action, source: capture, context: context,
                                           start: start, end: end, regions: rects)
            return ObservedTarget(context: capture.metadata, path: [], directGesture: path)
        }
        return try guardedTarget(action, capture: capture, context: context, points: (start, end), rects: rects)
    }

    private func guardedTarget(_ action: DeviceAction, capture: CapturedObservation, context: ScreenContext,
                               points: (CGPoint, CGPoint?), rects: [ScreenRect]) throws -> ObservedTarget {
        let (start, end) = points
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
        return ObservedTarget(context: capture.metadata, path: [], gesture: gesture)
    }

    // A bare keyboard command addresses the system keyboard. AX may help choose
    // an input method, but an editor or an echoed value is not a prerequisite.
    private func textTarget(_ action: DeviceAction, entry: Entry) throws -> ObservedTarget {
        let capture = entry.capture
        guard let raw = capture.metadata["screenContext"] as? [String: Any] else {
            throw NativeInputFrames.stale
        }
        let context = try JSONDecoder().decode(ScreenContext.self, from: jsonData(raw))
        var target = ObservedTarget(context: capture.metadata, path: [], preparedText: try action.nativeTextPlan(),
                                    textSource: capture, keyboardContext: context)
        let focused = NativeTextResponder(capture, use: .focusedEditor)
        if action.reference.node != nil {
            // Resolve the exact reference the caller chose. Only a targeted edit
            // may need a focus tap. Never substitute another editor.
            let node = try resolveCurrent(action.reference)
            let selected = NativeTextResponder(capture, selecting: node)
            target.textEditor = selected
            if action.kind == "type", node.attributes["keyboardFocus"] as? Bool != true,
               selected?.sameEditor(as: focused) != true {
                let rect = try visibleRect(action.reference, in: context.screen.cgRect)
                target.focusPoint = CGPoint(x: rect.midX, y: rect.midY)
            }
        } else {
            target.textEditor = focused ?? NativeTextResponder.focusedInsert(capture)
        }
        if action.requestsImageComparison, let field = action.textRegion {
            target.textGuard = try ScreenGuard(png: capture.screenshot, context: context, rects: [field],
                                               policy: .init(), ignoring: action.ignoredScreenRect)
            let fieldGuard = try NativeTextFieldGuard(png: capture.screenshot, context: context, field: field)
            target.textFieldGuard = fieldGuard
            target.textCaretGuard = try action.caretRegion.map {
                try NativeBoundCaretGuard(field: fieldGuard, caret: $0, observationID: entry.id)
            }
        }
        return target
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
    private func visibleRect(_ reference: ObservationReference, in bounds: CGRect) throws -> CGRect {
        let node = try resolveCurrent(reference)
        guard let raw = node.attributes["frame"] as? [String: Any],
            let rect = try? JSONDecoder().decode(ScreenRect.self, from: jsonData(raw)), rect.valid
        else {
            throw IPhoneUseError("invalid_target_frame", "The captured element has no usable bounds")
        }
        let visible = rect.cgRect.intersection(bounds)
        guard !visible.isEmpty else {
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
            let rect = try visibleRect(action.reference, in: context.scope.cgRect)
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
