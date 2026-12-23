import XCTest
@testable import CapillaryCore

final class ReadinessTests: XCTestCase {
    let token = String(repeating: "0123456789abcdef", count: 4)

    func testTokenAndAddress() {
        XCTAssertEqual(Readiness(line: #"{"token":"\#(token)","ip":"192.168.64.5"}"#), .ready(token: token, ip: "192.168.64.5"))
    }

    func testNoNetwork() {
        XCTAssertEqual(Readiness(line: #"{"token":"\#(token)","ip":""}"#), .ready(token: token, ip: ""))
    }

    func testError() {
        XCTAssertEqual(Readiness(line: #"{"error":"no data disk is attached"}"#), .failed("no data disk is attached"))
    }

    func testNonsense() {
        for line in ["", "{", "[]", "{}", #"{"error":""}"#, #"{"token":"","ip":"1.2.3.4"}"#, #"{"token":"abc"}"#,
                     #"{"token":"\#(token.dropLast())/","ip":""}"#, #"{"token":5,"ip":""}"#] {
            XCTAssertNil(Readiness(line: line), line)
        }
    }
}

final class LinkTests: XCTestCase {
    private func go(_ url: String, clicked: Bool = false, newWindow: Bool = false) -> Destination {
        Destination(url: URL(string: url), dashboardPort: 7117, clicked: clicked, newWindow: newWindow)
    }

    func testDashboardStaysInTheWindow() {
        XCTAssertEqual(go("http://127.0.0.1:7117/#token=x"), .window)
        XCTAssertEqual(go("http://127.0.0.1:7117/", clicked: true), .window)
    }

    func testPortLinksOpenInTheBrowser() {
        XCTAssertEqual(go("http://localhost:8080", clicked: true, newWindow: true), .browser)
        XCTAssertEqual(go("http://127.0.0.1:8080", clicked: true, newWindow: true), .browser)
        XCTAssertEqual(go("https://example.com/", clicked: true), .browser)
    }

    func testOtherSitesDoNotLoad() {
        XCTAssertEqual(go("https://example.com/"), .nowhere)
        XCTAssertEqual(go("http://127.0.0.1:8080/"), .nowhere)
        XCTAssertEqual(go("https://127.0.0.1:7117/"), .nowhere)
        XCTAssertEqual(go("http://127.0.0.1.example.com:7117/"), .nowhere)
        XCTAssertEqual(go("http://127.0.0.1:7117@example.com/"), .nowhere)
    }

    func testOnlyWebLinks() {
        for url in ["file:///etc/passwd", "ssh://host", "javascript:alert(1)", "about:blank"] {
            XCTAssertEqual(go(url, clicked: true, newWindow: true), .nowhere, url)
        }
        XCTAssertEqual(Destination(url: nil, dashboardPort: 7117, clicked: true, newWindow: true), .nowhere)
    }
}
