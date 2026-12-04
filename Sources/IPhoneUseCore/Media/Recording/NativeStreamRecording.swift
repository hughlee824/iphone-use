import Foundation
import CoreVideo

protocol NativeRecordingSource: AnyObject {
    func recordingConfiguration() -> [String: Any]
    var snapshots: NativeVideoSnapshot? { get }
    func requestKeyframe()
    func health() -> [String: Any]
}

extension NativeRTPReceiver: NativeRecordingSource {}

// The decoder only enqueues frames. Encoding and file I/O run on the recording queue.
final class NativeStreamRecording {
    final class Job {
        let id = UUID().uuidString
        let directory: URL
        let duration: Double
        var startedAt = Date().timeIntervalSince1970
        var started: Double
        var mediaID: String
        let rotation: String
        weak var receiver: NativeRecordingSource?
        let writer: NativeVideoWriter
        var snapshots: NativeVideoSnapshot?
        var baseline = NativeVideoSnapshot.RecordingCounters()
        var accumulated = NativeVideoSnapshot.RecordingCounters()
        var decodedSeedAge: Double?
        var sharedTimestamp: UInt32?
        var sharedTicks: Int64 = 0
        var result: [String: Any]?
        var lastPLI = 0.0
        var firstFrameAt: Double?
        var failure: Error?
        var sourceGeneration = 0
        var refreshStarted: Double?
        var sourceRefreshes: [[String: Any]] = []
        init(
            root: URL, duration: Double, receiver: NativeRecordingSource, mediaID: String,
            orientation: NativeVideoOrientation, clock: Int32, started: Double,
            makeWriter: (URL, Int32, NativeVideoOrientation) -> NativeVideoWriter
        ) {
            self.duration = duration; self.receiver = receiver; self.mediaID = mediaID
            self.started = started
            self.rotation = orientation.rawValue
            directory = root.appendingPathComponent(id)
            writer = makeWriter(directory.appendingPathComponent("screen.mp4"), clock, orientation)
        }
    }
    let queue = DispatchQueue(label: "iphone-use.native.recording.stream")
    let pendingLock = NSLock()
    var pendingBytes = 0
    var overflow = false
    var timer: DispatchSourceTimer?
    private let root: URL
    let now: () -> Double
    let onFinish: (_ recordingID: String, _ mediaID: String) -> Void
    var current: Job?
    private var jobs: [String: Job] = [:]
    var closed = false
    private let makeWriter: (URL, Int32, NativeVideoOrientation) -> NativeVideoWriter
    init(
        root: URL, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
        onFinish: @escaping (String, String) -> Void = { _, _ in },
        makeWriter: @escaping (URL, Int32, NativeVideoOrientation) -> NativeVideoWriter = {
            NativeVideoWriter(url: $0, timescale: $1, orientation: $2)
        }
    ) {
        self.root = root; self.now = now; self.makeWriter = makeWriter; self.onFinish = onFinish
    }

    static func supports(_ config: [String: Any]) -> Bool {
        config["RxPayloadType"] as? Int == 100 && config["TilesPerFrame"] as? Int == 1
            && config["SRTPCipherSuite"] as? Int == 0
    }
    var isActive: Bool { queue.sync { current != nil && current?.result == nil } }
    func status() -> [String: Any] {
        queue.sync { current.map(facts) ?? ["state": "idle", "method": "native_rtp"] }
    }

    func start(
        duration: Double, receiver: NativeRecordingSource, mediaID: String, rotation: String
    ) throws -> [String: Any] {
        try queue.sync {
            guard !closed else { throw IPhoneUseError("recording_closed", "Recording owner closed") }
            guard current == nil || current?.result != nil else {
                throw IPhoneUseError("recording_busy", "A recording is already active")
            }
            _ = try NativeRecordingOptions.duration(["duration": duration])
            guard let orientation = NativeVideoOrientation(rawValue: rotation) else {
                throw IPhoneUseError(
                    "native_recording_orientation_unsupported", "Unverified video orientation")
            }
            let config = receiver.recordingConfiguration()
            guard Self.supports(config), let clock = config["RTPClockRate"] as? Int32,
                let snapshots = receiver.snapshots else {
                throw IPhoneUseError(
                    "native_recording_format_unavailable",
                    "Need a shared HEVC decoder and a clock confirmed by sender reports")
            }
            let job = Job(
                root: root, duration: duration, receiver: receiver, mediaID: mediaID,
                orientation: orientation,
                clock: clock, started: now(), makeWriter: makeWriter)
            try prepareWriter(job, snapshots: snapshots)
            jobs[job.id] = job; current = job
            pendingLock.lock(); overflow = false; pendingLock.unlock()
            subscribe(job, to: snapshots, notBefore: job.started - Self.maximumSeedAge)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer; timer.resume()
            return facts(job)
        }
    }

    private func prepareWriter(_ job: Job, snapshots: NativeVideoSnapshot) throws {
        do {
            try SessionPaths.secureDirectory(root); try SessionPaths.secureDirectory(job.directory)
            guard let seed = snapshots.previewFrame(), seed.firstPacketAt >= job.started - Self.maximumSeedAge
            else { return }
            try job.writer.prepare(seed.pixels)
            // Preparation is not recording time. Subscribe only after the encoder is ready.
            job.started = now(); job.startedAt = Date().timeIntervalSince1970
        } catch {
            job.writer.cancel()
            if error is IPhoneUseError { throw error }
            // Filesystem and AVFoundation failures here precede registration and subscription.
            // They are local rejections, never an uncertain media request.
            throw IPhoneUseError("recording_writer_failed", String(describing: error))
        }
    }

    func stop(id: String, reason: String = "requested") throws -> [String: Any] {
        try queue.sync {
            guard let job = jobs[id] else {
                throw IPhoneUseError("recording_not_found", "Unknown recording ID in this session")
            }
            if job.result == nil { finish(job, reason: reason) }
            return facts(job)
        }
    }
    func endSegment(reason: String) {
        queue.sync { if let current, current.result == nil { finish(current, reason: reason) } }
    }
    func close() -> [String: Any] {
        queue.sync {
            closed = true
            if let current, current.result == nil { finish(current, reason: "session_closed") }
            return [
                "recordingProcessExited": true, "recordingSinkDetached": true,
                "recording": current.map(facts) ?? ["state": "idle", "method": "native_rtp"]
            ]
        }
    }
}
