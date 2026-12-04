import Darwin
import Foundation

/// A second, independent descriptor waits on the host's directory lock. The kernel
/// releases it even on SIGKILL. Neither a PID nor a failed IPC probe establishes death.
enum SessionCacheGuard {
    static func launch(_ paths: SessionPaths, session: String, cache: ObservationCache) throws -> FileHandle {
        let owner = try openDirectory(paths)
        guard flock(owner.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw invalid }
        let directory = owner.fileDescriptor
        guard mkdirat(directory, "observations", 0o700) == 0 else { throw invalid }
        var created = stat()
        guard fstatat(directory, "observations", &created, AT_SYMLINK_NOFOLLOW) == 0,
            created.st_mode & S_IFMT == S_IFDIR else { throw invalid }
        cache.ownedDirectory = created
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["_session-cache-guard", "--owner-session", session,
                             "--cache-inode", String(created.st_ino)]
        // A duplicate of owner would keep the host's lock alive in the child.
        let independent = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard independent >= 0 else { throw invalid }
        process.standardInput = FileHandle(fileDescriptor: independent, closeOnDealloc: true)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        try process.run()
        return owner
    }

    private static func openDirectory(_ paths: SessionPaths) throws -> FileHandle {
        let descriptor = Darwin.open(paths.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw invalid }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static var invalid: IPhoneUseError {
        IPhoneUseError("session_cache_unavailable", "Could not verify the private session cache")
    }
}

/// Runs only in the isolated helper. Pin all operations to the inherited directory,
/// including when a different directory has been installed at its original path.
public func guardSessionCache(session: String, cacheInode: UInt64) throws {
    let paths = try SessionPaths(session: session)
    var held = stat(), named = stat()
    guard fstat(STDIN_FILENO, &held) == 0, held.st_uid == getuid(),
        held.st_mode & S_IFMT == S_IFDIR, held.st_mode & 0o777 == 0o700,
        lstat(paths.directory.path, &named) == 0, held.st_dev == named.st_dev, held.st_ino == named.st_ino,
        fchdir(STDIN_FILENO) == 0 else { throw SessionCacheGuard.invalid }
    while flock(STDIN_FILENO, LOCK_EX) != 0 {
        if errno != EINTR { throw SessionCacheGuard.invalid }
    }
    var configFile = stat()
    guard lstat("config.json", &configFile) == 0, configFile.st_mode & S_IFMT == S_IFREG,
        let data = FileManager.default.contents(atPath: "config.json"),
        let config = try? JSONDecoder().decode(HostConfiguration.self, from: data),
        config.session == session, config.startupHandoff == true else { throw SessionCacheGuard.invalid }
    // Never manufacture a clean device receipt. Preserve exit, recovery and diagnostic files.
    var socket = stat()
    if lstat("ipc.sock", &socket) == 0, socket.st_mode & S_IFMT == S_IFSOCK {
        _ = unlink("ipc.sock")
    }
    var cache = stat()
    if lstat("observations", &cache) == 0, cache.st_mode & S_IFMT == S_IFDIR,
        cache.st_uid == getuid(), cache.st_mode & 0o777 == 0o700,
        cache.st_dev == held.st_dev, cache.st_ino == cacheInode {
        try FileManager.default.removeItem(atPath: "observations")
    }
}
