import ArgumentParser
import Foundation
import IPhoneUseCore

struct TaskCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "task",
        abstract: "Run a bounded Standard navigation or reading plan. Review the returned evidence.",
        discussion: """
        Provide {"goal":"…","app":"…","steps":[{"op":"navigate","text":"…"},{"op":"read","limit":2}]}.
        The default runs locally. Explicit provider "codex" sends the goal, progress, AX and screenshot to
        a private Codex planning thread using the existing ChatGPT login. Never repeat unresolved input.
        Optional timeoutSeconds covers the whole task. Use Ctrl-C or SIGTERM to cancel.
        """)
    @OptionGroup var options: SessionOptions
    @OptionGroup var presentation: ActionObservationOptions
    @Argument(help: "Current Standard observation oN.") var reference: String
    @Flag(help: "Read a JSON task object from stdin (up to 65536 bytes).") var stdin = false

    func run() throws {
        guard stdin else { throw ValidationError("Provide the plan via --stdin") }
        let session = try options.requiredSession()
        let directory = options.evidence.directory
        try output(agentOutput: presentation.output.agentOutput, evidenceDir: directory) {
            try withPlanInput { data, cancelled in
                try SessionClient.task(session: session, reference: reference, data: data,
                                       evidence: directory.map { URL(fileURLWithPath: $0) }, cancelled: cancelled)
            }
        }
    }
}
