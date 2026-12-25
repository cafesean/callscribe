import Foundation

/// Every user-specific value lives here, in UserDefaults; nothing personal is compiled in.
enum Prefs {
    enum Key {
        static let myName = "myName"
        static let theirName = "theirName"
        static let allowlist = "allowlist"
        static let ignoreList = "ignoreList"
        static let notesFolder = "notesFolder"
        static let noteNameTemplate = "noteNameTemplate"
        static let noteTags = "noteTags"
        static let noteFrontmatter = "noteFrontmatter"
        static let model = "model"
        static let language = "language"
        static let autoRecord = "autoRecord"
        static let startAfterSeconds = "startAfterSeconds"
        static let stopAfterSeconds = "stopAfterSeconds"
        static let lastTranscript = "lastTranscript"
    }

    /// Call apps watched for microphone use. Safari's audio runs in WebKit's GPU process.
    static let defaultAllowlist = [
        "com.google.Chrome",
        "com.tinyspeck.slackmacgap",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "us.zoom.xos",
        "net.whatsapp.WhatsApp",
        "com.apple.FaceTime",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.apple.Safari",
    ].joined(separator: "\n")

    /// Dictation tools hold the mic too; never treat them as a call. Matched as case-insensitive
    /// substrings of the bundle ID or process name.
    static let defaultIgnoreList = ["hyperwhisper", "superwhisper"].joined(separator: "\n")

    /// Empty = Parakeet Unified English 0.6B (GGUF), reused from Handy when installed.
    static let defaultModel = ""

    static func register() {
        UserDefaults.standard.register(defaults: [
            Key.myName: "Me",
            Key.theirName: "Them",
            Key.allowlist: defaultAllowlist,
            Key.ignoreList: defaultIgnoreList,
            Key.notesFolder: "",
            Key.noteNameTemplate: "{date} {app} call {time}",
            Key.noteTags: "call",
            Key.noteFrontmatter: "",
            Key.model: defaultModel,
            Key.language: "en",
            Key.autoRecord: true,
            Key.startAfterSeconds: 3.0,
            Key.stopAfterSeconds: 20.0,
            DictationKey.enabled: false, // dictation stays off until turned on in Settings
            DictationKey.historyDays: HistoryKeep.defaultDays,
        ])
    }

    private static var d: UserDefaults { .standard }

    static func string(_ key: String) -> String {
        (d.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lines(_ key: String) -> [String] {
        (d.string(forKey: key) ?? "")
            .split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static var myName: String { string(Key.myName).isEmpty ? "Me" : string(Key.myName) }
    static var theirName: String { string(Key.theirName).isEmpty ? "Them" : string(Key.theirName) }
    static var allowlist: [String] { lines(Key.allowlist) }
    static var ignoreList: [String] { lines(Key.ignoreList).map { $0.lowercased() } }
    static var model: String { string(Key.model) }
    static var language: String { string(Key.language) }
    static var autoRecord: Bool { d.bool(forKey: Key.autoRecord) }
    static var startAfter: TimeInterval { max(0, d.double(forKey: Key.startAfterSeconds)) }
    static var stopAfter: TimeInterval { max(2, d.double(forKey: Key.stopAfterSeconds)) }
    static var dictationEnabled: Bool { d.bool(forKey: DictationKey.enabled) }

    /// The dictation shortcut, saved as JSON text (DICT-11); the default when unset or unreadable.
    static func dictationShortcut(in defaults: UserDefaults = .standard) -> DictationShortcut {
        defaults.string(forKey: DictationKey.shortcut).flatMap(DictationShortcut.init(json:)) ?? .defaultShortcut
    }

    static func setDictationShortcut(_ shortcut: DictationShortcut, in defaults: UserDefaults = .standard) {
        defaults.set(shortcut.json, forKey: DictationKey.shortcut)
    }

    /// Hold (default) or toggle (DICT-12).
    static func dictationMode(in defaults: UserDefaults = .standard) -> DictationMode {
        defaults.string(forKey: DictationKey.mode).flatMap(DictationMode.init(rawValue:)) ?? .hold
    }

    static func setDictationMode(_ mode: DictationMode, in defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: DictationKey.mode)
    }

    /// Days the dictation history keeps (DICT-16); 0 = forever.
    static func dictationHistoryDays(in defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: DictationKey.historyDays) != nil else { return HistoryKeep.defaultDays }
        return max(0, defaults.integer(forKey: DictationKey.historyDays))
    }

    static var notesFolder: URL? {
        let path = (string(Key.notesFolder) as NSString).expandingTildeInPath
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }
}

enum Paths {
    static var appSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CallScribe", isDirectory: true)
    }

    static var recordings: URL { appSupport.appendingPathComponent("Recordings", isDirectory: true) }
    static var models: URL { appSupport.appendingPathComponent("Models", isDirectory: true) }
}
