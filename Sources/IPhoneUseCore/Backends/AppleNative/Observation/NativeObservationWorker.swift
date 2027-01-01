import Foundation
import Darwin

// Serial service requests; AX and screenshot have independent instances and may run in parallel.
// A timeout retires the entire process: semantic AX replies cannot safely be reassigned to a new request.
final class NativeObservationWorker {
    final class Connection {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let mailbox = ObservationWorkerOutput()
        let drained = DispatchGroup()
        let generation = UUID().uuidString
        var inputStateAvailable = false
        var cleanup: [String: Any]?
    }
    let device: String
    let kind: String
    let executable: URL
    let arguments: [String]
    private let requestTimeout: TimeInterval
    private let transaction = NSLock()
    private var connection: Connection?
    private let revoked = NativeCancellation()
    private var pendingAXPrewarmFailure: [String: Any]?
    private var cleanup: [String: Any] = ["connectionClosed": true, "tunnelClosed": true]

    init(device: String, kind: String, executable: URL = Bundle.main.executableURL!,
         arguments: [String] = ["_observation-worker"], requestTimeout: TimeInterval = 16) {
        precondition(requestTimeout.isFinite && requestTimeout > 0 && requestTimeout <= 16)
        self.device = device; self.kind = kind; self.executable = executable; self.arguments = arguments
        self.requestTimeout = requestTimeout
    }
    func prewarm(afterHome: Bool = false, cancelled: () -> Bool = { false }) throws {
        transaction.lock(); defer { transaction.unlock() }
        // A capture may win the race with the background handshake. Leave its
        // generation intact even if the late prewarm has already been cancelled.
        if afterHome {
            guard kind == "ax", !revoked.isCancelled, !cancelled() else { throw NativeInputFrames.stale }
            if connection != nil { return }
        }
        let started = uptime
        pendingAXPrewarmFailure = nil
        do { _ = try open(deadline: started + 12, afterHome: afterHome, cancelled: cancelled) } catch {
            if kind == "ax" {
                pendingAXPrewarmFailure = AXReadDiagnostics.failure(error, stage: "ax.service_open", started: started)
            }
            retire()
            throw error
        }
    }

    var homeReleaseFailure: IPhoneUseError? {
        transaction.lock(); defer { transaction.unlock() }
        return unresolvedRelease
    }

    // Keep the first failed generation's evidence even after read-only recovery.
    private var unresolvedRelease: IPhoneUseError?

    // Returning Home can suspend the foreground app with a live accessibility
    // subscription. Retire only this generation, keeping the worker reusable.
    func releaseBeforeHome() throws -> [String: Any] {
        transaction.lock(); defer { transaction.unlock() }
        guard kind == "ax", !revoked.isCancelled else { throw NativeInputFrames.stale }
        // Never retire a replacement used by other controls for an already blocked Home.
        if let unresolvedRelease { throw unresolvedRelease }
        let previous = connection
        retire()
        if let unresolvedRelease { throw unresolvedRelease }
        guard !revoked.isCancelled else { throw NativeInputFrames.stale }
        guard let previous else { return [:] }
        return ["previousGeneration": previous.generation, "cleanup": previous.cleanup ?? [:]]
    }

    func read(startBefore: TimeInterval? = nil, demand: AXDemand = .full,
              cancelled: () -> Bool) throws -> [String: Any] {
        transaction.lock(); defer { transaction.unlock() }
        let deadline = uptime + requestTimeout
        var diagnostics = kind == "ax" ? AXReadDiagnostics(prewarmFailure: pendingAXPrewarmFailure) : nil
        pendingAXPrewarmFailure = nil
        // Only read-only acquisitions are retried, on a NEW generation, within the original deadline.
        for attempt in 0..<2 {
            if let startBefore, uptime >= startBefore { throw samplingEnded }
            let started = uptime
            var stage = "ax.service_open"
            do {
                let current = try open(deadline: deadline, cancelled: cancelled)
                stage = "ax.capture"
                if let startBefore, uptime >= startBefore { throw samplingEnded }
                var command: [String: Any] = ["op": "capture"]
                if demand != .full, kind == "ax", startBefore == nil {
                    command["axDemand"] = demand.rawValue
                }
                command["screenshotStartDeadline"] = startBefore
                var value = try exchange(command, on: current, deadline: deadline, cancelled: cancelled)
                if let diagnostics { value["axReadDiagnostics"] = diagnostics.completed(started: started) }
                return value
            } catch let error as IPhoneUseError where error.code == "capture_timeout" {
                throw error // An idle, healthy connection may outlive the sampling window.
            } catch {
                diagnostics?.record(AXReadDiagnostics.failure(error, stage: stage, started: started))
                retire()
                if attempt == 1 || revoked.isCancelled || cancelled() || uptime >= deadline
                    || startBefore.map({ uptime >= $0 }) == true
                    || (error as? IPhoneUseError)?.code == "observation_service_failed" {
                    throw diagnostics?.reporting(error) ?? error
                }
            }
        }
        throw IPhoneUseError("observation_worker_unavailable", "Observation connection unavailable")
    }

    // Only the observation between spelling and selection can reconnect. Keep the
    // transaction locked from the original lease through the one fresh acquisition.
    func readCandidates(lease: String, scoped: Bool, cancelled: () -> Bool) throws -> AXCandidateRead {
        transaction.lock(); defer { transaction.unlock() }
        let original = try currentAX(lease, cancelled: cancelled)
        let started = uptime, deadline = started + requestTimeout
        func capture(_ current: Connection) throws -> AXCandidateRead {
            var command = ["op": "capture"]
            if scoped { command["axDemand"] = "keyboard" }
            let value = try exchange(command, on: current, deadline: deadline, cancelled: cancelled)
            return try AXCandidateRead(value, device: device, scoped: scoped, lease: current.generation)
        }
        var diagnostics = AXReadDiagnostics(prewarmFailure: nil)
        do { return try capture(original) } catch {
            diagnostics.record(AXReadDiagnostics.failure(error, stage: "ax.capture", started: started))
            retire()
            guard AXCandidateRead.canRecover(error), !revoked.isCancelled, !cancelled(), uptime < deadline else {
                throw diagnostics.reporting(error)
            }
        }
        let retry = uptime
        var stage = "ax.service_open"
        do {
            let fresh = try open(deadline: deadline, cancelled: cancelled)
            stage = "ax.capture"
            var read = try capture(fresh)
            read.recovery = diagnostics.completed(started: retry)
            return read
        } catch {
            diagnostics.record(AXReadDiagnostics.failure(error, stage: stage, started: retry))
            retire()
            throw diagnostics.reporting(error)
        }
    }

    private func currentAX(_ lease: String, cancelled: () -> Bool) throws -> Connection {
        guard kind == "ax", let current = connection, current.generation == lease,
              !revoked.isCancelled, !cancelled()
        else { throw NativeInputFrames.stale }
        return current
    }

    var inputStateGeneration: String? {
        transaction.lock(); defer { transaction.unlock() }
        guard let connection, connection.inputStateAvailable else { return nil }
        return connection.generation
    }

    // A guard belongs to one prewarmed worker. Never reopen or retry it on a new connection.
    func readInputState(generation: String, cancelled: () -> Bool) throws -> [String: Any] {
        transaction.lock(); defer { transaction.unlock() }
        guard let current = connection, current.inputStateAvailable, current.generation == generation,
            !revoked.isCancelled, !cancelled() else { throw NativeInputFrames.stale }
        do {
            return try exchange(["op": "inputState"], on: current, deadline: uptime + requestTimeout,
                                cancelled: cancelled)
        } catch {
            retire()
            throw error
        }
    }

    private func exchange(_ operation: [String: Any], on current: Connection, deadline: TimeInterval,
                          cancelled: () -> Bool) throws -> [String: Any] {
        let identifier = UUID().uuidString
        var command = operation
        command["id"] = identifier
        command["generation"] = current.generation
        try send(command, to: current)
        let response = try wait(current, deadline: deadline, cancelled: cancelled)
        guard response["event"] as? String == "result", response["id"] as? String == identifier,
            let payload = response["value"] as? [String: Any], payload["deviceID"] as? String == device,
            connection === current, !revoked.isCancelled, !cancelled(), uptime < deadline else {
            throw IPhoneUseError(
                "observation_worker_stale", "Observation response no longer belongs to this request")
        }
        var result = payload
        result["connectionLease"] = [
            "generation": current.generation, "requestID": identifier, "state": "current"
        ]
        return result
    }
    func close() -> [String: Any] {
        revoked.cancel()
        transaction.lock(); defer { transaction.unlock() }
        retire()
        return cleanup
    }
    private var samplingEnded: IPhoneUseError {
        IPhoneUseError("capture_timeout", "Tap screenshot sampling has ended")
    }
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

// Process lifetime and generation-bound worker messages.
extension NativeObservationWorker {
    private func open(deadline: TimeInterval, afterHome: Bool = false, cancelled: () -> Bool) throws -> Connection {
        guard !revoked.isCancelled, !cancelled(), uptime < deadline else {
            throw IPhoneUseError("native_cancelled", "Observation session closed or expired")
        }
        if let connection, connection.process.isRunning { return connection }
        retire()
        let current = Connection()
        current.process.executableURL = executable
        current.process.arguments = arguments + [
            "--device", device, "--kind", afterHome ? "ax-handshake" : kind, "--generation", current.generation
        ]
        current.process.standardInput = current.input
        current.process.standardOutput = current.output
        current.process.standardError = FileHandle.nullDevice
        guard fcntl(current.input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw IPhoneUseError("observation_worker_pipe", "Cannot protect observation command pipe")
        }
        try current.process.run()
        connection = current
        try? current.input.fileHandleForReading.close()
        try? current.output.fileHandleForWriting.close()
        current.drained.enter()
        DispatchQueue.global(qos: .utility).async {
            defer {
                current.mailbox.finish(); try? current.output.fileHandleForReading.close(); current.drained.leave()
            }
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = Darwin.read(current.output.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count > 0 {
                    current.mailbox.append(Data(buffer.prefix(count)))
                } else if count < 0 && errno == EINTR { continue } else { break }
            }
        }
        let ready = try wait(current, deadline: deadline, cancelled: cancelled)
        guard ready["event"] as? String == "ready" else {
            throw IPhoneUseError("observation_worker_unavailable", "Observation service did not become ready")
        }
        current.inputStateAvailable = kind == "screenshot" && ready["inputStateAvailable"] as? Bool == true
        return current
    }
    private func send(_ command: [String: Any], to current: Connection) throws {
        var data = try jsonData(command); data.append(10)
        try current.input.fileHandleForWriting.write(contentsOf: data)
    }
    private func wait(
        _ current: Connection, deadline: TimeInterval, cancelled: () -> Bool
    ) throws -> [String: Any] {
        while uptime < deadline, !revoked.isCancelled, !cancelled(), connection === current {
            if let value = try current.mailbox.next() {
                guard value["generation"] as? String == current.generation else {
                    throw IPhoneUseError("observation_worker_stale", "Observation connection generation changed")
                }
                if value["event"] as? String == "closed" {
                    current.cleanup = value["cleanup"] as? [String: Any] ?? [:]
                    let failureCode = value["errorKind"] as? String == "connection"
                        ? "observation_connection_failed" : "observation_service_failed"
                    throw IPhoneUseError(
                        value["error"] is String ? failureCode : "observation_worker_closed",
                        value["error"] as? String ?? "Observation service closed",
                        diagnostics: kind == "ax" ? AXReadDiagnostics.workerFailure(value) : [:])
                }
                return value
            }
            current.mailbox.waitForOutput(until: min(deadline, uptime + 0.002))
        }
        throw IPhoneUseError("observation_worker_timeout", "Observation request cancelled or expired")
    }
    private func retire() {
        guard let current = connection else { return }
        connection = nil // Revoke publication before requesting shutdown or draining a late result.
        var facts = current.cleanup ?? ["connectionClosed": false, "tunnelClosed": false]
        try? send(["op": "close", "generation": current.generation], to: current)
        try? current.input.fileHandleForWriting.close()
        let deadline = uptime + 5
        while current.process.isRunning, uptime < deadline {
            if let value = try? current.mailbox.next(), value["event"] as? String == "closed",
                value["generation"] as? String == current.generation {
                facts = value["cleanup"] as? [String: Any] ?? [:]
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if current.process.isRunning { current.process.terminate() }
        if !waitForExit(current.process, timeout: 0.5) { kill(current.process.processIdentifier, SIGKILL) }
        let exited = waitForExit(current.process, timeout: 1)
        let drained = current.drained.wait(timeout: .now() + 1) == .success
        if !drained { try? current.output.fileHandleForReading.close() }
        while let value = try? current.mailbox.next() {
            if value["event"] as? String == "closed", value["generation"] as? String == current.generation {
                facts = value["cleanup"] as? [String: Any] ?? [:]
            }
        }
        facts["processExited"] = exited
        if !exited {
            facts["connectionClosed"] = false
            facts["tunnelClosed"] = false
        }
        recordCleanup(facts, for: current)
    }

    private func recordCleanup(_ reply: [String: Any], for current: Connection) {
        var facts = reply
        if kind == "ax" {
            // Only a JSON boolean can confirm closure. Preserve this generation's
            // own acknowledgement separately from the cumulative summary.
            let keys = ["connectionClosed", "tunnelClosed", "processExited", "subscriptionStopAcknowledged"]
            facts = reply.filter { key, value in
                guard keys.contains(key), let flag = value as? NSNumber else { return false }
                return CFGetTypeID(flag) == CFBooleanGetTypeID()
            }
            current.cleanup = facts
        }
        mergeCleanup(&facts, expectsLockdown: current.inputStateAvailable)
        cleanup = facts
        if kind == "ax", unresolvedRelease == nil,
            ["connectionClosed", "tunnelClosed", "processExited"].contains(where: { facts[$0] as? Bool != true }) {
            unresolvedRelease = IPhoneUseError("ax_release_uncertain", "Could not confirm AX release before Home",
                                              diagnostics: ["axCleanup": facts])
        }
    }

    // A replacement can only acknowledge its own resources. Keep one bounded summary
    // across generations. AX unsubscribe is diagnostic when the owned DTX stream closed.
    private func mergeCleanup(_ facts: inout [String: Any], expectsLockdown: Bool) {
        let usb = expectsLockdown || facts["lockdownSessionStarted"] != nil || facts["lockdownClosed"] != nil
        if usb && facts["lockdownClosed"] as? Bool != true { facts["lockdownClosed"] = false }
        for key in ["connectionClosed", "tunnelClosed"] where facts[key] as? Bool != true {
            facts[key] = false
        }
        for key in ["connectionClosed", "tunnelClosed", "processExited", "subscriptionStopAcknowledged",
                    "screenshotTransportClosed",
                    "lockdownClosed", "lockdownSessionStopped", "lockdownDisconnected"]
            where cleanup[key] as? Bool == false || facts[key] == nil {
            facts[key] = cleanup[key]
        }
        if cleanup["lockdownSessionStarted"] as? Bool == true { facts["lockdownSessionStarted"] = true }
        if facts["lockdownClosed"] as? Bool == false { facts["connectionClosed"] = false }
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
        // waitUntilExit pumps the calling run loop and can wait indefinitely on Foundation
        // exit notification work, even after isRunning is false. Keep every exit wait bounded.
        let deadline = uptime + timeout
        while process.isRunning, uptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
        return !process.isRunning
    }
}
