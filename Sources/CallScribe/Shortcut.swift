import AppKit
import CoreGraphics

/// One keyboard event as the shortcut logic sees it, copied out of a CGEvent.
struct KeyEvent: Equatable {
    enum Kind { case flagsChanged, keyDown, keyUp }
    var kind: Kind
    var keyCode: Int64
    /// CGEventFlags raw value, including the side-specific device bits.
    var flags: UInt64 = 0
    var isRepeat = false
    /// Posted by CallScribe itself (eventSourceUserData == SyntheticEvent.marker).
    var isSynthetic = false
    /// eventSourceUnixProcessID: 0 for the keyboard, the poster's pid for events another app posted.
    var sourcePID: Int64 = 0
}

/// Side-specific chord tracking (spec Part 3 "Shortcut"), pure so tests feed it synthetic events.
/// Start on the edge to active, stop on the edge to inactive, Esc cancels.
struct ChordTracker {
    enum Output: Equatable { case start, stop, escape }

    /// Right Shift + Right Command (the default; Settings can change it, DICT-11).
    static let defaultChord: Set<Int64> = DictationShortcut.defaultShortcut.keys
    static let escapeKey: Int64 = 53

    let chord: Set<Int64>
    /// Physically pressed keys.
    private(set) var pressed: Set<Int64> = []
    private(set) var active = false
    /// After a reset (wake, tap re-enabled) the chord must be seen inactive before it can start.
    private var armed = true
    /// Ordinary keys whose keyDown was swallowed; their repeats and keyUp are swallowed too.
    private var swallowed: Set<Int64> = []

    init(chord: Set<Int64> = ChordTracker.defaultChord) {
        self.chord = chord
    }

    init(shortcut: DictationShortcut) {
        self.init(chord: shortcut.keys)
    }

    /// Modifier key code -> (class flag, device flag for that side, device flags of both sides).
    private static let modifiers: [Int64: (cls: UInt64, dev: UInt64, sides: UInt64)] = {
        let shift = CGEventFlags.maskShift.rawValue
        let command = CGEventFlags.maskCommand.rawValue
        let option = CGEventFlags.maskAlternate.rawValue
        let control = CGEventFlags.maskControl.rawValue
        // NX_DEVICE*KEYMASK bits from IOLLEvent.h.
        let lShift: UInt64 = 0x02, rShift: UInt64 = 0x04
        let lCmd: UInt64 = 0x08, rCmd: UInt64 = 0x10
        let lAlt: UInt64 = 0x20, rAlt: UInt64 = 0x40
        let lCtl: UInt64 = 0x01, rCtl: UInt64 = 0x2000
        return [
            56: (shift, lShift, lShift | rShift), 60: (shift, rShift, lShift | rShift),
            55: (command, lCmd, lCmd | rCmd), 54: (command, rCmd, lCmd | rCmd),
            58: (option, lAlt, lAlt | rAlt), 61: (option, rAlt, lAlt | rAlt),
            59: (control, lCtl, lCtl | rCtl), 62: (control, rCtl, lCtl | rCtl),
            63: (CGEventFlags.maskSecondaryFn.rawValue, 0, 0),
        ]
    }()

    /// Whether a modifier is down according to the flags; nil when the flags cannot tell sides.
    private static func isDown(_ key: Int64, flags: UInt64) -> Bool? {
        guard let m = modifiers[key] else { return nil }
        if flags & m.cls == 0 { return false }
        if m.sides == 0 { return true } // fn has no sides
        if flags & m.sides == 0 { return nil } // class bit only (some virtual keyboards)
        return flags & m.dev != 0
    }

    /// Updates a set of physically pressed keys with one event (shared with ShortcutRecording).
    static func apply(_ event: KeyEvent, to pressed: inout Set<Int64>) {
        switch event.kind {
        case .flagsChanged:
            if event.sourcePID != 0 {
                // Posted by another app (Handy posts a Left Command change right after its own
                // chord): its flags are that app's idea of the modifiers, not the keyboard's, so
                // only this event's own key is taken from it. Rebuilding from it once released a
                // held chord after 0.2 s and the dictation stopped with nothing heard.
                if let down = isDown(event.keyCode, flags: event.flags) {
                    if down { pressed.insert(event.keyCode) } else { pressed.remove(event.keyCode) }
                } else if pressed.contains(event.keyCode) {
                    pressed.remove(event.keyCode)
                } else {
                    pressed.insert(event.keyCode)
                }
                return
            }
            // Rebuild every known modifier from the flags, so a missed event heals at the next one.
            var sawEventKey = false
            for key in modifiers.keys {
                if let down = isDown(key, flags: event.flags) {
                    if down { pressed.insert(key) } else { pressed.remove(key) }
                    if key == event.keyCode { sawEventKey = true }
                }
            }
            if !sawEventKey { // unknown key or no side information: toggle it
                if pressed.contains(event.keyCode) { pressed.remove(event.keyCode) } else { pressed.insert(event.keyCode) }
            }
        case .keyDown:
            pressed.insert(event.keyCode)
        case .keyUp:
            pressed.remove(event.keyCode)
        }
    }

    /// Modifier-only chords: every chord key held (exact sides; other keys may be held too).
    /// Chords with an ordinary key: that key held and exactly the chord's modifier classes held,
    /// either side (so ⌥ Space works with both Option keys and ⌘⌥ Space stays another shortcut's).
    static func isHeld(chord: Set<Int64>, pressed: Set<Int64>) -> Bool {
        let others = chord.subtracting(DictationShortcut.modifierKeys)
        if others.isEmpty { return !chord.isEmpty && chord.isSubset(of: pressed) }
        guard others.isSubset(of: pressed) else { return false }
        let want = Set(chord.compactMap(DictationShortcut.modifierClass))
        let have = Set(pressed.compactMap(DictationShortcut.modifierClass))
        return want == have
    }

    mutating func handle(_ event: KeyEvent) -> [Output] {
        if event.isSynthetic { return [] }
        if event.kind == .keyDown, event.isRepeat { return [] }
        var out: [Output] = []
        Self.apply(event, to: &pressed)
        if event.kind == .keyDown, event.keyCode == Self.escapeKey { out.append(.escape) }
        let held = Self.isHeld(chord: chord, pressed: pressed)
        if !held { armed = true }
        let nowActive = held && armed
        if nowActive != active {
            active = nowActive
            out.append(nowActive ? .start : .stop)
        }
        return out
    }

    /// handle(_:) plus the active-tap decision (DICT-11): with swallowKeys, the chord's ordinary
    /// key is kept from the front app while the chord is active: its keyDown, its repeats and its
    /// keyUp. Modifiers and every other key always pass.
    mutating func process(_ event: KeyEvent, swallowKeys: Bool) -> (outputs: [Output], swallow: Bool) {
        let outputs = handle(event)
        guard swallowKeys, !event.isSynthetic, event.kind != .flagsChanged,
              chord.contains(event.keyCode), !DictationShortcut.isModifier(event.keyCode) else {
            return (outputs, false)
        }
        switch event.kind {
        case .keyDown:
            if event.isRepeat { return (outputs, swallowed.contains(event.keyCode)) }
            if active {
                swallowed.insert(event.keyCode)
                return (outputs, true)
            }
            return (outputs, false)
        case .keyUp:
            return (outputs, swallowed.remove(event.keyCode) != nil)
        case .flagsChanged:
            return (outputs, false)
        }
    }

    /// Forget every pressed key (sleep, wake, tap disabled). With requireRelease the chord is
    /// accepted only after it has been seen released once.
    mutating func reset(requireRelease: Bool) {
        pressed = []
        active = false
        armed = !requireRelease
        swallowed = []
    }
}

/// What the controller needs from the shortcut watcher (a fake in tests).
@MainActor
protocol ShortcutWatching: AnyObject {
    var onStart: (() -> Void)? { get set }
    var onStop: (() -> Void)? { get set }
    var onEscape: (() -> Void)? { get set }
    /// The tap was disabled by the system (the active dictation must be canceled).
    var onDisabled: ((String) -> Void)? { get set }
    /// The combo to watch; set before install().
    var shortcut: DictationShortcut { get set }
    /// While true (the Settings recorder is open) no edge fires and no key is swallowed.
    var isSuspended: Bool { get set }
    var isInstalled: Bool { get }
    /// Set by install() when it had to fall back to a listen-only tap for a combo with an
    /// ordinary key (that key then also reaches the front app).
    var installWarning: String? { get }
    /// Creates the tap; false when the system refuses it (Input Monitoring missing).
    func install() -> Bool
    func remove()
    /// Clears the pressed-key set; see ChordTracker.reset.
    func reset(requireRelease: Bool)
    /// Re-enables or recreates a disabled tap. Returns a problem to show, or nil when healthy.
    func checkHealth() -> String?
}

/// CGEventTap on flagsChanged, keyDown and keyUp. Created only when dictation is on and Input
/// Monitoring is granted. Modifier-only combos use a listen-only tap. A combo with an ordinary key
/// uses an active tap that swallows that key while the combo is active, so it is not typed into
/// the front app (DICT-11); nothing else is ever changed.
@MainActor
final class ShortcutWatcher: ShortcutWatching {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onEscape: (() -> Void)?
    var onDisabled: ((String) -> Void)?
    var shortcut = DictationShortcut.defaultShortcut
    var isSuspended = false {
        didSet { if isSuspended != oldValue { tracker.reset(requireRelease: true) } }
    }
    private(set) var installWarning: String?

    private var tracker = ChordTracker()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var box: ShortcutTapBox?
    /// True when the tap is active (may return nil to swallow).
    private var swallowing = false

    var isInstalled: Bool { tap != nil }

    func install() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let box = ShortcutTapBox(self)
        let wantActive = shortcut.hasNonModifierKey
        func create(_ options: CGEventTapOptions) -> CFMachPort? {
            CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: options,
                eventsOfInterest: mask, callback: shortcutTapCallback,
                userInfo: Unmanaged.passUnretained(box).toOpaque()
            )
        }
        installWarning = nil
        var port = wantActive ? create(.defaultTap) : create(.listenOnly)
        swallowing = wantActive && port != nil
        if wantActive, port == nil {
            port = create(.listenOnly)
            if port != nil {
                installWarning = "\(shortcut.displayName) also types its key into the app: turn on Accessibility for CallScribe"
            }
        }
        let name = shortcut.displayName
        guard let port else {
            DictationLog.logger.error("tap install failed (shortcut \(name, privacy: .public), active \(wantActive, privacy: .public))")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.box = box
        self.tap = port
        self.source = source
        tracker = ChordTracker(shortcut: shortcut)
        tracker.reset(requireRelease: true)
        let kind = swallowing ? "active" : "listen-only"
        DictationLog.logger.info("tap installed: \(kind, privacy: .public), shortcut \(name, privacy: .public)\(self.installWarning == nil ? "" : " (fell back to listen-only)", privacy: .public)")
        return true
    }

    func remove() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            DictationLog.logger.info("tap removed")
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        box = nil
        swallowing = false
        tracker.reset(requireRelease: true)
    }

    func reset(requireRelease: Bool) {
        tracker.reset(requireRelease: requireRelease)
    }

    func checkHealth() -> String? {
        guard let tap else { return nil }
        if CGEvent.tapIsEnabled(tap: tap) { return nil }
        CGEvent.tapEnable(tap: tap, enable: true)
        if CGEvent.tapIsEnabled(tap: tap) { return nil }
        remove()
        return install() ? nil : "The shortcut watcher stopped and could not be restarted"
    }

    /// Runs on the main run loop (the tap's source is added there): record the key, hand the
    /// outcome off asynchronously so the tap callback returns at once. Returns true to swallow.
    fileprivate func received(_ event: KeyEvent) -> Bool {
        if isSuspended { return false }
        let (outputs, swallow) = tracker.process(event, swallowKeys: swallowing)
        if !outputs.isEmpty {
            // Which event moved the chord (modifier key codes and flag bits only, never text).
            DictationLog.logger.info("chord event \(String(describing: event.kind), privacy: .public) key \(event.keyCode, privacy: .public) flags 0x\(String(event.flags, radix: 16), privacy: .public) pid \(event.sourcePID, privacy: .public) -> \(String(describing: outputs), privacy: .public)")
        }
        for output in outputs {
            let action: (() -> Void)?
            switch output {
            case .start: action = onStart
            case .stop: action = onStop
            case .escape: action = onEscape
            }
            if let action { DispatchQueue.main.async { action() } }
        }
        return swallow
    }

    fileprivate func disabledBySystem(_ type: CGEventType) {
        tracker.reset(requireRelease: true)
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        let reason = type == .tapDisabledByTimeout
            ? "The shortcut watcher was paused by macOS (timeout); dictation canceled"
            : "The shortcut watcher was paused by macOS; dictation canceled"
        DictationLog.logger.error("tap disabled by system: \(reason, privacy: .public)")
        if let onDisabled { DispatchQueue.main.async { onDisabled(reason) } }
    }
}

private func shortcutTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let box = Unmanaged<ShortcutTapBox>.fromOpaque(refcon).takeUnretainedValue()
    let kind: KeyEvent.Kind?
    switch type {
    case .flagsChanged: kind = .flagsChanged
    case .keyDown: kind = .keyDown
    case .keyUp: kind = .keyUp
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        MainActor.assumeIsolated { box.watcher?.disabledBySystem(type) }
        return Unmanaged.passUnretained(event)
    default: kind = nil
    }
    if let kind {
        let key = KeyEvent(
            kind: kind,
            keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            flags: event.flags.rawValue,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            isSynthetic: event.getIntegerValueField(.eventSourceUserData) == SyntheticEvent.marker,
            sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID)
        )
        let swallow = MainActor.assumeIsolated { box.watcher?.received(key) ?? false }
        if swallow { return nil }
    }
    return Unmanaged.passUnretained(event)
}

/// Holds the watcher for the C callback (refcon); weak so the tap never keeps it alive.
private final class ShortcutTapBox {
    weak var watcher: ShortcutWatcher?
    init(_ watcher: ShortcutWatcher) { self.watcher = watcher }
}
