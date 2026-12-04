import CryptoKit
import Foundation
import IPhoneUseRunnerSupport
import Network

struct PreviewGuardProof: Codable {
    let sample: PreviewFrameDescriptor
    let context: ScreenContext
    let hash: String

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
        encoderQueue.async { [self] in
            let result = try? encodedInputFrame(connection, start: start, generation: expected,
                                                geometry: expectedGeometry)
            queue.async { [self] in
                selectionPending = false
                guard let result, generation == expected,
                    connections[ObjectIdentifier(connection)] != nil, liveInputGeometry() == expectedGeometry,
                    PreviewGuardProof.fresh(first: result.proof.sample.firstPacket,
                                            completed: result.proof.sample.completed,
                                            now: ProcessInfo.processInfo.systemUptime)
                else { send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return }
                send(connection, type: "image/png", data: result.png, headers: "X-Preview-Guard: \(result.header)\r\n")
            }
        }
    }

    private func liveInputGeometry() -> String? {
        guard !closed, error == nil, !transitioning, let display, display.backlightOn, let receiver,
            receiver.health()["healthy"] as? Bool == true, let frame = receiver.snapshots?.previewFrame(),
            NativeVideoSnapshot.isFresh(frame, after: 0, now: ProcessInfo.processInfo.systemUptime)
        else { return nil }
        return observationGeometry(frame, display: display)
    }

    private func encodedInputFrame(_ connection: NWConnection, start: Double, generation expected: String,
                                   geometry: String) throws -> InputExport {
        while ProcessInfo.processInfo.systemUptime < start + 0.5 {
            let next: (Candidate, ScreenContext)? = try queue.sync {
                guard generation == expected, connections[ObjectIdentifier(connection)] != nil,
                    let display, liveInputGeometry() == geometry else { throw PreviewSampleClient.unavailable }
                guard let frame = receiver?.snapshots?.previewFrame(),
                    NativeVideoSnapshot.isFresh(frame, after: start, now: ProcessInfo.processInfo.systemUptime)
                else { return nil }
                let candidate = try fullCandidate(frame, display: display, rotation: display.rotation,
                                                  context: display.context)
                guard candidate.sample.observationGeometry == geometry else { throw PreviewSampleClient.unavailable }
                return (candidate, display.context)
            }
            if let (candidate, context) = next {
                let hash = try decodedTapPixels(candidate, generation: expected, context: [:]).fingerprint().hash
                let proof = PreviewGuardProof(sample: candidate.sample, context: context, hash: hash)
                guard let png = candidate.pin.png(), png.count <= 4 * 1024 * 1024 else {
                    throw PreviewSampleClient.unavailable
                }
                let header = try JSONEncoder().encode(proof).base64EncodedString()
                return InputExport(proof: proof, png: png, header: header)
            }
            Thread.sleep(forTimeInterval: 0.004)
        }
        throw PreviewSampleClient.unavailable
    }
}
