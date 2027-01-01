import Foundation

extension TaskFrame {
    /// A screenshot returned by the input guard has no new controls. A root
    /// that changed during AX traversal supplies none either. Neither case
    /// establishes that we can keep acting in the previous application.
    enum MissingTree: String, Codable {
        case guardImage, changingRoot, unavailableCandidates

        init?(metadata: TaskReply) {
            guard metadata["sourceBundleId"] == nil, metadata["axApplicationBundleId"] == nil,
                  metadata["readingLease"] == nil else { return nil }
            let status = metadata["axStatus"] as? String
            let diagnostics = metadata["axReadDiagnostics"] as? TaskReply
            let failure = diagnostics?["firstFailure"] as? TaskReply
            if status == "unavailable", metadata["axScope"] as? String == "application",
               metadata["axErrorCode"] as? String == "observation_service_failed",
               let stage = failure?["stage"] as? String {
                switch stage {
                case "ax.root_after": self = .changingRoot
                case "ax.candidates", "ax.candidate_visibility", "ax.keyboard_visibility":
                    self = .unavailableCandidates
                default: return nil
                }
            } else if status == nil || status == "unavailable", metadata["axScope"] == nil,
                      metadata["snapshotSource"] == nil, metadata["axErrorCode"] == nil {
                self = .guardImage
            } else { return nil }
        }
    }

    func permitsReadback(in app: String?, afterRefusal: Bool) -> Bool {
        guard let app, !app.isEmpty, bundle == nil, !visual, !interrupted, partial, elements.isEmpty,
              reportedForeground == nil || reportedForeground == app else { return false }
        return missingTree == .changingRoot || missingTree == .unavailableCandidates
            || (afterRefusal && missingTree == .guardImage)
    }
}

extension TaskExecution {
    /// The host explicitly failed to capture the post-action page. A
    /// transport timeout or an inconsistent observation ID is a different
    /// failure and cannot be repaired by substituting a screenshot.
    func canRecoverCapture(after operation: String) -> Bool {
        guard controller != nil, latest?["ok"] as? Bool == false, latest?["error"] is String,
              latest?["result"] == nil, lastFacts["afterObservationID"] == nil,
              lastFacts["controlAvailable"] as? Bool == true, lastFacts["sessionClosing"] as? Bool == false,
              lastFacts["cleanup"] == nil, lastFacts["writeUncertain"] as? Bool != true,
              lastFacts["focusTapQueued"] as? Bool != true else { return false }
        switch operation {
        case "text-finish": return lastFacts["pasteboardRestoreAcknowledged"] as? Bool == true
        case "task-open": return lastFacts["transportStatus"] as? String == "acknowledged"
        case "type" where controller?.entry == .delegated &&
            (trace.last?["error"] as? TaskReply)?["code"] as? String == "native_ime_selection":
            // Read the editor only. The original dispatch is still unresolved.
            return lastFacts["keyboardReleaseQueued"] as? Bool == true && lastFacts["pasteboard"] == nil
        case "tap", "swipe", "press", "type":
            let release = operation == "tap" || operation == "swipe" ? "contactReleaseQueued" : "keyboardReleaseQueued"
            return lastFacts["transportStatus"] as? String == "sent" && lastFacts[release] as? Bool == true
        default: return false
        }
    }

    /// A launch acknowledgement is not evidence that the foreground tree
    /// has arrived. Only read again, never issue a second launch.
    func destination(of opened: TaskPage, from origin: TaskPage, expected: String) throws -> TaskPage {
        var page = opened
        let reads = controller != nil ? 2 : 1
        for attempt in 0...reads {
            let frame = page.frame
            guard !frame.interrupted, !frame.visual, !expected.isEmpty else { break }
            if frame.bundle == expected { return page }
            if frame.hasScreen(for: expected), frame.missingTree != .changingRoot || attempt > 0 {
                _ = try page.png()
                return page
            }
            guard attempt < reads, !frame.hasKeys else { break }
            let prior = frame.bundle == origin.frame.bundle && frame.bundle != nil
            let missing = frame.bundle == nil && frame.elements.isEmpty &&
                (frame.reportedForeground == nil || frame.reportedForeground == expected)
            guard (attempt == 0 && (prior || missing)) ||
                    frame.permitsReadback(in: expected, afterRefusal: false) else { break }
            page = try refresh(page)
        }
        throw Self.noScope
    }
}
