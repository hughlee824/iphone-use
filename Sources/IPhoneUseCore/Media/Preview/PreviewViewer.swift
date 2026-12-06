import Foundation

/// Only the canonical device page published by PreviewService, never a general browser.
public enum PreviewViewerURL {
    // Rotation can change the binding suffix. A new capture has a different stream UUID.
    static func streamID(_ generation: String) -> UUID? {
        let parts = generation.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, UInt(parts[1]) != nil else { return nil }
        return UUID(uuidString: String(parts[0]))
    }

    public static func parse(_ value: String) -> URL? {
        guard let url = URL(string: value), let port = url.port, (1...65535).contains(port),
            let token = UUID(uuidString: url.lastPathComponent),
            value == "http://127.0.0.1:\(port)/v/\(token.uuidString)/" else { return nil }
        return url
    }
}

/// One launch per warmup. A closed window stays closed until a new session starts.
final class PreviewViewer {
    private let process: Process
    private let lease: FileHandle

    var running: Bool { process.isRunning }

    init(process: Process, lease: FileHandle) {
        self.process = process
        self.lease = lease
    }

    convenience init?(status: [String: Any]) {
        guard status["ownsWarmPreview"] as? Bool == true,
            let key = status["viewerLease"] as? String, let viewerLease = UUID(uuidString: key),
            let value = status["url"] as? String, let url = PreviewViewerURL.parse(value),
            let generation = status["generation"] as? String, let stream = PreviewViewerURL.streamID(generation),
            let executable = Bundle.main.executableURL else { return nil }
        let child = Process()
        child.executableURL = executable
        child.arguments = ["_viewer"]
        // The parent is the session host. Only fixed, capability-free events go to its private log.
        child.standardOutput = FileHandle.standardOutput
        child.standardError = FileHandle.nullDevice
        do {
            let writer = try SessionStartupHandoff.launch(child)
            let handoff = "\(stream.uuidString) \(viewerLease.uuidString) \(url.absoluteString)\n"
            try writer.write(contentsOf: Data(handoff.utf8))
            self.init(process: child, lease: writer)
        } catch {
            if child.isRunning { child.terminate() }
            return nil
        }
    }

    func close() -> Bool {
        try? lease.close()
        guard process.isRunning else { return true }
        let exit = try? PreviewProcessExit(pid: process.processIdentifier)
        if exit?.wait(timeout: 0.75) == true || !process.isRunning { return true }
        process.terminate()
        return exit?.wait(timeout: 0.25) == true || !process.isRunning
    }
}

/// A viewer follows display changes inside one stream, never the next owner of the same URL.
public struct PreviewViewerBinding {
    public let generation: String

    public init?(stream: UUID, generation: String) {
        guard PreviewViewerURL.streamID(generation) == stream else { return nil }
        self.generation = generation
    }

    public func frame(_ response: HTTPURLResponse, after sequence: Int) -> (sequence: Int, rotation: String)? {
        guard response.statusCode == 200, response.mimeType == "image/jpeg",
            response.value(forHTTPHeaderField: "X-Preview-Generation") == generation,
            let number = response.value(forHTTPHeaderField: "X-Preview-Sequence").flatMap(Int.init),
            number >= 0, number >= sequence,
            let rotation = response.value(forHTTPHeaderField: "X-Preview-Rotation"),
            ["rot0", "rot90", "rot180", "rot270"].contains(rotation) else { return nil }
        return (number, rotation)
    }
}
