import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Listens on 127.0.0.1 and forwards every connection to a socket that `dial` opens.
public final class Loopback {
    /// Opens the other end of a connection and passes it on, or nil if that failed.
    public typealias Dial = (@escaping (Int32?) -> Void) -> Void

    public let port: UInt16
    private let source: DispatchSourceRead

    /// Port 0 means any free port. See `relay` for `grace`.
    public init(port wanted: UInt16, grace: Double = 5, dial: @escaping Dial) throws {
        let fd = try Loopback.listen(wanted)
        port = onLoopback(0) { getsockname(fd, $0, &$1) }.1
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "capillary.loopback"))
        source.setEventHandler { Loopback.accept(fd, grace, dial) }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    /// Opens the wanted port, or another free one if a program already uses it.
    public static func open(preferring wanted: UInt16, dial: @escaping Dial) throws -> Loopback {
        do {
            return try Loopback(port: wanted, dial: dial)
        } catch let error as SystemError where error.code == EADDRINUSE {
            return try Loopback(port: 0, dial: dial)
        }
    }

    /// Stops accepting connections. Open ones go on until either side closes them.
    public func stop() { source.cancel() }

    deinit { source.cancel() }

    private static func listen(_ port: UInt16) throws -> Int32 {
        let fd = try tcpSocket()
        // SO_REUSEADDR gets past the remains of old connections, which hold a port for a while. But on
        // a Mac it would also take the port from a program that listens on all addresses, so it is set
        // only after a normal bind worked or nothing answered. Linux wants it on the old socket too.
        func reuse() {
            var yes: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        }
        var ok = onLoopback(port) { bind(fd, $0, $1) }.0 == 0
        if ok {
            reuse()
        } else if errno == EADDRINUSE && !answers(port) {
            reuse()
            ok = onLoopback(port) { bind(fd, $0, $1) }.0 == 0
        }
        #if canImport(Glibc)
        ok = ok && Glibc.listen(fd, 128) == 0
        #else
        ok = ok && Darwin.listen(fd, 128) == 0
        #endif
        guard ok else {
            let error = SystemError("open port \(port)")
            close(fd)
            throw error
        }
        setNonBlocking(fd)
        return fd
    }

    /// Whether a program accepts connections on the port.
    private static func answers(_ port: UInt16) -> Bool {
        guard let fd = try? tcpSocket() else { return true }
        defer {
            close(fd)
            errno = EADDRINUSE
        }
        // A program that is stuck leaves this waiting, which counts as an answer.
        setNonBlocking(fd)
        if onLoopback(port, { connect(fd, $0, $1) }).0 == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        guard wait(fd, for: Int32(POLLOUT), until: Date(timeIntervalSinceNow: 0.5)) else { return true }
        var error: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 && error == 0
    }

    private static func accept(_ listener: Int32, _ grace: Double, _ dial: Dial) {
        #if canImport(Glibc)
        let client = Glibc.accept(listener, nil, nil)
        #else
        let client = Darwin.accept(listener, nil, nil)
        #endif
        guard client >= 0 else {
            // Out of files: the connection stays in the queue, so try again a little later.
            if errno == EMFILE || errno == ENFILE { usleep(50000) }
            return
        }
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        // Pass small answers on at once. The other end already decided when to send them.
        var yes: Int32 = 1
        _ = setsockopt(client, Int32(IPPROTO_TCP), TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        dial { guest in
            guard let guest else {
                close(client)
                return
            }
            let thread = Thread { relay(client, guest, grace: grace) }
            thread.name = "capillary.relay"
            thread.start()
        }
    }
}
