import CallScribeKit
import XCTest

final class DictationSignalTests: XCTestCase {
    func testNamesMatchTheHyprMuxContract() {
        XCTAssertEqual(DictationSignal.began, "com.hyprvox.dictation.began")
        XCTAssertEqual(DictationSignal.ended, "com.hyprvox.dictation.ended")
    }

    func testTransitionPostsOnlyOnChange() {
        let began = expectation(description: "began")
        let ended = expectation(description: "ended")
        let t1 = DarwinNotifier.shared.observe(DictationSignal.began) { began.fulfill() }
        let t2 = DarwinNotifier.shared.observe(DictationSignal.ended) { ended.fulfill() }
        DictationSignal.transition(from: false, to: false) // no post
        DictationSignal.transition(from: false, to: true)
        DictationSignal.transition(from: true, to: false)
        wait(for: [began, ended], timeout: 2)
        _ = (t1, t2)
    }

    /// HyprMux contract 2026-12-26: the listening session's on / off, and a query HyprMux posts to learn it.
    func testSessionNamesMatchTheHyprMuxContract() {
        XCTAssertEqual(DictationSignal.sessionOn, "com.hyprvox.session.on")
        XCTAssertEqual(DictationSignal.sessionOff, "com.hyprvox.session.off")
        XCTAssertEqual(DictationSignal.sessionQuery, "com.hyprvox.session.query")
    }

    func testSessionTransitionPostsOnlyOnChange() {
        let on = expectation(description: "on")
        let off = expectation(description: "off")
        let t1 = DarwinNotifier.shared.observe(DictationSignal.sessionOn) { on.fulfill() }
        let t2 = DarwinNotifier.shared.observe(DictationSignal.sessionOff) { off.fulfill() }
        DictationSignal.sessionTransition(from: true, to: true) // no post
        DictationSignal.sessionTransition(from: false, to: true)
        DictationSignal.sessionTransition(from: true, to: false)
        wait(for: [on, off], timeout: 2)
        _ = (t1, t2)
    }
}
