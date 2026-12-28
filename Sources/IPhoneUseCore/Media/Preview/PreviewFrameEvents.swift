import Foundation

// A wake-up carries no pixels or authorization. Always read the latest candidate
// and check its binding again on the preview queue. Never block that queue or the decoder.
final class PreviewFrameEvents {
    private let id = UUID()
    private let lock = NSLock()
    private var pending: DispatchGroup?

    func replace(_ old: NativeVideoSnapshot?, with new: NativeVideoSnapshot?) {
        guard old !== new else { return }
        old?.setMotionObserver(id, receive: nil)
        new?.setMotionObserver(id) { [weak self] _ in self?.notify() }
        notify()
    }

    func notify() {
        lock.lock()
        let previous = pending
        pending = nil
        lock.unlock()
        previous?.leave()
    }

    private func nextEvent() -> DispatchGroup {
        lock.lock(); defer { lock.unlock() }
        if let pending { return pending }
        let event = DispatchGroup()
        event.enter()
        pending = event
        return event
    }

    // Subscribe before looking at the decoder cache so a frame arriving between
    // the read and the wait cannot be missed. Only an idle proof needs a timer.
    func wait<T>(until deadline: Double, read: (inout Double) throws -> T?) rethrows -> T? {
        while ProcessInfo.processInfo.systemUptime < deadline {
            let event = nextEvent()
            var wakeAt = deadline
            if let value = try read(&wakeAt) { return value }
            let remaining = min(wakeAt, deadline) - ProcessInfo.processInfo.systemUptime
            if remaining > 0 { _ = event.wait(timeout: .now() + remaining) }
        }
        return nil
    }

    deinit { notify() }
}
