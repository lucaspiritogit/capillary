import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The files the app keeps: the data disk with all images and containers, and the log.
public final class Files {
    /// The most the data disk can hold. The file only takes up what is really used.
    public static let diskSize: Int64 = 64 << 30

    public let disk: URL
    public let log: URL
    private let lockFile: URL
    private let earlierLog: URL
    private var lock: Int32 = -1

    public init(support: URL, logs: URL) throws {
        for folder in [support, logs] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        disk = support.appendingPathComponent("data.img")
        lockFile = support.appendingPathComponent("lock")
        log = logs.appendingPathComponent("console.log")
        earlierLog = logs.appendingPathComponent("console.previous.log")
    }

    /// The usual places in the user's Library folder.
    public convenience init() throws {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        try self.init(support: library.appendingPathComponent("Application Support/Capillary"),
                      logs: library.appendingPathComponent("Logs/Capillary"))
    }

    deinit { if lock >= 0 { close(lock) } }

    /// Makes sure no other instance uses the data disk. Two VMs writing to it would destroy it.
    /// Returns false if one does. The system releases the lock when the app ends, however it ends.
    public func takeLock() throws -> Bool {
        if lock >= 0 { return true }
        let fd = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SystemError("open \(lockFile.path)") }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            lock = fd
            return true
        }
        let error = SystemError("lock \(lockFile.path)")
        close(fd)
        if error.code == EWOULDBLOCK { return false }
        throw error
    }

    /// Creates the empty data disk on the first start. An existing one is never changed.
    public func createDiskIfMissing(size: Int64 = Files.diskSize) throws {
        let fd = open(disk.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SystemError("create \(disk.path)") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw SystemError("read \(disk.path)") }
        if info.st_size == 0 && ftruncate(fd, off_t(size)) != 0 { throw SystemError("create \(disk.path)") }
    }

    /// Starts a new log and keeps the one before it, which may tell why the last start failed.
    public func newLog() throws -> FileHandle {
        _ = rename(log.path, earlierLog.path)
        let fd = open(log.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SystemError("create \(log.path)") }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
