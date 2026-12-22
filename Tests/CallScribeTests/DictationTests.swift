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
    private func make(_ probe: FakeProbe, _ watchers: Box<[FakeWatcher]>) -> (DictationController, FakeCapture) {
        let defaults = UserDefaults(suiteName: "callscribe-tests-\(UUID().uuidString)")!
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
        XCTAssertEqual(c.statusText, "Dictation: hold Right Shift + Right Command")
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
