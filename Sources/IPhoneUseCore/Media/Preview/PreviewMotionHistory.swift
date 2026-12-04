import Foundation
import IPhoneUseRunnerSupport

// Owned by one preview binding. Sparse sampling runs off the decoder queue with at most one frame in flight.
final class PreviewMotionHistory {
    let id = UUID()
    let display: NativeDisplay
    let grid: PreviewMotionGrid
    private let lock = NSLock()
    private let queue: DispatchQueue
    private var timeline = PreviewMotionTimeline()
    private var sampling = false
    private var lastScheduled = -Double.infinity
    // Only the background worker accesses the learner.
    private var learner: PreviewMotionLearner
    private var learnerEpoch = -1

    init?(display: NativeDisplay, queue: DispatchQueue = DispatchQueue(label: "iphone-use.preview.motion",
                                                                      qos: .utility)) {
        guard let grid = PreviewMotionGrid(display: display) else { return nil }
        self.queue = queue
        self.grid = grid
        self.display = display
        learner = PreviewMotionLearner(grid: grid)
    }

    func receive(_ frame: NativeVideoSnapshot.Frame, now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock(); defer { lock.unlock() }
        let valid = grid.accepts(frame, display: display) && NativeVideoSnapshot.isFresh(frame, after: 0, now: now)
        timeline.accept(sequence: frame.sequence, time: frame.completedAt, valid: valid)
        guard valid, !sampling, frame.completedAt - lastScheduled >= 0.05 else { return }
        if frame.completedAt - lastScheduled >= 0.1 { timeline.resetSamples() }
        lastScheduled = frame.completedAt
        sampling = true
        let epoch = timeline.epoch
        queue.async { [self] in analyze(frame, epoch: epoch) }
    }

    private func analyze(_ frame: NativeVideoSnapshot.Frame, epoch: Int) {
        let result = grid.luminance(frame, display: display)
        if learnerEpoch != epoch {
            learner = PreviewMotionLearner(grid: grid)
            learnerEpoch = epoch
        }
        let region = result.flatMap { learner.record($0) }.flatMap { grid.screenRect(native: $0, display: display) }
        lock.lock(); defer { lock.unlock() }
        sampling = false
        guard timeline.epoch == epoch else { return }
        if result == nil { timeline.resetSamples(); return }
        timeline.record(region, time: frame.completedAt)
    }

    func region(before start: Double, rotation: String, context: ScreenContext, now: Double) -> ScreenRect? {
        guard context.valid, display.rotation == rotation, display.screen.matches(context.screen) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return timeline.region(before: start, now: now)
    }
}

struct PreviewMotionTimeline {
    private(set) var epoch = 0
    private var lastSequence: Int?
    private var lastTime: Double?
    private var snapshots: [(time: Double, region: ScreenRect?)] = []

    mutating func resetSamples() {
        epoch += 1
        snapshots.removeAll(keepingCapacity: true)
    }

    mutating func accept(sequence: Int, time: Double, valid: Bool) {
        if !valid || lastSequence != sequence - 1 || lastTime.map({ time <= $0 || time - $0 >= 0.1 }) != false {
            resetSamples()
        }
        lastSequence = valid ? sequence : nil
        lastTime = valid ? time : nil
    }

    mutating func record(_ region: ScreenRect?, time: Double) {
        snapshots.append((time, region))
        if snapshots.count > 128 { snapshots.removeFirst() }
    }

    func region(before start: Double, now: Double) -> ScreenRect? {
        guard let lastTime, lastTime <= now, now - lastTime < 0.1, start.isFinite, start <= now,
            let latest = snapshots.last(where: { $0.time < start }), start - latest.time < 0.1 else { return nil }
        return latest.region
    }
}

extension NativePreview {
    // Call only on the preview queue. Removing a subscription never touches recording or another binding.
    func replaceMotionHistory(receiver next: NativeRTPReceiver? = nil, display: NativeDisplay? = nil) {
        if let motionHistory { receiver?.snapshots?.setMotionObserver(motionHistory.id, receive: nil) }
        motionHistory = nil
        guard let display, let snapshots = next?.snapshots, let history = PreviewMotionHistory(display: display) else {
            return
        }
        motionHistory = history
        snapshots.setMotionObserver(history.id) { [weak history] frame in history?.receive(frame) }
    }

    func persistentRegion(before start: Double, rotation: String, context: ScreenContext) -> ScreenRect? {
        guard !closed, error == nil, receiver?.snapshots?.previewFrame(includeReducedResolution: true) != nil else {
            return nil
        }
        return motionHistory?.region(before: start, rotation: rotation, context: context,
                                     now: ProcessInfo.processInfo.systemUptime)
    }
}
