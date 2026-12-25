@testable import CallScribeKit
import Foundation
import XCTest

final class NoteStoreTests: XCTestCase {
    var dir: URL!
    let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let gb = Locale(identifier: "en_GB")
    let now = Date(timeIntervalSince1970: 1_798_205_400) // 2026-12-25 13:30 UTC

    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testSaveReadNewestFirstUpdateDelete() throws {
        let store = NoteStore(directory: dir)
        XCTAssertEqual(store.all(), [])
        let old = Note(title: "Design kickoff", date: now.addingTimeInterval(-86_400), seconds: 3300, transcript: "t1", status: .ready)
        let new = Note(title: "Menu review", date: now.addingTimeInterval(-3600), seconds: 2520, status: .recording)
        try store.save(old)
        try store.save(new)
        XCTAssertEqual(store.all().map(\.title), ["Menu review", "Design kickoff"])

        // A second store on the same folder (a later launch) reads the same notes.
        let again = NoteStore(directory: dir)
        XCTAssertEqual(again.all(), store.all())

        let changed = try store.update(new.id) {
            $0.status = .ready
            $0.transcript = "Let's keep the menu one tap away"
            $0.thoughts = "Ask Maya for photos"
            $0.title = "Menu review with Alix"
        }
        XCTAssertEqual(changed?.status, .ready)
        XCTAssertEqual(store.note(new.id)?.thoughts, "Ask Maya for photos")
        XCTAssertEqual(store.note(new.id)?.title, "Menu review with Alix")
        XCTAssertNil(try store.update(UUID()) { $0.title = "x" })

        // Saving an existing id replaces it, never duplicates.
        var edited = old
        edited.title = "Kickoff"
        try store.save(edited)
        XCTAssertEqual(store.all().count, 2)
        XCTAssertEqual(store.note(old.id)?.title, "Kickoff")

        FileManager.default.createFile(atPath: store.audioURL(for: new.id).path, contents: Data([1, 2, 3]))
        try store.delete(new.id)
        XCTAssertEqual(store.all().map(\.id), [old.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(for: new.id).path))
    }

    func testFileIsJSONNewestFirstMode0600() throws {
        let store = NoteStore(directory: dir)
        try store.save(Note(title: "a", date: now.addingTimeInterval(-10)))
        try store.save(Note(title: "b", date: now))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        let titles = (json?["notes"] as? [[String: Any]])?.compactMap { $0["title"] as? String }
        XCTAssertEqual(titles, ["b", "a"])
    }

    func testUnreadableFileReadsAsEmpty() throws {
        let store = NoteStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url)
        XCTAssertEqual(store.all(), [])
    }

    func testSectionsTodayYesterdayThenDays() {
        let notes = [
            Note(title: "Design kickoff", date: now.addingTimeInterval(-86_400)),
            Note(title: "Menu review", date: now.addingTimeInterval(-3 * 3600)),
            Note(title: "Site visit", date: now.addingTimeInterval(-4 * 3600)),
            Note(title: "Old", date: now.addingTimeInterval(-4 * 86_400)),
        ]
        let sections = NoteStore.sections(notes, now: now, calendar: utc, locale: gb)
        XCTAssertEqual(sections.map(\.title), ["Today", "Yesterday", "Mon 21 Dec"])
        XCTAssertEqual(sections[0].notes.map(\.title), ["Menu review", "Site visit"])
    }

    func testLengthAndTimerText() {
        XCTAssertEqual(NoteStore.lengthText(35), "35 sec")
        XCTAssertEqual(NoteStore.lengthText(42 * 60 + 10), "42 min")
        XCTAssertEqual(NoteStore.lengthText(3600), "1 h")
        XCTAssertEqual(NoteStore.lengthText(3900), "1 h 5 min")
        XCTAssertEqual(NoteStore.timerText(761), "12:41")
        XCTAssertEqual(NoteStore.timerText(3725), "1:02:05")
        XCTAssertEqual(NoteStore.timerText(-3), "00:00")
        XCTAssertEqual(NoteStore.defaultTitle(utc.date(bySettingHour: 10, minute: 30, second: 0, of: now)!, calendar: utc, locale: gb), "Note 10:30")
    }
}
