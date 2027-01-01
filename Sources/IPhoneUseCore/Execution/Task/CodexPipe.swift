import Darwin
import Foundation

/// Only for the explicitly selected local Codex installation. No shell,
/// inherited provider credentials, user working directory or stderr forwarding.
final class CodexPipe {
    static let unavailable = IPhoneUseError("task_codex_unavailable",
        "Use the caller to continue. Codex CLI with a ChatGPT login and an isolated planner is required.")
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let cancelled: () -> Bool
    private var buffer = Data()
    private var closed = false
    private static let allowed = Set([
        "HOME", "LOGNAME", "USER", "TMPDIR", "LANG", "LC_ALL", "TZ", "PATH", "CODEX_HOME"
    ])

    init(arguments: [String], directory: URL, cancelled: @escaping () -> Bool) throws {
        self.cancelled = cancelled
        let env = ProcessInfo.processInfo.environment.filter { Self.allowed.contains($0.key) }
        let paths = (env["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
        let candidates = paths.map { URL(fileURLWithPath: String($0)).appendingPathComponent("codex") }
        guard let file = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw Self.unavailable
        }
        process.currentDirectoryURL = directory
        process.executableURL = file
        process.arguments = arguments
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0, fcntl(writer, F_SETFL, O_NONBLOCK) == 0 else {
            throw Self.unavailable
        }
        try process.run()
    }

    deinit { close() }

    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        guard process.isRunning else { return }
        process.terminate()
        let until = Self.now + 0.6
        while process.isRunning && Self.now < until { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    private func wait(_ descriptorNumber: Int32, for event: Int32, until deadline: Double) throws {
        var descriptor = pollfd(fd: descriptorNumber, events: Int16(event), revents: 0)
        while Self.now < deadline {
            guard !cancelled() else { throw IPhoneUseError("task_cancelled", "Cancelled planning") }
            let ready = Darwin.poll(&descriptor, 1, 100)
            if ready > 0 { return }
            if ready < 0 && errno != EINTR { throw Self.unavailable }
        }
        throw IPhoneUseError("task_planner_timeout", "The planner did not respond within its time limit")
    }

    func send(_ packet: TaskReply, until deadline: Double) throws {
        let descriptorNumber = input.fileHandleForWriting.fileDescriptor
        var data = try jsonData(packet)
        data.append(10)
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { throw Self.unavailable }
            var offset = 0
            while offset < bytes.count {
                try wait(descriptorNumber, for: POLLOUT, until: deadline)
                let sent = Darwin.write(descriptorNumber, start.advanced(by: offset), bytes.count - offset)
                if sent < 0 && [EINTR, EAGAIN].contains(errno) { continue }
                guard sent > 0 else { throw Self.unavailable }
                offset += sent
            }
        }
    }

    private func read(until deadline: Double) throws -> Bool {
        let descriptorNumber = output.fileHandleForReading.fileDescriptor
        try wait(descriptorNumber, for: POLLIN, until: deadline)
        var bytes = [UInt8](repeating: 0, count: 65_536)
        let count = Darwin.read(descriptorNumber, &bytes, bytes.count)
        if count < 0 && errno == EINTR { return true }
        guard count >= 0, buffer.count + count <= 40 << 20 else { throw Self.unavailable }
        buffer.append(contentsOf: bytes.prefix(count))
        return count > 0
    }

    func receive(until deadline: Double) throws -> TaskReply {
        var start = buffer.startIndex
        while true {
            if let end = buffer[start...].firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                return try jsonObject(line)
            }
            start = buffer.endIndex
            guard try read(until: deadline) else { throw Self.unavailable }
        }
    }

    func collect() throws -> Data {
        try input.fileHandleForWriting.close()
        let deadline = Self.now + 10
        while try read(until: deadline) {}
        while process.isRunning && Self.now < deadline {
            if cancelled() { throw TaskTiming.cancelled }
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard !process.isRunning, process.terminationStatus == 0 else { throw Self.unavailable }
        return buffer
    }
}
