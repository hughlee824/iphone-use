import ArgumentParser
import IPhoneUseCore
import Foundation

struct SessionOptions: ParsableArguments {
    @Option(help: "Session identifier returned by connect.") var session: String?
    @OptionGroup var evidence: EvidenceOptions

    func requiredSession() throws -> String {
        guard let session else { throw ValidationError("--session is required") }
        return session
    }
}

@main
struct IPhoneUse: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "iphone-use", abstract: "Eyes and hands for agents operating a real iPhone.",
        version: UpgradeRuntime.identity,
        subcommands: [
            Diagnostics.self, Configuration.self, Setup.self, BuildRunner.self, Devices.self, Sessions.self,
            Upgrade.self, PrepareUpgrade.self, Connect.self,
            Status.self,
            Apps.self, Open.self, Terminate.self, Relaunch.self, Observe.self, Inspect.self, Tap.self,
            DoubleTap.self,
            Pinch.self, LongPress.self, Swipe.self, Home.self, Focus.self, Clear.self, TypeText.self, TextPrepare.self,
            TextFinish.self, Batch.self, TaskCommand.self, RunLocal.self, ResumeLocal.self, StartLocal.self,
            DelegateCodex.self,
            Press.self, RecordStart.self, RecordStop.self, Preview.self, Viewer.self, Disconnect.self, Host.self,
            SessionCacheGuardCommand.self, AuthorizationMonitor.self, AXPObserveHost.self, ObservationWorkerHost.self,
            AXAutomationCommand.self, AXTextCommand.self,
            PreviewServiceHost.self, PreviewCaptureHostCommand.self, ViewerCommand.self,
            PreviewRevoke.self, PreviewServiceStop.self
        ])
    @OptionGroup var options: SessionOptions
}

struct EvidenceOptions: ParsableArguments {
    @Option(
        name: .customLong("evidence-dir"),
        help: "Save a private receipt and returned observation files here; never retries input.")
    var directory: String?

    mutating func validate() throws {
        if let directory, directory.isEmpty { throw ValidationError("--evidence-dir must not be empty") }
    }
}

func output(
    compact: Bool = false, agentOutput: Bool = false, evidenceDir: String? = nil, history: Bool = false,
    _ operation: () throws -> [String: Any]
) throws {
    var response: [String: Any]
    do { response = try operation() } catch {
        response = [
            "ok": false,
            "error": [
                "code": (error as? IPhoneUseError)?.code ?? "command_failed",
                "message": String(describing: error)
            ]
        ]
    }
    // Earlier screenshots are transport-only, never duplicate them into a receipt.
    let pictures = history ? response.removeValue(forKey: "earlierScreens") : nil
    var presented = evidenceDir.map {
        EvidenceArchive.render(response, directory: URL(fileURLWithPath: $0), agentOutput: agentOutput)
    } ?? (agentOutput ? AgentOutput.render(response) : response)
    if let pictures { presented["earlierScreens"] = pictures }
    if compact, evidenceDir == nil, response["ok"] as? Bool == true, let result = response["result"] as? [String: Any],
        let text = result["text"] as? String {
        print(text)
        if let recovery = result["recovery"] as? [String: Any],
            recovery["nextAction"] as? String == "reconnect_and_observe",
            let message = recovery["message"] as? String {
            FileHandle.standardError.write(Data("Control unavailable. \(message)\n".utf8))
        }
    } else {
        print(
            String(
                data: try jsonData(presented), encoding: .utf8)!)
    }
    if response["ok"] as? Bool != true { throw ExitCode.failure }
}

struct AgentOutputOptions: ParsableArguments {
    @Flag(
        help:
            """
            Return a concise diagnostic summary and a private temporary receipt path containing the full\
             response. Does not change execution or exit status.
            """
    ) var agentOutput = false
}

struct ActionObservationOptions: ParsableArguments {
    @OptionGroup var output: AgentOutputOptions
    @Flag(
        help:
            """
            Follow this action with a fresh observation. Return JSON with separate action and observation\
             results; never replay input.
            """
    ) var observe = false
}

func outputAction(
    session: String, observe: Bool, agentOutput: Bool, evidenceDir: String? = nil,
    _ operation: () throws -> [String: Any]
) throws {
    try output(agentOutput: agentOutput, evidenceDir: evidenceDir) {
        let action = try operation()
        return observe ? SessionClient.observing(session: session, action: action) : action
    }
}
