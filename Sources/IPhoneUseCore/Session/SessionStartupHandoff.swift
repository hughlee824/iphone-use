import Darwin
import Foundation

// Only the creating CLI owns the write end. Death before its first successful status
// produces EOF. Once confirmed, the session outlives that CLI and all later clients.
enum SessionStartupHandoff {
    static func launch(_ host: Process, notifyWhenReady: Bool = false) throws -> FileHandle {
        if notifyWhenReady {
            let (client, child) = try endpoints()
            defer { try? child.close() }
            host.standardInput = child
            try host.run()
            return client
        }
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
              fcntl(writer.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0 else {
            throw IPhoneUseError("host_start_failed", "Cannot protect session startup pipe")
        }
        host.standardInput = pipe.fileHandleForReading
        try host.run()
        try? pipe.fileHandleForReading.close()
        return writer
    }

    // Standard mode uses one private duplex socket for ready → status → confirmation.
    // Runner retains its original progress reporting and one-way startup pipe.
    static func endpoints() throws -> (FileHandle, FileHandle) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            throw IPhoneUseError("host_start_failed", "Cannot create session startup socket")
        }
        let handles = pair.map { FileHandle(fileDescriptor: $0, closeOnDealloc: true) }
        var enabled: Int32 = 1
        for descriptor in pair {
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
                setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
            else { throw IPhoneUseError("host_start_failed", "Cannot protect session startup socket") }
        }
        return (handles[0], handles[1])
    }

    @discardableResult
    static func notify(_ handle: FileHandle, ready: Bool) -> Bool {
        var byte: UInt8 = ready ? 1 : 0
        while true {
            let sent = Darwin.send(handle.fileDescriptor, &byte, 1, 0)
            if sent < 0 && errno == EINTR { continue }
            return sent == 1
        }
    }

    static func waitForReady(_ handle: FileHandle, deadline: TimeInterval,
                             stop: (() -> IPhoneUseError?)? = nil) -> Bool {
        var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, stop?() == nil else { return false }
            let interval = stop == nil ? Double(Int32.max) : 100
            let timeout = Int32(min(interval, ceil(remaining * 1000)))
            let result = Darwin.poll(&descriptor, 1, timeout)
            if result == 0 { continue }
            if result < 0 && errno == EINTR { continue }
            guard result > 0, descriptor.revents & Int16(POLLIN) != 0 else { return false }
            let count = Darwin.recv(handle.fileDescriptor, &byte, 1, MSG_DONTWAIT)
            if count < 0 && errno == EINTR { continue }
            return count == 1 && byte == 1
        }
    }

    static func confirm(_ writer: FileHandle) throws {
        defer { try? writer.close() }
        do { try writer.write(contentsOf: Data([1])) } catch {
            throw IPhoneUseError("host_start_failed", "Session host closed before startup confirmation")
        }
    }

    static func watch(_ reader: FileHandle, queue: DispatchQueue, abandoned: @escaping () -> Void)
        -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: reader.fileDescriptor, queue: queue)
        source.setEventHandler {
            var byte: UInt8 = 0
            let count = Darwin.read(reader.fileDescriptor, &byte, 1)
            if count < 0 && errno == EINTR { return }
            source.cancel()
            if count != 1 || byte != 1 { abandoned() }
        }
        return source
    }
}
