import Foundation

extension UpgradeCoordinator {
    func host(_ candidate: SessionDiscovery.Candidate, devices: inout Set<String>) throws -> Stop? {
        let config = candidate.config
        let reply = try SessionClient.call(paths: candidate.paths, session: config.session, operation: "upgrade-check",
                                           fields: [:], timeout: 4)
        guard let info = reply["result"] as? [String: Any], info["device"] as? String == config.device,
              let generation = info["hostGeneration"] as? String, UUID(uuidString: generation) != nil,
              let runtime = info["hostRuntime"] as? String, info["hostVersion"] as? String == runtime,
              let pid = info["hostPid"] as? Int32 else {
            if errorCode(reply) == "session_unavailable", try !owned(root, by: config.device) { return nil }
            throw IPhoneUseError("upgrade_legacy_session",
                                 "Finish recording and input, then disconnect --session \(config.session) and retry.")
        }
        devices.insert(info["hardwareDevice"] as? String ?? config.device)
        guard try outdated(runtime) else { return nil }
        try requireReady(reply)
        let observer = try PreviewProcessExit(pid: pid)
        return Stop(notice: "Disconnecting an older control session. Reconnect after upgrading.") {
            let pending = PendingUpgradeDisconnect(directory: candidate.paths.directory.path, pid: pid,
                                                   requestID: UUID().uuidString)
            try JSONEncoder().encode(pending).write(to: pendingDisconnectURL, options: .atomic)
            let fields = ["hostGeneration": generation, "hostRuntime": runtime, "hostVersion": runtime]
            let response = try SessionClient.call(paths: candidate.paths, session: config.session,
                                                  operation: "upgrade-disconnect", fields: fields,
                                                  timeout: 60, requestID: pending.requestID)
            if response["ok"] as? Bool == false, response["outcome"] as? String == "not_dispatched" {
                try FileManager.default.removeItem(at: pendingDisconnectURL)
                try requireReady(response)
            }
            guard pending.confirmed(response, config: config), observer.wait(timeout: 6)
            else { throw unresolvedDisconnect(pending) }
            try FileManager.default.removeItem(at: pendingDisconnectURL)
        }
    }

    private func errorCode(_ response: [String: Any]) -> String? {
        (response["error"] as? [String: Any])?["code"] as? String
    }

    private func requireReady(_ response: [String: Any]) throws {
        guard response["ok"] as? Bool != true else { return }
        let code = errorCode(response) ?? ""
        switch code {
        case "upgrade_recording": throw IPhoneUseError(code, "Finish recording with record-stop before upgrading.")
        case "upgrade_clipboard_pending":
            throw IPhoneUseError(code, "Use text-finish or inspect the clipboard and disconnect manually.")
        case "upgrade_busy": throw IPhoneUseError(code, "Wait for the active operation to finish, then retry.")
        default: throw unconfirmed
        }
    }

    func capture(_ directory: URL) throws -> Stop? {
        let device = String(directory.lastPathComponent.dropFirst("preview-".count))
        let client = try PreviewCaptureClient(device: device, root: root)
        let ping = try captureIdentity(client)
        guard try outdated(ping["runtimeID"]) else { return nil }
        guard let generation = ping["captureGeneration"] as? String, UUID(uuidString: generation) != nil,
              let pid = ping["pid"] as? Int32 else { throw unconfirmed }
        func request(lease: String? = nil) throws -> (active: Bool, lease: String) {
            let stop = lease != nil
            var fields = ["captureGeneration": generation]
            fields["previewLease"] = lease
            let result = try client.call(stop ? "upgrade-stop" : "upgrade-check",
                                         fields: fields, timeout: stop ? 60 : 5)
            guard result["captureGeneration"] as? String == generation,
                  result["runtimeID"] as? String == ping["runtimeID"] as? String,
                  let current = result["previewLease"] as? String, UUID(uuidString: current) != nil,
                  lease == nil || current == lease,
                  result["stopped"] as? Bool == stop, let active = result["previewActive"] as? Bool
            else { throw unconfirmed }
            return (active, current)
        }
        let check = try request()
        let observer = try PreviewProcessExit(pid: pid)
        return Stop(notice: check.active ? "Stopping an older preview. Restart preview after upgrading." : nil) {
            _ = try request(lease: check.lease)
            guard observer.wait(timeout: 6), try !owned(directory, by: "capture") else { throw unconfirmed }
        }
    }

    // Old capture daemons renew their ten-minute idle timer on every ping. Do not keep them alive on retry.
    private func captureIdentity(_ client: PreviewCaptureClient) throws -> [String: Any] {
        let legacy = IPhoneUseError(
            "upgrade_legacy_capture",
            "Finish any recording, stop preview --device \(client.device) --stop and disconnect. "
                + "Allow up to 10 idle minutes for the old capture process to exit, then retry.")
        let socket = client.directory.appendingPathComponent("ipc.sock")
        let marker = client.directory.appendingPathComponent("legacy-capture.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: socket.path)
        guard attributes[.type] as? FileAttributeType == .typeSocket,
              let number = attributes[.systemFileNumber] as? NSNumber,
              let created = attributes[.creationDate] as? Date else { throw unconfirmed }
        let identity = Data("\(number)-\(created.timeIntervalSince1970)".utf8)
        if (try? Data(contentsOf: marker)) == identity { throw legacy }
        let ping = try client.call("ping", fields: ["upgradeProbe": true])
        guard ping["runtimeID"] != nil else {
            try identity.write(to: marker, options: .atomic)
            throw legacy
        }
        return ping
    }

    func viewer(_ directory: URL) throws -> Stop? {
        guard let port = UInt16(directory.lastPathComponent) else { throw unconfirmed }
        let client = try PreviewServiceClient(port: port, directory: directory)
        let ping = try client.call("ping")
        guard let generation = ping["serviceGeneration"] as? String, UUID(uuidString: generation) != nil else {
            throw IPhoneUseError("upgrade_legacy_viewer",
                                 "Stop the older viewer with preview-service-stop --port \(port), then retry.")
        }
        guard try outdated(ping["runtimeID"]) else { return nil }
        return Stop {
            let result = try client.stopAndWait(expectedGeneration: generation)
            guard result["exited"] as? Bool == true, try !owned(directory, by: "service") else { throw unconfirmed }
        }
    }
}
