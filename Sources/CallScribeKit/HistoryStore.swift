import Foundation

// Dictation history (IOS-06; same fields as the Mac's DictationHistory, DICT-16): every dictation
// outcome kept on the device, so text that could not be typed is never lost. JSON lines, oldest
// first, file mode 0600, never synced. The text is user data: it is never logged.
//
// File: <App Group>/dictation-history.jsonl. Single writer: the iPhone app (HistoryStore in the
// app process). The keyboard only reads it (history strip).

public enum DictationOutcome: String, Codable, CaseIterable, Sendable {
    case typed
    case copiedOnly
    case failed
    case nothingHeard
}

public struct DictationEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    /// The app the text went to, when the system tells (the Mac always does; the iPhone rarely).
    public var appName: String?
    public var bundleID: String?
    public var text: String
    /// Length of the captured audio.
    public var seconds: Double
    public var outcome: DictationOutcome

    public init(
        id: UUID = UUID(), date: Date = Date(), appName: String? = nil, bundleID: String? = nil, text: String,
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
}

/// The "Keep history for" choices. 0 = forever.
public enum HistoryKeep {
    public static let defaultDays = 90
    public static let forever = 0
    public static let choices: [(days: Int, title: String)] = [
        (7, "7 days"), (30, "30 days"), (90, "90 days"), (365, "1 year"), (forever, "Forever"),
    ]

    /// The setting in the shared defaults (default 90 days).
    public static func days(in defaults: UserDefaults = AppGroup.defaults) -> Int {
        defaults.object(forKey: SharedKey.historyKeepDays) == nil ? defaultDays : defaults.integer(forKey: SharedKey.historyKeepDays)
    }
}

/// Thread safe; every file operation runs under one lock.
public final class HistoryStore: @unchecked Sendable {
    public let url: URL
    private let keepDays: @Sendable () -> Int
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    public init(
        url: URL = AppGroup.history,
        keepDays: @escaping @Sendable () -> Int = { HistoryKeep.days() },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.url = url
        self.keepDays = keepDays
        self.now = now
    }

    /// Appends one line (creating the file with mode 0600), then drops entries past keep-for.
    public func append(_ entry: DictationEntry) throws {
        lock.lock()
        defer { lock.unlock() }
        let line = try Self.encode(entry)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else if !FileManager.default.createFile(atPath: url.path, contents: line, attributes: [.posixPermissions: 0o600]) {
            throw KitError("Could not create the history file")
        }
        try pruneLocked()
    }

    /// All entries, oldest first, inside the keep-for window. Unreadable lines are skipped.
    public func read() -> [DictationEntry] {
        lock.lock()
        defer { lock.unlock() }
        return Self.pruned(readLocked(), keepDays: keepDays(), now: now())
    }

    public func delete(_ id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        try rewriteLocked(readLocked().filter { $0.id != id })
    }

    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        try rewriteLocked([])
    }

    /// Drops entries older than keep-for from the file.
    public func prune() throws {
        lock.lock()
        defer { lock.unlock() }
        try pruneLocked()
    }

    // MARK: Pure helpers

    /// Entries inside the window of keepDays days before now (0 = all).
    public static func pruned(_ entries: [DictationEntry], keepDays: Int, now: Date) -> [DictationEntry] {
        guard keepDays > 0 else { return entries }
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        return entries.filter { $0.date >= cutoff }
    }

    /// One JSON line, encoded the way the Mac's DictationHistory does (iso8601, sorted keys).
    public static func encode(_ entry: DictationEntry) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(entry)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    public static func decode(lines data: Data) -> [DictationEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(DictationEntry.self, from: Data($0)) }
    }

    // MARK: Internals (lock held)

    private func readLocked() -> [DictationEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return Self.decode(lines: data)
    }

    private func pruneLocked() throws {
        let all = readLocked()
        let kept = Self.pruned(all, keepDays: keepDays(), now: now())
        if kept.count != all.count { try rewriteLocked(kept) }
    }

    /// Writes the whole file atomically, mode 0600.
    private func rewriteLocked(_ entries: [DictationEntry]) throws {
        var data = Data()
        for entry in entries { data.append(try Self.encode(entry)) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
