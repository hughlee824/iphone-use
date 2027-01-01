import IPhoneUseRunnerSupport
import Foundation

extension HostRequestExecution {
    func prepareText() throws {
        // Bind preparation to a fresh observation, even when the selected
        // keyboard is already ready. Preparation does not focus a field.
        effective = true
        response["result"] = try engine.dispatch { try backend.prepareText() }
        response["outcome"] = "completed"
        response["requiresObservation"] = true
    }

    func finishText() throws {
        let metadata = try observations.resolveTextConfirmation(
            reference!, nativeOnly: config.backend == "apple-native")
        if let raw = metadata["textObservationOptions"] as? [String: Any] {
            textObservationOptions = try JSONDecoder().decode(
                NativeTextObservationOptions.self, from: jsonData(raw))
        }
        let transaction = validatedValue(request["transaction"], as: String.self)
        let result: [String: Any]
        if touchPaste.owns(transaction) {
            result = try engine.dispatch {
                try touchPaste.finish(
                    transaction: transaction,
                    observedAt: validatedValue(metadata["hostStoredAtUptime"], as: Double.self))
            }
        } else {
            guard config.backend == "apple-native" else {
                throw IPhoneUseError(
                    "invalid_text_transaction",
                    "No matching touch-paste transaction exists in this Runner session")
            }
            result = try engine.dispatch { try backend.finishText(transaction: transaction, observation: metadata) }
        }
        response["result"] = result
        effective = true
        let finished = result["pasteboardRestoreAcknowledged"] as? Bool == true
        response["ok"] = finished
        response["outcome"] = finished ? "completed" : "unknown"
        response["requiresObservation"] = true
        if !finished {
            let direct = result["pasteboardPolicy"] as? String == NativeTextPasteboard.Policy.replace.rawValue
            response["error"] = [
                "code": direct ? "native_pasteboard_uncertain" : "native_pasteboard_restore_unconfirmed",
                "message": direct
                    ? "Clipboard write unconfirmed. Inspect clipboard status and close the session without replay."
                    : "Restoration unconfirmed. Inspect clipboard status and close the session without replay."
            ]
        }
    }

    func performAction() throws {
        if action!.touchPaste {
            _ = try observations.resolveTextConfirmation(action!.reference, nativeOnly: false)
            if config.backend == "apple-native",
                let pasteboard = try backend.status()["pasteboard"] as? [String: Any],
                pasteboard["restorePending"] as? Bool == true
                    || pasteboard["writeUncertain"] as? Bool == true {
                throw IPhoneUseError(
                    "native_pasteboard_pending",
                    "Finish the existing native clipboard transaction before touch-paste")
            }
            effective = true
            response["result"] = try engine.dispatch {
                try touchPaste.stage(validatedValue(action!.fields["text"], as: String.self),
                                     observation: action!.reference.observation)
            }
            response["outcome"] = "prepared"
            response["requiresObservation"] = true
            return
        }
        let target = try observations.resolveTarget(for: action!, readingLease: readingLease)
        try prepareActionPreview(target)
        sourceEditor = target.textEditor
        if ["type", "press"].contains(action!.kind), let field = action!.textRegion {
            textObservationOptions = NativeTextObservationOptions(
                field: field, ignoring: action!.ignoredScreenRect)
        }
        effective = true
        let previewGesture = NativePreviewGesture(
            action: action!, target: target,
            previewRotation: backend.previewGestureRotation)
        response["result"] = try engine.dispatch {
            try backend.perform(action!, target: target) { [backend] in
                // Only the backend can signal the actual dispatch boundary.
                if let gesture = previewGesture { backend.showPreviewGesture(gesture) }
            }
        }
        response["outcome"] = "completed"
        if config.backend == "apple-native",
            (response["result"] as? [String: Any])?["transportStatus"] as? String == "sent" {
            // RemoteXPC's send barrier is not a device execution acknowledgement.
            response["outcome"] = "unknown"
            response["ok"] = false
            response["requiresObservation"] = true
            response["error"] = [
                "code": "native_input_unacknowledged",
                "message":
                    "Input reports were queued; inspect the new screenshot to judge the result. Input was not replayed."
            ]
        }
    }

    private func prepareActionPreview(_ target: ObservedTarget) throws {
        if config.backend == "apple-native", let raw = target.context["screenContext"] as? [String: Any] {
            if action?.kind == "home" {
                // A missing transition reference only changes the post-action capture path.
                postActionSourceContext = try? JSONDecoder().decode(ScreenContext.self, from: jsonData(raw))
            } else {
                postActionSourceContext = try JSONDecoder().decode(ScreenContext.self, from: jsonData(raw))
            }
        }
        guard let kind = PreviewActionKind(rawValue: operation),
            kind == .home || target.geometry != nil,
            let warmup = (backend as? AppleDeviceBackend)?.tapWarmup else { return }
        let lease = target.context["previewGuardLease"] as? String
        if kind == .home {
            guard postActionSourceContext?.valid == true,
                target.context["captureSource"] as? String == "preview_decoded_frame",
                let lease, !lease.isEmpty else { return }
        }
        if let frame = warmup.frameForTap(), let rotation = target.context["displayRotation"] as? String,
            kind != .home || target.context["previewGeneration"] as? String == frame.state.generation {
            let bounds = target.geometry?.regions ?? []
            automaticPreview = PreparedActionPreview(frame: frame, rotation: rotation, kind: kind,
                                                      protectedBounds: bounds,
                                                      homeGuardLease: kind == .home ? lease : nil)
            if let action, kind != .home {
                automaticPreview?.demand = AXDemand.afterGesture(action, gesture: target.geometry,
                    requireFull: request["includeBatchFrame"] as? Bool == true && !batchKeyboardNext)
                automaticPreview?.taskNavigationReceipt = batchKeyboardNext
                    || (kind == .tap && target.directGesture != nil && action.taskGestureRequested)
                if automaticPreview?.demand == .reading, let readingLease {
                    // A final swipe needs current controls for the next caller.
                    // It can still use the same short sampling window as earlier swipes.
                    automaticPreview?.taskReading = target.directGesture != nil && action.taskGestureRequested
                    if request["visualReceipt"] as? Bool == true { automaticPreview?.readingLease = readingLease }
                }
            }
        }
        response["tapPreviewWarmup"] = warmup.reportedStatus
    }
}
