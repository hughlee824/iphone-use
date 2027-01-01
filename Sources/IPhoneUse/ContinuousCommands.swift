import ArgumentParser
import Foundation
import IPhoneUseCore

struct RunLocal: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run one Standard navigation, search and reading goal locally, with no model.",
        discussion: """
        Example input {"goal":"Find the warranty","route":["Support"],"reading":"document","terms":["Warranty"]}.
        Supply ordered queries, optional target and qualifiers for searches. Use require for initial context.
        Optional timeoutSeconds sets the overall deadline (default 90). Cancel with Ctrl-C or SIGTERM.
        Review evidence. On need_decision, resolve the obstacle on that observation with resume-local.
        """)
    @OptionGroup var input: ContinuousInput
    @Argument(help: "Current Standard observation oN.") var reference: String

    @Flag(help: "Include bounded earlier screenshots as read-only evidence.") var includeHistory = false

    func run() throws { try input.run(.local, reference: reference, includeHistory: includeHistory) }
}

struct ResumeLocal: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Resume one paused local route on the same observation with a correction.",
        discussion: """
        Supply the returned ticket, steps like task, and optional replace (first, insert or all).
        Optional timeoutSeconds applies to this call (default 90).
        Never repeat an unresolved input. A new observation or a different session invalidates the ticket.
        """)
    @OptionGroup var input: ContinuousInput
    @Argument(help: "Observation oN returned with the ticket.") var reference: String

    @Flag(help: "Include bounded earlier screenshots as read-only evidence.") var includeHistory = false

    func run() throws { try input.run(.resume, reference: reference, includeHistory: includeHistory) }
}

struct ContinuousInput: ParsableArguments {
    @OptionGroup var options: SessionOptions
    @OptionGroup var presentation: ActionObservationOptions
    @Flag(help: "Read a JSON object from stdin (up to 65536 bytes).") var stdin = false

    var evidence: URL? { options.evidence.directory.map { URL(fileURLWithPath: $0) } }
    var agentOutput: Bool { presentation.output.agentOutput }

    func run(_ entry: TaskEntry, reference: String, includeHistory: Bool = false) throws {
        guard stdin else { throw ValidationError("Provide the goal or correction via --stdin") }
        let session = try options.requiredSession()
        try output(agentOutput: agentOutput, evidenceDir: options.evidence.directory, history: includeHistory) {
            try withPlanInput { data, cancelled in
                try SessionClient.continuous(entry: entry, session: session, reference: reference,
                                             data: data, evidence: evidence, history: includeHistory,
                                             cancelled: cancelled)
            }
        }
    }
}

struct DelegateCodex: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Explicitly delegate a read-only Standard task using your Codex ChatGPT login.",
        discussion: """
        Provide {"app":"…","goal":"…"} and optional require, bounds, model and effort (low, medium or high).
        timeoutSeconds sets the overall deadline (default 210). Cancel with Ctrl-C or SIGTERM.
        Sends goal, authorized screenshots, AX and progress to an ephemeral Codex thread. No API key.
        Use --session with oN, or --device alone for a new, automatically closed Standard session.
        """)
    @OptionGroup var input: ContinuousInput
    @Argument(help: "Current Standard observation oN when using --session.") var reference: String?
    @Option(help: "Exact device identifier for a new standalone task.") var device: String?
    @Flag(inversion: .prefixedNo, help: "Prewarm frames for --device. On for local tasks even with piped JSON.")
    var prewarmPreview: Bool?

    func run() throws {
        guard input.stdin else { throw ValidationError("Provide the goal via --stdin") }
        if let device {
            guard input.options.session == nil, reference == nil, !device.isEmpty else {
                throw ValidationError("Use --device alone or --session with a current observation")
            }
            try output { try withPlanInput { try standalone(device, data: $0, cancelled: $1) } }
        } else {
            guard prewarmPreview == nil else { throw ValidationError("Only --device can set preview prewarming") }
            guard let reference else { throw ValidationError("Missing observation or --device") }
            try input.run(.delegated, reference: reference)
        }
    }

    private func standalone(_ device: String, data: Data, cancelled: @escaping () -> Bool) throws -> [String: Any] {
        let connection = try TaskConnection(device: device, prewarm: prewarmPreview)
        do {
            let response = try SessionClient.delegate(data: data, evidence: input.evidence,
                                                      cancelled: cancelled, startSession: connection.create)
            var result = input.evidence.map {
                EvidenceArchive.render(response, directory: $0, agentOutput: input.agentOutput)
            } ?? (input.agentOutput ? AgentOutput.render(response) : response)
            result["connection"] = connection.receipt
            connection.close(&result)
            return result
        } catch {
            return try connection.failure(error, code: "delegation_failed")
        }
    }
}
