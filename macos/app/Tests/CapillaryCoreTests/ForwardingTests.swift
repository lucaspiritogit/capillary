import XCTest
@testable import CapillaryCore

/// Outside the class, because on a Mac every object has another method called "bind".
func listenOnAllAddresses() throws -> (Int32, UInt16) {
    let fd = try tcpSocket()
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    XCTAssertEqual(bound, 0)
    XCTAssertEqual(listen(fd, 5), 0)
    return (fd, onLoopback(0) { getsockname(fd, $0, &$1) }.1)
}

/// Forwarding is tested with socket pairs in place of the VM's sockets.
final class ForwardingTests: XCTestCase {
    /// Two connected sockets.
    private func pair() -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        #if canImport(Glibc)
        let kind = Int32(SOCK_STREAM.rawValue)
        #else
        let kind = SOCK_STREAM
        #endif
        XCTAssertEqual(socketpair(AF_UNIX, kind, 0, &fds), 0)
        return (fds[0], fds[1])
    }

    /// Never blocks for more than 10 seconds, so a bug fails the test instead of hanging it.
    private func limitWaiting(_ fd: Int32) {
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        for side in [SO_RCVTIMEO, SO_SNDTIMEO] {
            XCTAssertEqual(setsockopt(fd, SOL_SOCKET, side, &limit, socklen_t(MemoryLayout<timeval>.size)), 0)
        }
    }

    private func call(_ port: UInt16) throws -> Int32 {
        let fd = try tcpSocket()
        limitWaiting(fd)
        XCTAssertEqual(onLoopback(port) { connect(fd, $0, $1) }.0, 0)
        return fd
    }

    private func send(_ fd: Int32, _ bytes: [UInt8]) {
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + sent, bytes.count - sent) }
            guard n > 0 else { return XCTFail("write: \(String(cString: strerror(errno)))") }
            sent += n
        }
    }

    /// Reads until the other side closes, or until it has `count` bytes.
    private func receive(_ fd: Int32, _ count: Int = .max) -> [UInt8] {
        var got: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65536)
        while got.count < count {
            let n = read(fd, &buffer, min(buffer.count, count - got.count))
            if n < 0 { XCTFail("read: \(String(cString: strerror(errno)))") }
            if n <= 0 { break }
            got += buffer[..<n]
        }
        return got
    }

    private func inBackground(_ work: @escaping () -> Void) -> XCTestExpectation {
        let done = expectation(description: "background work")
        Thread.detachNewThread {
            work()
            done.fulfill()
        }
        return done
    }

    /// Starts a relay and returns its two outer ends.
    private func relayed(grace: Double = 5) -> (client: Int32, guest: Int32, done: XCTestExpectation) {
        let (client, a) = pair(), (b, guest) = pair()
        limitWaiting(client)
        limitWaiting(guest)
        return (client, guest, inBackground { relay(a, b, grace: grace) })
    }

    // MARK: Bytes

    func testLargeStreamsBothWaysAtOnce() {
        let up = (0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
        let down = (0..<7_000_000).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ $0 >> 9) }
        let (client, guest, done) = relayed()
        let sentUp = inBackground { self.send(client, up); shutdown(client, Int32(SHUT_WR)) }
        let sentDown = inBackground { self.send(guest, down); shutdown(guest, Int32(SHUT_WR)) }
        var gotUp: [UInt8] = []
        let received = inBackground { gotUp = self.receive(guest) }
        XCTAssertTrue(receive(client) == down)
        wait(for: [sentUp, sentDown, received, done], timeout: 20)
        XCTAssertTrue(gotUp == up)
        close(client)
        close(guest)
    }

    func testAnswerAfterTheClientFinishedSending() {
        let (client, guest, done) = relayed()
        send(client, Array("question".utf8))
        shutdown(client, Int32(SHUT_WR))
        XCTAssertEqual(receive(guest), Array("question".utf8))
        send(guest, Array("answer".utf8))
        close(guest)
        XCTAssertEqual(receive(client), Array("answer".utf8))
        wait(for: [done], timeout: 5)
        close(client)
    }

    func testQuietConnectionStaysOpen() {
        let (client, guest, done) = relayed(grace: 0.1)
        usleep(500_000)
        send(guest, [1])
        XCTAssertEqual(receive(client, 1), [1])
        close(client)
        close(guest)
        wait(for: [done], timeout: 5)
    }

    func testEndsWhenTheClientLeavesAndTheGuestIsQuiet() {
        let (client, guest, done) = relayed(grace: 0.2)
        close(client)
        XCTAssertEqual(receive(guest), [])
        wait(for: [done], timeout: 5)
        close(guest)
    }

    func testEndsWhenTheClientLeavesAndTheGuestKeepsSending() {
        let (client, guest, done) = relayed()
        close(client)
        let sender = inBackground {
            let some = [UInt8](repeating: 7, count: 4096)
            while write(guest, some, some.count) > 0 {}
        }
        wait(for: [done, sender], timeout: 5)
        close(guest)
    }

    // MARK: Listener

    func testForwardsManyConnections() throws {
        let server = try Loopback(port: 0) { reply in
            let (ours, theirs) = self.pair()
            Thread.detachNewThread {
                self.send(theirs, self.receive(theirs, 5).reversed())
                close(theirs)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { reply(ours) }
        }
        defer { server.stop() }
        let clients = try (0..<50).map { _ in try call(server.port) }
        for (i, fd) in clients.enumerated() { send(fd, [1, 2, 3, 4, UInt8(i)]) }
        for (i, fd) in clients.enumerated() {
            XCTAssertEqual(receive(fd), [UInt8(i), 4, 3, 2, 1])
            close(fd)
        }
    }

    func testClosesTheConnectionIfTheGuestDoesNotAnswer() throws {
        let server = try Loopback(port: 0) { $0(nil) }
        defer { server.stop() }
        let fd = try call(server.port)
        XCTAssertEqual(receive(fd), [])
        close(fd)
    }

    func testPortChoice() throws {
        let first = try Loopback(port: 0) { $0(nil) }
        XCTAssertThrowsError(try Loopback(port: first.port) { $0(nil) }) {
            XCTAssertEqual(($0 as? SystemError)?.code, EADDRINUSE)
        }
        let second = try Loopback.open(preferring: first.port) { $0(nil) }
        XCTAssertNotEqual(second.port, first.port)
        XCTAssertNotEqual(second.port, 0)
        second.stop()
        first.stop()
    }

    /// A Mac would let us take the port, and the other program would stop getting its connections.
    func testLeavesAProgramThatListensOnAllAddresses() throws {
        let (other, taken) = try listenOnAllAddresses()
        defer { close(other) }
        XCTAssertThrowsError(try Loopback(port: taken) { $0(nil) })
    }

    /// The side that closes first leaves the port in TIME_WAIT. That must not change the port.
    func testSamePortAgainAfterUse() throws {
        let first = try Loopback(port: 0) { $0(nil) }
        let fd = try call(first.port)
        XCTAssertEqual(receive(fd), [])
        close(fd)
        first.stop()
        usleep(200_000)
        let again = try Loopback(port: first.port) { $0(nil) }
        XCTAssertEqual(again.port, first.port)
        again.stop()
    }

    func testStopFreesThePort() throws {
        let server = try Loopback(port: 0) { $0(nil) }
        server.stop()
        usleep(200_000)
        let fd = try tcpSocket()
        XCTAssertNotEqual(onLoopback(server.port) { connect(fd, $0, $1) }.0, 0)
        close(fd)
    }

    // MARK: Questions to the guest

    func testAsk() {
        let (ours, theirs) = pair()
        limitWaiting(theirs)
        let guest = inBackground {
            XCTAssertEqual(self.receive(theirs, 9), Array("shutdown\n".utf8))
            self.send(theirs, Array("o".utf8))
            usleep(50000)
            self.send(theirs, Array("k\nmore".utf8))
            close(theirs)
        }
        XCTAssertEqual(ask(ours, "shutdown", timeout: 5), "ok")
        wait(for: [guest], timeout: 5)
    }

    func testAskWithoutAnAnswer() {
        let (ours, theirs) = pair()
        send(theirs, Array("half a line".utf8))
        close(theirs)
        XCTAssertNil(ask(ours, timeout: 5))

        let (silent, end) = pair()
        let began = Date()
        XCTAssertNil(ask(silent, timeout: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        close(end)
    }

    func testOnlyTheFirstResultCounts() async {
        let value = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
            let once = Once(c)
            XCTAssertTrue(once.finish(1))
            XCTAssertFalse(once.finish(2))
        }
        XCTAssertEqual(value, 1)
    }
}
