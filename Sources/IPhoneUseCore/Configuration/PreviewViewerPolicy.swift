import CoreGraphics
import Foundation

/// Resolved once by the connecting CLI. A reused host keeps its original policy.
public struct PreviewViewerPolicy {
    public let prewarm: Bool
    public let showViewer: Bool

    public static var hasLocalDisplay: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session[kCGSessionOnConsoleKey] as? Bool == true
            && session[kCGSessionUserIDKey] as? UInt32 == getuid()
    }

    public init(prewarm: Bool?, viewer: Bool?, mode: ControlMode = .standard) {
        self.init(prewarm: prewarm, viewer: viewer, mode: mode, environment: ProcessInfo.processInfo.environment,
                  terminal: isatty(STDOUT_FILENO) == 1, localDisplay: Self.hasLocalDisplay)
    }

    /// A standalone task consumes frames even when a caller reads JSON through
    /// a pipe. This does not opt a noninteractive caller into a viewer window.
    public static func standaloneTask(prewarm: Bool?) -> Self {
        Self(prewarm: prewarm, viewer: nil, mode: .standard, environment: ProcessInfo.processInfo.environment,
             terminal: isatty(STDOUT_FILENO) == 1, localDisplay: Self.hasLocalDisplay, taskFrames: true)
    }

    init(prewarm: Bool?, viewer: Bool?, mode: ControlMode = .standard, environment: [String: String], terminal: Bool,
         localDisplay: @autoclosure () -> Bool, taskFrames: Bool = false) {
        let managed = environment["IPHONE_USE_MANAGED_VIEWER"]
        let codex = environment["IPHONE_USE_CODEX_INTERACTIVE"]
        let local = environment["CI"] == nil && environment["SSH_CONNECTION"] == nil
            && environment["SSH_CLIENT"] == nil && environment["SSH_TTY"] == nil
        // Legacy Codex manages its own browser, even when launched from a terminal.
        let interactive = managed == "1" || (managed == nil && codex == nil && terminal && local)
        // The older Codex marker only requested Standard observation frames.
        let supportsPrewarm = mode == .standard || managed != nil
        let automatic = supportsPrewarm ? codex.map { $0 == "1" } ?? interactive : interactive
        let consumesFrames = taskFrames && mode == .standard && local && managed == nil && codex == nil
        self.prewarm = prewarm ?? (viewer == true || automatic || consumesFrames)
        guard self.prewarm, local, viewer ?? interactive, localDisplay() else {
            showViewer = false
            return
        }
        // An unreadable window preference must never interrupt control or expose an unexpected window.
        showViewer = viewer ?? ((try? PreviewConfiguration(environment: environment).viewerPreference()) == .auto)
    }
}

extension PreviewConfiguration {
    enum ViewerPreference: String, Codable {
        case auto, off
    }

    private struct ViewerDocument: Codable {
        let version: Int
        let viewer: ViewerPreference
    }

    // Keep the port file readable by older CLIs that reject unknown fields.
    private var viewerFile: URL { directory.appendingPathComponent("viewer.json") }

    public func getViewer() throws -> [String: Any] {
        let saved = try readViewer()
        return [
            "viewer": (saved ?? .auto).rawValue, "viewerSource": saved == nil ? "default" : "configuration",
            "configPath": viewerFile.path, "saved": saved != nil
        ]
    }

    public func setViewer(_ value: String) throws -> [String: Any] {
        guard let preference = ViewerPreference(rawValue: value) else {
            throw IPhoneUseError("invalid_viewer", "Use auto or off for viewer")
        }
        try save(ViewerDocument(version: 1, viewer: preference), to: viewerFile) { _ = try readViewer() }
        return [
            "viewer": value, "viewerSource": "configuration", "configPath": viewerFile.path,
            "saved": true, "appliesTo": "new_sessions"
        ]
    }

    fileprivate func viewerPreference() throws -> ViewerPreference {
        try readViewer() ?? .auto
    }

    private func readViewer() throws -> ViewerPreference? {
        do {
            guard let data = try contents(of: viewerFile) else { return nil }
            guard Set(try jsonObject(data).keys) == ["version", "viewer"] else {
                throw IPhoneUseError("invalid_configuration", "Expected only version and viewer fields")
            }
            let document = try JSONDecoder().decode(ViewerDocument.self, from: data)
            guard document.version == 1 else {
                throw IPhoneUseError("invalid_configuration", "Unsupported viewer configuration version")
            }
            return document.viewer
        } catch {
            throw IPhoneUseError("invalid_configuration", "Cannot read \(viewerFile.path): \(error)")
        }
    }
}
