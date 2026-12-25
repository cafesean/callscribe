import CoreGraphics
import XCTest
@testable import CallScribe

// Fakes for the dictation contracts: no microphone, no model, no pasteboard, no event tap.

private struct EngineError: LocalizedError {
    var errorDescription: String? { "model failed" }
}

private final class FakeEngine: SpeechTranscribing, @unchecked Sendable {
    var segments: [Segment] = [Segment(start: 0, end: 1, text: " hello world ")]
    var fails = false
    var calls = 0
    func transcribe(_ pcm16k: [Float], priority: SpeechPriority) async throws -> [Segment] {
        calls += 1
        if fails { throw EngineError() }
        return segments
    }
}

@MainActor
private final class FakeCapture: AudioCapturing {
    var onReady: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var started = 0
    var stopped = 0
    var canceled = 0
    var samples: [Float] = Array(repeating: 0.1, count: 16000)
    func start(inputUID: String?, maxSeconds: Double) throws { started += 1 }
    func stop() -> [Float] { stopped += 1; return samples }
    func cancel() { canceled += 1 }
    func takeLevel() -> Float { 0.5 }
}

@MainActor
private final class FakeInserter: TextInserting {
    var inserted: [String] = []
    var copied: [String] = []
    var outcome = InsertOutcome.pasted
    var lastCanPost: Bool?
    func insert(_ text: String, expectedPID: pid_t, canPost: Bool) async -> InsertOutcome {
        inserted.append(text)
        lastCanPost = canPost
        return outcome
    }
    func copy(_ text: String) { copied.append(text) }
}

@MainActor
private final class FakeProbe: PermissionProbing {
    var caps = DictationCapabilities(microphone: true, listen: true, post: true)
    var asks: [[DictationCapability]] = []
    func read() -> DictationCapabilities { caps }
    func ask(missing: [DictationCapability]) { asks.append(missing) }
}

@MainActor
private final class FakeWatcher: ShortcutWatching {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onEscape: (() -> Void)?
    var onDisabled: ((String) -> Void)?
    var shortcut = DictationShortcut.defaultShortcut
    var isSuspended = false
    var installWarning: String?
    var isInstalled = false
    var installs = 0
    var removes = 0
    var resets = 0
    var health: String?
    func install() -> Bool { installs += 1; isInstalled = true; return true }
    func remove() { removes += 1; isInstalled = false }
    func reset(requireRelease: Bool) { resets += 1 }
    func checkHealth() -> String? { health }
}

@MainActor
final class DictationStateTests: XCTestCase {
    private var engine: FakeEngine!
    private var capture: FakeCapture!
    private var inserter: FakeInserter!
    private var canPost = true

    private func make(timeout: TimeInterval = 2) -> Dictation {
        engine = FakeEngine()
        capture = FakeCapture()
        inserter = FakeInserter()
        let capture = self.capture!
        let d = Dictation(
            engine: engine, makeCapture: { capture }, inserter: inserter, startTimeout: timeout,
            frontmostPID: { 42 }, canListen: { true }, canPost: { [unowned self] in self.canPost }
        )
        d.turnOn()
        return d
    }

    func testHoldThenReleaseInsertsText() async {
        let d = make()
        d.chordActive()
        XCTAssertEqual(d.state, .starting)
        capture.onReady?()
        XCTAssertEqual(d.state, .listening)
        d.chordInactive()
        XCTAssertEqual(d.state, .transcribing)
        await d.pending?.value
        XCTAssertEqual(inserter.inserted, ["hello world"])
        XCTAssertEqual(d.lastText, "hello world")
        XCTAssertEqual(d.state, .idle)
        XCTAssertNil(d.message)
        d.copyLast()
        XCTAssertEqual(inserter.copied, ["hello world"])
    }

    func testEscWhileHoldingInsertsNothing() async {
        let d = make()
        d.chordActive()
        capture.onReady?()
        d.escape()
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(capture.canceled, 1)
        d.chordInactive() // the release after Esc
        XCTAssertEqual(d.state, .idle)
        await d.pending?.value
        XCTAssertEqual(engine.calls, 0)
        XCTAssertTrue(inserter.inserted.isEmpty)
    }

    func testEscWhileTranscribingDropsResult() async {
        let d = make()
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        let task = d.pending
        d.escape()
        XCTAssertEqual(d.state, .idle)
        await task?.value
        XCTAssertTrue(inserter.inserted.isEmpty)
        XCTAssertEqual(d.state, .idle)
    }

    func testDisableWhileListeningCancels() async {
        let d = make()
        d.chordActive()
        capture.onReady?()
        d.turnOff()
        XCTAssertEqual(d.state, .off)
        XCTAssertEqual(capture.canceled, 1)
        capture.onReady?() // late callback is dropped
        XCTAssertEqual(d.state, .off)
        d.chordActive() // off ignores the shortcut
        XCTAssertEqual(capture.started, 1)
    }

    func testTurnOffClearsLastText() async {
        let d = make()
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        await d.pending?.value
        XCTAssertNotNil(d.lastText)
        d.turnOff()
        XCTAssertNil(d.lastText)
    }

    func testEngineFailureShowsError() async {
        let d = make()
        engine.fails = true
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        await d.pending?.value
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(d.message, "Dictation failed: model failed")
        XCTAssertTrue(inserter.inserted.isEmpty)
    }

    func testEmptyTextSaysNothingHeard() async {
        let d = make()
        engine.segments = [Segment(start: 0, end: 1, text: "  ")]
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        await d.pending?.value
        XCTAssertEqual(d.message, "Nothing heard")
        XCTAssertTrue(inserter.inserted.isEmpty)
    }

    func testCopyOnlyWithoutAccessibility() async {
        let d = make()
        canPost = false
        inserter.outcome = .copiedOnly("Accessibility is off")
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        await d.pending?.value
        XCTAssertEqual(inserter.lastCanPost, false)
        XCTAssertEqual(d.lastText, "hello world")
        XCTAssertEqual(d.message, "Copied to the clipboard, not typed: Accessibility is off")
    }

    // MARK: History outcomes (DICT-16)

    private func run(_ d: Dictation) async -> [Dictation.Record] {
        var records: [Dictation.Record] = []
        d.onOutcome = { records.append($0) }
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        await d.pending?.value
        return records
    }

    func testHistoryRecordsEachOutcome() async {
        var d = make()
        var got = await run(d)
        XCTAssertEqual(got, [Dictation.Record(text: "hello world", seconds: 1, outcome: .typed, pid: 42)])

        d = make()
        inserter.outcome = .copiedOnly("Accessibility is off")
        got = await run(d)
        XCTAssertEqual(got.map(\.outcome), [.copiedOnly])

        d = make()
        inserter.outcome = .failed("no target")
        let failed = await run(d)
        XCTAssertEqual(failed.map(\.outcome), [.failed])
        XCTAssertEqual(failed.first?.text, "hello world", "text that could not be typed is kept")

        d = make()
        engine.fails = true
        got = await run(d)
        XCTAssertEqual(got.map(\.outcome), [.failed])

        d = make()
        engine.segments = [Segment(start: 0, end: 1, text: " ")]
        got = await run(d)
        XCTAssertEqual(got.map(\.outcome), [.nothingHeard])
    }

    func testHistorySkipsEmptyCaptureAndCancel() async {
        var d = make()
        capture.samples = []
        let none = await run(d)
        XCTAssertTrue(none.isEmpty, "no audio: not kept")

        d = make()
        var records: [Dictation.Record] = []
        d.onOutcome = { records.append($0) }
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        let task = d.pending
        d.escape()
        await task?.value
        XCTAssertTrue(records.isEmpty, "Esc: not kept")
    }

    func testCaptureFailureAndStartTimeoutReturnToIdle() async throws {
        let d = make(timeout: 0.05)
        d.chordActive()
        capture.onFailure?("device lost")
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(d.message, "device lost")
        d.chordActive()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(d.message, "Microphone did not start within 0 s")
        capture.onReady?() // late first buffer of the timed-out operation
        XCTAssertEqual(d.state, .idle)
    }

    func testBusyIgnoresChord() async {
        let d = make()
        d.chordActive()
        capture.onReady?()
        d.chordInactive()
        d.chordActive() // while transcribing
        XCTAssertEqual(capture.started, 1)
        await d.pending?.value
        XCTAssertEqual(inserter.inserted.count, 1)
    }
}

final class ChordTrackerTests: XCTestCase {
    private let shift = CGEventFlags.maskShift.rawValue
    private let command = CGEventFlags.maskCommand.rawValue
    private let rShift: UInt64 = 0x04, rCmd: UInt64 = 0x10, lShift: UInt64 = 0x02, lCmd: UInt64 = 0x08

    private func run(_ events: [KeyEvent], _ tracker: inout ChordTracker) -> [ChordTracker.Output] {
        events.flatMap { tracker.handle($0) }
    }

    func testRightShiftRightCommandGivesOneStartOneStop() {
        var t = ChordTracker()
        let out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift | command | rCmd),
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: 0),
        ], &t)
        XCTAssertEqual(out, [.start, .stop])
        XCTAssertTrue(t.pressed.isEmpty)
    }

    func testOtherOrderAndTypingWhileHeld() {
        var t = ChordTracker()
        let out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: command | rCmd),
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: shift | rShift | command | rCmd),
            KeyEvent(kind: .keyDown, keyCode: 0, flags: shift | rShift | command | rCmd),
            KeyEvent(kind: .keyDown, keyCode: 0, flags: shift | rShift | command | rCmd, isRepeat: true),
            KeyEvent(kind: .keyUp, keyCode: 0, flags: shift | rShift | command | rCmd),
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: command | rCmd),
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: 0),
        ], &t)
        XCTAssertEqual(out, [.start, .stop])
    }

    func testLeftSideChordDoesNothing() {
        var t = ChordTracker()
        let out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 56, flags: shift | lShift),
            KeyEvent(kind: .flagsChanged, keyCode: 55, flags: shift | lShift | command | lCmd),
            KeyEvent(kind: .flagsChanged, keyCode: 55, flags: shift | lShift),
            KeyEvent(kind: .flagsChanged, keyCode: 56, flags: 0),
        ], &t)
        XCTAssertEqual(out, [])
    }

    func testMixedSidesDoNothing() {
        var t = ChordTracker()
        let out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 55, flags: shift | rShift | command | lCmd),
        ], &t)
        XCTAssertEqual(out, [])
    }

    func testEscapeAndSyntheticEvents() {
        var t = ChordTracker()
        var out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift | command | rCmd),
            KeyEvent(kind: .keyDown, keyCode: 53, flags: shift | rShift | command | rCmd),
            KeyEvent(kind: .keyDown, keyCode: 53, flags: shift | rShift | command | rCmd, isRepeat: true),
            KeyEvent(kind: .keyUp, keyCode: 53, flags: shift | rShift | command | rCmd),
        ], &t)
        XCTAssertEqual(out, [.start, .escape])
        // Our own Cmd+V (marked) changes nothing, even a flagsChanged with Command only.
        out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 55, flags: command | lCmd, isSynthetic: true),
            KeyEvent(kind: .keyDown, keyCode: 9, flags: command, isSynthetic: true),
            KeyEvent(kind: .keyUp, keyCode: 9, flags: command, isSynthetic: true),
        ], &t)
        XCTAssertEqual(out, [])
        XCTAssertTrue(t.active)
    }

    func testOrdinaryKeyChordStopsOnKeyUp() {
        var t = ChordTracker(chord: [60, 49]) // Right Shift + Space
        let out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: shift | rShift),
            KeyEvent(kind: .keyDown, keyCode: 49, flags: shift | rShift),
            KeyEvent(kind: .keyDown, keyCode: 49, flags: shift | rShift, isRepeat: true),
            KeyEvent(kind: .keyUp, keyCode: 49, flags: shift | rShift),
        ], &t)
        XCTAssertEqual(out, [.start, .stop])
    }

    func testAfterWakeChordNeedsARelease() {
        var t = ChordTracker()
        t.reset(requireRelease: true)
        // Chord held across the reset: the next event sees it held, but no start.
        var out = run([KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift | command | rCmd)], &t)
        XCTAssertEqual(out, [])
        out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift | command | rCmd),
        ], &t)
        XCTAssertEqual(out, [.start])
    }

    func testAnotherAppsModifierEventDoesNotReleaseTheChord() {
        // Seen on x 2026-12-25 13:04 and 13:06: Handy (same default chord) posted a Left Command
        // flagsChanged 0.17 s after the chord started; rebuilt from its flags, the chord read as
        // released and the dictation stopped with 0 samples.
        var t = ChordTracker()
        var out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift | command | rCmd),
            KeyEvent(kind: .flagsChanged, keyCode: 55, flags: 0x2010_0108, sourcePID: 1530),
            KeyEvent(kind: .flagsChanged, keyCode: 55, flags: 0x2000_0100, sourcePID: 1530),
        ], &t)
        XCTAssertEqual(out, [.start])
        XCTAssertTrue(t.active)
        out = run([
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: 0),
        ], &t)
        XCTAssertEqual(out, [.stop])
    }

    func testMissedReleaseHealsFromFlags() {
        var t = ChordTracker()
        _ = run([
            KeyEvent(kind: .flagsChanged, keyCode: 60, flags: shift | rShift),
            KeyEvent(kind: .flagsChanged, keyCode: 54, flags: shift | rShift | command | rCmd),
        ], &t)
        // The release of 54 was missed; the next flagsChanged (left Option) shows no Command.
        let out = run([KeyEvent(kind: .flagsChanged, keyCode: 58, flags: shift | rShift | CGEventFlags.maskAlternate.rawValue | 0x20)], &t)
        XCTAssertEqual(out, [.stop])
    }
}

@MainActor
final class DictationControllerTests: XCTestCase {
    private func make(
        _ probe: FakeProbe, _ watchers: Box<[FakeWatcher]>,
        defaults: UserDefaults = UserDefaults(suiteName: "callscribe-tests-\(UUID().uuidString)")!
    ) -> (DictationController, FakeCapture) {
        let c = DictationController(probe: probe, makeWatcher: {
            let w = FakeWatcher()
            watchers.value.append(w)
            return w
        }, defaults: defaults)
        let capture = FakeCapture()
        c.configure(engine: FakeEngine(), makeCapture: { capture }, inserter: FakeInserter(), frontmostPID: { 1 })
        return (c, capture)
    }

    final class Box<T> { var value: T; init(_ v: T) { value = v } }

    func testOffByDefaultMeansNoTapNoAsk() {
        let probe = FakeProbe()
        probe.caps = DictationCapabilities(microphone: true, listen: false, post: false)
        let watchers = Box<[FakeWatcher]>([])
        let (c, _) = make(probe, watchers)
        c.applySavedPreference()
        XCTAssertFalse(c.isOn)
        XCTAssertEqual(c.statusText, "Dictation: off")
        XCTAssertTrue(watchers.value.isEmpty)
        XCTAssertTrue(probe.asks.isEmpty)
        XCTAssertTrue(c.missing.isEmpty)
    }

    func testTurningOnAsksForMissingAndWaitsForListen() {
        let probe = FakeProbe()
        probe.caps = DictationCapabilities(microphone: true, listen: false, post: false)
        let watchers = Box<[FakeWatcher]>([])
        let (c, _) = make(probe, watchers)
        c.setEnabled(true)
        XCTAssertTrue(c.isOn)
        XCTAssertEqual(probe.asks, [[.listen, .post]])
        XCTAssertTrue(watchers.value.isEmpty) // no tap without Input Monitoring
        XCTAssertEqual(c.missing, [.listen, .post])
        XCTAssertEqual(c.statusText, "Dictation: needs Input Monitoring")
        probe.caps.listen = true // granted in System Settings
        c.recheck()
        XCTAssertEqual(watchers.value.count, 1)
        XCTAssertEqual(c.missing, [.post])
        XCTAssertEqual(c.statusText, "Dictation: hold Right ⇧ Right ⌘")
    }

    func testShortcutDrivesDictationAndOffRemovesTap() {
        let probe = FakeProbe()
        let watchers = Box<[FakeWatcher]>([])
        let (c, capture) = make(probe, watchers)
        c.setEnabled(true)
        let w = watchers.value[0]
        w.onStart?()
        capture.onReady?()
        XCTAssertEqual(c.state, .listening)
        c.setEnabled(false)
        XCTAssertEqual(c.state, .off)
        XCTAssertEqual(capture.canceled, 1)
        XCTAssertEqual(w.removes, 1)
        XCTAssertNil(c.watcher)
    }

    func testListenLostAndSleepCancel() {
        let probe = FakeProbe()
        let watchers = Box<[FakeWatcher]>([])
        let (c, capture) = make(probe, watchers)
        c.start()
        watchers.value[0].onStart?()
        capture.onReady?()
        c.willSleep()
        XCTAssertEqual(c.state, .idle)
        XCTAssertEqual(watchers.value[0].resets, 1)
        c.didWake()
        XCTAssertEqual(watchers.value.count, 2) // tap recreated
        watchers.value[1].onStart?()
        capture.onReady?()
        probe.caps.listen = false
        c.recheck()
        XCTAssertEqual(c.state, .idle)
        XCTAssertNil(c.watcher)
        XCTAssertEqual(c.message, "Input Monitoring was turned off; dictation canceled")
    }

    func testTapProblemCancelsAndShowsNote() {
        let probe = FakeProbe()
        let watchers = Box<[FakeWatcher]>([])
        let (c, capture) = make(probe, watchers)
        c.start()
        watchers.value[0].onStart?()
        capture.onReady?()
        watchers.value[0].health = "tap gone"
        c.recheck()
        XCTAssertEqual(c.state, .idle)
        XCTAssertEqual(c.note, "tap gone")
    }
}

// MARK: v1.1 (DICT-10, DICT-11, DICT-12)

private let shiftF = CGEventFlags.maskShift.rawValue
private let commandF = CGEventFlags.maskCommand.rawValue
private let optionF = CGEventFlags.maskAlternate.rawValue
private let controlF = CGEventFlags.maskControl.rawValue
private let rShiftF: UInt64 = 0x04, rCmdF: UInt64 = 0x10, lCmdF: UInt64 = 0x08
private let lAltF: UInt64 = 0x20, rAltF: UInt64 = 0x40, lCtlF: UInt64 = 0x01

private func flags(_ code: Int64, _ f: UInt64) -> KeyEvent { KeyEvent(kind: .flagsChanged, keyCode: code, flags: f) }
private func down(_ code: Int64, _ f: UInt64 = 0, repeat r: Bool = false) -> KeyEvent {
    KeyEvent(kind: .keyDown, keyCode: code, flags: f, isRepeat: r)
}
private func up(_ code: Int64, _ f: UInt64 = 0) -> KeyEvent { KeyEvent(kind: .keyUp, keyCode: code, flags: f) }

final class DictationShortcutTests: XCTestCase {
    func testDefaultAndDisplayNames() {
        XCTAssertEqual(DictationShortcut.defaultShortcut.keys, [60, 54])
        XCTAssertEqual(DictationShortcut.defaultShortcut.displayName, "Right ⇧ Right ⌘")
        XCTAssertFalse(DictationShortcut.defaultShortcut.hasNonModifierKey)
        XCTAssertEqual(DictationShortcut(keys: [58, 49]).displayName, "⌥ Space")
        XCTAssertEqual(DictationShortcut(keys: [61, 49]).displayName, "⌥ Space")
        XCTAssertEqual(DictationShortcut(keys: [58, 59, 2]).displayName, "⌃⌥ D")
        XCTAssertEqual(DictationShortcut(keys: [55, 56, 0]).displayName, "⇧⌘ A")
        XCTAssertEqual(DictationShortcut(keys: [61]).displayName, "Right ⌥")
        XCTAssertEqual(DictationShortcut(keys: [62, 59]).displayName, "Left ⌃ Right ⌃")
        XCTAssertEqual(DictationShortcut(keys: [63, 49]).displayName, "fn Space")
        XCTAssertTrue(DictationShortcut(keys: [58, 49]).hasNonModifierKey)
    }

    func testValidity() {
        XCTAssertTrue(DictationShortcut(keys: [60, 54]).isValid)
        XCTAssertTrue(DictationShortcut(keys: [61]).isValid)
        XCTAssertTrue(DictationShortcut(keys: [58, 49]).isValid)
        XCTAssertFalse(DictationShortcut(keys: []).isValid)
        XCTAssertFalse(DictationShortcut(keys: [0]).isValid, "a bare key would block typing it")
        XCTAssertFalse(DictationShortcut(keys: [58, 0, 1]).isValid, "one ordinary key at most")
        XCTAssertFalse(DictationShortcut(keys: [58, 53]).isValid, "Esc cancels")
    }

    func testJSONRoundTripAndPrefsDefault() throws {
        let s = DictationShortcut(keys: [58, 49])
        XCTAssertEqual(s.json, #"{"keys":[49,58]}"#)
        XCTAssertEqual(DictationShortcut(json: s.json), s)
        XCTAssertNil(DictationShortcut(json: "nonsense"))
        XCTAssertNil(DictationShortcut(json: #"{"keys":[0]}"#))
        // Codable as a value too.
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(DictationShortcut.self, from: data), s)

        let d = UserDefaults(suiteName: "callscribe-tests-\(UUID().uuidString)")!
        XCTAssertEqual(Prefs.dictationShortcut(in: d), .defaultShortcut)
        Prefs.setDictationShortcut(s, in: d)
        XCTAssertEqual(d.string(forKey: "dictationShortcut"), #"{"keys":[49,58]}"#)
        XCTAssertEqual(Prefs.dictationShortcut(in: d), s)
        d.set(#"{"keys":[0]}"#, forKey: "dictationShortcut")
        XCTAssertEqual(Prefs.dictationShortcut(in: d), .defaultShortcut)

        XCTAssertEqual(Prefs.dictationMode(in: d), .hold)
        Prefs.setDictationMode(.toggle, in: d)
        XCTAssertEqual(d.string(forKey: "dictationMode"), "toggle")
        XCTAssertEqual(Prefs.dictationMode(in: d), .toggle)
    }
}

@MainActor
final class ShortcutRecorderTests: XCTestCase {
    private var changes: [Bool] = []
    private var recorded: [DictationShortcut] = []

    private func make() -> ShortcutRecorder {
        changes = []
        recorded = []
        let r = ShortcutRecorder(installMonitors: false, onRecordingChanged: { [unowned self] in self.changes.append($0) })
        r.onRecorded = { [unowned self] in self.recorded.append($0) }
        r.start()
        return r
    }

    func testModifierOnlyPeakIsSavedOnRelease() {
        let r = make()
        XCTAssertTrue(r.isRecording)
        r.handle(flags(60, shiftF | rShiftF))
        XCTAssertEqual(r.preview, DictationShortcut(keys: [60]))
        r.handle(flags(54, shiftF | rShiftF | commandF | rCmdF))
        XCTAssertEqual(r.preview?.displayName, "Right ⇧ Right ⌘")
        r.handle(flags(54, shiftF | rShiftF))
        XCTAssertTrue(r.isRecording, "still holding Right Shift")
        XCTAssertTrue(recorded.isEmpty)
        r.handle(flags(60, 0))
        XCTAssertEqual(recorded, [DictationShortcut(keys: [60, 54])])
        XCTAssertFalse(r.isRecording)
        XCTAssertNil(r.preview)
        XCTAssertEqual(changes, [true, false])
    }

    func testKeyComboAndPeakAcrossPartialRelease() {
        let r = make()
        r.handle(flags(58, optionF | lAltF))
        r.handle(down(49, optionF | lAltF))
        r.handle(down(49, optionF | lAltF, repeat: true))
        r.handle(up(49, optionF | lAltF))
        r.handle(flags(58, 0))
        XCTAssertEqual(recorded.map(\.displayName), ["⌥ Space"])
        XCTAssertEqual(recorded.first?.keys, [58, 49])

        // ⌃⌥D: release Control first, then D, then Option; the peak is kept.
        r.start()
        r.handle(flags(59, controlF | lCtlF))
        r.handle(flags(58, controlF | lCtlF | optionF | lAltF))
        r.handle(down(2, controlF | lCtlF | optionF | lAltF))
        r.handle(flags(59, optionF | lAltF))
        r.handle(up(2, optionF | lAltF))
        XCTAssertEqual(recorded.count, 1)
        r.handle(flags(58, 0))
        XCTAssertEqual(recorded.last?.keys, [59, 58, 2])
        XCTAssertEqual(recorded.last?.displayName, "⌃⌥ D")
    }

    func testMissedKeyUpUnderCommandStillEnds() {
        let r = make()
        r.handle(flags(55, commandF | lCmdF))
        r.handle(down(2, commandF | lCmdF))
        r.handle(flags(55, 0)) // the keyUp of D never came
        XCTAssertEqual(recorded.first?.keys, [55, 2])
        XCTAssertFalse(r.isRecording)
    }

    func testEscCancels() {
        let r = make()
        r.handle(flags(60, shiftF | rShiftF))
        r.handle(down(53, shiftF | rShiftF))
        XCTAssertFalse(r.isRecording)
        XCTAssertTrue(recorded.isEmpty)
        XCTAssertEqual(changes, [true, false])
        r.handle(flags(60, 0)) // after cancel nothing is recorded
        XCTAssertTrue(recorded.isEmpty)
    }

    func testBareKeyRefusedThenComboAccepted() {
        let r = make()
        r.handle(down(0))
        r.handle(up(0))
        XCTAssertTrue(recorded.isEmpty)
        XCTAssertTrue(r.isRecording, "refused keeps recording")
        XCTAssertNotNil(r.hint)
        r.handle(flags(61, optionF | rAltF))
        r.handle(flags(61, 0))
        XCTAssertEqual(recorded, [DictationShortcut(keys: [61])])
    }

    func testCancelButton() {
        let r = make()
        r.handle(flags(60, shiftF | rShiftF))
        r.cancel()
        XCTAssertFalse(r.isRecording)
        XCTAssertEqual(changes, [true, false])
        XCTAssertTrue(recorded.isEmpty)
    }
}

final class ChordSwallowTests: XCTestCase {
    func testKeyComboEitherSideAndNoExtraModifiers() {
        var t = ChordTracker(shortcut: DictationShortcut(keys: [58, 49])) // ⌥ Space, recorded with Left Option
        XCTAssertEqual(t.handle(flags(61, optionF | rAltF)), [])
        XCTAssertEqual(t.handle(down(49, optionF | rAltF)), [.start], "Right Option works too")
        XCTAssertEqual(t.handle(up(49, optionF | rAltF)), [.stop])
        XCTAssertEqual(t.handle(flags(55, optionF | rAltF | commandF | lCmdF)), [])
        XCTAssertEqual(t.handle(down(49, optionF | rAltF | commandF | lCmdF)), [], "⌘⌥ Space is another shortcut")
    }

    func testActiveTapSwallowsOnlyTheComboKey() {
        var t = ChordTracker(shortcut: DictationShortcut(keys: [58, 49]))
        let o = optionF | lAltF
        var r = t.process(flags(58, o), swallowKeys: true)
        XCTAssertEqual(r.outputs, []); XCTAssertFalse(r.swallow, "modifiers always pass")
        r = t.process(down(49, o), swallowKeys: true)
        XCTAssertEqual(r.outputs, [.start]); XCTAssertTrue(r.swallow)
        r = t.process(down(49, o, repeat: true), swallowKeys: true)
        XCTAssertTrue(r.swallow, "repeats of a swallowed key")
        r = t.process(down(0, o), swallowKeys: true)
        XCTAssertFalse(r.swallow, "other keys pass")
        _ = t.process(up(0, o), swallowKeys: true)
        r = t.process(up(49, o), swallowKeys: true)
        XCTAssertEqual(r.outputs, [.stop]); XCTAssertTrue(r.swallow, "its keyUp too")
        _ = t.process(flags(58, 0), swallowKeys: true)

        // Space alone is typed.
        r = t.process(down(49), swallowKeys: true)
        XCTAssertFalse(r.swallow)
        r = t.process(up(49), swallowKeys: true)
        XCTAssertFalse(r.swallow)

        // Option released before Space: the held Space's repeats and keyUp stay swallowed.
        _ = t.process(flags(58, o), swallowKeys: true)
        XCTAssertTrue(t.process(down(49, o), swallowKeys: true).swallow)
        r = t.process(flags(58, 0), swallowKeys: true)
        XCTAssertEqual(r.outputs, [.stop])
        XCTAssertTrue(t.process(down(49, 0, repeat: true), swallowKeys: true).swallow)
        XCTAssertTrue(t.process(up(49), swallowKeys: true).swallow)
    }

    func testListenOnlyNeverSwallows() {
        var t = ChordTracker(shortcut: DictationShortcut(keys: [58, 49]))
        _ = t.process(flags(58, optionF | lAltF), swallowKeys: false)
        let r = t.process(down(49, optionF | lAltF), swallowKeys: false)
        XCTAssertEqual(r.outputs, [.start]); XCTAssertFalse(r.swallow)

        var m = ChordTracker(shortcut: .defaultShortcut) // modifier-only
        _ = m.process(flags(60, shiftF | rShiftF), swallowKeys: true)
        XCTAssertEqual(m.process(flags(54, shiftF | rShiftF | commandF | rCmdF), swallowKeys: true).outputs, [.start])
        XCTAssertFalse(m.process(down(0, shiftF | rShiftF | commandF | rCmdF), swallowKeys: true).swallow)
    }

    func testSyntheticNeverSwallowed() {
        var t = ChordTracker(shortcut: DictationShortcut(keys: [58, 49]))
        _ = t.process(flags(58, optionF | lAltF), swallowKeys: true)
        let e = KeyEvent(kind: .keyDown, keyCode: 49, flags: optionF | lAltF, isSynthetic: true)
        XCTAssertFalse(t.process(e, swallowKeys: true).swallow)
    }
}

@MainActor
final class DictationModeTests: XCTestCase {
    private var engine: FakeEngine!
    private var capture: FakeCapture!
    private var inserter: FakeInserter!

    private func make(_ mode: DictationMode, cap: TimeInterval = Dictation.maxCaptureSeconds) -> Dictation {
        engine = FakeEngine()
        capture = FakeCapture()
        inserter = FakeInserter()
        let capture = self.capture!
        let d = Dictation(
            engine: engine, makeCapture: { capture }, inserter: inserter,
            frontmostPID: { 42 }, canListen: { true }, canPost: { true }, maxCaptureSeconds: cap
        )
        d.mode = mode
        d.turnOn()
        return d
    }

    func testHoldUnchanged() async {
        let d = make(.hold)
        d.pressEdge()
        capture.onReady?()
        XCTAssertEqual(d.state, .listening)
        d.pressEdge() // a second press edge while holding changes nothing
        XCTAssertEqual(d.state, .listening)
        d.releaseEdge()
        XCTAssertEqual(d.state, .transcribing)
        await d.pending?.value
        XCTAssertEqual(inserter.inserted, ["hello world"])
    }

    func testTogglePressPress() async {
        let d = make(.toggle)
        d.pressEdge()
        capture.onReady?()
        d.releaseEdge()
        XCTAssertEqual(d.state, .listening, "release is ignored in toggle mode")
        d.pressEdge()
        XCTAssertEqual(d.state, .transcribing)
        XCTAssertEqual(capture.stopped, 1)
        d.releaseEdge()
        await d.pending?.value
        XCTAssertEqual(inserter.inserted, ["hello world"])
        XCTAssertEqual(d.state, .idle)
        d.pressEdge() // the next press starts again
        XCTAssertEqual(d.state, .starting)
        XCTAssertEqual(capture.started, 2)
    }

    func testToggleEscCancels() async {
        let d = make(.toggle)
        d.pressEdge()
        capture.onReady?()
        d.releaseEdge()
        d.escape()
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(capture.canceled, 1)
        await d.pending?.value
        XCTAssertEqual(engine.calls, 0)
        XCTAssertTrue(inserter.inserted.isEmpty)
    }

    func testStopFromWidgetInsertsInBothModes() async {
        for mode in [DictationMode.hold, .toggle] {
            let d = make(mode)
            d.pressEdge()
            capture.onReady?()
            d.stopFromWidget()
            XCTAssertEqual(d.state, .transcribing, "\(mode)")
            await d.pending?.value
            XCTAssertEqual(inserter.inserted, ["hello world"], "\(mode)")
            d.stopFromWidget() // idle: nothing
            XCTAssertEqual(d.state, .idle)
        }
    }

    func testCancelFromWidget() async {
        let d = make(.toggle)
        d.pressEdge()
        capture.onReady?()
        d.cancelFromWidget()
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(capture.canceled, 1)
        XCTAssertTrue(inserter.inserted.isEmpty)
    }

    func testListeningSince() async {
        let d = make(.toggle)
        XCTAssertNil(d.listeningSince)
        d.pressEdge()
        XCTAssertNil(d.listeningSince, "set at the first buffer")
        capture.onReady?()
        let since = try? XCTUnwrap(d.listeningSince)
        XCTAssertNotNil(since)
        d.pressEdge()
        XCTAssertNil(d.listeningSince)
        await d.pending?.value
    }

    func testCapStopsAndInsertsWhatWasHeard() async throws {
        let d = make(.toggle, cap: 0.1)
        d.pressEdge()
        capture.onReady?()
        try await Task.sleep(nanoseconds: 400_000_000)
        await d.pending?.value
        XCTAssertEqual(capture.stopped, 1)
        XCTAssertEqual(capture.canceled, 0, "the cap keeps the audio")
        XCTAssertEqual(inserter.inserted, ["hello world"])
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(d.message, "Stopped after 0 seconds; typed what was heard")
        XCTAssertEqual(Dictation.maxCaptureSeconds, 600)
    }
}

@MainActor
final class DictationControllerV11Tests: XCTestCase {
    final class Box<T> { var value: T; init(_ v: T) { value = v } }

    private func make(_ defaults: UserDefaults) -> (DictationController, FakeCapture, Box<[FakeWatcher]>) {
        let watchers = Box<[FakeWatcher]>([])
        let c = DictationController(probe: FakeProbe(), makeWatcher: {
            let w = FakeWatcher()
            watchers.value.append(w)
            return w
        }, defaults: defaults)
        let capture = FakeCapture()
        c.configure(engine: FakeEngine(), makeCapture: { capture }, inserter: FakeInserter(), frontmostPID: { 1 })
        return (c, capture, watchers)
    }

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "callscribe-tests-\(UUID().uuidString)")!
    }

    func testSetShortcutSavesAndReinstallsAtOnce() {
        let defaults = freshDefaults()
        let (c, capture, watchers) = make(defaults)
        XCTAssertEqual(c.shortcut, .defaultShortcut)
        c.start()
        XCTAssertEqual(watchers.value[0].shortcut, .defaultShortcut)
        watchers.value[0].onStart?()
        capture.onReady?()
        let combo = DictationShortcut(keys: [58, 49])
        c.setShortcut(combo)
        XCTAssertEqual(c.shortcut, combo)
        XCTAssertEqual(c.state, .idle, "an active dictation is canceled")
        XCTAssertEqual(watchers.value[0].removes, 1)
        XCTAssertEqual(watchers.value.count, 2)
        XCTAssertEqual(watchers.value[1].shortcut, combo)
        XCTAssertTrue(watchers.value[1].isInstalled)
        XCTAssertEqual(c.statusText, "Dictation: hold ⌥ Space")
        XCTAssertEqual(Prefs.dictationShortcut(in: defaults), combo)
        // A new controller reads it back.
        let (c2, _, _) = make(defaults)
        XCTAssertEqual(c2.shortcut, combo)
        // Invalid combos are not taken.
        c.setShortcut(DictationShortcut(keys: [0]))
        XCTAssertEqual(c.shortcut, combo)
    }

    func testSetShortcutWhileOffInstallsNothing() {
        let (c, _, watchers) = make(freshDefaults())
        c.setShortcut(DictationShortcut(keys: [61]))
        XCTAssertTrue(watchers.value.isEmpty)
        c.start()
        XCTAssertEqual(watchers.value[0].shortcut, DictationShortcut(keys: [61]))
    }

    func testToggleModeThroughTheWatcher() async {
        let defaults = freshDefaults()
        let (c, capture, watchers) = make(defaults)
        c.setMode(.toggle)
        XCTAssertEqual(c.mode, .toggle)
        XCTAssertEqual(Prefs.dictationMode(in: defaults), .toggle)
        c.start()
        XCTAssertEqual(c.statusText, "Dictation: press Right ⇧ Right ⌘ to start")
        let w = watchers.value[0]
        w.onStart?()
        capture.onReady?()
        w.onStop?()
        XCTAssertEqual(c.state, .listening)
        XCTAssertNotNil(c.listeningSince)
        XCTAssertEqual(c.takeLevel(), 0.5)
        w.onStart?()
        XCTAssertEqual(c.state, .transcribing)
        await c.dictation?.pending?.value
        XCTAssertEqual(c.state, .idle)
        let (c2, _, _) = make(defaults)
        XCTAssertEqual(c2.mode, .toggle)
        XCTAssertEqual(c2.dictation?.mode, .toggle)
    }

    func testWidgetStopAndCancel() async {
        let (c, capture, watchers) = make(freshDefaults())
        c.start()
        watchers.value[0].onStart?()
        capture.onReady?()
        c.cancelFromWidget()
        XCTAssertEqual(c.state, .idle)
        watchers.value[0].onStart?()
        capture.onReady?()
        c.stopFromWidget()
        XCTAssertEqual(c.state, .transcribing)
        await c.dictation?.pending?.value
        XCTAssertEqual(c.lastText, "hello world")
    }

    func testRecorderPausesTheWatcher() {
        let (c, _, watchers) = make(freshDefaults())
        c.start()
        let recorder = ShortcutRecorder(installMonitors: false, onRecordingChanged: { c.setRecorderActive($0) })
        recorder.onRecorded = { c.setShortcut($0) }
        recorder.start()
        XCTAssertTrue(watchers.value[0].isSuspended)
        recorder.handle(flags(58, optionF | lAltF))
        recorder.handle(down(49, optionF | lAltF))
        recorder.handle(up(49, optionF | lAltF))
        recorder.handle(flags(58, 0))
        XCTAssertEqual(c.shortcut, DictationShortcut(keys: [58, 49]))
        XCTAssertEqual(watchers.value.count, 2)
        XCTAssertFalse(watchers.value[1].isSuspended, "recording ended before the new watcher was made")
        XCTAssertFalse(watchers.value[0].isSuspended)
    }
}
