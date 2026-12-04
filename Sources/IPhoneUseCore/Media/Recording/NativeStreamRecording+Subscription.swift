import Foundation

extension NativeVideoSnapshot {
    struct RecordingCounters {
        var packets = 0, reduced = 0, dropped = 0, gaps = 0, malformed = 0, failures = 0
        var closed = false
        var latestPacket: Double?

        var intact: Bool {
            !closed && dropped == 0 && gaps == 0 && malformed == 0 && failures == 0
        }

        func addingInterval(from start: Self, to end: Self) -> Self {
            Self(
                packets: packets + (end.packets - start.packets),
                reduced: reduced + (end.reduced - start.reduced),
                dropped: dropped + (end.dropped - start.dropped),
                gaps: gaps + (end.gaps - start.gaps),
                malformed: malformed + (end.malformed - start.malformed),
                failures: failures + (end.failures - start.failures),
                closed: closed || start.closed || end.closed)
        }
    }
}

extension NativeStreamRecording.Job {
    var counters: NativeVideoSnapshot.RecordingCounters {
        guard let snapshots else { return accumulated }
        return accumulated.addingInterval(from: baseline, to: snapshots.recordingCounters())
    }

    func detach() {
        guard let snapshots else { return }
        let final = snapshots.setRecordingHandler(nil)
        accumulated = accumulated.addingInterval(from: baseline, to: final)
        self.snapshots = nil
    }
}

extension NativeStreamRecording {
    static let maximumSeedAge = 0.5

    @discardableResult
    func subscribe(_ job: Job, to snapshots: NativeVideoSnapshot, notBefore: Double) -> Bool {
        let generation = job.sourceGeneration
        job.snapshots = snapshots
        job.baseline = snapshots.setRecordingHandler(
            notBefore: notBefore, rotation: job.rotation
        ) { [weak self, weak job] frame in
            // A packet already queued for decoding at subscription may also be stale.
            guard let self, let job, frame.firstPacketAt >= notBefore else { return }
            if frame.image.isReducedResolution {
                // Only the direction marker crosses the queue, never the reduced pixels.
                self.queue.async {
                    guard job === self.current, job.result == nil, job.sourceGeneration == generation else { return }
                    self.finish(job, reason: "display_changed")
                }
            } else {
                self.enqueue(frame, job: job, generation: generation)
            }
        }
        if let packet = job.baseline.latestPacket, packet >= notBefore, !job.baseline.closed { return true }
        job.lastPLI = now()
        job.receiver?.requestKeyframe()
        return false
    }

    func subscribeReplacement(_ job: Job, to snapshots: NativeVideoSnapshot, after started: Double) throws {
        guard subscribe(job, to: snapshots, notBefore: max(started, now() - Self.maximumSeedAge)) else {
            throw IPhoneUseError("recording_refresh_unverified", "Replacement frame expired before subscription")
        }
    }
}
