import Foundation

/// Freeze the verified release while the executable still belongs to this installation.
public enum UpgradeRuntime {
    public static let identity = RunnerSetup.releaseVersion
}

extension UpgradeRuntime {
    public struct Admission {
        fileprivate let lock: DeviceLock
    }

    public static func admission() throws -> Admission? {
        guard UpgradeCoordinator.release(identity) else { return nil }
        return Admission(lock: try coordinator.admit())
    }

    public static func prepareInstallation() throws {
        try coordinator.run(beforeInstall: true)
    }

    static func requireCurrent(_ runtime: Any?, expected: String = identity) throws {
        guard UpgradeCoordinator.release(expected) else { return }
        guard runtime as? String == expected else {
            throw IPhoneUseError("upgrade_runtime_conflict",
                                 "The connection belongs to another release. Close it with its original CLI and retry.")
        }
    }

    private static var coordinator: UpgradeCoordinator {
        let environment = ProcessInfo.processInfo.environment
        let config = environment["IPHONE_USE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".iphone-use")
        return UpgradeCoordinator(
            version: identity, root: SessionPaths.defaultRoot,
            selected: SessionPaths.stateRoot(environment: environment),
            viewers: config.appendingPathComponent("previews"))
    }
}
