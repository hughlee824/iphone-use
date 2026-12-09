import Foundation

extension NativeRTPReceiver {
    // A recent RTP packet alone can make health() true. Reuse requires both live RTCP directions
    // and a full-size image covering every packet admitted through this socket barrier.
    func idleTapFrame() -> NativeVideoSnapshot.Frame? {
        queue.sync {
            guard socketFD >= 0 else { return nil }
            drain()
            let time = now()
            guard failed == nil, !peerEnded, expectedSSRC != nil, snapshotFormatSupported,
                let lastPacket, time - lastPacket >= 0.5,
                let lastReport, let lastValidatedReport, lastValidatedReport >= lastPacket,
                (0..<5).contains(time - lastReport), (0..<5).contains(time - lastValidatedReport),
                senderProgress.confirmIdle(receivedThrough: receivedThrough)
            else { return nil }
            return snapshots?.idleInputFrame()
        }
    }
}

extension NativePreview {
    func idleTapFrame(geometry: String) -> NativeVideoSnapshot.Frame? {
        guard !closed, error == nil, !transitioning, let display, display.backlightOn,
            let frame = receiver?.idleTapFrame(),
            observationGeometry(frame, display: display) == geometry else { return nil }
        return frame
    }
}
