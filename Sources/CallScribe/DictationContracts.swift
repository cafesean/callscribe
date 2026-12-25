import Foundation

// Shared types and interfaces for dictation (spec p1-dictation). Builders implement these; the
// Dictation state machine depends only on the protocols, so each part can be built and tested alone.

/// One recognised stretch of speech, in seconds from the start of the audio passed in.
struct Segment: Sendable, Equatable {
    var start: Double
    var end: Double
    var text: String
}

enum SpeechPriority: Sendable {
    case dictation
    case call
}

enum SpeechReadiness: Equatable, Sendable {
    case idle
    case loading
    case ready
    case failed(String)
}

/// The one speech engine: one model, one compute at a time, dictation first (DICT-01).
protocol SpeechTranscribing: Sendable {
    func transcribe(_ pcm16k: [Float], priority: SpeechPriority) async throws -> [Segment]
}

/// Live microphone capture for one dictation (DICT-03).
@MainActor
protocol AudioCapturing: AnyObject {
    /// Called once when the first buffer arrives.
    var onReady: (() -> Void)? { get set }
    /// Called when capture cannot continue (start failure, device lost, configuration change).
    var onFailure: ((String) -> Void)? { get set }
    /// Starts capture from the input with this device UID (nil = system default input).
    func start(inputUID: String?, maxSeconds: Double) throws
    /// Stops, flushes and returns 16 kHz mono float samples.
    func stop() -> [Float]
    /// Stops and discards everything.
    func cancel()
    /// Loudest sample since the last call (0 = silence).
    func takeLevel() -> Float
}

enum InsertOutcome: Equatable {
    case pasted
    case copiedOnly(String)
    case failed(String)
}

/// Puts dictated text into the app the user dictated into (DICT-04).
@MainActor
protocol TextInserting: AnyObject {
    func insert(_ text: String, expectedPID: pid_t, canPost: Bool) async -> InsertOutcome
    /// Copies text to the clipboard as this-Mac-only (copy again, copy-only mode).
    func copy(_ text: String)
}

/// UserDefaults keys for dictation settings (DICT-09).
enum DictationKey {
    static let enabled = "dictationEnabled"
    static let shortcut = "dictationShortcut"
    static let mode = "dictationMode"
    static let shortcutImported = "dictationShortcutImported"
    static let holdMs = "dictationHoldMs"
    static let trailingSpace = "dictationTrailingSpace"
    static let inputUID = "dictationInputUID"
    static let sounds = "dictationSounds"
    /// Keep history for this many days; 0 = forever (DICT-16).
    static let historyDays = "dictationHistoryDays"
}

/// Event source user data that marks events CallScribe posts itself, so the shortcut watcher
/// ignores them.
enum SyntheticEvent {
    static let marker: Int64 = 0x43_53_44_43 // "CSDC"
}
