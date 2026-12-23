import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// One direction of a forwarded connection.
private struct Lane {
    let from: Int32, to: Int32
    var buffer = [UInt8](repeating: 0, count: 65536)
    var start = 0, end = 0
    var ended = false

    init(from: Int32, to: Int32) { (self.from, self.to) = (from, to) }

    var waiting: Bool { start < end }

    enum Step { case moved, blocked, broken }

    /// Reads or writes once, whichever is next.
    mutating func move() -> Step {
        let n: Int
        if waiting {
            n = buffer.withUnsafeBytes { write(to, $0.baseAddress! + start, end - start) }
            if n > 0 { start += n }
        } else {
            n = buffer.withUnsafeMutableBytes { read(from, $0.baseAddress!, $0.count) }
            if n > 0 { (start, end) = (0, n) }
            if n == 0 {
                ended = true
                _ = shutdown(to, Int32(SHUT_WR))
            }
        }
        if n >= 0 { return .moved }
        return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? .blocked : .broken
    }
}

/// Copies bytes both ways between two connected sockets, and closes both when it is done.
/// When one side has finished sending, the other may still answer. After `grace` seconds without any
/// bytes, it counts as finished too. The VM does the same with the same
/// times: short for the dashboard, long for containers, which may need a while to answer.
public func relay(_ a: Int32, _ b: Int32, grace: Double = 5) {
    _ = ignoreBrokenPipes
    setNonBlocking(a)
    setNonBlocking(b)
    defer {
        close(a)
        close(b)
    }
    var lanes = [Lane(from: a, to: b), Lane(from: b, to: a)]
    while true {
        let open = lanes.indices.filter { !lanes[$0].ended }
        if open.isEmpty { return }
        var polls = open.map { i in
            pollfd(fd: lanes[i].waiting ? lanes[i].to : lanes[i].from,
                   events: Int16(lanes[i].waiting ? POLLOUT : POLLIN), revents: 0)
        }
        let ready = poll(&polls, nfds_t(polls.count), open.count == 2 ? -1 : Int32(grace * 1000))
        if ready == 0 { return }
        if ready < 0 {
            if errno == EINTR { continue }
            return
        }
        var moved = false
        for (k, i) in open.enumerated() where polls[k].revents != 0 {
            switch lanes[i].move() {
            case .moved: moved = true
            case .blocked: break
            case .broken: return
            }
        }
        // A closed peer can be reported again and again before its side can be written to.
        if !moved { usleep(10000) }
    }
}
