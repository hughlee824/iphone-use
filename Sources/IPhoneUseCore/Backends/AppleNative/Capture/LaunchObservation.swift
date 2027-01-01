import Foundation

extension CapturedObservation {
    /// A fresh, ordinary full-screen capture, never an input guard or a leased reading image.
    /// An absent tree says nothing about the application in the picture.
    var unownedScreen: Bool {
        let meta = metadata
        let axScope = meta["axScope"] as? String
        let standalone = axScope == nil && meta["observationAcquisition"] != nil
        return nodes.isEmpty && !screenshot.isEmpty && meta["scope"] as? String == "screen"
            && (meta["axStatus"] as? String ?? "unavailable") == "unavailable"
            && (axScope == "application" || standalone)
            && meta["axApplicationBundleId"] == nil && meta["sourceBundleId"] == nil
            && meta["reviewLease"] == nil && meta["readingLease"] == nil
    }
}

/// Launch is already acknowledged. Race a fresh preview with a delayed native
/// capture while a single AX read is in flight. No worker can launch the app.
final class LaunchObservation {
    private let group = DispatchGroup()
    private var frame: CapturedObservation?

    init(sample: @escaping () throws -> CapturedObservation) {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { group.leave() }
            frame = try? sample()
        }
    }

    func image(grace: Double, native: () throws -> CapturedObservation) throws -> CapturedObservation {
        defer { group.wait() }
        if group.wait(timeout: .now() + grace) == .success, let frame { return frame }
        return try native()
    }

    static func matches(_ frame: CapturedObservation, bundle: String) -> Bool {
        let meta = frame.metadata
        return !bundle.isEmpty && meta["axScope"] as? String == "application"
            && meta["axApplicationBundleId"] as? String == bundle
            && (meta["sourceBundleId"] as? String ?? bundle) == bundle
            && (meta["foregroundBundleId"] as? String ?? bundle) == bundle
            && frame.nodes.contains { $0.attributes["visible"] as? Bool == true }
    }

    static func usable(_ frame: CapturedObservation, for bundle: String) -> Bool {
        if matches(frame, bundle: bundle) { return true }
        // The launch was acknowledged and the capture is already bound to the
        // current display. Keep its pixels for review without inventing a match.
        return frame.unownedScreen && !bundle.isEmpty
            && (frame.metadata["foregroundBundleId"] as? String ?? bundle) == bundle
    }
}

extension AppleDeviceBackend {
    func observeLaunch(_ bundle: String?) throws -> CapturedObservation {
        if let bundle, let device = cli?.device, let feed = tapWarmup?.frameForTap() {
            do {
                let image = try launchImage(feed, device: device)
                if LaunchObservation.usable(image, for: bundle) { return image }
            } catch {
                try cancellation.check()
            }
        }
        return try observeNativeAction(actionKind: "open", textOptions: nil, ignoring: nil,
                                       sourceContext: nil, demand: .receipt)
    }

    private func launchImage(_ feed: PreparedPreviewFrame, device: String) throws -> CapturedObservation {
        let identity = (device: device, generation: generation)
        let now = ProcessInfo.processInfo.systemUptime
        let binding = try feed.observationBinding(identity: identity, deadline: now + 0.25)
        // Acknowledge activation before requesting a new packet. A packet
        // decoded during launch can show the old app beside the new AX tree.
        // Share the bounded AX head start with editing, without a second tree.
        let deadline = now + 30
        let frame = try AXPObservation.capture(device: device, generation: generation,
            axFirst: true, overlapTransition: true,
            read: accessibilityRead(device: device, deadline: deadline, demand: .receipt),
            screenshot: {
                let race = LaunchObservation {
                    try feed.observationFrame(binding, deadline: ProcessInfo.processInfo.systemUptime + 0.72)
                }
                return try race.image(grace: 0.16) {
                    try self.cancellation.check()
                    let budget = NativeCaptureBudget(requestDeadline: deadline, purpose: .observation)
                    return try self.capture(budget: budget)
                }
            }, checkCancellation: { try self.cancellation.check() })
        if frame.metadata["captureSource"] as? String == "preview_decoded_frame" {
            try feed.verifyObservation(binding, frame: frame, deadline: deadline)
            guard tapWarmup?.frameForTap()?.state === feed.state else { throw PreviewSampleClient.unavailable }
        }
        try cancellation.check()
        return frame
    }
}
