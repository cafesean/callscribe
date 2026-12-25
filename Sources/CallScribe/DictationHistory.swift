import AppKit
import Foundation

// Dictation history (DICT-16, spec p1-dictation D15): every dictation outcome kept on this Mac, so
// text that could not be pasted is never lost. JSON lines, newest last, file mode 0600, no sync.
// The text is user data: it is never logged.

enum DictationOutcome: String, Codable, CaseIterable, Sendable {
    case typed
    case copiedOnly
    case failed
    case nothingHeard

    /// The badge text in the History window.
    var badge: String {
        switch self {
        case .typed: return "typed"
        case .copiedOnly: return "copied, not typed"
        case .failed: return "could not type"
        case .nothingHeard: return "nothing heard"
        }
    }
}

struct DictationEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var date: Date
    var appName: String
    var bundleID: String
    var text: String
    /// Length of the captured audio.
    var seconds: Double
    var outcome: DictationOutcome

    init(
        id: UUID = UUID(), date: Date = Date(), appName: String, bundleID: String, text: String,
        seconds: Double, outcome: DictationOutcome
    ) {
        self.id = id
        self.date = date
        self.appName = appName
        self.bundleID = bundleID
        self.text = text
        self.seconds = seconds
        self.outcome = outcome
    }

    /// Name and bundle id of a running app (the frontmost app when dictation stopped).
    @MainActor
    static func app(for pid: pid_t) -> (name: String, bundleID: String) {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return ("Unknown app", "") }
        let bundleID = app.bundleIdentifier ?? ""
        return (app.localizedName ?? (bundleID.isEmpty ? "Unknown app" : bundleID), bundleID)
    }
}

/// The "Keep history for" choices (Settings > Dictation). 0 = forever.
enum HistoryKeep {
    static let defaultDays = 90
    static let forever = 0
    static let choices: [(days: Int, title: String)] = [
        (7, "7 days"), (30, "30 days"), (90, "90 days"), (365, "1 year"), (forever, "Forever"),
    ]
}

@MainActor
final class DictationHistory: ObservableObject {
    static let shared = DictationHistory(
        url: Paths.appSupport.appendingPathComponent("dictation-history.jsonl"),
        keepDays: { Prefs.dictationHistoryDays() }
    )

    /// Oldest first, as in the file.
    @Published private(set) var entries: [DictationEntry] = []

    let url: URL
    private let keepDays: () -> Int
    private let now: () -> Date
    private var loaded = false

    init(url: URL, keepDays: @escaping () -> Int, now: @escaping () -> Date = Date.init) {
        self.url = url
        self.keepDays = keepDays
        self.now = now
    }

    /// At launch: read the file and drop entries older than the keep-for window.
    func load() {
        entries = read()
        loaded = true
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        prune()
    }

    /// The one writer of new entries: appends a line, then prunes.
    func append(_ entry: DictationEntry) {
        if !loaded { load() }
        guard let line = Self.encode(entry) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else if !FileManager.default.createFile(atPath: url.path, contents: line, attributes: Self.fileAttributes) {
                DictationLog.logger.error("history: could not create the file")
                return
            }
        } catch {
            DictationLog.logger.error("history: append failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        entries.append(entry)
        DictationLog.logger.info("history: saved (\(entry.outcome.rawValue, privacy: .public))") // never the text
        prune()
    }

    func delete(_ id: UUID) {
        if !loaded { load() }
        entries.removeAll { $0.id == id }
        rewrite()
    }

    func clearAll() {
        entries = []
        loaded = true
        rewrite()
    }

    /// The only reader of the file. Unreadable lines are skipped.
    func read() -> [DictationEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var skipped = 0
        let result: [DictationEntry] = data.split(separator: UInt8(ascii: "\n")).compactMap { line in
            if let entry = try? decoder.decode(DictationEntry.self, from: Data(line)) { return entry }
            skipped += 1
            return nil
        }
        if skipped > 0 { DictationLog.logger.error("history: skipped \(skipped, privacy: .public) unreadable lines") }
        return result
    }

    // MARK: Pure helpers

    /// Entries inside the window of keepDays days before now (0 = all).
    nonisolated static func pruned(_ entries: [DictationEntry], keepDays: Int, now: Date) -> [DictationEntry] {
        guard keepDays > 0 else { return entries }
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        return entries.filter { $0.date >= cutoff }
    }

    /// Rows for the window: newest first, filtered by words in the text or app name.
    nonisolated static func search(_ entries: [DictationEntry], _ query: String) -> [DictationEntry] {
        let newestFirst = Array(entries.reversed())
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return newestFirst }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return newestFirst.filter { $0.text.range(of: q, options: options) != nil || $0.appName.range(of: q, options: options) != nil }
    }

    /// "Today 13:16", "Yesterday 18:20", else "12 Dec 09:05" (year added when not this year).
    nonisolated static func timeLabel(
        _ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        func format(_ template: String) -> String {
            let f = DateFormatter()
            f.locale = locale
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.setLocalizedDateFormatFromTemplate(template)
            return f.string(from: date)
        }
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(format("jmm"))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(format("jmm"))"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return format(sameYear ? "dMMMjmm" : "dMMMyyyyjmm")
    }

    // MARK: Internals

    private static let fileAttributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]

    private static func encode(_ entry: DictationEntry) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(entry) else { return nil }
        data.append(UInt8(ascii: "\n"))
        return data
    }

    private func prune() {
        let kept = Self.pruned(entries, keepDays: keepDays(), now: now())
        guard kept.count != entries.count else { return }
        DictationLog.logger.info("history: pruned \(self.entries.count - kept.count, privacy: .public) old entries")
        entries = kept
        rewrite()
    }

    /// Writes the whole file from entries (delete, clear, prune), mode 0600.
    private func rewrite() {
        var data = Data()
        for entry in entries { if let line = Self.encode(entry) { data.append(line) } }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            DictationLog.logger.error("history: no folder: \(error.localizedDescription, privacy: .public)")
            return
        }
        if !FileManager.default.createFile(atPath: url.path, contents: data, attributes: Self.fileAttributes) {
            DictationLog.logger.error("history: could not write the file")
        }
    }
}
