import Darwin
import Foundation

/// Preflight every owner before sending the first stop. Each owner checks again on its own serial queue.
struct UpgradeCoordinator {
    let version: String
    let root: URL
    let selected: URL
    let viewers: URL
    var notice: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }

    struct Stop {
        var notice: String?
        let perform: () throws -> Void
    }

    private var marker: URL { root.appendingPathComponent("upgrade-runtime.json") }

    private func stamp() throws -> Data {
        try JSONEncoder().encode([version, selected.standardizedFileURL.path, viewers.standardizedFileURL.path])
    }

    private func gate(shared: Bool) throws -> DeviceLock {
        do {
            return try DeviceLock(root: root, device: "upgrade", shared: shared)
        } catch let error as IPhoneUseError where error.code == "device_busy" {
            throw IPhoneUseError("upgrade_busy", "Another connection or upgrade is starting. Retry when it finishes.")
        }
    }

    // Keep the shared lock until the new host or preview has actually been handed to its caller.
    // A cache hit cannot bypass an exclusive migration. Recheck after changing lock modes.
    func admit() throws -> DeviceLock {
        try SessionPaths.secureDirectory(root)
        try SessionPaths.secureDirectory(selected)
        let expected = try stamp()
        for attempt in 0...1 {
            do {
                let admission = try gate(shared: true)
                var info = stat()
                if lstat(pendingDisconnectURL.path, &info) == -1, errno == ENOENT,
                   (try? Data(contentsOf: marker)) == expected { return admission }
            }
            if attempt == 0 { try run(beforeInstall: false) }
        }
        throw IPhoneUseError("upgrade_changed", "Installation changed while connecting. Retry with the current CLI.")
    }

    func run(beforeInstall: Bool) throws {
        guard Self.release(version) else {
            throw IPhoneUseError("upgrade_unverified", "Cannot verify the new CLI release. Reinstall the full package.")
        }
        try SessionPaths.secureDirectory(root)
        try SessionPaths.secureDirectory(selected)
        let lock = try gate(shared: false)
        defer { withExtendedLifetime(lock) {} }
        try reconcilePendingDisconnect()
        let stamp = try stamp()
        if !beforeInstall, (try? Data(contentsOf: marker)) == stamp { return }
        let plan = try preflight()
        for step in plan {
            if let message = step.notice { notice(message) }
            try step.perform()
        }
        // An old CLI may have started more work since discovery. Never chase it with a second stop.
        guard try preflight().isEmpty else {
            throw IPhoneUseError("upgrade_changed", "Another connection appeared during upgrade. Retry when idle.")
        }
        // A failed link switch must not suppress the check on the first real connection.
        if !beforeInstall { try stamp.write(to: marker, options: .atomic) }
    }

    private func preflight() throws -> [Stop] {
        let roots = selected.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path
            ? [root] : [root, selected]
        let candidates = try roots.flatMap { try SessionDiscovery.candidates(root: $0, device: nil) }
        var devices = Set<String>()
        var steps = try candidates.compactMap { try host($0, devices: &devices) }
        try checkOwners(devices)
        for directory in try children(root, pattern: "^preview-[A-Za-z0-9-]{1,64}$") {
            if try owned(directory, by: "capture"), let step = try capture(directory) { steps.append(step) }
        }
        for directory in try children(viewers, pattern: "^[1-9][0-9]{3,4}$") {
            if try owned(directory, by: "service"), let step = try viewer(directory) { steps.append(step) }
        }
        return steps
    }

    // A custom state root, a host still starting or a surviving AX helper can own the global
    // device lock without a usable session endpoint. Do not stop its media behind its back.
    private func checkOwners(_ devices: Set<String>) throws {
        for file in try children(root, pattern: #"^device-[A-Za-z0-9-]+\.lock$"#) {
            let device = String(file.lastPathComponent.dropFirst(7).dropLast(5))
            if device != "upgrade", !devices.contains(device), try owned(root, by: device) {
                throw IPhoneUseError("upgrade_unknown_owner",
                                     "Device busy. Finish setup or disconnect in its original state directory.")
            }
        }
    }

    private func children(_ directory: URL, pattern: String) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.range(of: pattern, options: .regularExpression) != nil }
            .sorted { $0.path < $1.path }
    }

    func owned(_ directory: URL, by owner: String) throws -> Bool {
        try SessionPaths.secureDirectory(directory)
        do {
            let lock = try DeviceLock(root: directory, device: owner)
            withExtendedLifetime(lock) {}
            return false
        } catch let error as IPhoneUseError where error.code == "device_busy" {
            return true
        }
    }

    static func release(_ value: String) -> Bool {
        value.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
    }

    func outdated(_ value: Any?) throws -> Bool {
        guard let other = value as? String, Self.release(other),
              other.compare(version, options: .numeric) != .orderedDescending else {
            throw IPhoneUseError("upgrade_runtime_conflict",
                                 "A newer or unrecognized runtime is active. Close it with its own CLI first.")
        }
        return other != version
    }

    var unconfirmed: IPhoneUseError {
        IPhoneUseError("upgrade_cleanup_unconfirmed", "Could not verify shutdown. Inspect sessions and preview first.")
    }
}
