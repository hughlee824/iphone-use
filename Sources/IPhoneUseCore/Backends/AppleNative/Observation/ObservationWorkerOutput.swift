import Foundation

// One bounded mailbox per process generation. Old readers can only write to their own mailbox.
final class ObservationWorkerOutput {
    private let lock = NSCondition()
    private var partial = Data()
    private var scannedBytes = 0
    private var frames: [Data] = []
    private var queuedBytes = 0
    private var failure = false
    private var ended = false
    static let maximumFrame = 48 * 1024 * 1024

    func append(_ data: Data) {
        lock.lock()
        defer {
            if failure || !frames.isEmpty { lock.signal() }
            lock.unlock()
        }
        guard !failure, !ended else { return }
        partial.append(data)
        while true {
            guard let end = JSONTransport.lineEnd(in: partial, scannedBytes: scannedBytes) else {
                scannedBytes = partial.count
                break
            }
            let size = partial.distance(from: partial.startIndex, to: end)
            guard size <= Self.maximumFrame, frames.count < 4,
                queuedBytes + size <= 64 * 1024 * 1024 else { failure = true; partial = Data(); return }
            let frame = Data(partial.prefix(size))
            frames.append(frame); queuedBytes += size
            partial.removeSubrange(partial.startIndex...end)
            scannedBytes = 0
        }
        if partial.count > Self.maximumFrame { failure = true; partial = Data() }
    }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        if !partial.isEmpty { failure = true }
        ended = true
        lock.signal()
    }

    // One serial consumer per generation. A complete line or a terminal event
    // wakes it immediately; a partial write cannot consume the cancellation budget.
    func waitForOutput(until deadline: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        while frames.isEmpty, !failure, !ended {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, lock.wait(until: Date().addingTimeInterval(remaining)) else { return }
        }
    }
    func next() throws -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        guard !failure else { throw IPhoneUseError("observation_worker_invalid", "Invalid observation worker output") }
        if !frames.isEmpty {
            let data = frames.removeFirst(); queuedBytes -= data.count
            return try jsonObject(data)
        }
        if ended { throw IPhoneUseError("observation_worker_closed", "Observation connection closed") }
        return nil
    }
}
