import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// A port that a running container publishes in the VM.
public struct PublishedPort: Equatable {
    public let container: String
    /// The address in the VM. One that listens on all addresses is reached through 127.0.0.1.
    public let address: String
    public let port: UInt16

    public init(container: String, address: String, port: UInt16) {
        self.container = container
        self.address = address == "0.0.0.0" || address.isEmpty ? "127.0.0.1" : address
        self.port = port
    }

    /// Reads the engine's answer to /containers/json. Returns nil if it is something else.
    public static func list(_ json: Data) -> [PublishedPort]? {
        struct Container: Decodable {
            struct Port: Decodable {
                let IP: String?
                let PublicPort: UInt16?
                let `Type`: String
            }
            let Names: [String]
            let Ports: [Port]
        }
        guard let containers = try? JSONDecoder().decode([Container].self, from: json) else { return nil }
        return containers.flatMap { container in
            container.Ports.compactMap { port in
                guard port.Type == "tcp", let number = port.PublicPort, number > 0 else { return nil }
                let name = container.Names.first ?? "a container"
                return PublishedPort(container: name.hasPrefix("/") ? String(name.dropFirst()) : name,
                                     address: port.IP ?? "", port: number)
            }
        }
    }

    /// Tells the VM where a new connection to its port for published ports should go.
    /// Returns nil, and closes the connection, if that failed.
    public func connect(through fd: Int32) -> Int32? {
        _ = ignoreBrokenPipes
        let line = Array("\(address) \(port)\n".utf8)
        // The connection is new, so there is always room for one line.
        if write(fd, line, line.count) == line.count { return fd }
        close(fd)
        return nil
    }
}

/// What to change so that the open ports match the published ones.
struct PortPlan: Equatable {
    var open: [PublishedPort] = []
    /// Already open, but now for another container or address.
    var move: [PublishedPort] = []
    var close: [UInt16] = []
    /// Another container has the same port, at another address in the VM. The Mac has only one.
    var clashes: [PublishedPort] = []

    init(open now: [UInt16: PublishedPort], published: [PublishedPort]) {
        var wanted: [UInt16: PublishedPort] = [:]
        // A port that is open stays with its container.
        for p in published where now[p.port] == p { wanted[p.port] = p }
        for p in published where wanted[p.port] != p {
            if wanted[p.port] != nil {
                clashes.append(p)
            } else {
                wanted[p.port] = p
                if now[p.port] == nil { open.append(p) } else { move.append(p) }
            }
        }
        close = now.keys.filter { wanted[$0] == nil }.sorted()
    }
}

/// Keeps one port open on 127.0.0.1 of this Mac for every port that containers publish in the VM.
@MainActor
public final class PortForwarder {
    /// Opens a connection to a published port in the VM and passes it on, or nil if that failed.
    public typealias Dial = @MainActor (PublishedPort, @escaping (Int32?) -> Void) -> Void

    public enum Link: Equatable {
        case open(URL)
        case problem(String)
    }

    private struct Failure {
        let port: PublishedPort
        let reason: String
        let since: Date
    }

    private let dial: Dial
    private var listeners: [UInt16: Loopback] = [:]
    private var targets: [UInt16: PublishedPort] = [:]
    private var failures: [Failure] = []
    private var clashes: [PublishedPort] = []

    public init(dial: @escaping Dial) { self.dial = dial }

    /// Opens and closes ports to match. A port that could not be opened is tried again after
    /// `patience` seconds, because each try connects to the program that has it.
    public func update(_ published: [PublishedPort], patience: Double = 10) {
        let plan = PortPlan(open: targets, published: published)
        for port in plan.close {
            listeners.removeValue(forKey: port)?.stop()
            targets[port] = nil
        }
        for p in plan.move { targets[p.port] = p }
        clashes = plan.clashes
        let earlier = failures
        failures = []
        for p in plan.open {
            if let failure = earlier.first(where: { $0.port == p }), -failure.since.timeIntervalSinceNow < patience {
                failures.append(failure)
                continue
            }
            do {
                listeners[p.port] = try Loopback(port: p.port, grace: 3600) { [weak self] reply in
                    Task { @MainActor in
                        guard let self, let target = self.targets[p.port] else { return reply(nil) }
                        self.dial(target, reply)
                    }
                }
                targets[p.port] = p
            } catch {
                failures.append(Failure(port: p, reason: PortForwarder.explain(p, error), since: Date()))
            }
        }
    }

    public func closeAll() { update([]) }

    /// The ports that are open on this Mac.
    public var ports: [UInt16] { listeners.keys.sorted() }

    /// One sentence or more for the user about each published port that is not open on this Mac.
    public var problems: [String] { failures.map(\.reason) + clashes.map(explain) }

    /// What a link in the dashboard to a published port leads to on this Mac. The dashboard shows the
    /// address in the VM. The browser gets 127.0.0.1, because "localhost" can also mean ::1, where
    /// another program may be listening.
    public func follow(_ url: URL) -> Link {
        let host = url.host ?? "", port = url.port ?? 80
        let address = host == "localhost" ? "127.0.0.1" : host
        func same(_ p: PublishedPort) -> Bool { Int(p.port) == port && p.address == address }
        if let failure = failures.first(where: { same($0.port) }) { return .problem(failure.reason) }
        if let clash = clashes.first(where: same) { return .problem(explain(clash)) }
        guard targets.values.contains(where: same), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .problem("Port \(port) is not open on this Mac. Its container may have stopped.")
        }
        parts.host = "127.0.0.1"
        return parts.url.map(Link.open) ?? .problem("\(url) is not a link that can be opened.")
    }

    private func explain(_ clash: PublishedPort) -> String {
        let other = targets[clash.port]?.container ?? failures.first { $0.port.port == clash.port }?.port.container ?? "another container"
        return "Port \(clash.port) of \(clash.container) is not open on this Mac, because \(other) publishes the same port at another address. Publish one of them on another port."
    }

    private static func explain(_ p: PublishedPort, _ error: Error) -> String {
        let start = "Port \(p.port) of \(p.container) is not open on this Mac"
        switch (error as? SystemError)?.code {
        case EADDRINUSE:
            return "\(start), because another program uses it. Quit that program, or publish the container on another port."
        case EACCES, EPERM:
            return p.port < 1024
                ? "\(start), because macOS does not let apps open ports below 1024 this way. Publish the container on a higher port, such as \(Int(p.port) + 8000)."
                : "\(start), because macOS refused it. Publish the container on another port."
        default:
            return "\(start). \(error.localizedDescription)"
        }
    }
}
