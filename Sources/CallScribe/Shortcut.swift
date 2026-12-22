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
}

/// Side-specific chord tracking (spec Part 3 "Shortcut"), pure so tests feed it synthetic events.
/// Start on the edge to active, stop on the edge to inactive, Esc cancels.
struct ChordTracker {
    enum Output: Equatable { case start, stop, escape }

    /// Right Shift + Right Command (fixed in v1, the same chord Handy uses by default).
    static let defaultChord: Set<Int64> = [60, 54]
    static let escapeKey: Int64 = 53

    let chord: Set<Int64>
    /// Physically pressed keys.
    private(set) var pressed: Set<Int64> = []
    private(set) var active = false
    /// After a reset (wake, tap re-enabled) the chord must be seen inactive before it can start.
    private var armed = true

    init(chord: Set<Int64> = ChordTracker.defaultChord) {
        self.chord = chord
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

    mutating func handle(_ event: KeyEvent) -> [Output] {
        if event.isSynthetic { return [] }
        var out: [Output] = []
        switch event.kind {
        case .flagsChanged:
            // Rebuild every known modifier from the flags, so a missed event heals at the next one.
            var sawEventKey = false
            for key in Self.modifiers.keys {
                if let down = Self.isDown(key, flags: event.flags) {
                    if down { pressed.insert(key) } else { pressed.remove(key) }
                    if key == event.keyCode { sawEventKey = true }
                }
            }
            if !sawEventKey { // unknown key or no side information: toggle it
                if pressed.contains(event.keyCode) { pressed.remove(event.keyCode) } else { pressed.insert(event.keyCode) }
            }
        case .keyDown:
            if event.isRepeat { return [] }
            pressed.insert(event.keyCode)
            if event.keyCode == Self.escapeKey { out.append(.escape) }
        case .keyUp:
            pressed.remove(event.keyCode)
        }
        let held = chord.isSubset(of: pressed)
        if !held { armed = true }
        let nowActive = held && armed
        if nowActive != active {
            active = nowActive
            out.append(nowActive ? .start : .stop)
        }
        return out
    }

    /// Forget every pressed key (sleep, wake, tap disabled). With requireRelease the chord is
    /// accepted only after it has been seen released once.
    mutating func reset(requireRelease: Bool) {
        pressed = []
        active = false
        armed = !requireRelease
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
    var isInstalled: Bool { get }
    /// Creates the tap; false when the system refuses it (Input Monitoring missing).
    func install() -> Bool
    func remove()
    /// Clears the pressed-key set; see ChordTracker.reset.
    func reset(requireRelease: Bool)
    /// Re-enables or recreates a disabled tap. Returns a problem to show, or nil when healthy.
    func checkHealth() -> String?
}

/// Listen-only CGEventTap on flagsChanged, keyDown and keyUp. Created only when dictation is on
/// and Input Monitoring is granted; never posts or changes events.
@MainActor
final class ShortcutWatcher: ShortcutWatching {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onEscape: (() -> Void)?
    var onDisabled: ((String) -> Void)?

    private var tracker = ChordTracker()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var box: ShortcutTapBox?

    var isInstalled: Bool { tap != nil }

    func install() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let box = ShortcutTapBox(self)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: shortcutTapCallback,
            userInfo: Unmanaged.passUnretained(box).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.box = box
        self.tap = port
        self.source = source
        tracker.reset(requireRelease: true)
        return true
    }

    func remove() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        box = nil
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
    /// outcome off asynchronously so the tap callback returns at once.
    fileprivate func received(_ event: KeyEvent) {
        for output in tracker.handle(event) {
            let action: (() -> Void)?
            switch output {
            case .start: action = onStart
            case .stop: action = onStop
            case .escape: action = onEscape
            }
            if let action { DispatchQueue.main.async { action() } }
        }
    }

    fileprivate func disabledBySystem(_ type: CGEventType) {
        tracker.reset(requireRelease: true)
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        let reason = type == .tapDisabledByTimeout
            ? "The shortcut watcher was paused by macOS (timeout); dictation canceled"
            : "The shortcut watcher was paused by macOS; dictation canceled"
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
            isSynthetic: event.getIntegerValueField(.eventSourceUserData) == SyntheticEvent.marker
        )
        MainActor.assumeIsolated { box.watcher?.received(key) }
    }
    return Unmanaged.passUnretained(event)
}

/// Holds the watcher for the C callback (refcon); weak so the tap never keeps it alive.
private final class ShortcutTapBox {
    weak var watcher: ShortcutWatcher?
    init(_ watcher: ShortcutWatcher) { self.watcher = watcher }
}
