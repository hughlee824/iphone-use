import Foundation

struct PreviewOwner {
    let device: String
}

final class PreviewServiceClient {
    let directory: URL
    let port: UInt16
    private let authorization: String

    init(port: UInt16, directory: URL? = nil) throws {
        self.port = port
        let environment = ProcessInfo.processInfo.environment
        let config = environment["IPHONE_USE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".iphone-use")
        self.directory = directory ?? config.appendingPathComponent("previews/\(port)")
        guard self.directory.appendingPathComponent("ipc.sock").path.utf8.count < 104 else {
            throw IPhoneUseError("state_path_too_long", "Preview configuration path is too long for IPC")
        }
        try SessionPaths.secureDirectory(self.directory)
        // Serialize credential creation with service startup and other clients.
        let lock = try Self.startupLock(directory: self.directory)
        defer { withExtendedLifetime(lock) {} }
        authorization = try PreviewRegistry(directory: self.directory).authorization
    }

    private func ready() throws -> Bool {
        guard let reply = try? call("ping") else { return false }
        try UpgradeRuntime.requireCurrent(reply["runtimeID"])
        return true
    }

    func ensureRunning() throws {
        if try ready() { return }
        let lock = try Self.startupLock(directory: directory)
        defer { withExtendedLifetime(lock) {} }
        if try waitForService() { return }
        try launchService()
    }

    static func startupLock(directory: URL, timeout: TimeInterval = 15) throws -> DeviceLock {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            do { return try DeviceLock(root: directory, device: "startup") } catch {
                guard (error as? IPhoneUseError)?.code == "device_busy" else { throw error }
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            Thread.sleep(forTimeInterval: 0.05)
        } while true
        throw IPhoneUseError("preview_service_busy", "Timed out waiting for another preview service startup")
    }

    // A failed ping does not prove the old daemon has exited. Its ownership lock
    // fences shutdown (including the stop response drain) before we spawn a replacement.
    private func waitForService() throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        repeat {
            if try ready() { return true }
            do {
                let lock = try DeviceLock(root: directory, device: "service")
                withExtendedLifetime(lock) {}
                return false
            } catch {
                guard (error as? IPhoneUseError)?.code == "device_busy" else { throw error }
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            Thread.sleep(forTimeInterval: 0.05)
        } while true
        throw IPhoneUseError("preview_service_busy", "Preview service is stopping or unresponsive; try again later")
    }

    private func launchService() throws {
        let errorURL = directory.appendingPathComponent("startup-error.json")
        try? FileManager.default.removeItem(at: errorURL)
        let logURL = directory.appendingPathComponent("service.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["_preview-service", "--directory", directory.path, "--port", String(port)]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = log; process.standardError = log
        try process.run()
        if try PreviewServiceProcess.waitForStartup(process, ready: { (try? call("ping")) != nil }) {
            try UpgradeRuntime.requireCurrent(call("ping")["runtimeID"])
            return
        }
        if let data = try? Data(contentsOf: errorURL), let error = try? jsonObject(data) {
            throw IPhoneUseError(error["code"] as? String ?? "preview_service_failed",
                                 error["message"] as? String ?? "Preview service failed to start")
        }
        throw IPhoneUseError("preview_service_unavailable", "Cannot start preview service; see \(logURL.path)")
    }

    func stopAndWait(timeout: TimeInterval = 6, expectedGeneration: String? = nil) throws -> [String: Any] {
        // Keep a replacement from taking ownership before exit is confirmed.
        let lock = try Self.startupLock(directory: directory)
        defer { withExtendedLifetime(lock) {} }
        // A legacy replacement would ignore extra fields on ordinary stop. Use a distinct operation.
        let response: [String: Any]
        if let expectedGeneration {
            response = try call("upgrade-stop", fields: ["serviceGeneration": expectedGeneration])
            guard response["serviceGeneration"] as? String == expectedGeneration,
                response["state"] as? String == "stop_requested" else {
                throw IPhoneUseError("preview_service_changed", "Preview shutdown could not be verified")
            }
        } else {
            response = try call("stop")
        }
        var result: [String: Any] = ["state": "stop_requested", "stopAccepted": true,
                                     "exited": false, "port": Int(port)]
        guard let pid = response["pid"] as? Int, let identifier = Int32(exactly: pid),
            let observer = try? PreviewProcessExit(pid: identifier) else {
            result["reason"] = "exit_observation_unavailable"
            return result // Older daemons may acknowledge stop without process identity.
        }
        if observer.wait(timeout: timeout) {
            result["state"] = "stopped"; result["exited"] = true
        } else {
            result["reason"] = "exit_wait_timeout"
        }
        return result
    }

    @discardableResult
    func call(_ operation: String, fields: [String: Any] = [:]) throws -> [String: Any] {
        var request = fields
        request["id"] = UUID().uuidString; request["version"] = 1
        request["authorization"] = authorization; request["op"] = operation
        let response = try JSONTransport.exchange(
            endpoint: .unix(path: directory.appendingPathComponent("ipc.sock").path), request: request, timeout: 2)
        guard response["ok"] as? Bool == true else {
            let error = response["error"] as? [String: Any] ?? [:]
            throw IPhoneUseError(error["code"] as? String ?? "preview_service_failed",
                                 error["message"] as? String ?? "Preview service rejected request")
        }
        return response
    }
}

public func revokePreview(device: String, port: Int?) throws -> [String: Any] {
    let fields = try PreviewConfiguration().startFields(port: port)
    let selectedPort = fields["port"] as? Int ?? PreviewConfiguration.defaultPort
    let client = try PreviewServiceClient(port: PreviewConfiguration.validate(port: selectedPort))
    // Revocation must remain available on a previous release while migration is blocked.
    if (try? client.call("ping")) == nil { try client.ensureRunning() }
    try client.call("revoke", fields: ["device": device])
    return ["ok": true, "result": ["state": "revoked", "requiresPreviewRestart": true]]
}

public func stopPreviewService(port: Int?) throws -> [String: Any] {
    let fields = try PreviewConfiguration().startFields(port: port)
    let selectedPort = fields["port"] as? Int ?? PreviewConfiguration.defaultPort
    let client = try PreviewServiceClient(port: PreviewConfiguration.validate(port: selectedPort))
    return ["ok": true, "result": try client.stopAndWait()]
}
