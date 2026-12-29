import Foundation

extension HostRequestExecution {
    func captureAfterAction() {
        guard config.backend == "apple-native" || action?.touchPaste == true,
              appAction || action != nil || operation == "text-finish" || operation == "text-prepare",
              response["outcome"] as? String != "not_dispatched" else { return }
        var result = response["result"] as? [String: Any] ?? [:]
        let plan = ActionObservationPlan(operation: operation, action: action, facts: result,
                                         preview: automaticPreview, source: postActionSourceContext,
                                         options: textObservationOptions, standard: config.backend == "apple-native",
                                         editor: sourceEditor)
        do {
            let (after, capture) = try engine.observe(afterAction: true) { try plan.capture(using: backend) }
            attach(after, capture: capture)
            result["afterObservationID"] = after["observation"]
            if plan.observedRequestedValue(in: capture) { result["observedEditorTextMatches"] = true }
            response["result"] = result
        } catch {
            recordCaptureFailure(error)
        }
    }

    private func attach(_ after: [String: Any], capture: CapturedObservation) {
        var observation: [String: Any] = ["ok": true, "result": after]
        if let stability = capture.stabilityReceipt {
            observation["stability"] = stability
            if stability["stable"] as? Bool != true {
                let reason = stability["reason"] as? String ?? "frame_stability_timeout"
                observation["warning"] =
                    "\(reason): inspect the latest screenshot and capture diagnostics; do not replay input"
            }
        }
        response["observation"] = observation
    }

    private func recordCaptureFailure(_ error: Error) {
        response["observation"] = ["ok": false, "error": String(describing: error)]
        if let failure = error as? IPhoneUseError {
            response["observation"] = [
                "ok": false, "error": failure.description,
                "errorCode": failure.code, "diagnostics": failure.diagnostics
            ]
        }
        if action?.touchPaste == true, response["outcome"] as? String == "prepared" {
            response["ok"] = false
            response["error"] = [
                "code": "touch_paste_observation_failed",
                "message":
                    "Clipboard staging completed but capture failed; observe before touching Paste. Do not stage again."
            ]
        }
        if operation == "text-prepare" {
            // Preparation completed, but there is no usable input baseline.
            response["ok"] = false
            response["error"] = [
                "code": "native_prepare_observation_failed",
                "message":
                    "Keyboard preparation completed but screenshot capture failed; observe before input: \(error)"
            ]
        }
    }
}
