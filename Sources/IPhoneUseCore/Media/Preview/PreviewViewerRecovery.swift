import Foundation

/// State replies establish ownership, but only a decoded frame proves playback recovered.
public struct PreviewViewerRecovery {
    public private(set) var failures = 0
    public init() {}

    public mutating func failed() -> Duration? {
        failures += 1
        guard failures < 10 else { return nil }
        return .milliseconds(150 << min(3, failures - 1))
    }

    public mutating func recovered() { failures = 0 }
}

/// Shared by video and gestures. A stale binding may be a rotation within the same lease.
public enum PreviewViewerAccess: Error {
    case ended, rebind

    public static func validate(_ response: HTTPURLResponse, lease: UUID, generation: String?) throws {
        switch response.statusCode {
        case 403, 404: throw Self.ended
        case 409: throw Self.rebind
        case 200:
            guard response.value(forHTTPHeaderField: "X-Preview-Viewer-Lease") == lease.uuidString else {
                throw Self.ended
            }
            if let generation, response.value(forHTTPHeaderField: "X-Preview-Generation") != generation {
                throw Self.rebind
            }
        default: throw URLError(.badServerResponse)
        }
    }

    // The private pipe carries exactly one line. After that, EOF or any further input cancels startup.
    public static func hostPresent(_ descriptor: Int32) -> Bool {
        var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&event, 1, 0) == 0
    }
}

/// Start each binding at the current cursor. Failed polls never advance it.
public struct PreviewGestureCursor {
    public struct Event: Decodable {
        let sequence: Int
        public let kind: String
        public let rotation: String
        public let aspect: Double
        public let paths: [[[Double]]]
    }

    private struct Batch: Decodable {
        let sequence: Int
        let events: [Event]
    }

    public private(set) var sequence: Int?
    public init() {}

    public mutating func consume(_ data: Data, response: HTTPURLResponse, generation: String) throws -> [Event] {
        guard response.statusCode == 200, response.mimeType == "application/json",
            response.value(forHTTPHeaderField: "X-Preview-Generation") == generation
        else { throw URLError(.badServerResponse) }
        let batch = try JSONDecoder().decode(Batch.self, from: data)
        guard batch.sequence >= (sequence ?? 0), batch.events.count <= 16 else {
            throw URLError(.badServerResponse)
        }
        var previous = sequence ?? -1
        for event in batch.events {
            guard event.sequence > previous, event.sequence <= batch.sequence else {
                throw URLError(.badServerResponse)
            }
            previous = event.sequence
        }
        defer { sequence = batch.sequence }
        return sequence == nil ? [] : batch.events
    }
}
