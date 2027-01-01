import Foundation
import Network
import Darwin

public enum SessionClient {
    /// Compose existing host operations without replaying input or requiring a newer host protocol.
    public static func observing(session: String, action: [String: Any]) -> [String: Any] {
        observing(session: session, action: action) {
            let parent = action["session"] as? String == session ? action["id"] as? String : nil
            let fields = parent.map { ["followingAction": $0] } ?? [:]
            return try call(session: session, operation: "observe", fields: fields)
        }
    }

    static func observing(session: String, action: [String: Any], capture: () throws -> [String: Any])
        -> [String: Any] {
        if action["session"] as? String == session, let observation = action["observation"] as? [String: Any] {
            return [
                "session": session, "ok": action["ok"] as? Bool == true && observation["ok"] as? Bool == true,
                "action": action, "observation": observation
            ]
        }
        let rejected =
            action["session"] as? String == session && action["ok"] as? Bool == false
            && action["outcome"] as? String == "not_dispatched"
            && (action["requiresObservation"] == nil || action["requiresObservation"] as? Bool == false)
        if rejected {
            return [
                "session": session, "ok": false, "action": action,
                "observation": ["skipped": "not_dispatched"]
            ]
        }
        let observation: [String: Any]
        do { observation = try capture() } catch {
            observation = [
                "session": session, "ok": false,
                "error": [
                    "code": (error as? IPhoneUseError)?.code ?? "observation_failed",
                    "message": String(describing: error)
                ]
            ]
        }
        return [
            "session": session, "ok": action["ok"] as? Bool == true && observation["ok"] as? Bool == true,
            "action": action, "observation": observation
        ]
    }

    public static func connect(
        device: String, xctestrun: URL, idleTimeout: IdleTimeout, modeSource: String = "explicit_runner",
        previewPort: Int? = nil, previewOptional: Bool = false, prewarmPreview: Bool = false,
        showPreviewViewer: Bool = false, managedPreview: Bool? = nil, onProgress: (([String: Any]) -> Void)? = nil
    ) throws -> [String: Any] {
        guard FileManager.default.isReadableFile(atPath: xctestrun.path),
            xctestrun.pathExtension == "xctestrun"
        else {
            throw IPhoneUseError(
                "runner_not_built",
                "Run build-runner, then provide its readable .xctestrun path using --xctestrun")
        }
        return try connect(
            device: device, runnerPath: xctestrun.path, backend: "xctest", idleTimeout: idleTimeout,
            modeSource: modeSource, previewPort: previewPort, previewOptional: previewOptional,
            prewarmPreview: prewarmPreview, showPreviewViewer: showPreviewViewer,
            managedPreview: managedPreview ?? (prewarmPreview && previewPort == nil), onProgress: onProgress)
    }

    public static func connectNative(
        device: String, idleTimeout: IdleTimeout, endpointInventory: String? = nil,
        modeSource: String = "explicit_standard", prewarmPreview: Bool = false, showPreviewViewer: Bool = false,
        stop: (() -> IPhoneUseError?)? = nil
    ) throws -> [String: Any] {
        try connect(
            device: device, runnerPath: "", backend: "apple-native", idleTimeout: idleTimeout,
            endpointInventory: endpointInventory.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
            modeSource: modeSource, prewarmPreview: prewarmPreview, showPreviewViewer: showPreviewViewer,
            stop: stop)
    }

    private static func connect(
        device: String, runnerPath: String, backend: String, idleTimeout: IdleTimeout,
        endpointInventory: String? = nil,
        modeSource: String, previewPort: Int? = nil, previewOptional: Bool = false, prewarmPreview: Bool = false,
        showPreviewViewer: Bool = false, managedPreview: Bool? = nil, onProgress: (([String: Any]) -> Void)? = nil,
        stop: (() -> IPhoneUseError?)? = nil
    ) throws -> [String: Any] {
        umask(0o077)
        let session = "s" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let paths = try SessionPaths(session: session)
        try SessionPaths.secureDirectory(paths.directory)
        let config = HostConfiguration(
            session: session, device: device, xctestrun: runnerPath,
            idleTimeoutSeconds: idleTimeout.seconds, backend: backend,
            nativeEndpointInventory: endpointInventory,
            modeSource: modeSource, startupPreviewPort: previewPort, startupPreviewOptional: previewOptional,
            prewarmPreview: prewarmPreview, showPreviewViewer: showPreviewViewer,
            managedPreview: managedPreview, startupHandoff: true, notifyWhenReady: backend == "apple-native")
        try JSONEncoder().encode(config).write(to: paths.config, options: .atomic)
        FileManager.default.createFile(atPath: paths.log.path, contents: nil)
        let log = try FileHandle(forWritingTo: paths.log)
        defer { try? log.close() }
        let host = Process()
        host.executableURL = Bundle.main.executableURL
        host.arguments = ["_host", "--directory", paths.directory.path]
        host.standardOutput = log
        host.standardError = log
        let notify = config.notifyWhenReady == true
        let handoff = try SessionStartupHandoff.launch(host, notifyWhenReady: notify)
        onProgress?([
            "event": "connection_progress", "session": session, "phase": "starting",
            "requiresUserAction": false, "viewerManaged": config.managesRunnerPreview,
            "message":
                """
            Keep the iPhone unlocked. If Enable UI Automation appears, complete authentication on the phone\
             now. Do not send the passcode to the agent.
            """
        ])
        do {
            let result = try awaitHost(host, paths: paths, config: config,
                                       readiness: (notify ? handoff : nil, stop), onProgress: onProgress)
            if let reason = stop?() { throw reason }
            try SessionStartupHandoff.confirm(handoff)
            return result
        } catch {
            try? handoff.close()
            throw SessionExit.startupFailure(error, host: host, paths: paths, config: config)
        }
    }

    private static func awaitHost(
        _ host: Process, paths: SessionPaths, config: HostConfiguration,
        readiness: (handle: FileHandle?, stop: (() -> IPhoneUseError?)?), onProgress: (([String: Any]) -> Void)?
    ) throws -> [String: Any] {
        let session = config.session, device = config.device
        var previousProgress: Data?
        let deadline = ProcessInfo.processInfo.systemUptime + 150
        let ready = readiness.handle.map {
            SessionStartupHandoff.waitForReady($0, deadline: deadline, stop: readiness.stop)
        } ?? true
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let reason = readiness.stop?() { throw reason }
            if let onProgress,
                let data = try? Data(
                    contentsOf: paths.directory.appendingPathComponent("connection-progress.json")),
                data != previousProgress,
                var progress = try? jsonObject(data) {
                previousProgress = data; progress["event"] = "connection_progress"
                progress["session"] = session
                onProgress(progress)
            }
            let errorURL = paths.directory.appendingPathComponent("startup-error.json")
            if let data = try? Data(contentsOf: errorURL), let error = try? jsonObject(data) {
                throw IPhoneUseError(
                    error["code"] as? String ?? "host_start_failed",
                    error["message"] as? String ?? "Host startup failed")
            }
            guard ready, host.isRunning else {
                throw IPhoneUseError("host_start_failed", "Session host exited; see \(paths.log.path)")
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { break }
            let fields = config.managesRunnerPreview ? ["connecting": true] : [:]
            if let response = try? call(session: session, operation: "status", fields: fields,
                                        timeout: min(4, remaining)),
                response["ok"] as? Bool == true {
                try UpgradeRuntime.requireCurrent(response["hostRuntime"])
                var response = response
                response["directory"] = paths.directory.path
                response["device"] = device
                response["reused"] = false
                response["lifecycle"] = ["ownership": "created", "disconnectOnFinish": true]
                return response
            }
            Thread.sleep(forTimeInterval: max(0, min(0.2, deadline - ProcessInfo.processInfo.systemUptime)))
        }
        if host.isRunning { host.terminate() }
        throw IPhoneUseError(
            "connect_timeout", "Host did not become ready; cleanup requested. See \(paths.log.path)")
    }

    public static func call(session: String, operation: String, fields: [String: Any] = [:]) throws -> [String: Any] {
        try call(session: session, operation: operation, fields: fields,
                 timeout: TextInput.commandTimeout(for: operation, fields: fields))
    }

    public static func call(
        session: String, operation: String, fields: [String: Any] = [:], timeout: TimeInterval
    )
        throws -> [String: Any] {
        try call(paths: SessionPaths(session: session), session: session, operation: operation,
                 fields: fields, timeout: timeout)
    }

    static func call(paths: SessionPaths, session: String, operation: String, fields: [String: Any],
                     timeout: TimeInterval, requestID id: String = UUID().uuidString) throws -> [String: Any] {
        var request = fields
        request["id"] = id
        // Old hosts must reject new action semantics rather than silently auto-focus.
        let explicitAction = (DeviceAction.operations + ["type-with-method", "type-with-caret", "press-with-caret"])
            .contains(operation)
        request["version"] = explicitAction ? 2 : 1
        request["session"] = session
        request["op"] = operation
        do {
            let response = try JSONTransport.exchange(
                endpoint: .unix(path: paths.socket), request: request, timeout: timeout)
            guard response["session"] as? String == session else {
                throw TransportError(description: "Response session does not match", possiblySent: true)
            }
            return response
        } catch {
            let uncertain = (error as? TransportError)?.possiblySent ?? false
            let disconnect = operation == "disconnect" || operation == "upgrade-disconnect"
            if disconnect, uncertain,
                let recovered = SessionExit.disconnect(paths: paths, session: session, requestID: id) {
                return recovered
            }
            var response: [String: Any] = [
                "id": id, "session": session, "ok": false,
                "error": ["code": "session_unavailable", "message": String(describing: error)]
            ]
            if !uncertain, !FileManager.default.fileExists(atPath: paths.socket) {
                response["hint"] = "Compare --session exactly with this task's connect receipt before continuing."
            }
            if disconnect && uncertain {
                response["cleanupConfirmed"] = false
                response["outcome"] = "unknown"
            } else if operation == "upgrade-disconnect" {
                response["outcome"] = "not_dispatched"
            }
            if [
                "open", "task-open", "terminate", "relaunch", "text-finish", "text-prepare", "text-prepare-scoped",
                "text-prepare-rsd",
                "type-with-method", "record-start", "record-stop", "preview-start",
                "preview-start-current", "preview-stop", "viewer-show", "viewer-hide"
            ].contains(operation) || DeviceAction.operations.contains(operation) {
                response["outcome"] = uncertain ? "unknown" : "not_dispatched"
            }
            if let data = try? Data(contentsOf: paths.config),
                let config = try? JSONDecoder().decode(HostConfiguration.self, from: data),
                config.backend == "apple-native" {
                NativeRecovery.enrich(&response, control: nil)
            }
            return response
        }
    }
}
