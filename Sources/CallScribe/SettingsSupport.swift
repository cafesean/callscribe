import AppKit
import Foundation

// Pure parts of the v1.1 Settings and the recording bubble (DICT-13, DICT-14, DICT-15), kept
// apart from the views so tests can check them.

/// The call-app and ignore lists (DICT-14). Prefs keep them as text, one entry per line (commas
/// also split, as Prefs.lines reads them); entries are bundle IDs or, in the ignore list, name
/// fragments. Edits keep that format.
enum AppList {
    static func entries(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Appends the new entries, skipping any already there (case does not matter) or repeated.
    static func adding(_ new: [String], to text: String) -> String {
        var list = entries(text)
        var seen = Set(list.map { $0.lowercased() })
        for raw in new {
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty, seen.insert(entry.lowercased()).inserted else { continue }
            list.append(entry)
        }
        return list.joined(separator: "\n")
    }

    /// Drops every entry in the set (exact text, as the rows show it).
    static func removing(_ gone: Set<String>, from text: String) -> String {
        entries(text).filter { !gone.contains($0) }.joined(separator: "\n")
    }
}

/// Notes > "Save a note for each call" (DICT-15): on when a notes folder is set. Turning it on
/// asks for a folder (canceling leaves it off); turning it off clears the folder.
enum NotesSwitch {
    static func isOn(folder: String) -> Bool {
        !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The folder value after the switch is set.
    static func folder(afterSetting on: Bool, current: String, pick: () -> String?) -> String {
        if !on { return "" }
        if isOn(folder: current) { return current }
        return pick() ?? current
    }

    /// The folder's own name for the row ("Triage"), or "" when none.
    static func folderName(_ path: String) -> String {
        let expanded = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        return expanded.isEmpty ? "" : (expanded as NSString).lastPathComponent
    }
}

/// Settings > Calls start and stop delays (DICT-15): menu choices instead of a stepper.
enum DelayChoices {
    static let start: [Double] = [0, 1, 2, 3, 5, 10, 15, 30]
    static let stop: [Double] = [5, 10, 20, 30, 60, 120]

    /// The choices, plus the saved value when it is not one of them (so the menu can show it).
    static func options(_ base: [Double], including saved: Double) -> [Double] {
        base.contains(saved) ? base : (base + [saved]).sorted()
    }

    static func label(_ seconds: Double) -> String {
        let whole = seconds.rounded() == seconds ? String(Int(seconds)) : String(format: "%.1f", seconds)
        return seconds == 1 ? "1 second" : "\(whole) seconds"
    }
}

/// Settings > Model (DICT-15): the built-in Parakeet (empty pref) or a chosen model file. An
/// older https URL value still works and shows as the chosen file.
enum ModelChoice: Equatable {
    case builtIn
    case custom(String)

    init(pref: String) {
        let value = pref.trimmingCharacters(in: .whitespacesAndNewlines)
        self = value.isEmpty ? .builtIn : .custom(value)
    }

    /// The menu title of the chosen file: its file name.
    var title: String {
        switch self {
        case .builtIn: return "Parakeet English (built in)"
        case .custom(let value):
            if let url = URL(string: value), let scheme = url.scheme, scheme.hasPrefix("http") {
                let name = url.lastPathComponent
                return name.isEmpty || name == "/" ? value : name
            }
            let name = ((value as NSString).expandingTildeInPath as NSString).lastPathComponent
            return name.isEmpty ? value : name
        }
    }
}

/// The bubble's live wave (DICT-13): the last N levels, oldest first, each shaped to 0...1.
struct WaveBuffer: Equatable {
    let capacity: Int
    private(set) var levels: [Float]

    init(capacity: Int = 28) {
        self.capacity = max(1, capacity)
        levels = Array(repeating: 0, count: self.capacity)
    }

    /// One sample of the loudest level (a peak amplitude, 0...1 or more).
    mutating func push(_ level: Float) {
        levels.removeFirst()
        levels.append(Self.shape(level))
    }

    mutating func reset() {
        levels = Array(repeating: 0, count: capacity)
    }

    /// Speech peaks sit around 0.05...0.5; a square root lifts quiet speech so the bars move.
    static func shape(_ level: Float) -> Float {
        guard level.isFinite, level > 0 else { return 0 }
        return min(1, (level * 2.5).squareRoot())
    }
}

/// Where the bubble sits (DICT-13): bottom centre of the screen with the pointer, 80 pt above
/// the bottom of its visible frame (above the Dock).
enum BubblePlacement {
    static let bottomGap: CGFloat = 80

    static func origin(size: CGSize, visibleFrame: CGRect) -> CGPoint {
        CGPoint(x: (visibleFrame.midX - size.width / 2).rounded(), y: visibleFrame.minY + bottomGap)
    }

    /// The frame of the screen that holds the point; else the first screen; else nil.
    static func visibleFrame(containing point: CGPoint, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        screens.first { $0.frame.contains(point) }?.visible ?? screens.first?.visible
    }

    /// "0:42", "10:00".
    static func elapsed(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// What the bubble shows (DICT-13), from the dictation state and its message.
enum BubblePhase: Equatable {
    case hidden
    /// Capturing; the time shows only in toggle mode.
    case listening(showsTime: Bool)
    /// Transcribing or inserting: spinner and "Typing…".
    case typing
    /// A failure or note, shown for a few seconds.
    case message(String)

    static let messageSeconds: TimeInterval = 3

    /// The next phase after the controller changed. A message shows when a busy operation ends
    /// with one, or when a new message appears while idle (for example Input Monitoring off).
    static func next(
        from old: (state: Dictation.State, message: String?),
        to new: (state: Dictation.State, message: String?),
        mode: DictationMode,
        current: BubblePhase
    ) -> BubblePhase {
        switch new.state {
        case .starting, .listening:
            return .listening(showsTime: mode == .toggle)
        case .transcribing, .inserting:
            return .typing
        case .off:
            return .hidden
        case .idle:
            if let message = new.message, !message.isEmpty {
                let wasBusy = old.state != .idle && old.state != .off
                if wasBusy || message != old.message { return .message(message) }
            }
            if case .message = current, new.message != nil { return current } // keep it until its timer
            return .hidden
        }
    }
}
