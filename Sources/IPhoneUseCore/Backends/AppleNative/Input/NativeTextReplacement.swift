import Foundation
import Darwin
import AppleNativeBridge

/// The USB AX service needs an isolated process. Keep the session's control
/// lease on stdin and use a private socket for the payload, never argv or disk.
struct NativeTextReplacement: Codable {
    let device: String
    let pid: Int
    let objectID: String
    let text: String
    let offset: Int

    func send(ownership: SessionDeviceLock, cancelled: () -> Bool,
              executable: URL = Bundle.main.executableURL!, prefix: [String] = ["_ax-text"]) -> ASAXEditState {
        let process = Process()
        var started = false
        do {
            let lease = try ownership.inheritedLease(for: device)
            defer { try? lease.close() }
            let data = try JSONEncoder().encode(self)
            let (parent, child) = try SessionStartupHandoff.endpoints()
            defer { try? parent.close(); try? child.close() }
            process.executableURL = executable
            process.arguments = prefix
            process.standardInput = lease
            process.standardOutput = child
            process.standardError = FileHandle.nullDevice
            if cancelled() { return .unavailable }
            try process.run()
            started = true
            try child.close()
            try parent.write(contentsOf: data)
            shutdown(parent.fileDescriptor, SHUT_WR)
            let end = ProcessInfo.processInfo.systemUptime + 18
            while process.isRunning && !cancelled() && ProcessInfo.processInfo.systemUptime < end {
                Thread.sleep(forTimeInterval: 0.01)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            guard process.terminationStatus == 0, let reply = try parent.read(upToCount: 2),
                  reply.count == 1, let state = ASAXEditState(rawValue: Int(reply[0])) else { return .attempted }
            // Imported NS_ENUMs can represent raw values unknown to this host.
            switch state {
            case .unavailable, .valueSent, .selectionSent: return state
            default: return .attempted
            }
        } catch {
            if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
            return started ? .attempted : .unavailable
        }
    }

    func apply() -> ASAXEditState {
        let value = text as NSString
        guard offset >= 0, offset < value.length,
              value.rangeOfComposedCharacterSequence(at: offset) == NSRange(location: offset, length: 1),
              text.utf8.count <= TextInput.maximumBytes else { return .unavailable }
        let character = value.character(at: offset)
        guard character == 10 || (32...126).contains(character) else { return .unavailable }
        return ASAXReplaceText(device, NSNumber(value: pid), objectID, text,
                               NSRange(location: offset, length: 1)) { getppid() != 1 }
    }
}

public enum AXTextHost {
    public static func run() throws {
        alarm(17)
        defer { alarm(0) }
        let socket = FileHandle(fileDescriptor: STDOUT_FILENO, closeOnDealloc: false)
        // The socket carries one JSON-encoded 4 KiB input and its address.
        var data = Data()
        while let part = try socket.read(upToCount: 8192), !part.isEmpty {
            data.append(part)
            if data.count > TextInput.maximumBytes * 8 { throw CocoaError(.fileReadTooLarge) }
        }
        let request = try JSONDecoder().decode(NativeTextReplacement.self, from: data)
        try InheritedDeviceLock.validate(device: request.device)
        try socket.write(contentsOf: Data([UInt8(request.apply().rawValue)]))
    }
}
