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

// Drain the in-flight primitive on cancellation. Only a short-lived CLI
// installs the handler, never the device host or the planner.
func withPlanInput(_ run: (Data, @escaping () -> Bool) throws -> [String: Any]) throws -> [String: Any] {
    let cancelled = DispatchSemaphore(value: 0)
    let previous = signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    source.setEventHandler { cancelled.signal() }
    source.resume()
    defer {
        source.cancel()
        signal(SIGTERM, previous)
    }
    var data = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount: 65537 - data.count), !chunk.isEmpty {
        data.append(chunk)
        if data.count > 65536 { break }
    }
    return try run(data) {
        guard cancelled.wait(timeout: .now()) == .success else { return false }
        cancelled.signal()
        return true
    }
}
