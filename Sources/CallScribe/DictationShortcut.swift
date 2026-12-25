import AppKit
import Foundation
import os

/// Dictation logs (DICT-10). Never the dictated words: only states, counts, lengths and outcomes.
enum DictationLog {
    static let logger = Logger(subsystem: "io.github.cafesean.CallScribe", category: "dictation")
}

/// Push to talk (hold) or press to start and press again to stop (toggle) (DICT-12).
enum DictationMode: String, Codable, CaseIterable {
    case hold
    case toggle
}

/// The user-set dictation shortcut (DICT-11): side-specific modifier key codes plus at most one
/// other key. Modifier-only combos match the exact sides (Right Shift + Right Command); a combo
/// with an ordinary key matches either side of each modifier, with no extra modifiers held.
struct DictationShortcut: Codable, Equatable {
    var keys: Set<Int64>

    init(keys: Set<Int64>) {
        self.keys = keys
    }

    /// Right Shift + Right Command.
    static let defaultShortcut = DictationShortcut(keys: [60, 54])

    /// Side-specific modifier key codes: 54 Right Command, 55 Left Command, 56 Left Shift,
    /// 58 Left Option, 59 Left Control, 60 Right Shift, 61 Right Option, 62 Right Control, 63 fn.
    static let modifierKeys: Set<Int64> = [54, 55, 56, 58, 59, 60, 61, 62, 63]

    static func isModifier(_ key: Int64) -> Bool { modifierKeys.contains(key) }

    var modifiers: Set<Int64> { keys.intersection(Self.modifierKeys) }
    var nonModifierKeys: Set<Int64> { keys.subtracting(Self.modifierKeys) }
    var hasNonModifierKey: Bool { !nonModifierKeys.isEmpty }

    /// Usable as a shortcut: at least one key, at most one ordinary key, never a bare ordinary key
    /// (it would block typing it) and never Esc (Esc cancels).
    var isValid: Bool {
        let others = nonModifierKeys
        if keys.isEmpty || others.count > 1 { return false }
        if others.contains(ChordTracker.escapeKey) { return false }
        if !others.isEmpty && modifiers.isEmpty { return false }
        return true
    }

    // MARK: Names

    /// Modifier class of a modifier key code, in the macOS menu order ⌃ ⌥ ⇧ ⌘ fn.
    enum ModifierClass: Int, Comparable, CaseIterable {
        case control, option, shift, command, function
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        var symbol: String {
            switch self {
            case .control: return "⌃"
            case .option: return "⌥"
            case .shift: return "⇧"
            case .command: return "⌘"
            case .function: return "fn"
            }
        }
    }

    static func modifierClass(_ key: Int64) -> ModifierClass? {
        switch key {
        case 59, 62: return .control
        case 58, 61: return .option
        case 56, 60: return .shift
        case 55, 54: return .command
        case 63: return .function
        default: return nil
        }
    }

    static func isRightSide(_ key: Int64) -> Bool { [54, 60, 61, 62].contains(key) }

    /// "Right ⇧ Right ⌘" (modifier-only: sides matter), "⌥ Space", "⌃⌥ D".
    var displayName: String {
        let mods = modifiers.sorted { a, b in
            let ca = Self.modifierClass(a)!, cb = Self.modifierClass(b)!
            if ca != cb { return ca < cb }
            return !Self.isRightSide(a) && Self.isRightSide(b) // left before right
        }
        if let key = nonModifierKeys.first {
            var seen: [ModifierClass] = []
            for m in mods { if let c = Self.modifierClass(m), !seen.contains(c) { seen.append(c) } }
            let prefix = seen.map(\.symbol).joined()
            return prefix.isEmpty ? Self.keyName(key) : "\(prefix) \(Self.keyName(key))"
        }
        if mods.isEmpty { return "None" }
        return mods.map { m -> String in
            let c = Self.modifierClass(m)!
            if c == .function { return c.symbol }
            return (Self.isRightSide(m) ? "Right " : "Left ") + c.symbol
        }.joined(separator: " ")
    }

    /// Names of ordinary keys by key code (US layout positions).
    static func keyName(_ key: Int64) -> String {
        if let name = keyNames[key] { return name }
        return "Key \(key)"
    }

    private static let keyNames: [Int64: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 10: "§",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3",
        21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]",
        31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'",
        40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab",
        49: "Space", 50: "`", 51: "Delete", 53: "Esc", 65: "Keypad .", 67: "Keypad *",
        69: "Keypad +", 71: "Clear", 75: "Keypad /", 76: "Enter", 78: "Keypad -", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4",
        87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 105: "F13",
        106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15", 114: "Help", 115: "Home",
        116: "Page Up", 117: "Forward Delete", 118: "F4", 119: "End", 120: "F2", 121: "Page Down",
        122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    // MARK: Saved form

    /// JSON text in UserDefaults (Prefs key dictationShortcut).
    var json: String {
        let sorted = SavedForm(keys: keys.sorted())
        guard let data = try? JSONEncoder().encode(sorted) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// nil for missing, unreadable or invalid text.
    init?(json: String) {
        guard let data = json.data(using: .utf8),
              let form = try? JSONDecoder().decode(SavedForm.self, from: data) else { return nil }
        let shortcut = DictationShortcut(keys: Set(form.keys))
        guard shortcut.isValid else { return nil }
        self = shortcut
    }

    private struct SavedForm: Codable { var keys: [Int64] }
}

/// The pure part of recording a shortcut: keys held at their largest are the result once every
/// key is released; Esc cancels; a bare ordinary key is refused.
struct ShortcutRecording {
    enum Outcome: Equatable {
        case none
        case recorded(DictationShortcut)
        case canceled
        /// A bare ordinary key or another unusable combo; recording goes on.
        case refused(String)
    }

    private(set) var pressed: Set<Int64> = []
    /// The largest usable set seen since the last release of every key.
    private(set) var peak: Set<Int64> = []
    /// The ordinary key held most recently (one only goes into a shortcut).
    private var lastKey: Int64?

    var preview: DictationShortcut? { peak.isEmpty ? nil : DictationShortcut(keys: peak) }

    mutating func handle(_ event: KeyEvent) -> Outcome {
        if event.isSynthetic { return .none }
        if event.kind == .keyDown, event.isRepeat { return .none }
        if event.kind == .keyDown, event.keyCode == ChordTracker.escapeKey {
            reset()
            return .canceled
        }
        ChordTracker.apply(event, to: &pressed)
        if event.kind == .keyDown, !DictationShortcut.isModifier(event.keyCode) { lastKey = event.keyCode }
        if let key = lastKey, !pressed.contains(key) { lastKey = nil }

        var candidate = pressed.intersection(DictationShortcut.modifierKeys)
        if let lastKey { candidate.insert(lastKey) }
        if candidate.count > peak.count { peak = candidate }

        // Done once nothing is held. A missed keyUp (macOS drops some while Command is down) must
        // not keep recording open, so the release of the last modifier also ends a key combo.
        let modifiersDown = !pressed.intersection(DictationShortcut.modifierKeys).isEmpty
        let done = pressed.isEmpty || (!modifiersDown && event.kind == .flagsChanged && !DictationShortcut(keys: peak).modifiers.isEmpty)
        guard done, !peak.isEmpty else { return .none }
        let result = DictationShortcut(keys: peak)
        reset()
        if result.isValid { return .recorded(result) }
        if result.modifiers.isEmpty {
            return .refused("Add a modifier such as ⌥ or ⌃: a single key alone would stop you typing it")
        }
        return .refused("That combo cannot be used")
    }

    mutating func reset() {
        pressed = []
        peak = []
        lastKey = nil
    }
}

/// Settings > Dictation > Shortcut: records the next combo pressed (DICT-11). While recording,
/// the dictation watcher is paused so the keys pressed do not start a dictation.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    /// The combo held so far while recording.
    @Published private(set) var preview: DictationShortcut?
    /// Why the last combo was not taken (a bare key); cleared on the next press.
    @Published private(set) var hint: String?
    var onRecorded: ((DictationShortcut) -> Void)?

    private var recording = ShortcutRecording()
    private var monitors: [Any] = []
    /// Active tap used while recording: it sees the keys whatever app is in front and keeps them
    /// from that app. NSEvent monitors are the fallback when macOS refuses the tap.
    private var recordTap: CFMachPort?
    private var recordSource: CFRunLoopSource?
    private var recordBox: RecorderTapBox?
    private let installMonitors: Bool
    private let onRecordingChanged: @MainActor (Bool) -> Void

    /// - Parameters:
    ///   - installMonitors: false in tests, which feed handle(_:) directly.
    ///   - onRecordingChanged: pauses and resumes the dictation watcher.
    init(
        installMonitors: Bool = true,
        onRecordingChanged: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.installMonitors = installMonitors
        self.onRecordingChanged = onRecordingChanged ?? { DictationController.shared.setRecorderActive($0) }
    }

    func start() {
        guard !isRecording else { return }
        recording.reset()
        preview = nil
        hint = nil
        isRecording = true
        onRecordingChanged(true)
        guard installMonitors else { return }
        // CallScribe is a menu bar app: a click on its Settings window does not make it active, and
        // macOS refuses to activate it while another app is in front, so the keys went to that app
        // (seen on x 2026-12-25: Space typed into TextEdit, only Option recorded). An active tap
        // sees every key and swallows it while recording.
        if installRecordTap() { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let key = Self.keyEvent(event)
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isRecording else { return false }
                if let key { self.handle(key) }
                return true // keys pressed while recording do nothing else (⌘W must not close Settings)
            }
            return consumed ? nil : event
        }) {
            monitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let key = Self.keyEvent(event)
            MainActor.assumeIsolated {
                if let self, self.isRecording, let key { self.handle(key) }
            }
        }) {
            monitors.append(global)
        }
    }

    func cancel() {
        guard isRecording else { return }
        end()
        DictationLog.logger.info("shortcut recording canceled")
    }

    /// One key event while recording (the monitors call it; tests call it directly).
    func handle(_ event: KeyEvent) {
        guard isRecording else { return }
        let outcome = recording.handle(event)
        preview = recording.preview
        switch outcome {
        case .none:
            if !recording.pressed.isEmpty { hint = nil }
        case .canceled:
            cancel()
        case .refused(let why):
            hint = why
            preview = nil
            DictationLog.logger.info("shortcut refused: \(why, privacy: .public)")
        case .recorded(let shortcut):
            end()
            DictationLog.logger.info("shortcut recorded: \(shortcut.displayName, privacy: .public)")
            onRecorded?(shortcut)
        }
    }

    private func installRecordTap() -> Bool {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let box = RecorderTapBox(self)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: recorderTapCallback,
            userInfo: Unmanaged.passUnretained(box).toOpaque()
        ) else {
            DictationLog.logger.info("shortcut recording: active tap refused, using event monitors")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        recordTap = port
        recordSource = source
        recordBox = box
        return true
    }

    fileprivate func tapReceived(_ event: KeyEvent) {
        handle(event)
    }

    fileprivate func tapDisabled() {
        if let recordTap { CGEvent.tapEnable(tap: recordTap, enable: true) }
    }

    private func removeRecordTap() {
        if let recordTap {
            CGEvent.tapEnable(tap: recordTap, enable: false)
            CFMachPortInvalidate(recordTap)
        }
        if let recordSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), recordSource, .commonModes) }
        recordTap = nil
        recordSource = nil
        recordBox = nil
    }

    private func end() {
        removeRecordTap()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        recording.reset()
        preview = nil
        isRecording = false
        onRecordingChanged(false)
    }

    /// NSEvent to KeyEvent; the modifier flags carry the same class and device side bits as a CGEvent's.
    nonisolated static func keyEvent(_ event: NSEvent) -> KeyEvent? {
        let kind: KeyEvent.Kind
        switch event.type {
        case .flagsChanged: kind = .flagsChanged
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        default: return nil
        }
        return KeyEvent(
            kind: kind,
            keyCode: Int64(event.keyCode),
            flags: UInt64(event.modifierFlags.rawValue),
            isRepeat: kind == .keyDown && event.isARepeat
        )
    }
}


/// Holds the recorder for the C callback; weak so the tap never keeps it alive.
private final class RecorderTapBox {
    weak var recorder: ShortcutRecorder?
    init(_ recorder: ShortcutRecorder) { self.recorder = recorder }
}

/// Runs on the main run loop. Every key event is given to the recorder and swallowed, so the keys
/// pressed while recording never reach the app in front.
private func recorderTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let box = Unmanaged<RecorderTapBox>.fromOpaque(refcon).takeUnretainedValue()
    let kind: KeyEvent.Kind
    switch type {
    case .flagsChanged: kind = .flagsChanged
    case .keyDown: kind = .keyDown
    case .keyUp: kind = .keyUp
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        MainActor.assumeIsolated { box.recorder?.tapDisabled() }
        return Unmanaged.passUnretained(event)
    default:
        return Unmanaged.passUnretained(event)
    }
    let key = KeyEvent(
        kind: kind,
        keyCode: event.getIntegerValueField(.keyboardEventKeycode),
        flags: event.flags.rawValue,
        isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    )
    MainActor.assumeIsolated { box.recorder?.tapReceived(key) }
    // Modifier changes pass on so the system's modifier state stays right; keys are swallowed.
    return type == .flagsChanged ? Unmanaged.passUnretained(event) : nil
}
