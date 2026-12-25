@testable import CallScribeKit
import Foundation
import XCTest

final class HistoryStoreTests: XCTestCase {
    var url: URL!

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("hist-\(UUID().uuidString)/dictation-history.jsonl")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    func testAppendReadDeleteClear() throws {
        let store = HistoryStore(url: url, keepDays: { 90 })
        let a = DictationEntry(text: "first", seconds: 1.5, outcome: .typed)
        let b = DictationEntry(appName: "Notes", text: "second", seconds: 2, outcome: .copiedOnly)
        try store.append(a)
        try store.append(b)
        XCTAssertEqual(store.read().map(\.text), ["first", "second"])
        XCTAssertEqual(store.read()[1].appName, "Notes")
        try store.delete(a.id)
        XCTAssertEqual(store.read().map(\.id), [b.id])
        try store.clear()
        XCTAssertEqual(store.read(), [])
    }

    func testFileMode0600() throws {
        let store = HistoryStore(url: url, keepDays: { 90 })
        try store.append(DictationEntry(text: "x", seconds: 1, outcome: .typed))
        XCTAssertEqual(try mode(), 0o600)
        try store.append(DictationEntry(text: "y", seconds: 1, outcome: .failed))
        try store.delete(store.read()[0].id) // rewrite keeps the mode
        XCTAssertEqual(try mode(), 0o600)
    }

    func testPrunesPastKeepFor() throws {
        let now = Date()
        let store = HistoryStore(url: url, keepDays: { 7 }, now: { now })
        try store.append(DictationEntry(date: now.addingTimeInterval(-8 * 86_400), text: "old", seconds: 1, outcome: .typed))
        try store.append(DictationEntry(date: now.addingTimeInterval(-60), text: "new", seconds: 1, outcome: .nothingHeard))
        XCTAssertEqual(store.read().map(\.text), ["new"])
        let raw = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(raw.contains("old"), "pruned entries leave the file")
    }

    func testForeverKeepsAll() {
        let old = DictationEntry(date: Date(timeIntervalSince1970: 0), text: "old", seconds: 1, outcome: .typed)
        XCTAssertEqual(HistoryStore.pruned([old], keepDays: HistoryKeep.forever, now: Date()).count, 1)
    }

    func testDefaultKeepDays() {
        let suite = "callscribe.tests.history"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        XCTAssertEqual(HistoryKeep.days(in: defaults), 90)
        defaults.set(0, forKey: SharedKey.historyKeepDays)
        XCTAssertEqual(HistoryKeep.days(in: defaults), 0)
        defaults.removePersistentDomain(forName: suite)
    }

    /// A line the Mac's DictationHistory writes reads here, and ours skips bad lines.
    func testReadsMacLinesAndSkipsBadOnes() throws {
        let mac = #"{"appName":"Slack","bundleID":"com.tinyspeck.slackmacgap","date":"2026-12-25T10:00:00Z","id":"6E1F2D4C-0D7B-4C55-9B7A-4B7E3E1E9A11","outcome":"copiedOnly","seconds":3.5,"text":"hi there"}"#
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((mac + "\nnot json\n").utf8).write(to: url)
        let entries = HistoryStore(url: url, keepDays: { 0 }).read()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].appName, "Slack")
        XCTAssertEqual(entries[0].outcome, .copiedOnly)
    }

    func testEncodingMatchesMacFormat() throws {
        let entry = DictationEntry(
            id: UUID(uuidString: "6E1F2D4C-0D7B-4C55-9B7A-4B7E3E1E9A11")!, date: Date(timeIntervalSince1970: 0),
            appName: "Notes", bundleID: "com.apple.mobilenotes", text: "a/b", seconds: 1, outcome: .typed
        )
        let line = String(decoding: try HistoryStore.encode(entry), as: UTF8.self)
        XCTAssertEqual(line, #"{"appName":"Notes","bundleID":"com.apple.mobilenotes","date":"1970-01-01T00:00:00Z","id":"6E1F2D4C-0D7B-4C55-9B7A-4B7E3E1E9A11","outcome":"typed","seconds":1,"text":"a/b"}"# + "\n")
    }

    private func mode() throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}
