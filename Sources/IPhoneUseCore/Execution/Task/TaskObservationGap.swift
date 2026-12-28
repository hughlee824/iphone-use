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
