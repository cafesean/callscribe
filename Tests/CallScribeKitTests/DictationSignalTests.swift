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
}
