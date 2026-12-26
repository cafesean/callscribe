import CallScribeKit
import XCTest

/// Auto-return (Sean 2026-12-26): the keyboard's host query, the start URL with return=, and the back link allow-list.
final class HostReturnTests: XCTestCase {
    func testNamesMatchTheHyprMuxContract() {
        XCTAssertEqual(HostReturn.query, "com.hyprvox.host.query")
        XCTAssertEqual(HostReturn.hyprmux, "com.hyprvox.host.hyprmux")
    }

    func testStartURLCarriesAKnownReturnOnly() {
        XCTAssertEqual(KeyboardLinkClient.startSessionURL(returnTo: "hyprmux").absoluteString, "callscribe://start-session?return=hyprmux")
        XCTAssertEqual(KeyboardLinkClient.startSessionURL(returnTo: nil), KeyboardLinkClient.startSessionURL)
        XCTAssertEqual(KeyboardLinkClient.startSessionURL(returnTo: "evil"), KeyboardLinkClient.startSessionURL)
    }

    func testBackLinkIsAnAllowListNeverAQueryString() {
        XCTAssertEqual(HostReturn.backURL("hyprmux")?.absoluteString, "hyprmux://back")
        XCTAssertNil(HostReturn.backURL("https://example.test"))
        XCTAssertEqual(HostReturn.returnApp(in: URL(string: "callscribe://start-session?return=hyprmux")!), "hyprmux")
        XCTAssertNil(HostReturn.returnApp(in: URL(string: "callscribe://start-session?return=https%3A%2F%2Fx.test")!))
        XCTAssertNil(HostReturn.returnApp(in: URL(string: "callscribe://start-session")!))
    }

    func testHyprMuxAnswerArrives() {
        let got = expectation(description: "answer")
        let t = DarwinNotifier.shared.observe(HostReturn.hyprmux) { got.fulfill() }
        DictationSignal.post(HostReturn.hyprmux)
        wait(for: [got], timeout: 2)
        DarwinNotifier.shared.remove(t)
    }
}
