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
    private enum InputMode { case fresh, allowIdle, homeBaseline }

    private struct InputExport {
        let proof: PreviewGuardProof
        let pixels: FrameFingerprint
        let png: Data?
    }

    // A read-only copy. Guard requests cannot replace the selected post-action pin or issue input.
    func sendInputFrame(_ connection: NWConnection, target: String) {
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        let start = ProcessInfo.processInfo.systemUptime
        guard !selectionPending else { rejectInput(connection, .busy); return }
        guard query?.first(where: { $0.name == "generation" })?.value == generation,
            let expectedGeometry = query?.first(where: { $0.name == "geometry" })?.value,
            !expectedGeometry.isEmpty else {
            rejectInput(connection, .binding); return
        }
        // Bound full-size encodes even when a viewer issues concurrent read requests.
        selectionConnection = ObjectIdentifier(connection)
        let expected = generation
        let allowIdle = query?.contains(URLQueryItem(name: "idleTap", value: "1")) == true
        let baseline = query?.contains(URLQueryItem(name: "homeBaseline", value: "1")) == true
        let mode: InputMode = baseline ? .homeBaseline : (allowIdle ? .allowIdle : .fresh)
        // Older hosts still request a PNG for Home.
        let home = query?.contains(URLQueryItem(name: "home", value: "1")) == true
        encoderQueue.async { [self] in
            let export = Result {
                try encodedInputFrame(connection, start: start, generation: expected,
                                      geometry: expectedGeometry, mode: mode)
            }
            queue.async { [self] in
                selectionConnection = nil
                guard generation == expected, connections[ObjectIdentifier(connection)] != nil else {
                    rejectInput(connection, .binding); return
                }
                let result: InputExport
                do { result = try export.get() } catch {
                    rejectInput(connection, error as? PreviewInputFailure ?? .exportFailed); return
                }
                guard validExport(result.proof, geometry: expectedGeometry) else {
                    rejectInput(connection, .invalidated); return
                }
                if baseline || home { retainHomeGuard(result.proof, pixels: result.pixels) }
                if baseline {
                    let body = try? jsonData(["homeBaselineID": result.proof.sample.pin.uuidString])
                    send(connection, type: "application/json", data: body ?? Data())
                    return
                }
                guard let png = result.png, let header = try? JSONEncoder().encode(result.proof).base64EncodedString()
                else { rejectInput(connection, .exportFailed); return }
                send(connection, type: "image/png", data: png, headers: "X-Preview-Guard: \(header)\r\n")
            }
        }
    }

    private func rejectInput(_ connection: NWConnection, _ failure: PreviewInputFailure) {
        send(connection, code: "409 Conflict", type: "text/plain", data: Data(),
             headers: "\(PreviewInputFailure.header): \(failure.rawValue)\r\n")
    }

    private func validExport(_ proof: PreviewGuardProof, geometry: String) -> Bool {
        if let checked = proof.idleCheckedAt {
            return idleTapFrame(geometry: geometry)?.sequence == proof.sample.sequence
                && ProcessInfo.processInfo.systemUptime - checked <= 0.5
        }
        let sample = proof.sample
        return (try? liveInputFrame(geometry: geometry)) != nil && PreviewGuardProof.fresh(
            first: sample.firstPacket, completed: sample.completed, now: ProcessInfo.processInfo.systemUptime)
    }

    private func liveInputFrame(geometry: String) throws -> NativeVideoSnapshot.Frame {
        guard !closed, error == nil, !transitioning, let display, display.backlightOn, let receiver,
            receiver.health()["healthy"] as? Bool == true else { throw PreviewInputFailure.unavailable }
        guard let frame = receiver.snapshots?.previewFrame() else { throw PreviewInputFailure.noFreshFrame }
        guard observationGeometry(frame, display: display) == geometry else { throw PreviewInputFailure.geometry }
        guard NativeVideoSnapshot.isFresh(frame, after: 0, now: ProcessInfo.processInfo.systemUptime)
        else { throw PreviewInputFailure.noFreshFrame }
        return frame
    }

    private struct InputCandidate {
        let candidate: Candidate
        let context: ScreenContext
        let checked: Double?
    }

    private func inputCandidate(start: Double, geometry: String, allowIdle: Bool,
                                wakeAt: inout Double) throws -> InputCandidate? {
        guard let display else { throw PreviewInputFailure.binding }
        let frame: NativeVideoSnapshot.Frame
        let checked: Double?
        do {
            let live = try liveInputFrame(geometry: geometry)
            guard live.firstPacketAt >= start else {
                // A static display can become provably idle without delivering another frame.
                if allowIdle { wakeAt = min(wakeAt, live.completedAt + 0.5) }
                return nil
            }
            frame = live
            checked = nil
        } catch PreviewInputFailure.noFreshFrame where allowIdle {
            guard let idle = idleTapFrame(geometry: geometry) else {
                throw PreviewInputFailure.idleUnverified
            }
            frame = idle
            checked = ProcessInfo.processInfo.systemUptime
        }
        let candidate = try fullCandidate(frame, display: display, rotation: display.rotation, context: display.context)
        guard candidate.sample.observationGeometry == geometry else { throw PreviewInputFailure.geometry }
        return InputCandidate(candidate: candidate, context: display.context, checked: checked)
    }

    private func encodedInputFrame(_ connection: NWConnection, start: Double, generation expected: String,
                                   geometry: String, mode: InputMode) throws -> InputExport {
        let next: InputCandidate? = try frameEvents.wait(until: start + 0.5) { wakeAt in
            try queue.sync {
                guard generation == expected, connections[ObjectIdentifier(connection)] != nil else {
                    throw PreviewInputFailure.binding
                }
                return try inputCandidate(start: mode == .homeBaseline ? 0 : start, geometry: geometry,
                                          allowIdle: mode != .fresh, wakeAt: &wakeAt)
            }
        }
        guard let next else { throw PreviewInputFailure.timeout }
        let candidate = next.candidate
        let pixels = try decodedTapPixels(candidate, generation: expected, context: [:]).fingerprint()
        let proof = PreviewGuardProof(sample: candidate.sample, context: next.context, hash: pixels.hash,
                                      idleCheckedAt: next.checked)
        if mode == .homeBaseline { return InputExport(proof: proof, pixels: pixels, png: nil) }
        guard let png = candidate.pin.png(), png.count <= 4 * 1024 * 1024 else {
            throw PreviewInputFailure.exportFailed
        }
        return InputExport(proof: proof, pixels: pixels, png: png)
    }
}
