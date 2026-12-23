import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// A failed system call, such as opening a port that is in use.
public struct SystemError: LocalizedError, Equatable {
    public let code: Int32
    public let action: String

    public init(_ action: String, code: Int32 = errno) {
        self.action = action
        self.code = code
    }

    public var errorDescription: String? { "Could not \(action): \(String(cString: strerror(code)))." }
}

/// Lets each file and socket be a separate limit. A Mac app starts with room for only 256, and every
/// forwarded connection takes two.
public func allowManyConnections() {
    var limit = rlimit()
    #if canImport(Glibc)
    let files = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
    #else
    let files = RLIMIT_NOFILE
    #endif
    guard getrlimit(files, &limit) == 0 else { return }
    limit.rlim_cur = min(max(limit.rlim_cur, 10240), limit.rlim_max)
    _ = setrlimit(files, &limit)
}

/// Writing to a closed connection should be an error, not the end of the app.
let ignoreBrokenPipes: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

func setNonBlocking(_ fd: Int32) {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
}

func tcpSocket() throws -> Int32 {
    #if canImport(Glibc)
    let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    #endif
    guard fd >= 0 else { throw SystemError("open a socket") }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    return fd
}

/// Calls bind, connect or getsockname with 127.0.0.1 and the port. Returns the result and the port.
func onLoopback(_ port: UInt16, _ call: (UnsafeMutablePointer<sockaddr>, inout socklen_t) -> Int32) -> (Int32, UInt16) {
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let result = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, &size) }
    }
    return (result, UInt16(bigEndian: address.sin_port))
}

/// Waits until a socket can be read (or written), and returns false when the time is up.
func wait(_ fd: Int32, for events: Int32, until deadline: Date) -> Bool {
    while true {
        let left = deadline.timeIntervalSinceNow
        guard left > 0 else { return false }
        var p = pollfd(fd: fd, events: Int16(events), revents: 0)
        let n = poll(&p, 1, Int32(min(left * 1000 + 1, 1_000_000)))
        if n > 0 { return true }
        if n < 0 && errno != EINTR { return false }
    }
}
