import XCTest
@testable import CapillaryCore

private func published(_ container: String, _ port: UInt16, _ address: String = "0.0.0.0") -> PublishedPort {
    PublishedPort(container: container, address: address, port: port)
}

private func open(_ ports: PublishedPort...) -> [UInt16: PublishedPort] {
    Dictionary(uniqueKeysWithValues: ports.map { ($0.port, $0) })
}

/// What a program on this Mac gets from the port, or nil if it is closed.
private func get(_ port: UInt16) async -> String? {
    await withCheckedContinuation { c in
        DispatchQueue.global().async {
            guard let fd = try? tcpSocket() else { return c.resume(returning: nil) }
            defer { close(fd) }
            guard onLoopback(port, { connect(fd, $0, $1) }).0 == 0 else { return c.resume(returning: nil) }
            guard wait(fd, for: Int32(POLLIN), until: Date(timeIntervalSinceNow: 5)) else { return c.resume(returning: "silence") }
            var buffer = [UInt8](repeating: 0, count: 100)
            let n = max(0, read(fd, &buffer, buffer.count))
            c.resume(returning: String(decoding: buffer[..<n], as: UTF8.self))
        }
    }
}

final class PortListTests: XCTestCase {
    func testReadsTheEnginesList() {
        let json = """
        [{"Id":"a","Names":["/web"],"State":"running","Ports":[
            {"IP":"0.0.0.0","PrivatePort":80,"PublicPort":8080,"Type":"tcp"},
            {"IP":"127.0.0.1","PrivatePort":80,"PublicPort":8081,"Type":"tcp"},
            {"IP":"10.0.2.15","PrivatePort":80,"PublicPort":8082,"Type":"tcp"},
            {"PrivatePort":443,"Type":"tcp"},
            {"IP":"0.0.0.0","PrivatePort":53,"PublicPort":53,"Type":"udp"}]},
         {"Id":"b","Names":["/idle"],"State":"running","Ports":[]}]
        """
        XCTAssertEqual(PublishedPort.list(Data(json.utf8)), [
            published("web", 8080, "127.0.0.1"), published("web", 8081, "127.0.0.1"), published("web", 8082, "10.0.2.15"),
        ])
        XCTAssertEqual(PublishedPort.list(Data("[]".utf8)), [])
    }

    /// Not the same as an empty list, which would close every port.
    func testNonsense() {
        for text in ["", "{}", #"{"message":"no"}"#, #"[{"Names":["/a"]}]"#] {
            XCTAssertNil(PublishedPort.list(Data(text.utf8)), text)
        }
    }
}

final class PortPlanTests: XCTestCase {
    func testOpensAndCloses() {
        let web = published("web", 8080), db = published("db", 5432), new = published("new", 9000)
        var plan = PortPlan(open: [:], published: [web, db])
        XCTAssertEqual(plan.open, [web, db])
        XCTAssertEqual(plan.close, [])

        plan = PortPlan(open: open(web, db), published: [db, new])
        XCTAssertEqual(plan.open, [new])
        XCTAssertEqual(plan.close, [8080])

        plan = PortPlan(open: open(web, db), published: [])
        XCTAssertEqual(plan.close, [5432, 8080])
    }

    func testNothingToDo() {
        let web = published("web", 8080)
        let plan = PortPlan(open: open(web), published: [web])
        XCTAssertEqual(plan, PortPlan(open: [:], published: []))
    }

    func testSamePortForAnotherContainer() {
        let old = published("old", 8080), new = published("new", 8080)
        let plan = PortPlan(open: open(old), published: [new])
        XCTAssertEqual(plan.move, [new])
        XCTAssertEqual(plan.open, [])
        XCTAssertEqual(plan.close, [])
    }

    func testClash() {
        let first = published("first", 8080), second = published("second", 8080, "10.0.2.15")
        var plan = PortPlan(open: [:], published: [first, second])
        XCTAssertEqual(plan.open, [first])
        XCTAssertEqual(plan.clashes, [second])
        // The one that is open stays open, whatever the order.
        plan = PortPlan(open: open(second), published: [first, second])
        XCTAssertEqual(plan.clashes, [first])
        XCTAssertEqual(plan.open + plan.move, [])
        XCTAssertEqual(plan.close, [])
    }
}

@MainActor
final class PortForwarderTests: XCTestCase {
    /// Answers every connection with the name of the container it was meant for.
    private let forwarder = PortForwarder { target, reply in
        var fds: [Int32] = [0, 0]
        #if canImport(Glibc)
        socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds)
        #else
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        #endif
        let name = Array(target.container.utf8)
        XCTAssertEqual(write(fds[1], name, name.count), name.count)
        close(fds[1])
        reply(fds[0])
    }

    private func freePort() async throws -> UInt16 {
        let probe = try Loopback(port: 0) { $0(nil) }
        probe.stop()
        try await settle()
        return probe.port
    }

    /// A closed listener lets go of its port a moment later.
    private func settle() async throws { try await Task.sleep(nanoseconds: 200_000_000) }

    func testFollowsTheContainers() async throws {
        let port = try await freePort()
        forwarder.update([published("one", port)])
        XCTAssertEqual(forwarder.ports, [port])
        var got = await get(port)
        XCTAssertEqual(got, "one")

        forwarder.update([published("two", port)])
        got = await get(port)
        XCTAssertEqual(got, "two")

        forwarder.update([])
        try await settle()
        got = await get(port)
        XCTAssertNil(got)
        XCTAssertEqual(forwarder.problems, [])
    }

    func testPortInUse() async throws {
        let (other, taken) = try listenOnAllAddresses()
        let link = URL(string: "http://localhost:\(taken)")!
        forwarder.update([published("web", taken)])
        XCTAssertEqual(forwarder.ports, [])
        XCTAssertEqual(forwarder.problems, ["Port \(taken) of web is not open on this Mac, because another program uses it. Quit that program, or publish the container on another port."])
        XCTAssertEqual(forwarder.follow(link), .problem(forwarder.problems[0]))

        close(other)
        forwarder.update([published("web", taken)])
        XCTAssertEqual(forwarder.problems.count, 1, "it should not try again at once")
        forwarder.update([published("web", taken)], patience: 0)
        XCTAssertEqual(forwarder.problems, [])
        XCTAssertEqual(forwarder.follow(link), .open(URL(string: "http://127.0.0.1:\(taken)")!))
        let got = await get(taken)
        XCTAssertEqual(got, "web")
        forwarder.closeAll()
    }

    func testRefusedPort() throws {
        let port: UInt16 = 81
        do {
            try Loopback(port: port) { $0(nil) }.stop()
            throw XCTSkip("this user may open port \(port)")
        } catch let error as SystemError {
            XCTAssertEqual(error.code, EACCES)
        }
        forwarder.update([published("web", port)])
        XCTAssertEqual(forwarder.problems, ["Port 81 of web is not open on this Mac, because macOS does not let apps open ports below 1024 this way. Publish the container on a higher port, such as 8081."])
    }

    func testLinks() async throws {
        let port = try await freePort()
        forwarder.update([published("a", port, "127.0.0.2"), published("b", port)])
        XCTAssertEqual(forwarder.follow(URL(string: "http://127.0.0.2:\(port)")!), .open(URL(string: "http://127.0.0.1:\(port)")!))
        XCTAssertEqual(forwarder.follow(URL(string: "http://localhost:\(port)")!), .problem(forwarder.problems[0]))
        XCTAssertTrue(forwarder.problems[0].contains("of b is not open on this Mac, because a publishes the same port"))
        XCTAssertEqual(forwarder.follow(URL(string: "http://localhost:1")!), .problem("Port 1 is not open on this Mac. Its container may have stopped."))
        forwarder.closeAll()
    }
}

final class FetchTests: XCTestCase {
    private final class Request: @unchecked Sendable { var text = "" }

    /// Sends the pieces as the answer and returns the result and the request.
    private func fetched(_ pieces: String...) -> (String?, String) {
        var fds: [Int32] = [0, 0]
        #if canImport(Glibc)
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        #else
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        #endif
        let engine = fds[1]
        let request = Request()
        let done = expectation(description: "answered")
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 1000)
            let n = max(0, read(engine, &buffer, buffer.count))
            request.text = String(decoding: buffer[..<n], as: UTF8.self)
            for piece in pieces {
                _ = write(engine, piece, piece.utf8.count)
                usleep(20000)
            }
            close(engine)
            done.fulfill()
        }
        let answer = fetch(fds[0], "/containers/json", token: "secret", timeout: 5)
        wait(for: [done], timeout: 5)
        return (answer.map { String(decoding: $0, as: UTF8.self) }, request.text)
    }

    func testAnswer() {
        let (body, request) = fetched("HTTP/1.1 200 OK\r\nServer: x\r\nContent-Le", "ngth: 5\r\n\r", "\n[1,", "2]")
        XCTAssertEqual(body, "[1,2]")
        XCTAssertEqual(request, "GET /containers/json HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Capillary-Token: secret\r\n\r\n")
    }

    func testFailures() {
        XCTAssertNil(fetched("HTTP/1.1 401 Error\r\nContent-Length: 2\r\n\r\n{}").0)
        XCTAssertNil(fetched("HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n[]").0, "cut short")
        XCTAssertNil(fetched("HTTP/1.1 200 OK\r\n\r\n[]").0)
        XCTAssertNil(fetched().0)
    }
}
