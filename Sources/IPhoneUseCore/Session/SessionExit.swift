import Foundation

enum SessionExit {
    private static func stopped(_ facts: [String: Any], config: HostConfiguration) -> Bool {
        let key = config.backend == "apple-native" ? "backendStopped" : "runnerProcessExited"
        return facts[key] as? Bool == true && facts["shutdownAcknowledged"] as? Bool == true
    }

    static func clean(_ facts: [String: Any], config: HostConfiguration) -> Bool {
        let paste = facts["touchPaste"] as? [String: Any]
        return stopped(facts, config: config) && paste?["pasteboardRestoreAcknowledged"] as? Bool == true
            && paste?["connectionsClosed"] as? Bool == true && facts["observationCacheRemoved"] as? Bool == true
    }

    static func startupFailure(_ error: Error, host: Process, paths: SessionPaths, config: HostConfiguration,
                               timeout: TimeInterval = 10) -> IPhoneUseError {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while host.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let exited = !host.isRunning
        let confirmed = exited && startupClean(paths: paths, config: config, pid: host.processIdentifier)
        let status = confirmed ? "Cleanup confirmed." : "Cleanup unconfirmed. Check \(paths.directory.path)."
        return IPhoneUseError((error as? IPhoneUseError)?.code ?? "host_start_failed", "\(error) \(status)",
                             diagnostics: ["session": config.session, "hostExited": exited,
                                           "cleanupConfirmed": confirmed])
    }

    private static func startupClean(paths: SessionPaths, config: HostConfiguration, pid: Int32) -> Bool {
        func receipt(_ url: URL) -> [String: Any]? {
            guard let data = try? Data(contentsOf: url), let result = try? jsonObject(data),
                  result["session"] as? String == config.session, result["hostPid"] as? Int32 == pid else { return nil }
            return result
        }
        if let result = receipt(paths.exit), let cleanup = result["cleanup"] as? [String: Any] {
            return clean(cleanup, config: config)
        }
        // Listener construction failed before any command or observation could be admitted.
        guard let early = receipt(paths.directory.appendingPathComponent("startup-cleanup.json")) else { return false }
        return stopped(early, config: config)
    }

    // The client may have lost just the reply. Never send another disconnect, and never
    // substitute a different request, an idle expiry or an uncorrelated legacy receipt.
    static func disconnect(paths: SessionPaths, session: String, requestID: String,
                           timeout: TimeInterval = 5) -> [String: Any]? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if let data = try? Data(contentsOf: paths.exit) {
                guard let result = try? jsonObject(data), result["session"] as? String == session,
                      result["reason"] as? String == "disconnect", result["requestID"] as? String == requestID,
                      let facts = result["cleanup"] as? [String: Any],
                      let configData = try? Data(contentsOf: paths.config),
                      let config = try? JSONDecoder().decode(HostConfiguration.self, from: configData),
                      config.session == session else { return nil }
                var response = config.modeSelection.result
                if config.managesRunnerPreview { response["viewerManaged"] = true }
                response["id"] = requestID
                response["session"] = session
                response["ok"] = clean(facts, config: config)
                response["result"] = result
                return response
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        } while true
    }
}
