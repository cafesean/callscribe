import Foundation

// Notetaker notes (IOS-07): one JSON file in the App Group, newest first, file mode 0600, never
// synced. Transcripts and thoughts are user data: never logged.
//
// Files (writer: the iPhone app, Notetaker only):
//   <App Group>/Notes/notes.json     {"notes": [Note]} newest first
//   <App Group>/Notes/<id>.f32       the recording, 16 kHz mono Float32, kept with the note

public struct Note: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// The mic is on for this note.
        case recording
        /// Recorded; the speech model is turning it into text.
        case transcribing
        case ready
        case failed
    }

    public var id: UUID
    public var title: String
    /// When the recording started.
    public var date: Date
    public var seconds: Double
    public var transcript: String
    /// "My thoughts": the user's own text.
    public var thoughts: String
    public var status: Status
    public var error: String?
    /// The model that made the transcript.
    public var modelName: String?

    public init(
        id: UUID = UUID(), title: String, date: Date = Date(), seconds: Double = 0, transcript: String = "",
        thoughts: String = "", status: Status = .recording, error: String? = nil, modelName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.seconds = seconds
        self.transcript = transcript
        self.thoughts = thoughts
        self.status = status
        self.error = error
        self.modelName = modelName
    }
}

public struct NoteSection: Equatable, Sendable {
    public var title: String
    public var notes: [Note]
}

/// Thread safe; every file operation runs under one lock.
public final class NoteStore: @unchecked Sendable {
    public let directory: URL
    public var url: URL { directory.appendingPathComponent("notes.json") }
    private let lock = NSLock()

    public static var defaultDirectory: URL { AppGroup.containerURL.appendingPathComponent("Notes", isDirectory: true) }

    public init(directory: URL = NoteStore.defaultDirectory) {
        self.directory = directory
    }

    /// The recording of a note.
    public func audioURL(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).f32") }

    /// All notes, newest first.
    public func all() -> [Note] {
        lock.lock()
        defer { lock.unlock() }
        return readLocked()
    }

    public func note(_ id: UUID) -> Note? { all().first { $0.id == id } }

    /// Adds the note or replaces the one with its id.
    public func save(_ note: Note) throws {
        lock.lock()
        defer { lock.unlock() }
        var notes = readLocked().filter { $0.id != note.id }
        notes.append(note)
        try writeLocked(notes)
    }

    /// Changes one note in place; returns it, or nil when it is gone (deleted meanwhile).
    @discardableResult
    public func update(_ id: UUID, _ change: (inout Note) -> Void) throws -> Note? {
        lock.lock()
        defer { lock.unlock() }
        var notes = readLocked()
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return nil }
        change(&notes[index])
        try writeLocked(notes)
        return notes[index]
    }

    /// Deletes the note and its recording.
    public func delete(_ id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        try writeLocked(readLocked().filter { $0.id != id })
        try? FileManager.default.removeItem(at: audioURL(for: id))
    }

    // MARK: Pure helpers

    /// Newest first.
    public static func sorted(_ notes: [Note]) -> [Note] { notes.sorted { $0.date > $1.date } }

    /// "Today", "Yesterday", then one section per day ("Mon 21 Dec"), newest first.
    public static func sections(_ notes: [Note], now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> [NoteSection] {
        var result: [NoteSection] = []
        for note in sorted(notes) {
            let title = dayTitle(note.date, now: now, calendar: calendar, locale: locale)
            if result.last?.title == title { result[result.count - 1].notes.append(note) } else { result.append(NoteSection(title: title, notes: [note])) }
        }
        return result
    }

    public static func dayTitle(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = locale
        format.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "EEEdMMM" : "dMMMy")
        return format.string(from: date)
    }

    /// "42 min", "1 h 5 min", "35 sec".
    public static func lengthText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) sec" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// The running timer on the recording card: "12:41", "1:02:05".
    public static func timerText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// A first title the user can change: "Note 10:30".
    public static func defaultTitle(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = locale
        format.setLocalizedDateFormatFromTemplate("jm")
        return "Note \(format.string(from: date))"
    }

    // MARK: File (lock held)

    private struct File: Codable { var notes: [Note] }

    private func readLocked() -> [Note] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return Self.sorted((try? decoder.decode(File.self, from: data))?.notes ?? [])
    }

    /// Writes the whole file atomically, newest first, mode 0600.
    private func writeLocked(_ notes: [Note]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(File(notes: Self.sorted(notes)))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
