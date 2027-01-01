import Foundation

/// One monotonic clock for planning, connection and execution. Receipts and
/// observation counts are telemetry, never reasons to stop a task.
struct TaskTiming {
    let seconds: TimeInterval
    private let start: TimeInterval
    private let clock: () -> TimeInterval

    init(seconds: TimeInterval, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        self.start = clock()
        self.seconds = seconds
    }

    init(delegated: Bool, requested: Any?) throws {
        guard let requested else {
            self.init(seconds: Self.standardTimeout(delegated: delegated))
            return
        }
        guard let number = requested as? NSNumber, !isJSONBool(requested),
              number.doubleValue.isFinite, number.doubleValue > 0 else { throw TaskPlan.invalid }
        self.init(seconds: number.doubleValue)
    }

    static func standardTimeout(delegated: Bool) -> TimeInterval { delegated ? 210 : 90 }

    var remaining: TimeInterval { max(0, seconds - (clock() - start)) }

    /// A quiet planner must not lose its own host before the caller's
    /// deadline. Existing sessions keep their owner's idle configuration.
    func connect(_ start: SessionClient.TaskSessionStarter, cancelled: @escaping () -> Bool) throws -> String {
        let idle = try IdleTimeout("\(max(300, seconds))s")
        return try start(idle) { stopReason(cancelled) }
    }

    static let cancelled = IPhoneUseError("task_cancelled", "Cancelled. No further operation will start.")

    func stopReason(_ cancelled: () -> Bool) -> IPhoneUseError? {
        if cancelled() { return Self.cancelled }
        if remaining == 0 { return IPhoneUseError("task_timeout", "The overall task timeout elapsed.") }
        return nil
    }

    func interrupt(_ cancelled: @escaping () -> Bool) -> () -> Bool {
        { cancelled() || remaining == 0 }
    }
}
