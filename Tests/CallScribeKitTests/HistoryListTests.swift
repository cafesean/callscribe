@testable import CallScribeKit
import Foundation
import XCTest

final class HistoryListTests: XCTestCase {
    let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let gb = Locale(identifier: "en_GB")
    // 2026-12-25 13:30 UTC
    let now = Date(timeIntervalSince1970: 1_798_205_400)

    func testNewestFirst() {
        let a = DictationEntry(date: now.addingTimeInterval(-300), text: "older", seconds: 1, outcome: .typed)
        let b = DictationEntry(date: now.addingTimeInterval(-60), text: "newer", seconds: 1, outcome: .typed)
        let c = DictationEntry(date: now.addingTimeInterval(-86_400), text: "oldest", seconds: 1, outcome: .failed)
        XCTAssertEqual(HistoryList.rows([a, c, b]).map(\.text), ["newer", "older", "oldest"])
    }

    func testSearchMatchesEveryWordInTextOrApp() {
        let a = DictationEntry(date: now, appName: "Slack", text: "Ship it after the review", seconds: 1, outcome: .copiedOnly)
        let b = DictationEntry(date: now.addingTimeInterval(-10), appName: "Notes", text: "Buy milk, eggs and coffee", seconds: 1, outcome: .typed)
        let c = DictationEntry(date: now.addingTimeInterval(-20), text: "Café at noon", seconds: 1, outcome: .typed)
        XCTAssertEqual(HistoryList.rows([a, b, c], query: "REVIEW").map(\.id), [a.id])
        XCTAssertEqual(HistoryList.rows([a, b, c], query: "notes milk").map(\.id), [b.id])
        XCTAssertEqual(HistoryList.rows([a, b, c], query: "cafe").map(\.id), [c.id])
        XCTAssertEqual(HistoryList.rows([a, b, c], query: "milk slack"), [])
        XCTAssertEqual(HistoryList.rows([a, b, c], query: "   ").count, 3)
    }

    func testCaptionTodayYesterdayOlder() {
        let today = DictationEntry(date: utc.date(bySettingHour: 13, minute: 16, second: 0, of: now)!, appName: "Messages", text: "x", seconds: 1, outcome: .typed)
        XCTAssertEqual(HistoryList.caption(today, now: now, calendar: utc, locale: gb), "13:16 · Messages · typed")
        let yesterday = DictationEntry(date: today.date.addingTimeInterval(-86_400), appName: "Slack", text: "x", seconds: 1, outcome: .copiedOnly)
        XCTAssertEqual(HistoryList.caption(yesterday, now: now, calendar: utc, locale: gb), "Yesterday 13:16 · Slack · copied, not typed")
        let noApp = DictationEntry(date: today.date.addingTimeInterval(-3 * 86_400), text: "x", seconds: 1, outcome: .failed)
        XCTAssertEqual(HistoryList.caption(noApp, now: now, calendar: utc, locale: gb), "22 Dec 13:16 · could not type")
    }

    func testOutcomeTitlesAndAttention() {
        XCTAssertEqual(DictationOutcome.allCases.map(HistoryList.outcomeTitle), ["typed", "copied, not typed", "could not type", "nothing heard"])
        XCTAssertEqual(DictationOutcome.allCases.filter(HistoryList.needsAttention), [.copiedOnly, .failed])
    }
}
