import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The vsock ports of the VM. macos/guest/README.md describes them.
public enum GuestPort {
    public static let dashboard: UInt32 = 7117
    public static let ready: UInt32 = 7118
    public static let control: UInt32 = 7119
    public static let published: UInt32 = 7120
}

/// What the VM answers on the ready port. Holds the dashboard token, so never print or log it.
public enum Readiness: Equatable {
    case ready(token: String, ip: String)
    case failed(String)

    public init?(line: String) {
        struct Answer: Decodable { var token, ip, error: String? }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(line.utf8)) else { return nil }
        if let error = answer.error, !error.isEmpty {
            self = .failed(error)
        } else if let token = answer.token, token.utf8.count == 64, token.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
            self = .ready(token: token, ip: answer.ip ?? "")
        } else {
            return nil
        }
    }
}

/// Sends a line, if there is one, and returns the line that comes back. Closes the socket.
/// This blocks, so don't call it on the main thread.
public func ask(_ fd: Int32, _ line: String? = nil, timeout: Double) -> String? {
    exchange(fd, line.map { $0 + "\n" } ?? "", limit: 65536, timeout: timeout) { got in
        got.firstIndex(of: 10).map { String(decoding: got[..<$0], as: UTF8.self) }
    }
}

/// Gets something from the engine's API over a connection to the dashboard port, and closes it.
/// Returns nil for anything but a complete answer with status 200. This blocks, like `ask`.
public func fetch(_ fd: Int32, _ path: String, token: String, timeout: Double) -> Data? {
    let request = "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Capillary-Token: \(token)\r\n\r\n"
    return exchange(fd, request, limit: 16 << 20, timeout: timeout) { got -> Data?? in
        guard let head = got.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: got[..<head.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let name = "content-length:"
        let field = lines.first { $0.lowercased().hasPrefix(name) }
        let length = field.flatMap { Int($0.dropFirst(name.count).trimmingCharacters(in: .whitespaces)) }
        guard lines[0].hasPrefix("HTTP/1.1 200 "), let length, length >= 0 else { return .some(nil) }
        let body = got[head.upperBound...]
        return body.count < length ? nil : .some(Data(body.prefix(length)))
    } ?? nil
}

/// Sends the text and reads until `finish` makes something of the bytes so far. Closes the socket.
private func exchange<Answer>(_ fd: Int32, _ text: String, limit: Int, timeout: Double, finish: (Data) -> Answer?) -> Answer? {
    _ = ignoreBrokenPipes
    setNonBlocking(fd)
    defer { close(fd) }
    let deadline = Date(timeIntervalSinceNow: timeout)

    var out = Array(text.utf8)
    while !out.isEmpty {
        guard wait(fd, for: Int32(POLLOUT), until: deadline) else { return nil }
        let n = write(fd, out, out.count)
        if n > 0 { out.removeFirst(n) } else if errno != EAGAIN && errno != EINTR { return nil }
    }
    var got = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while got.count < limit {
        guard wait(fd, for: Int32(POLLIN), until: deadline) else { return nil }
        let n = read(fd, &buffer, buffer.count)
        if n == 0 { return nil }
        if n < 0 {
            if errno == EAGAIN || errno == EINTR { continue }
            return nil
        }
        got.append(contentsOf: buffer[..<n])
        if let answer = finish(got) { return answer }
    }
    return nil
}

/// A continuation that several events may try to finish. Only the first one counts.
public final class Once<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    public init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }

    /// Returns false if it was already finished.
    @discardableResult
    public func finish(_ value: Value) -> Bool {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
        return waiting != nil
    }
}
