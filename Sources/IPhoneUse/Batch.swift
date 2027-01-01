import ArgumentParser
import Darwin
import Foundation
import IPhoneUseCore

struct Batch: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a bounded Standard plan on the current observation. Return progress and the last observation.")
    @OptionGroup var options: SessionOptions
    @OptionGroup var presentation: ActionObservationOptions
    @Argument(help: "Current Standard observation oN.") var reference: String
    @Flag(help: "Read a JSON action array from stdin (up to 65536 bytes).") var stdin = false

    func run() throws {
        guard stdin else { throw ValidationError("Provide actions via --stdin") }
        let session = try options.requiredSession()
        try output(agentOutput: presentation.output.agentOutput, evidenceDir: options.evidence.directory) {
            try withPlanInput { data, cancelled in
                try SessionClient.batch(session: session, reference: reference, data: data, cancelled: cancelled)
            }
        }
    }
}

// The planner and the device can poll simultaneously. Once set, cancellation
// must be visible to both readers without consuming a signal.
private final class PlanCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    func cancel() { lock.withLock { stopped = true } }
    func requested() -> Bool { lock.withLock { stopped } }
}

// Drain the in-flight primitive on cancellation. Only a short-lived CLI
// installs the handler, never the device host or the planner.
func withPlanInput(_ run: (Data, @escaping () -> Bool) throws -> [String: Any]) throws -> [String: Any] {
    // Before a plan exists there is no input to drain. Leave Ctrl-C and
    // SIGTERM active even if the writer has stopped feeding standard input.
    var data = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount: 65537 - data.count), !chunk.isEmpty {
        data.append(chunk)
        if data.count > 65536 { break }
    }
    let cancellation = PlanCancellation()
    let handlers = [SIGTERM, SIGINT].map { number in
        let previous = signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { cancellation.cancel() }
        source.resume()
        return (number, source, previous)
    }
    defer {
        for (number, source, previous) in handlers {
            source.cancel()
            signal(number, previous)
        }
    }
    return try run(data, cancellation.requested)
}
