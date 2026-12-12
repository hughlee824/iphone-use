import CryptoKit
import Foundation
import IPhoneUseRunnerSupport
import Network

struct PreviewGuardProof: Codable {
    let sample: PreviewFrameDescriptor
    let context: ScreenContext
    let hash: String
    var idleCheckedAt: Double?

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func fresh(first: Double, completed: Double, now: Double) -> Bool {
        first > 0 && first <= completed && completed <= now && now - first <= 0.5
    }
}

extension NativePreview {
    private struct InputExport {
        let proof: PreviewGuardProof
        let pixels: FrameFingerprint
        let png: Data
        let header: String
    }

    // A read-only copy. Guard requests cannot replace the selected post-action pin or issue input.
    func sendInputFrame(_ connection: NWConnection, target: String) {
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        let start = ProcessInfo.processInfo.systemUptime
        guard !selectionPending, query?.first(where: { $0.name == "generation" })?.value == generation,
            let expectedGeometry = query?.first(where: { $0.name == "geometry" })?.value,
            !expectedGeometry.isEmpty else {
            send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return
        }
        // Bound full-size encodes even when a viewer issues concurrent read requests.
        selectionPending = true
        let expected = generation
        let allowIdle = query?.contains(URLQueryItem(name: "idleTap", value: "1")) == true
        let home = query?.contains(URLQueryItem(name: "home", value: "1")) == true
        encoderQueue.async { [self] in
            let result = try? encodedInputFrame(connection, start: start, generation: expected,
                                                geometry: expectedGeometry, allowIdle: allowIdle)
            queue.async { [self] in
                selectionPending = false
                guard let result, generation == expected,
                    connections[ObjectIdentifier(connection)] != nil,
                    validExport(result.proof, geometry: expectedGeometry)
                else { send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return }
                if home { retainHomeGuard(result.proof, pixels: result.pixels) }
                send(connection, type: "image/png", data: result.png, headers: "X-Preview-Guard: \(result.header)\r\n")
            }
        }
    }

    private func validExport(_ proof: PreviewGuardProof, geometry: String) -> Bool {
        if let checked = proof.idleCheckedAt {
            return idleTapFrame(geometry: geometry)?.sequence == proof.sample.sequence
                && ProcessInfo.processInfo.systemUptime - checked <= 0.5
        }
        let sample = proof.sample
        return liveInputFrame(geometry: geometry) != nil && PreviewGuardProof.fresh(
            first: sample.firstPacket, completed: sample.completed, now: ProcessInfo.processInfo.systemUptime)
    }

    private func liveInputFrame(geometry: String) -> NativeVideoSnapshot.Frame? {
        guard !closed, error == nil, !transitioning, let display, display.backlightOn, let receiver,
            receiver.health()["healthy"] as? Bool == true, let frame = receiver.snapshots?.previewFrame(),
            observationGeometry(frame, display: display) == geometry,
            NativeVideoSnapshot.isFresh(frame, after: 0, now: ProcessInfo.processInfo.systemUptime)
        else { return nil }
        return frame
    }

    private struct InputCandidate {
        let candidate: Candidate
        let context: ScreenContext
        let checked: Double?
    }

    private func encodedInputFrame(_ connection: NWConnection, start: Double, generation expected: String,
                                   geometry: String, allowIdle: Bool) throws -> InputExport {
        while ProcessInfo.processInfo.systemUptime < start + 0.5 {
            let next: InputCandidate? = try queue.sync {
                guard generation == expected, connections[ObjectIdentifier(connection)] != nil,
                    let display else { throw PreviewSampleClient.unavailable }
                let now = ProcessInfo.processInfo.systemUptime
                let frame: NativeVideoSnapshot.Frame
                let checked: Double?
                if let live = liveInputFrame(geometry: geometry) {
                    guard live.firstPacketAt >= start else { return nil }
                    frame = live
                    checked = nil
                } else if allowIdle, let idle = idleTapFrame(geometry: geometry) {
                    frame = idle
                    checked = now
                } else { throw PreviewSampleClient.unavailable }
                let candidate = try fullCandidate(frame, display: display, rotation: display.rotation,
                                                  context: display.context)
                guard candidate.sample.observationGeometry == geometry else { throw PreviewSampleClient.unavailable }
                return InputCandidate(candidate: candidate, context: display.context, checked: checked)
            }
            if let next {
                let candidate = next.candidate
                let pixels = try decodedTapPixels(candidate, generation: expected, context: [:]).fingerprint()
                let proof = PreviewGuardProof(sample: candidate.sample, context: next.context, hash: pixels.hash,
                                              idleCheckedAt: next.checked)
                guard let png = candidate.pin.png(), png.count <= 4 * 1024 * 1024 else {
                    throw PreviewSampleClient.unavailable
                }
                let header = try JSONEncoder().encode(proof).base64EncodedString()
                return InputExport(proof: proof, pixels: pixels, png: png, header: header)
            }
            Thread.sleep(forTimeInterval: 0.004)
        }
        throw PreviewSampleClient.unavailable
    }
}
