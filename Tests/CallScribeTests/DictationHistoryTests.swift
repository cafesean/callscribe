import Foundation
import XCTest
@testable import CallScribe

@MainActor
final class DictationHistoryTests: XCTestCase {
    private var dir: URL!
    private var url: URL { dir.appendingPathComponent("dictation-history.jsonl") }
    private var days = 90
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-history-\(UUID().uuidString)")
        days = 90
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func make() -> DictationHistory {
        let h = DictationHistory(url: url, keepDays: { [unowned self] in self.days }, now: { [now] in now })
        h.load()
        return h
    }

    private func entry(_ text: String, daysAgo: Double = 0, app: String = "TextEdit", _ outcome: DictationOutcome = .typed) -> DictationEntry {
        DictationEntry(
            date: now.addingTimeInterval(-daysAgo * 86_400), appName: app, bundleID: "com.apple.\(app)",
            text: text, seconds: 2.5, outcome: outcome
        )
    }

    private func mode() throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testAppendThenReadSurvivesRelaunch() throws {
        let h = make()
        let a = entry("first", daysAgo: 1)
        let b = entry("second", app: "Slack", .copiedOnly)
        h.append(a)
        h.append(b)
        XCTAssertEqual(h.entries, [a, b])
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(make().entries, [a, b], "a new instance (relaunch) reads the same entries")
    }

    func testFileModeIs0600() throws {
        let h = make()
        h.append(entry("one"))
        XCTAssertEqual(try mode(), 0o600)
        h.append(entry("two"))
        h.delete(h.entries[0].id)
        XCTAssertEqual(try mode(), 0o600)
        h.clearAll()
        XCTAssertEqual(try mode(), 0o600)
    }

    func testLoadFixesLooseMode() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o644])
        _ = make()
        XCTAssertEqual(try mode(), 0o600)
    }

    func testPruneByDaysOnLaunchAndAppend() {
        days = 0
        let h = make()
        h.append(entry("old", daysAgo: 40))
        h.append(entry("recent", daysAgo: 2))
        XCTAssertEqual(h.entries.count, 2)
        days = 30
        XCTAssertEqual(make().entries.map(\.text), ["recent"], "launch prunes")
        XCTAssertEqual(make().read().map(\.text), ["recent"], "file rewritten")
        days = 7
        let h2 = make()
        h2.append(entry("new"))
        XCTAssertEqual(h2.entries.map(\.text), ["recent", "new"])
        h2.append(entry("late", daysAgo: 8)) // older than the window: pruned at once
        XCTAssertEqual(h2.read().map(\.text), ["recent", "new"])
    }

    func testForeverKeepsEverything() {
        days = HistoryKeep.forever
        let h = make()
        h.append(entry("ancient", daysAgo: 3_000))
        XCTAssertEqual(make().entries.map(\.text), ["ancient"])
    }

    func testDeleteAndClearAll() {
        let h = make()
        h.append(entry("a"))
        h.append(entry("b"))
        h.delete(h.entries[0].id)
        XCTAssertEqual(make().entries.map(\.text), ["b"])
        h.clearAll()
        XCTAssertTrue(h.entries.isEmpty)
        XCTAssertTrue(make().entries.isEmpty)
    }

    func testUnreadableLinesSkipped() throws {
        let h = make()
        h.append(entry("good"))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n".utf8))
        try handle.close()
        XCTAssertEqual(make().entries.map(\.text), ["good"])
    }

    func testOutcomeRawValuesAndBadges() throws {
        XCTAssertEqual(DictationOutcome.allCases.map(\.rawValue), ["typed", "copiedOnly", "failed", "nothingHeard"])
        XCTAssertEqual(DictationOutcome.allCases.map(\.badge), ["typed", "copied, not typed", "could not type", "nothing heard"])
        let h = make()
        h.append(entry("x", .nothingHeard))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("\"outcome\":\"nothingHeard\""))
    }

    func testSearchNewestFirstCaseInsensitive() {
        let a = entry("Book a table", daysAgo: 2, app: "Messages")
        let b = entry("Ship it after the review", daysAgo: 1, app: "Slack")
        let c = entry("café review notes", app: "Notes")
        let all = [a, b, c]
        XCTAssertEqual(DictationHistory.search(all, ""), [c, b, a])
        XCTAssertEqual(DictationHistory.search(all, "  REVIEW "), [c, b])
        XCTAssertEqual(DictationHistory.search(all, "cafe"), [c], "diacritics ignored")
        XCTAssertEqual(DictationHistory.search(all, "slack"), [b], "app name matches")
        XCTAssertTrue(DictationHistory.search(all, "zebra").isEmpty)
    }

    func testTimeLabel() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 14))!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 13, minute: 16))!
        let yesterday = cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 18, minute: 20))!
        let older = cal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 9, minute: 5))!
        XCTAssertEqual(DictationHistory.timeLabel(today, now: now, calendar: cal, locale: locale), "Today 13:16")
        XCTAssertEqual(DictationHistory.timeLabel(yesterday, now: now, calendar: cal, locale: locale), "Yesterday 18:20")
        let label = DictationHistory.timeLabel(older, now: now, calendar: cal, locale: locale)
        XCTAssertTrue(label.contains("12") && label.contains("Dec") && label.contains("09:05"), label)
    }

    func testKeepForPrefDefaultsTo90() {
        let defaults = UserDefaults(suiteName: "cs-history-\(UUID().uuidString)")!
        XCTAssertEqual(Prefs.dictationHistoryDays(in: defaults), 90)
        defaults.set(0, forKey: DictationKey.historyDays)
        XCTAssertEqual(Prefs.dictationHistoryDays(in: defaults), 0)
        XCTAssertEqual(HistoryKeep.choices.map(\.days), [7, 30, 90, 365, 0])
    }
}
