import Darwin
import Foundation

// The global upgrade lock serializes disconnects. Persist one intent before transmission, since the
// host and its socket may both be gone by the time the next installer starts.
struct PendingUpgradeDisconnect: Codable {
    let directory: String
    let pid: Int32
    let requestID: String

    func confirmed(_ response: [String: Any], config: HostConfiguration) -> Bool {
        guard response["ok"] as? Bool == true,
              let result = response["result"] as? [String: Any],
              result["session"] as? String == config.session, result["hostPid"] as? Int32 == pid,
              result["reason"] as? String == "disconnect", result["requestID"] as? String == requestID,
              let cleanup = result["cleanup"] as? [String: Any] else { return false }
        return SessionExit.clean(cleanup, config: config)
    }
}

extension UpgradeCoordinator {
    var pendingDisconnectURL: URL { root.appendingPathComponent("upgrade-pending.json") }

    func unresolvedDisconnect(_ pending: PendingUpgradeDisconnect?) -> IPhoneUseError {
        let receipt = pending.map { " Inspect \($0.directory)/exit.json." } ?? ""
        return IPhoneUseError(
            "upgrade_cleanup_unconfirmed", "An earlier disconnect is unconfirmed.\(receipt) Retry when it finishes. "
                + "If unresolved, only after verifying resource release, archive \(pendingDisconnectURL.path).")
    }

    func reconcilePendingDisconnect() throws {
        let files = FileManager.default
        var info = stat()
        guard lstat(pendingDisconnectURL.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw unresolvedDisconnect(nil)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              let data = try? Data(contentsOf: pendingDisconnectURL),
              let pending = try? JSONDecoder().decode(PendingUpgradeDisconnect.self, from: data),
              UUID(uuidString: pending.requestID) != nil else { throw unresolvedDisconnect(nil) }
        let directory = URL(fileURLWithPath: pending.directory, isDirectory: true)
        let session = directory.lastPathComponent
        let paths = SessionPaths(directory: directory)
        guard session.range(of: "^s[0-9a-f]{32}$", options: .regularExpression) != nil,
              files.fileExists(atPath: directory.path), (try? SessionPaths.secureDirectory(directory)) != nil,
              let response = SessionExit.disconnect(paths: paths, session: session,
                                                    requestID: pending.requestID, timeout: 0),
              response["ok"] as? Bool == true, let result = response["result"] as? [String: Any],
              result["hostPid"] as? Int32 == pending.pid,
              let exit = try? PreviewProcessExit(pid: pending.pid), exit.wait(timeout: 0)
        else { throw unresolvedDisconnect(pending) }
        try files.removeItem(at: pendingDisconnectURL)
    }
}
