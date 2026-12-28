import Foundation
import Darwin

final class SessionHost {
    let paths: SessionPaths
    let diagnostics: SessionDiagnostics?
    let config: HostConfiguration
    let backend: SessionBackend
    let touchPaste: TouchPasteSession
    let taskControl = TaskControlSession()
    let observations: ObservationCache
    private let upgrade = HostUpgrade()
    private let control = DispatchQueue(label: "iphone-use.host.control")
    private let work = DispatchQueue(label: "iphone-use.host.device")
    private let done = DispatchSemaphore(value: 0)
    private var lifecycle: SessionLifecycle
    private var server: JSONServer?
    private var timer: DispatchSourceTimer?
    private var previewCheckPending = false
    private var lastPreviewCheck = 0.0
    private var signals: [DispatchSourceSignal] = []
    private var startupWatch: DispatchSourceRead?
    private var backendInfo: [String: Any] = [:]

    init(
        config: HostConfiguration, paths: SessionPaths, backend: SessionBackend,
        touchPaste: TouchPasteSession? = nil, diagnosticPreferences: DiagnosticPreferences? = nil
    ) {
        diagnostics = try? SessionDiagnostics(
            root: paths.directory.deletingLastPathComponent(), session: config.session,
            mode: config.modeSelection.mode.rawValue,
            preferences: diagnosticPreferences ?? DiagnosticPreferences.configured())
        self.config = config
        self.paths = paths
        self.backend = backend
        self.touchPaste = touchPaste ?? TouchPasteSession(config: config)
        observations = ObservationCache(directory: paths.directory)
        lifecycle = SessionLifecycle(timeout: config.idleTimeoutSeconds)
        backend.setEventDeliveryQueue(work)
    }

    func run(startupInput: FileHandle = .standardInput) throws {
        try? diagnostics?.lifecycle("connect", level: .info)
        do {
            let server = try JSONServer(path: paths.socket)
            self.server = server
            server.onRequest = { [self] request, reply in
                control.async { self.receive(request, reply: reply) }
            }
            server.onFailure = { [self] error in
                control.async { self.close(reason: "ipc_failed: \(error)") }
            }
            installShutdownHandlers(startupInput)
            server.start { [self] in
                control.async {
                    guard self.lifecycle.phase == .starting else { return }
                    self.work.async { self.startBackend(startupInput) }
                }
            }
            startupWatch?.resume()
            done.wait()
            timer?.cancel()
            signals.forEach { $0.cancel() }
            try? FileManager.default.removeItem(atPath: paths.socket)
        } catch {
            var cleanup = backend.stop()
            cleanup["session"] = config.session
            cleanup["hostPid"] = ProcessInfo.processInfo.processIdentifier
            try? saveJSON(cleanup, to: paths.directory.appendingPathComponent("startup-cleanup.json"))
            throw error
        }
    }

    private func startBackend(_ startupInput: FileHandle) {
        do {
            let info = try backend.start()
            control.async { [self] in
                backendInfo = info
                guard lifecycle.phase == .starting else { return }
                lifecycle.ready(at: ProcessInfo.processInfo.systemUptime)
                startTimer()
                if config.notifyWhenReady == true, !SessionStartupHandoff.notify(startupInput, ready: true) {
                    close(reason: "connect_abandoned")
                }
            }
        } catch {
            try? saveJSON(
                ["code": (error as? IPhoneUseError)?.code ?? "host_start_failed", "message": String(describing: error)],
                to: paths.directory.appendingPathComponent("startup-error.json"))
            if config.notifyWhenReady == true { SessionStartupHandoff.notify(startupInput, ready: false) }
            control.async { self.close(reason: "startup_failed") }
        }
    }

    private func installShutdownHandlers(_ startupInput: FileHandle) {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: control)
            source.setEventHandler { [self] in close(reason: "signal") }
            source.resume()
            signals.append(source)
        }
        if config.startupHandoff == true {
            startupWatch = SessionStartupHandoff.watch(startupInput, queue: control) { [weak self] in
                self?.close(reason: "connect_abandoned")
            }
        }
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: self.control)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [self] in
            let now = ProcessInfo.processInfo.systemUptime
            if lifecycle.isExpired(at: now) { close(reason: "idle_timeout") }
            if lifecycle.phase == .ready, !previewCheckPending, now - lastPreviewCheck >= 2 {
                previewCheckPending = true; lastPreviewCheck = now
                work.async {
                    if self.backend.previewTick() {
                        self.observations.invalidate("preview_display_changed")
                    }
                    self.control.async { self.previewCheckPending = false }
                }
            }
        }
        timer.resume()
        self.timer = timer
    }

    private func receive(_ request: [String: Any], reply originalReply: @escaping JSONServer.Reply) {
        let admission = HostRequest(request, config: config, reply: originalReply)
        guard admission.validate() else {
            recordRejection(admission)
            return
        }
        let operation = admission.operation
        let id = admission.id
        let reply = admission.reply
        if operation == "upgrade-check" || operation == "upgrade-disconnect" {
            receiveUpgrade(admission)
            return
        }
        if operation == "disconnect", lifecycle.phase == .starting {
            backend.cancelCurrent()
            close(reason: "disconnect", requestID: id, reply: reply)
            return
        }
        let pendingAtAdmission = lifecycle.pending
        guard lifecycle.accept(at: ProcessInfo.processInfo.systemUptime) else {
            admission.reject("session_closed", "Session has expired or is closing; connect again")
            recordRejection(admission)
            if lifecycle.isExpired(at: ProcessInfo.processInfo.systemUptime) { close(reason: "idle_timeout") }
            return
        }
        if operation == "disconnect" {
            close(reason: "disconnect", requestID: id, reply: reply)
            return
        }
        work.async { [self] in
            let execution = HostRequestExecution(host: self, admission: admission)
            execution.run()
            control.sync {
                lifecycle.finish(effective: execution.effective, at: ProcessInfo.processInfo.systemUptime)
                var response = execution.response
                if operation == "status" {
                    response["pendingOperationsAtRequest"] = pendingAtAdmission
                    response["hostRuntime"] = UpgradeRuntime.identity
                    response["hostPid"] = ProcessInfo.processInfo.processIdentifier
                    response["idleTimeoutSeconds"] = config.idleTimeoutSeconds
                    response["idleRemainingSeconds"] = max(
                        0,
                        config.idleTimeoutSeconds
                            - (ProcessInfo.processInfo.systemUptime - lifecycle.lastActivity))
                }
                reply(response, {})
            }
        }
    }

    private func receiveUpgrade(_ admission: HostRequest) {
        guard upgrade.matches(admission) else { return upgrade.reply(admission, .changed) }
        guard lifecycle.pending == 0, lifecycle.accept(at: ProcessInfo.processInfo.systemUptime) else {
            return upgrade.reply(admission, .busy)
        }
        // Read ownership on the device queue. If another command was admitted meanwhile,
        // it must finish undisturbed before a new upgrade attempt can close this host.
        work.async { [self] in
            let hardware = backend.upgradeDevice
            let blocker = touchPaste.pending ? .clipboard : backend.upgradeBlocker
            control.sync {
                lifecycle.finish(effective: false, at: ProcessInfo.processInfo.systemUptime)
                guard lifecycle.phase == .ready, lifecycle.pending == 0 else {
                    return upgrade.reply(admission, .busy)
                }
                if blocker == nil, admission.operation == "upgrade-disconnect" {
                    close(reason: "disconnect", requestID: admission.id, reply: admission.reply)
                } else {
                    upgrade.reply(admission, blocker, hardware: hardware)
                }
            }
        }
    }

    private func recordRejection(_ admission: HostRequest) {
        guard lifecycle.phase != .closing, admission.request["session"] as? String == config.session,
            let code = admission.rejectionCode, let diagnostics else { return }
        let operation = admission.operation
        guard admission.appAction || DeviceAction.operations.contains(operation)
            || ["observe", "text-prepare", "text-finish"].contains(operation) else { return }
        let facts: [String: Any] = ["operation": operation, "phase": "rejected", "outcome": "not_dispatched",
                                    "requestID": UUID(uuidString: admission.id)?.uuidString ?? UUID().uuidString,
                                    "errorCode": code]
        work.async { try? diagnostics.event(facts, level: .warn) }
    }

    private func close(reason: String, requestID: String? = nil, reply: JSONServer.Reply? = nil) {
        guard lifecycle.phase != .closing else { return }
        lifecycle.close()
        startupWatch?.cancel()
        if reason == "signal" || reason == "connect_abandoned" || reason.hasPrefix("ipc_failed") {
            backend.cancelCurrent()
        }
        timer?.cancel()
        server?.stopAccepting()
        // Already admitted work finishes first on this same serial queue.
        work.async { [self] in
            // Native health and HID availability may have changed since startup.
            // Its status is local; do not add a Runner request to XCTest teardown.
            let finalBackendInfo =
                config.backend == "apple-native" ? (try? backend.status()) ?? backendInfo : backendInfo
            let touchPasteCleanup = touchPaste.close()
            var cleanup = backend.stop()
            cleanup["touchPaste"] = touchPasteCleanup
            do { try observations.clear(); cleanup["observationCacheRemoved"] = true } catch {
                cleanup["observationCacheRemoved"] = false; cleanup["cacheError"] = String(describing: error)
            }
            let clean = SessionExit.clean(cleanup, config: config)
            var result: [String: Any] = [
                "session": config.session, "reason": reason,
                "hostPid": ProcessInfo.processInfo.processIdentifier, "backend": finalBackendInfo,
                "cleanup": cleanup, "endedAt": Date().timeIntervalSince1970
            ]
            result["requestID"] = requestID
            do {
                try saveJSON(result, to: paths.exit)
                try diagnostics?.lifecycle(reason.hasPrefix("ipc_failed") ? "ipc_failed" : reason,
                                           level: clean && ["idle_timeout", "disconnect"].contains(reason)
                                               ? .info : .error, clean: clean, cleanup: cleanup)
            } catch {
                result["diagnosticPersistenceError"] = true
            }
            if let reply, let requestID {
                reply(
                    ["id": requestID, "session": config.session, "ok": clean, "result": result],
                    { self.done.signal() })
            } else {
                done.signal()
            }
        }
    }
}

public func runHost(directory: URL) throws {
    umask(0o077)
    setsid()
    let paths = SessionPaths(directory: directory)
    do {
        try SessionPaths.secureDirectory(directory)
        let config = try JSONDecoder().decode(HostConfiguration.self, from: Data(contentsOf: paths.config))
        let backend: SessionBackend
        switch config.backend ?? "xctest" {
        case "xctest": backend = XCTestBackend(config: config, paths: paths)
        case "apple-native": backend = AppleDeviceBackend(config: config, paths: paths)
        default: throw IPhoneUseError("unsupported_backend", "Unknown session backend")
        }
        let host = SessionHost(config: config, paths: paths, backend: backend)
        let cacheLease = config.startupHandoff == true
            ? try SessionCacheGuard.launch(paths, session: config.session, cache: host.observations) : nil
        defer { try? cacheLease?.close() }
        try host.run()
    } catch {
        try? saveJSON(
            [
                "code": (error as? IPhoneUseError)?.code ?? "host_start_failed",
                "message": String(describing: error)
            ],
            to: directory.appendingPathComponent("startup-error.json"))
        throw error
    }
}
