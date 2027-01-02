import CryptoKit
import Foundation

/// A task owns one ephemeral planning thread. The app server gets no device
/// tools. The only output consumed by the executor is a revalidated TaskStep.
final class CodexTaskPlanner: TaskPlanner {
    typealias Cancel = () -> Bool
    private let cancelled: Cancel
    private let timing: TaskTiming
    private let interruption = NativeCancellation()
    private var model: String?
    private var effort = "low"
    private var continuous = false
    private var directory: URL?
    private var connection: CodexConnection?
    private var threadID: String?
    private var turns = Set<String>()
    private var reviewDelivered = false

    init(timing: TaskTiming, cancelled: @escaping Cancel) {
        self.timing = timing
        let stopped = timing.interrupt(cancelled)
        self.cancelled = { [interruption] in interruption.isCancelled || stopped() }
    }

    convenience init(options: TaskReply, timing: TaskTiming, cancelled: @escaping Cancel) throws {
        self.init(timing: timing, cancelled: cancelled)
        guard let effort = (options["effort"] ?? "medium") as? String,
              ["low", "medium", "high"].contains(effort) else { throw TaskPlan.invalid }
        self.effort = effort
        continuous = true
        if let requested = options["model"] {
            guard let name = requested as? String, name.range(
                of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,79}\z"#, options: .regularExpression) != nil else {
                throw TaskPlan.invalid
            }
            model = name
        }
    }

    func interrupt() { interruption.cancel() }

    func prepare() throws { _ = try start() }

    func close() {
        connection?.close()
        connection = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        threadID = nil
        reviewDelivered = false
        turns.removeAll()
    }

    private func start() throws -> (CodexConnection, String) {
        if let connection, let threadID { return (connection, threadID) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("iphone-plan-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        directory = folder
        let client = try CodexConnection(directory: folder, cancelled: cancelled)
        connection = client
        let instructions = continuous ? TaskRoute.instructions : CodexDecision.instructions
        let id = try client.start(folder: folder, instructions: instructions, model: model)
        threadID = id
        return (client, id)
    }

    func decide(_ context: TaskReply, png: Data) throws -> TaskDecision {
        let image = PlannerAttachment(png, compact: continuous)
        return try CodexDecision.parse(turn(context, images: [image], schema: CodexDecision.schema))
    }

    func turn(_ context: TaskReply, images: [PlannerAttachment], schema: TaskReply,
              output: PlannerOutput? = nil) throws -> String {
        guard !cancelled() else { throw IPhoneUseError("task_cancelled", "Cancelled before delegation") }
        let began = CodexPipe.now
        let (connection, id) = try start()
        let prepared = CodexPipe.now
        guard let data = String(data: try jsonData(context), encoding: .utf8) else { throw TaskPlan.invalid }
        let review = continuous && context["phase"] as? String == "review"
        let guide = review && !reviewDelivered ? TaskReview.guide : ""
        var prompt: [TaskReply] = [["type": "text", "text": guide + data, "text_elements": []]]
        var bytes = 0
        for image in images {
            let frame = image.encoded
            bytes += frame.data.count
            let url = "data:image/" + frame.format + ";base64," + frame.data.base64EncodedString()
            prompt.append(["type": "image", "url": url])
        }
        let encoded = CodexPipe.now
        var params: TaskReply = ["threadId": id, "input": prompt, "effort": effort, "outputSchema": schema]
        // The delegate consumes only the structured decision, never reasoning summaries.
        if continuous { params["summary"] = "none" }
        let reply = try connection.call("turn/start", params)
        guard let turn = reply["turn"] as? TaskReply, let key = turn["id"] as? String, !key.isEmpty,
              turns.insert(key).inserted else { throw CodexPipe.unavailable }
        let submitted = CodexPipe.now
        defer {
            if let output {
                output.metrics = [
                    "threadTurn": turns.count,
                    "prepareSeconds": prepared - began, "encodeSeconds": encoded - prepared,
                    "submitSeconds": submitted - encoded, "contextBytes": data.utf8.count + guide.utf8.count,
                    "guideBytes": guide.utf8.count, "images": images.count,
                    "imageBytes": images.reduce(0) { $0 + $1.sourceBytes }, "transportImageBytes": bytes
                ]
                if turns.count == 1 { output.metrics["startup"] = connection.startup }
                // Identify the actual projection in this turn without copying UI text into timing records.
                output.metrics.merge(Self.axReceipts(context)) { _, updated in updated }
                output.metrics["submittedUptime"] = submitted
                output.metrics["completedUptime"] = CodexPipe.now
                if let first = output.firstDelta {
                    output.metrics["beforeOutputSeconds"] = first - submitted
                    output.metrics["afterOutputSeconds"] = CodexPipe.now - first
                }
            }
        }
        let answer = try complete(connection, thread: id, turn: key,
                                  until: CodexPipe.now + timing.remaining, output: output)
        if review { reviewDelivered = true }
        return answer
    }

    static func axReceipts(_ input: TaskReply) -> TaskReply {
        func fingerprint(_ text: String) -> TaskReply {
            let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            return ["axBytes": text.utf8.count, "axSHA256": digest]
        }
        var receipt = (input["ax"] as? String).map(fingerprint) ?? [:]
        var history: [TaskReply] = []
        for page in input["evidence"] as? [TaskReply] ?? [] {
            guard let id = page["observation"] as? String else { continue }
            var entry: TaskReply = ["observation": id]
            if let passages = page["axPassages"] as? [String], !passages.isEmpty {
                entry["passages"] = passages.map(fingerprint)
            }
            if let rows = page["readRows"] as? [TaskReply], !rows.isEmpty {
                entry["readRows"] = rows.compactMap { row -> TaskReply? in
                    guard let key = row["id"] as? String, let fields = row["fields"] as? [String] else { return nil }
                    return ["id": key, "fields": fields.map(fingerprint)]
                }
            }
            if entry.count > 1 { history.append(entry) }
        }
        if !history.isEmpty { receipt["axHistory"] = history }
        return receipt
    }

    private func complete(_ connection: CodexConnection, thread id: String, turn key: String, until deadline: Double,
                          output: PlannerOutput?) throws -> String {
        var stream = CodexDecision(thread: id, turn: key)
        while true {
            let event = try connection.next(until: deadline)
            if let decision = try stream.receive(event) { return decision }
            output?.receive(event, thread: id, turn: key)
        }
    }
}

final class CodexConnection {
    private let pipe: CodexPipe
    private var serial = 0
    private var pending: [TaskReply] = []
    private(set) var startup: [String: Double] = [:]

    init(directory: URL, cancelled: @escaping () -> Bool) throws {
        func command(_ args: [String]) throws -> Data {
            let child = try CodexPipe(arguments: args, directory: directory, cancelled: cancelled)
            defer { child.close() }
            return try child.collect()
        }
        let began = CodexPipe.now
        guard let features = String(data: try command(["features", "list"]), encoding: .utf8) else {
            throw CodexPipe.unavailable
        }
        let known = Set(features.split(separator: "\n").compactMap { $0.split(separator: " ").first.map(String.init) })
        var flags = try Self.flags(known)
        let discovered = CodexPipe.now
        let listed = try command(flags + ["mcp", "list", "--json"])
        guard let servers = try JSONSerialization.jsonObject(with: listed) as? [TaskReply] else {
            throw CodexPipe.unavailable
        }
        for record in servers {
            guard let name = record["name"] as? String,
                  name.range(of: "^[A-Za-z0-9_-]+\\z", options: .regularExpression) != nil else {
                throw CodexPipe.unavailable
            }
            flags += ["-c", "mcp_servers." + name + ".enabled=false"]
        }
        let configured = CodexPipe.now
        pipe = try CodexPipe(arguments: flags + ["app-server"], directory: directory, cancelled: cancelled)
        startup = ["featuresSeconds": discovered - began, "configSeconds": configured - discovered]
    }

    static func flags(_ features: Set<String>) throws -> [String] {
        guard features.contains("shell_tool") else { throw CodexPipe.unavailable }
        let disabled: Set<String> = [
            "shell_tool", "unified_exec", "apps", "plugins", "hooks", "plugin_hooks", "memories", "multi_agent",
            "browser_use", "browser_use_external", "computer_use", "in_app_browser", "image_generation", "view_image",
            "sleep_tool", "tool_suggest", "web_search_request", "web_search_cached", "standalone_web_search",
            "skill_mcp_dependency_install", "request_permissions_tool", "js_repl", "js_repl_tools_only", "code_mode",
            "code_mode_only", "apply_patch_freeform", "cron", "remote_control", "multi_agent_v2", "goals"
        ]
        return disabled.intersection(features).sorted().flatMap { ["--disable", $0] }
            + ["-c", "model_provider=\"openai\"", "-c", "web_search=\"disabled\"", "-c", "project_doc_max_bytes=0",
               "-c", "analytics.enabled=false", "-c", "approval_policy=\"on-request\"",
               "-c", "sandbox_mode=\"read-only\""]
    }

    func start(folder: URL, instructions: String, model: String? = nil) throws -> String {
        let began = CodexPipe.now
        _ = try call("initialize", ["clientInfo": ["name": "iphone_use_task", "version": "1"]])
        try pipe.send(["method": "initialized"], until: CodexPipe.now + 5)
        let initialized = CodexPipe.now
        let account = try call("account/read", ["refreshToken": false])
        guard (account["account"] as? TaskReply)?["type"] as? String == "chatgpt" else { throw CodexPipe.unavailable }
        var fields: TaskReply = [
            "cwd": folder.path, "baseInstructions": instructions, "ephemeral": true, "modelProvider": "openai",
            "sandbox": "read-only", "approvalPolicy": "on-request", "config": ["web_search": "disabled"]
        ]
        fields["model"] = model
        let beganThread = CodexPipe.now
        let deadline = beganThread + 25
        let session = try CodexStartup(parameters: fields, send: { method, params in
            try send(method, params, until: deadline)
        }, receive: { try pipe.receive(until: deadline) })
        startup["initializeSeconds"] = initialized - began
        // Preserve the additive breakdown. Report overlapping time separately.
        startup["isolationSeconds"] = session.isolated - initialized
        startup["threadSeconds"] = max(0, session.created - session.isolated)
        startup["threadOverlapSeconds"] = min(session.created, session.isolated) - beganThread
        startup["instructionBytes"] = Double(instructions.utf8.count)
        return session.id
    }

    private func send(_ method: String, _ params: TaskReply, until deadline: TimeInterval) throws -> Int {
        serial += 1
        try pipe.send(["id": serial, "method": method, "params": params], until: deadline)
        return serial
    }

    func call(_ method: String, _ params: TaskReply) throws -> TaskReply {
        pending.removeAll(keepingCapacity: true)
        let deadline = CodexPipe.now + 25
        let request = try send(method, params, until: deadline)
        while true {
            let event = try pipe.receive(until: deadline)
            if event["id"] != nil {
                guard event["method"] == nil, event["id"] as? Int == request, let result = event["result"] as? TaskReply
                else { throw CodexPipe.unavailable }
                return result
            }
            if method == "turn/start" {
                guard pending.count < 512 else { throw CodexPipe.unavailable }
                pending.append(event)
            }
        }
    }

    func next(until deadline: Double) throws -> TaskReply {
        if !pending.isEmpty { return pending.removeFirst() }
        return try pipe.receive(until: deadline)
    }

    func close() { pipe.close() }
}
