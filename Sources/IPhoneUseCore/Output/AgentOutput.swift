import Foundation

/// An opt-in presentation of a completed CLI reply. Never performs device work.
public enum AgentOutput {
    public static func render(_ response: [String: Any]) -> [String: Any] {
        render(response, directory: FileManager.default.temporaryDirectory)
    }

    static func render(_ response: [String: Any], directory: URL) -> [String: Any] {
        do {
            // A unique private directory avoids sharing receipts across users or
            // following an existing path. Receipts outlive session disconnect.
            let folder = directory.appendingPathComponent("iphone-use-receipt-" + UUID().uuidString)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            let path = folder.appendingPathComponent("response.json")
            do {
                let data = try jsonData(response)
                guard
                    FileManager.default.createFile(
                        atPath: path.path, contents: data,
                        attributes: [.posixPermissions: 0o600])
                else {
                    throw IPhoneUseError("receipt_write_failed", "Could not save the complete response")
                }
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            var result = summarize(response)
            result["receipt"] = path.path
            return result
        } catch {
            // Output failure cannot replace an action's known or unknown outcome.
            var fallback = response
            fallback["agentOutputError"] = "Full response retained because receipt storage failed: \(error)"
            return fallback
        }
    }

    static func summarize(_ response: [String: Any]) -> [String: Any] {
        var result = response
        result.removeValue(forKey: "actionReceipts")
        var action = response["action"] as? [String: Any] ?? response
        var details = action["result"] as? [String: Any] ?? [:]
        let stages = preflightStages(details)
        details.removeValue(forKey: "preInputChecks")
        action["result"] = details
        let observation = response["observation"] as? [String: Any] ?? action["observation"] as? [String: Any]
        if response["action"] != nil {
            action.removeValue(forKey: "observation") // It is already in the envelope.
            result["action"] = action
        } else {
            result["result"] = details
        }
        var summary: [String: Any] = ["automaticReplayAllowed": false]
        summary["outcome"] = action["outcome"]
        summary["transportStatus"] = details["transportStatus"]
        summary["screenGuardPreparation"] = details["screenGuardPreparation"]
        summary["preflightStages"] = stages.isEmpty ? nil : stages
        if let guardValue = details["screenGuard"] as? [String: Any] {
            summary["comparison"] = comparison(guardValue)
        }
        addRecoveryHint(to: &summary, action: action, details: details)
        summary["preInputDeadlineExceeded"] = details["preInputDeadlineExceeded"]
        summary["pasteboard"] = details["pasteboard"]
        summary["pasteboardRestoreAcknowledged"] = details["pasteboardRestoreAcknowledged"]
        summary["pasteboardRestoreSkipped"] = details["pasteboardRestoreSkipped"]
        summary["pasteboardPolicy"] = details["pasteboardPolicy"]
        addNextStep(to: &summary, action: action, details: details, observation: observation)
        if details["controlAvailable"] as? Bool == false,
            let recovery = details["recovery"] as? [String: Any],
            let nextAction = recovery["nextAction"] as? String,
            nextAction == NativeRecovery.reconnectAndObserve.rawValue
                || details["phase"] as? String == "awaiting_touch_paste" {
            summary["nextStep"] = nextAction
            summary["recoveryHint"] = "Inspect any attached observation. "
                + (recovery["message"] as? String ?? "Reconnect and observe before new input.")
        }
        result["agentSummary"] = summary
        return result
    }

    private static func preflightStages(_ details: [String: Any]) -> [[String: Any]] {
        let checks = details["preInputChecks"] as? [[String: Any]] ?? []
        // Keep one final result per stage, rather than repeating media samples
        // and transport timings. Full diagnostics remain in the receipt.
        var stages: [[String: Any]] = []
        for check in checks {
            let stage = check["stage"] as? String ?? "unspecified"
            stages.removeAll { $0["stage"] as? String == stage }
            var entry = check.filter {
                [
                    "stage", "attempt", "inTime", "elapsedMs", "preparationMs", "validationAndCheckMs",
                    "captureError",
                    "captureDiagnostics", "phase"
                ].contains($0.key)
            }
            if let guardValue = check["screenGuard"] as? [String: Any] {
                entry["comparison"] = comparison(guardValue)
            }
            entry["recoveryTrigger"] = (check["orientationRecovery"] as? [String: Any])?["trigger"]
            stages.append(entry)
        }
        return stages
    }

    private static func addRecoveryHint(
        to summary: inout [String: Any], action: [String: Any], details: [String: Any]
    ) {
        let errorCode = (action["error"] as? [String: Any])?["code"] as? String
        let mismatches = (summary["comparison"] as? [String: Any])?["mismatches"] as? [String] ?? []
        if action["outcome"] as? String == "not_dispatched" {
            if ["dynamic_target_unusable", "dynamic_anchor_unusable"].contains(errorCode ?? "") {
                summary["recoveryHint"] =
                    """
                    Input was not sent: dynamic baseline preparation failed, before live screen comparison.\
                     Inspect screenGuardPreparation (component, rectangle in screen_points) and the current\
                     image. Check the dimensions of the image actually viewed, map its coordinates to screen\
                     points, and tightly bound the complete visible target or a separate recognizable page\
                     landmark. A local crop may help, but account for its origin and scale. Do not merely\
                     refresh the observation and reuse unchanged rectangles, run input probes, or loosen\
                     thresholds. Make at most one corrected attempt only with new visual evidence; otherwise\
                     report the blocker.
                    """
            } else if details["preInputDeadlineExceeded"] as? Bool == true
                || errorCode == "input_preflight_timeout" {
                summary["recoveryHint"] =
                    """
                    Input was not sent because execution-time validation exceeded its budget, not because the\
                     Agent took too long to think. Inspect the current observation and timing diagnostics; do\
                     not loop on an unchanged timeout.
                    """
            } else if ["stale_observation", "screen_changed"].contains(errorCode ?? ""), !mismatches.isEmpty {
                if (summary["comparison"] as? [String: Any])?["validationScope"] as? String
                    == "explicit_target_and_anchor" {
                    summary["recoveryHint"] =
                        """
                        Input was not sent because the dynamic target or page anchor did not match. Inspect\
                         the attached current image and dynamicMatches (target, anchor). Re-select tight\
                         bounds only if the same safe control and recognizable page landmark are visibly\
                         intact; otherwise re-plan or report the blocker. Do not loosen thresholds or repeat\
                         unchanged rectangles.
                        """
                } else {
                    summary["recoveryHint"] =
                        """
                        Input was not sent because the screen comparison failed. Inspect the attached current\
                         image; a new observation ID alone does not fix continuous motion. Only for a visually\
                         identified video, consider a coordinate tap with --dynamic-target and\
                         --dynamic-anchor for a visible safe control and a separate recognizable page landmark\
                         (target <=96x96 points, anchor <=256x96, non-overlapping, default thresholds, no\
                         ignore/protect options; not submissions, purchases or destructive actions).\
                         Alternatively, --ignore-rect may cover at most 25% of screen outside the gesture path\
                         and protected neighborhoods. If neither scoped method applies, re-plan or report the\
                         blocker; do not repeat the same failing strategy.
                        """
                }
            }
        }
    }
}

extension AgentOutput {
    private static func attachedEvidence(_ action: [String: Any], details: [String: Any],
                                         observation: [String: Any]?) -> String? {
        guard action["mode"] as? String == "standard", action["outcome"] as? String == "unknown",
              (action["error"] as? [String: Any])?["code"] as? String == "native_input_unacknowledged",
              details["transportStatus"] as? String == "sent",
              let id = details["afterObservationID"] as? String,
              id.range(of: #"^o[1-9][0-9]*\z"#, options: .regularExpression) != nil,
              observation?["phase"] == nil,
              observation?["ok"] as? Bool == true,
              let frame = observation?["result"] as? [String: Any], frame["refs"] as? String == "current",
              frame["observation"] as? String == id, (frame["screenshot"] as? String)?.isEmpty == false,
              (frame["text"] as? String)?.isEmpty == false else { return nil }
        let stable = (observation?["stability"] as? [String: Any])?["stable"] as? Bool
        if details["observedEditorTextMatches"] as? Bool == true, stable != false {
            return "The same focused editor in observation \(id) contains the exact requested text. "
                + "Check the attached image and AX. If clear, continue from this observation. "
                + "HID delivery is unacknowledged. Do not retry automatically. A new field can need the same text."
        }
        guard stable == true else { return nil }
        return "Inspect the attached post-input observation \(id) now. The effect is unconfirmed. "
            + "Observe again if the result or target is unclear, evidence conflicts, or a fresh read is required. "
            + "Do not retry automatically. Decide the next action from the current screen."
    }

    private static func addNextStep(
        to summary: inout [String: Any], action: [String: Any],
        details: [String: Any], observation: [String: Any]?
    ) {
        let stability = observation?["stability"] as? [String: Any]
        summary["postActionStability"] = stability
        if let stability, let hint = previewStabilityHint(stability) {
            summary["nextStep"] = "inspect_attached_observation"
            if summary["recoveryHint"] == nil { summary["recoveryHint"] = hint }
        } else if let before = stability?["beforeAX"] as? [String: Any], before["stable"] as? Bool == true,
            let change = stability?["axFrameChange"] as? [String: Any], change["status"] as? String == "changed" {
            summary["nextStep"] = "inspect_attached_observation"
            if summary["recoveryHint"] == nil {
                summary["recoveryHint"] = "Sampling settled before AX. Inspect the changed bounds and the task target. "
                    + "Observe again if the target, position or outcome is uncertain. Do not retry automatically."
            }
        } else if stability?["stable"] as? Bool == false {
            summary["nextStep"] = "inspect_unstable_observation_do_not_replay"
            if summary["recoveryHint"] == nil {
                summary["recoveryHint"] =
                    """
                    Visual stability was not confirmed; this does not mean input failed. Inspect it for the\
                     actual result. A separately requested observe captures a fresh read-only snapshot. Do not\
                     resend the preceding input or automatically repeat captures until the image settles.
                    """
            }
        } else if observation?["ok"] as? Bool == true {
            summary["nextStep"] = "inspect_attached_observation"
            summary["recoveryHint"] = summary["recoveryHint"]
                ?? attachedEvidence(action, details: details, observation: observation)
        } else if action["requiresObservation"] as? Bool == true
            || ["unknown", "completed"].contains(action["outcome"] as? String ?? "") {
            summary["nextStep"] = "observe_before_next_input"
        } else {
            summary["nextStep"] = "follow_error_and_reference_validity"
            if action["outcome"] as? String == "not_dispatched", details["phase"] as? String == "home_service_setup" {
                summary["recoveryHint"] = (details["recovery"] as? [String: Any])?["message"]
            }
        }
        if details["phase"] as? String == "awaiting_touch_paste" {
            summary["nextStep"] = "inspect_then_touch_paste_and_verify_before_text_finish"
            summary["textInserted"] = false
        }
    }

    private static func previewStabilityHint(_ stability: [String: Any]) -> String? {
        let sampled = stability["beforeAX"] as? [String: Any] ?? stability
        if sampled["reason"] as? String == "insufficient_capture_evidence" {
            return "Too few continuous preview frames to tell whether the screen was moving. "
                + "Inspect the attached observation. Observe again if the target or its position is unclear. "
                + "Do not retry automatically."
        }
        guard sampled["stableOutsideRegion"] as? Bool == true else { return nil }
        if stability["stableOutsideRegion"] as? Bool == true {
            return "The area outside dynamicRegionPoints settled before AX. Check the target against that box "
                + "and image. Observe again if the position or outcome is unclear. Do not retry automatically."
        }
        return "Only the area outside dynamicRegionPoints settled before AX. The newer frame did not confirm "
            + "that scope. Check axFrameChange and current target position. Do not retry automatically."
    }

    private static func comparison(_ check: [String: Any]) -> [String: Any] {
        var result = check.filter {
            [
                "accepted", "algorithm", "validationScope", "dynamicMatches", "screenChange",
                "maxScreenChange",
                "regionChanges",
                "maxRegionChange", "ignoredRect", "caretRect", "caretExclusionRect", "caretObservationID",
                "diagnosticOnlyGlobal", "diagnosticOnlyRegions"
            ].contains($0.key)
        }
        // In explicit dynamic scope, whole-screen motion is diagnostic only.
        // Match the guard's target/anchor decision instead of applying global thresholds again.
        if check["validationScope"] as? String == "explicit_target_and_anchor" {
            let matches = check["dynamicMatches"] as? [Bool]
            var reasons: [String] = []
            if let matches, matches.count == 2 {
                if !matches[0] { reasons.append("dynamic_target_changed") }
                if !matches[1] { reasons.append("dynamic_anchor_changed") }
            } else {
                reasons.append("dynamic_match_evidence_unavailable")
            }
            result["mismatches"] = reasons
            return result
        }
        let caret = check["fieldCaretMatch"] as? Bool == true
        let temporal = check["fieldTemporalMatch"] as? Bool == true
        let appearance = check["fieldAppearanceMatch"] as? Bool == true
        if let pixels = check["fieldPixelsMatch"] as? Bool {
            result["fieldMatch"] =
                caret
                ? "caret"
                : temporal ? "temporal" : (appearance ? "appearance" : (pixels ? "pixels" : "different"))
        }
        var reasons: [String] = []
        if check["diagnosticOnlyGlobal"] as? Bool != true,
            let change = check["screenChange"] as? Double, let limit = check["maxScreenChange"] as? Double,
            change > limit {
            reasons.append("screen_changed")
        }
        if !caret && !temporal && !appearance {
            if check["fieldPixelsMatch"] as? Bool == false { reasons.append("field_changed") }
            if let regions = check["regionChanges"] as? [Double],
                let limit = check["maxRegionChange"] as? Double,
                regions.enumerated().contains(where: {
                    !(check["diagnosticOnlyRegions"] as? [Int] ?? []).contains($0.offset) && $0.element > limit
                }) {
                reasons.append("protected_region_changed")
            }
        }
        result["mismatches"] = reasons
        return result
    }
}
