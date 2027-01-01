import Foundation
import IPhoneUseRunnerSupport

enum TaskVisualUse {
    case reading(quiet: Bool), opening, review

    // A keyboard appearing during navigation belongs to the thread.
    // Show the picture without creating a reading gesture lease.
    static func arrival(_ image: CapturedObservation, review: Bool) -> Self {
        review || TaskArrival.showsKeyboard(image) ? .review : .opening
    }
}

extension HostRequestExecution {
    // Resolve before observe retires the current entry. A cache miss
    // selects the normal observation path.
    var openingRead: (lease: String, source: TaskFrame)? {
        guard request["includeTaskFrame"] as? Bool == true,
              let lease = request["openingReadingLease"] as? String, UUID(uuidString: lease) != nil,
              let id = request["openingObservation"] as? String, observations.currentID == id,
              let entry = observations.entries.last, entry.id == id,
              let source = try? observations.projection(of: entry), source.bundle != nil,
              !source.hasKeys, !source.interrupted else { return nil }
        return (lease, source)
    }

    // A loading page may need newer pixels. Use the previous evidence
    // entry only to recover the lease. Nothing from it is actionable.
    var reviewRead: (lease: String, source: TaskFrame)? {
        guard request["includeTaskFrame"] as? Bool == true,
              let id = request["reviewObservation"] as? String, observations.currentID == id,
              let lease = request["taskReviewLease"] as? String,
              let entry = observations.entries.last, entry.id == id,
              entry.capture.metadata["reviewLease"] as? String == lease,
              let source = try? observations.projection(of: entry) else { return nil }
        return (lease, source)
    }

    var readingLease: String? {
        guard operation == "swipe", request["includeTaskFrame"] as? Bool == true,
              let value = request["readingLease"] as? String, UUID(uuidString: value) != nil else { return nil }
        return value
    }
}

extension AppleDeviceBackend {
    /// A read-only continuation can consume a settled video sample without a tree.
    /// Publish no previous AX data. A new decision must request its own live tree.
    func previewReceipt(_ selected: PreviewTapSelection, plan: PreparedActionPreview,
                        context: ScreenContext, device: String) throws -> CapturedObservation {
        let quiet = PreviewReadingWindow.qualifies(selected.stability, count: selected.completed.count)
        guard let lease = plan.readingLease, plan.kind == .swipe, plan.demand == .reading,
              adaptiveExecution, context.keyboardCount == 0,
              quiet || selected.stability["stable"] as? Bool == true else {
            let grouping = plan.kind == .tap && plan.taskNavigationReceipt && plan.demand == .receipt
            return try parallelPreviewObservation(selected, prepared: plan.frame, context: context,
                                                  device: device, demand: grouping ? .navigation : plan.demand)
        }
        let prepared = plan.frame
        let identity = (device, generation)
        if quiet && ProcessInfo.processInfo.systemUptime - selected.sample.completed > 0.25 {
            throw PreviewSampleClient.unavailable
        }
        let frame = try (quiet || selected.canExportDirectly())
            ? prepared.exportSettled(selected, context: context, identity: identity)
            : prepared.exportTap(selected, context: context, identity: identity)
        try prepared.verifyPublication(of: frame, sample: selected.sample)
        guard tapWarmup?.frameForTap()?.state === prepared.state else { throw PreviewSampleClient.unavailable }
        try cancellation.check()
        let image = try Self.readingImage(frame, lease: lease)
        return defaultPreviewResult(image, samples: selected.completed, decision: selected.decision,
                                    checkedGeneration: prepared.state.generation)
    }

    static func readingImage(_ frame: CapturedObservation, lease: String) throws -> CapturedObservation {
        let stability = frame.metadata["postActionStability"] as? TaskReply ?? [:]
        let quiet = PreviewReadingWindow.qualifies(stability, count: stability["samples"] as? Int ?? 0)
            && frame.validatedPixels?.hash == stability["frameHash"] as? String
        guard UUID(uuidString: lease) != nil, frame.nodes.isEmpty,
              frame.metadata["captureSource"] as? String == "preview_decoded_frame",
              let guardLease = frame.metadata["previewGuardLease"] as? String, !guardLease.isEmpty,
              quiet || frame.stabilityReceipt?["stable"] as? Bool == true else { throw PreviewSampleClient.unavailable }
        return visualFrame(frame, lease: lease, use: .reading(quiet: quiet))
    }

    /// Consume a newer sample on the same display. A review may use
    /// native pixels too, while a reading gesture needs a bound preview.
    func nextImage(after source: TaskFrame, lease: String) throws -> CapturedObservation {
        do {
            return try previewImage(after: source, lease: lease)
        } catch {
            try cancellation.check()
            guard source.visualReview == true else { throw error }
            let image = try capture()
            try cancellation.check()
            return Self.visualFrame(image, lease: lease, use: .review)
        }
    }

    private func previewImage(after source: TaskFrame, lease: String) throws -> CapturedObservation {
        try cancellation.check()
        guard let cli, let prepared = tapWarmup?.frameForTap() else { throw PreviewSampleClient.unavailable }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        let binding = try prepared.observationBinding(identity: (cli.device, generation), deadline: deadline)
        let review = source.visualReview == true
        let first = try prepared.readFullFrame(binding, deadline: deadline, allowIdle: !review) { _ in }
        let publication = ProcessInfo.processInfo.systemUptime + TaskArrival.publicationWindow
        let arrival = TaskArrival(screen: source.screen, choosing: review)
        let image = try prepared.updatedBody(first, binding: binding, for: arrival,
                                             deadline: publication, check: cancellation.check)
        guard source.canContinueReading(with: image.metadata) else { throw PreviewSampleClient.unavailable }
        let result = Self.visualFrame(image, lease: lease, use: .arrival(image, review: review))
        try prepared.verifyObservation(binding, frame: image, deadline: publication)
        guard tapWarmup?.frameForTap()?.state === prepared.state else { throw PreviewSampleClient.unavailable }
        try cancellation.check()
        return result
    }

    static func visualFrame(_ frame: CapturedObservation, lease: String,
                            use: TaskVisualUse) -> CapturedObservation {
        var meta = frame.metadata
        meta["axStatus"] = "unavailable"
        meta["axCoverage"] = "unknown"
        meta["sourceTruncated"] = true
        meta["axScope"] = "unknown"
        var reason = "visual_reading"
        switch use {
        case .review:
            reason = "visual_review"
            meta["reviewLease"] = lease
        case .opening:
            meta["readingLease"] = lease
        case let .reading(quiet):
            meta["readingLease"] = lease
            meta["readingQuiet"] = quiet
        }
        if meta["postActionStability"] == nil {
            meta["postActionStability"] = ["stable": false, "samples": 1, "automaticReplayAllowed": false,
                                           "reason": "single_visual_sample"] as TaskReply
        }
        meta["axCollection"] = ["reason": reason, "activeRead": false] as TaskReply
        return CapturedObservation(nodes: [], metadata: meta, screenshot: frame.screenshot,
                                   validatedPixels: frame.validatedPixels)
    }
}
