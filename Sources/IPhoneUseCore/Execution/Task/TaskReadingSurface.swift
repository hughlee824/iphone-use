import Foundation

/// A decoder can dip to a smaller canvas during a swipe and return to full
/// resolution. Prove continuity of the display, never of the old pixel target.
/// Only an already delivered, full-size read-only sample can use this proof.
struct TaskReadingSurface: Codable {
    private let binding: String
    private let format: Int
    private let capture: UUID
    private let sequence: Int
    private let started: Double
    private let completed: Double

    init?(metadata meta: TaskReply) {
        guard meta["captureSource"] as? String == "preview_decoded_frame",
              let geometry = meta["previewObservationGeometry"] as? String,
              let rotation = meta["displayRotation"] as? String,
              let decoder = meta["previewDecoderOrientationEpoch"] as? Int,
              decoder > 0, !isJSONBool(meta["previewDecoderOrientationEpoch"]),
              let pin = meta["captureID"] as? String, let capture = UUID(uuidString: pin),
              let sequence = meta["previewFrameSequence"] as? Int, sequence > 0,
              let start = meta["captureStartedUptime"] as? Double,
              let end = meta["previewFrameCompletedUptime"] as? Double,
              start.isFinite, end.isFinite, start > 0, end >= start else { return nil }
        let parts = geometry.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == rotation,
              ["rot0", "rot90", "rot180", "rot270"].contains(rotation),
              let display = Int(parts[0]), display > 0, let format = Int(parts[1]), format >= decoder,
              geometry == "\(display):\(format):\(rotation)",
              let device = meta["deviceID"] as? String, !device.isEmpty,
              let width = meta["screenshotWidth"] as? Int, width > 0,
              let height = meta["screenshotHeight"] as? Int, height > 0,
              let scale = meta["pointScale"] as? Double, scale.isFinite, scale > 0,
              let native = meta["nativeRotation"] as? String, !native.isEmpty else { return nil }
        // Device, session, rotation and display identity are also checked by
        // TaskFrame and the preview owner on every publication and input.
        binding = quoted([PreviewGuardProof.digest(device), String(display), String(decoder), rotation,
                          native, String(width), String(height), String(scale.bitPattern)])
        self.capture = capture
        self.format = format
        self.sequence = sequence
        started = start
        completed = end
    }

    func follows(_ prior: Self) -> Bool {
        binding == prior.binding && format >= prior.format && capture != prior.capture
            && sequence > prior.sequence && started > prior.started && completed > prior.completed
    }
}

extension TaskFrame {
    func acceptsReading(_ frame: TaskFrame, lease: String) -> Bool {
        guard frame.visual, frame.visualLease == lease else { return false }
        // Review images have no input targets. Each is a separately bound
        // screenshot of this display, including after a native fallback.
        if frame.visualReview == true { return true }
        return continues(preview: frame.preview, owner: frame.previewOwner, geometry: frame.geometry,
                         surface: frame.readingSurface)
    }

    func canContinueReading(with metadata: TaskReply) -> Bool {
        continues(preview: metadata["previewGeneration"] as? String, owner: metadata["previewGuardLease"] as? String,
                  geometry: metadata["previewObservationGeometry"] as? String,
                  surface: TaskReadingSurface(metadata: metadata))
    }

    private func continues(preview next: String?, owner: String?, geometry nextGeometry: String?,
                           surface: TaskReadingSurface?) -> Bool {
        guard let next, preview == nil || preview == next,
              previewOwner == nil || previewOwner == owner else { return false }
        if let readingSurface {
            guard let previewOwner, !previewOwner.isEmpty, preview != nil else { return false }
            return surface?.follows(readingSurface) == true
        }
        // An older producer cannot prove a decoder survived a format change.
        return geometry == nil || geometry == nextGeometry
    }
}
