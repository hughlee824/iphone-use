import ArgumentParser
import Foundation
import IPhoneUseCore

struct StartLocal: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Create a Standard session, observe, open an app and run a local route without a model.",
        discussion: """
        Use --device without --session. Supply app, goal and the run-local fields, including optional timeoutSeconds.
        Optional fromHome requires a visible Home screen.
        Use scopeTitle for a specific visible header and idleSearch to reject active searches.
        Keep the returned session for review or resume-local. Disconnect it when finished.
        A session conflict never borrows another task's connection. Never repeat a pending start.
        """)
    @OptionGroup var options: SessionOptions
    @OptionGroup var presentation: AgentOutputOptions
    @Option(help: "Exact device identifier for a new Standard connection.") var device: String
    @Flag(help: "Read a JSON object from stdin (up to 65536 bytes).") var stdin = false
    @Flag(help: "Include bounded earlier screenshots as read-only evidence.") var includeHistory = false
    @Flag(inversion: .prefixedNo, help: "Prewarm preview frames on the new connection.")
    var prewarmPreview: Bool?

    func run() throws {
        guard stdin, !device.isEmpty else { throw ValidationError("Provide --device and the goal via --stdin") }
        guard options.session == nil else { throw ValidationError("Use start-local without --session") }
        let evidence = options.evidence
        let archive = evidence.directory.map { URL(fileURLWithPath: $0) }
        try output(agentOutput: presentation.agentOutput, evidenceDir: evidence.directory, history: includeHistory) {
            try withPlanInput { data, cancelled in
                let connection = try TaskConnection(device: device, prewarm: prewarmPreview)
                do {
                    var reply = try SessionClient.startLocal(data: data, evidence: archive, history: includeHistory,
                                                             cancelled: cancelled, startSession: connection.create)
                    reply["connection"] = connection.receipt
                    if cancelled() { connection.close(&reply) }
                    return reply
                } catch {
                    return try connection.failure(error, code: "local_start_failed")
                }
            }
        }
    }
}

/// Only a created, owned session may be used or closed by a standalone entry.
/// Retain the admission through connection, execution and any synchronous cleanup.
final class TaskConnection {
    typealias Reply = [String: Any]
    private let device: String
    private let selection: ModeSelection
    private let policy: PreviewViewerPolicy
    private let admission: UpgradeRuntime.Admission?
    private(set) var receipt: Reply?
    private var owner: String?

    init(device: String, prewarm: Bool?) throws {
        self.device = device
        selection = try ModeConfiguration().select(mode: nil, backend: nil, xctestrun: nil,
                                                   nativeEndpointInventory: nil)
        guard selection.mode == .standard else { throw ValidationError("This task requires Standard mode") }
        policy = PreviewViewerPolicy.standaloneTask(prewarm: prewarm)
        admission = try UpgradeRuntime.admission()
    }

    func create(idleTimeout: IdleTimeout, stop: @escaping () -> IPhoneUseError?) throws -> String {
        guard receipt == nil else { throw ValidationError("A task can only create one session") }
        let info = try SessionClient.connectNative(device: device, idleTimeout: idleTimeout,
                                                   modeSource: selection.source, prewarmPreview: policy.prewarm,
                                                   showPreviewViewer: policy.showViewer, stop: stop)
        receipt = info
        guard info["reused"] as? Bool == false, let session = info["session"] as? String, !session.isEmpty,
              let lifecycle = info["lifecycle"] as? Reply,
              lifecycle["ownership"] as? String == "created", lifecycle["disconnectOnFinish"] as? Bool == true else {
            throw ValidationError("New Standard session unavailable")
        }
        owner = session
        guard info["ok"] as? Bool == true, info["device"] as? String == device,
              let status = info["result"] as? Reply, status["deviceID"] as? String == device,
              status["backend"] as? String == "apple-native", status["controlAvailable"] as? Bool == true,
              info["mode"] as? String == "standard" else { throw ValidationError("Standard control unavailable") }
        return session
    }

    func failure(_ error: Error, code: String) throws -> Reply {
        guard let owner else { throw error }
        var reply: Reply = ["session": owner, "ok": false, "automaticReplayAllowed": false,
                            "error": ["code": code, "message": String(describing: error)]]
        reply["connection"] = receipt
        close(&reply)
        return reply
    }

    func close(_ reply: inout Reply) {
        guard let owner else { return }
        self.owner = nil
        let result = try? SessionClient.call(session: owner, operation: "disconnect")
        reply["disconnect"] = result ?? ["ok": false, "session": owner]
        let exit = result?["result"] as? Reply
        let cleanup = exit?["cleanup"] as? Reply
        guard result?["ok"] as? Bool == true, result?["session"] as? String == owner,
              cleanup?["shutdownAcknowledged"] as? Bool == true, cleanup?["connectionsClosed"] as? Bool == true,
              cleanup?["releaseUncertain"] as? Bool == false else {
            reply["cleanupUnconfirmed"] = true
            reply["ok"] = false
            return
        }
    }
}
