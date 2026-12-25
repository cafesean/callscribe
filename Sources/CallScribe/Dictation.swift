import AppKit
import CallScribeKit
import Combine
import Foundation
import os

/// The dictation state machine (spec p1-dictation Part 4; hold and toggle modes, DICT-12). It
/// knows only the protocols in DictationContracts.swift, so tests drive it with fakes.
@MainActor
final class Dictation: ObservableObject {
    enum State: Equatable {
        case off
        case idle
        /// Capture asked to start; no buffer yet.
        case starting
        case listening
        case transcribing
        case inserting
    }

    @Published private(set) var state: State = .off {
        didSet {
            // Other apps (HyprMux) stop reading aloud while the mic is open for a dictation.
            DictationSignal.transition(
                from: oldValue == .starting || oldValue == .listening,
                to: state == .starting || state == .listening
            )
        }
    }
    /// The last dictated text, memory only; cleared when dictation is turned off.
    @Published private(set) var lastText: String?
    /// What the last operation ended with when it was not a plain paste (nothing heard, copy-only,
    /// a failure). Cleared when the next dictation starts.
    @Published private(set) var message: String?

    /// When the current capture got its first buffer (the widget's elapsed time); nil otherwise.
    @Published private(set) var listeningSince: Date?

    /// Hold: press starts, release stops. Toggle: press starts, the next press stops.
    var mode: DictationMode = .hold

    /// What one finished dictation ended with, for the history (DICT-16). Canceled dictations and
    /// empty captures are not reported.
    struct Record: Equatable {
        let text: String
        let seconds: Double
        let outcome: DictationOutcome
        /// The frontmost app when capture stopped.
        let pid: pid_t
    }

    /// Called once per finished dictation (typed, copied only, failed, nothing heard with audio).
    var onOutcome: ((Record) -> Void)?

    /// Longest capture (FR-11): at the cap the capture stops and what was heard is inserted.
    nonisolated static let maxCaptureSeconds = 600.0

    private let engine: SpeechTranscribing
    private let makeCapture: () -> AudioCapturing
    private let inserter: TextInserting
    private let startTimeout: TimeInterval
    private let frontmostPID: () -> pid_t
    private let canListen: () -> Bool
    private let canPost: () -> Bool
    private let maxCaptureSeconds: TimeInterval

    private var capture: AudioCapturing?
    /// Current operation id; bumping it drops every late callback or result of older operations.
    private var op = 0
    private var startTimer: Timer?
    private var capTimer: Timer?
    /// The transcription or insertion in flight (tests await it).
    private(set) var pending: Task<Void, Never>?

    init(
        engine: SpeechTranscribing,
        makeCapture: @escaping () -> AudioCapturing,
        inserter: TextInserting,
        startTimeout: TimeInterval = 2,
        frontmostPID: @escaping () -> pid_t,
        canListen: @escaping () -> Bool,
        canPost: @escaping () -> Bool,
        maxCaptureSeconds: TimeInterval = Dictation.maxCaptureSeconds
    ) {
        self.engine = engine
        self.makeCapture = makeCapture
        self.inserter = inserter
        self.startTimeout = startTimeout
        self.frontmostPID = frontmostPID
        self.canListen = canListen
        self.canPost = canPost
        self.maxCaptureSeconds = maxCaptureSeconds
    }

    var isCapturing: Bool { state == .starting || state == .listening }

    // MARK: On and off

    func turnOn() {
        guard state == .off else { return }
        state = .idle
        message = nil
    }

    /// Any state -> Off: cancel the operation, stop capture, forget the last text.
    func turnOff() {
        guard state != .off else { return }
        if isCapturing { capture?.cancel() }
        endOperation()
        capture = nil
        lastText = nil
        message = nil
        state = .off
    }

    // MARK: Shortcut events

    /// The shortcut's press edge. Hold: start. Toggle: start when idle, stop when capturing.
    func pressEdge() {
        switch mode {
        case .hold:
            chordActive()
        case .toggle:
            if state == .idle { chordActive() } else if isCapturing { chordInactive() }
        }
    }

    /// The shortcut's release edge. Hold: stop. Toggle: ignored.
    func releaseEdge() {
        if mode == .hold { chordInactive() }
    }

    /// The widget's stop: while capturing, stop and insert (both modes).
    func stopFromWidget() {
        chordInactive()
    }

    /// The widget's cancel: the same as Esc.
    func cancelFromWidget() {
        escape()
    }

    /// The chord became active (Idle -> Starting). Busy states ignore it.
    func chordActive() {
        guard state == .idle else {
            if state != .off { log.info("shortcut ignored: busy (\(String(describing: self.state), privacy: .public))") }
            return
        }
        guard canListen() else {
            message = "Input Monitoring is off: the shortcut cannot be watched"
            log.error("capture not started: Input Monitoring is off")
            return
        }
        log.info("capture starting (mode \(self.mode.rawValue, privacy: .public))")
        op += 1
        let id = op
        message = nil
        let capture = self.capture ?? makeCapture()
        self.capture = capture
        capture.onReady = { [weak self] in self?.captureReady(id) }
        capture.onFailure = { [weak self] reason in self?.captureFailed(id, reason) }
        state = .starting
        do {
            try capture.start(inputUID: nil, maxSeconds: maxCaptureSeconds)
        } catch {
            captureFailed(id, "Microphone did not start: \(error.localizedDescription)")
            return
        }
        guard op == id, state == .starting else { return } // onReady may have fired inside start
        startTimer = Timer.scheduledTimer(withTimeInterval: startTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startTimedOut(id) }
        }
        capTimer = Timer.scheduledTimer(withTimeInterval: maxCaptureSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.capReached(id) }
        }
    }

    /// The chord became inactive: Starting/Listening -> Transcribing.
    func chordInactive() {
        stopAndTranscribe(note: nil)
    }

    /// Stop capture and transcribe; note is the message shown after a plain paste (the cap).
    private func stopAndTranscribe(note: String?) {
        guard isCapturing, let capture else { return }
        let id = op
        startTimer?.invalidate()
        startTimer = nil
        capTimer?.invalidate()
        capTimer = nil
        listeningSince = nil
        let pid = frontmostPID()
        let samples = capture.stop()
        log.info("capture stopped: \(samples.count, privacy: .public) samples (\(String(format: "%.1f", Double(samples.count) / 16000), privacy: .public) s)")
        guard !samples.isEmpty else {
            finish(message: "Nothing heard") // no audio at all: not kept in the history
            return
        }
        let seconds = (Double(samples.count) / 16000 * 10).rounded() / 10
        state = .transcribing
        let engine = self.engine
        pending = Task { [weak self] in
            let result: Result<[Segment], Error>
            do {
                result = .success(try await engine.transcribe(samples, priority: .dictation))
            } catch {
                result = .failure(error)
            }
            await self?.transcribed(id, result, pid: pid, seconds: seconds, note: note)
        }
    }

    /// Esc: cancels while capturing, transcribing or inserting. While inserting, the insert task
    /// is canceled: before Cmd+V is posted the inserter restores the clipboard and types nothing;
    /// once Cmd+V is posted it cannot be taken back.
    func escape() {
        if isCapturing || state == .transcribing || state == .inserting {
            log.info("canceled by Esc (\(String(describing: self.state), privacy: .public))")
        }
        switch state {
        case .starting, .listening:
            capture?.cancel()
            finish(message: nil)
        case .transcribing:
            finish(message: nil) // the result is dropped when it arrives
        case .inserting:
            pending?.cancel()
            finish(message: nil)
        default:
            break
        }
    }

    /// Device lost, shortcut watcher disabled, sleep or listen access lost: cancel any capture.
    func interrupt(_ reason: String) {
        guard isCapturing else { return }
        log.error("capture interrupted: \(reason, privacy: .public)")
        capture?.cancel()
        finish(message: reason)
    }

    /// Loudest sample since the last call while capturing (0 otherwise).
    func takeLevel() -> Float {
        isCapturing ? (capture?.takeLevel() ?? 0) : 0
    }

    func copyLast() {
        if let lastText { inserter.copy(lastText) }
    }

    // MARK: Internals

    private func captureReady(_ id: Int) {
        guard id == op, state == .starting else { return }
        startTimer?.invalidate()
        startTimer = nil
        state = .listening
        listeningSince = Date()
        log.info("capture ready")
    }

    private func captureFailed(_ id: Int, _ reason: String) {
        guard id == op, isCapturing else { return }
        log.error("capture failed: \(reason, privacy: .public)")
        capture?.cancel()
        finish(message: reason)
    }

    private func startTimedOut(_ id: Int) {
        guard id == op, state == .starting else { return }
        capture?.cancel()
        log.error("capture failed: no audio within \(self.startTimeout, privacy: .public) s")
        finish(message: "Microphone did not start within \(Int(startTimeout)) s")
    }

    /// FR-11: the capture reached its cap; stop and insert what was heard.
    private func capReached(_ id: Int) {
        guard id == op, isCapturing else { return }
        let limit = maxCaptureSeconds >= 60 ? "\(Int(maxCaptureSeconds / 60)) minutes" : "\(Int(maxCaptureSeconds)) seconds"
        log.info("capture reached the \(limit, privacy: .public) cap")
        // Shown by the bubble and the menu after the paste (DICT-13).
        stopAndTranscribe(note: "Stopped after \(limit); typed what was heard")
    }

    private func transcribed(
        _ id: Int, _ result: Result<[Segment], Error>, pid: pid_t, seconds: Double, note: String?
    ) async {
        func report(_ outcome: DictationOutcome, _ text: String) {
            onOutcome?(Record(text: text, seconds: seconds, outcome: outcome, pid: pid))
        }
        guard id == op, state == .transcribing else { // canceled or turned off meanwhile
            log.info("transcript dropped (canceled)")
            return
        }
        let text: String
        switch result {
        case .failure(let error):
            log.error("transcription failed: \(error.localizedDescription, privacy: .public)")
            finish(message: "Dictation failed: \(error.localizedDescription)")
            report(.failed, "")
            return
        case .success(let segments):
            text = segments.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        log.info("transcript length \(text.count, privacy: .public) characters") // never the words
        guard !text.isEmpty else {
            finish(message: "Nothing heard")
            report(.nothingHeard, "")
            return
        }
        state = .inserting
        lastText = text
        let outcome = await inserter.insert(text, expectedPID: pid, canPost: canPost())
        guard id == op, state == .inserting else {
            log.info("insert ended after cancel")
            return
        }
        switch outcome {
        case .pasted:
            log.info("insert: pasted (pid \(pid, privacy: .public))")
            finish(message: note)
            report(.typed, text)
        case .copiedOnly(let why):
            log.error("insert: copied only: \(why, privacy: .public)")
            finish(message: "Copied to the clipboard, not typed: \(why)")
            report(.copiedOnly, text)
        case .failed(let why):
            log.error("insert failed: \(why, privacy: .public)")
            finish(message: "Could not insert the text (use Copy Last Dictation): \(why)")
            report(.failed, text)
        }
    }

    /// Back to Idle; invalidates the operation so late callbacks and results are dropped.
    private func finish(message: String?) {
        endOperation()
        self.message = message
        state = .idle
    }

    private func endOperation() {
        op += 1
        startTimer?.invalidate()
        startTimer = nil
        capTimer?.invalidate()
        capTimer = nil
        listeningSince = nil
        pending = nil
    }

    private var log: Logger { DictationLog.logger }
}

/// Owns everything dictation runs on: permissions, the shortcut watcher, the state machine and the
/// last text. Off by default; while off there is no tap, no capture and no permission ask
/// (spec DICT-09, FR-10). The app wires it once with configure(...) and applySavedPreference().
@MainActor
final class DictationController: ObservableObject {
    static let shared = DictationController(probe: SystemPermissionProbe(), makeWatcher: { ShortcutWatcher() })

    @Published private(set) var isOn = false
    /// A shortcut-watcher problem shown in the menu (could not create or restart the tap).
    @Published private(set) var note: String?
    /// Another dictation app that is running and may answer the same shortcut (shown in the menu
    /// and Settings; Handy uses Right Shift + Right Command by default too).
    @Published private(set) var otherDictationApp: String?

    private func refreshOtherDictationApp() {
        let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.pais.handy" }
        let text: String? = running
            ? "Handy is running. If it uses the same shortcut, both apps listen at once: quit Handy or give one of them another shortcut."
            : nil
        if text != otherDictationApp {
            otherDictationApp = text
            if running { DictationLog.logger.info("Handy is running") }
        }
    }
    /// The combo that starts dictation (DICT-11), saved in Prefs.
    @Published private(set) var shortcut: DictationShortcut
    /// Hold or toggle (DICT-12), saved in Prefs.
    @Published private(set) var mode: DictationMode
    /// True while the Settings shortcut recorder is open: the watcher is paused.
    private(set) var recorderActive = false

    let permissions: DictationPermissions
    private(set) var dictation: Dictation?
    private(set) var watcher: ShortcutWatching?
    private let makeWatcher: () -> ShortcutWatching
    private let defaults: UserDefaults
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var forwarding: [AnyCancellable] = []

    /// Spec Part 2: re-check every 2 s while dictation is on (listen access and tap health).
    static let recheckSeconds = 2.0

    init(probe: PermissionProbing, makeWatcher: @escaping () -> ShortcutWatching, defaults: UserDefaults = .standard) {
        permissions = DictationPermissions(probe: probe)
        self.makeWatcher = makeWatcher
        self.defaults = defaults
        shortcut = Prefs.dictationShortcut(in: defaults)
        mode = Prefs.dictationMode(in: defaults)
        forwarding.append(permissions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        forwarding.append(permissions.$capabilities.removeDuplicates().dropFirst().sink { [weak self] caps in
            if self?.isOn == true { Self.logPermissions(caps, "changed") }
        })
    }

    private static func logPermissions(_ caps: DictationCapabilities, _ when: String) {
        DictationLog.logger.info("permissions \(when, privacy: .public): mic \(caps.microphone, privacy: .public), listen \(caps.listen, privacy: .public), post \(caps.post, privacy: .public)")
    }

    /// Gives the controller the engine, capture and inserter. Call once at launch, before
    /// applySavedPreference().
    func configure(
        engine: SpeechTranscribing,
        makeCapture: @escaping () -> AudioCapturing,
        inserter: TextInserting,
        startTimeout: TimeInterval = 2,
        frontmostPID: @escaping () -> pid_t = { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 },
        history: DictationHistory? = nil
    ) {
        let wasOn = isOn
        if wasOn { stop() }
        let dictation = Dictation(
            engine: engine, makeCapture: makeCapture, inserter: inserter, startTimeout: startTimeout,
            frontmostPID: frontmostPID,
            canListen: { [weak self] in self?.permissions.refresh().listen ?? false },
            canPost: { [weak self] in self?.permissions.refresh().post ?? false }
        )
        dictation.mode = mode
        if let history {
            dictation.onOutcome = { [weak history] record in
                let app = DictationEntry.app(for: record.pid)
                history?.append(DictationEntry(
                    appName: app.name, bundleID: app.bundleID, text: record.text,
                    seconds: record.seconds, outcome: record.outcome
                ))
            }
        }
        self.dictation = dictation
        forwarding.append(dictation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        if wasOn { start() }
    }

    /// The saved switch (default off).
    var savedEnabled: Bool { defaults.bool(forKey: DictationKey.enabled) }

    /// Turns dictation on at launch when the saved switch says so.
    func applySavedPreference() {
        if savedEnabled { start() } else { stop() }
    }

    /// The Settings switch: saves it and turns dictation on or off.
    func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: DictationKey.enabled)
        if on { start() } else { stop() }
    }

    /// Turns dictation on: ask for missing permissions (only now), create the tap, start re-checks.
    func start() {
        guard !isOn else { return }
        guard let dictation else {
            note = "Dictation is not available in this build"
            return
        }
        isOn = true
        note = nil
        permissions.askIfNeeded()
        Self.logPermissions(permissions.refresh(), "at turn-on")
        dictation.turnOn()
        installWatcherIfPossible()
        timer = Timer.scheduledTimer(withTimeInterval: Self.recheckSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.recheck() }
        }
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) { $0.recheck() }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.willSleep() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.didWake() }
    }

    /// Turns dictation off: cancel any operation, remove the tap, stop re-checks, forget the last text.
    func stop() {
        guard isOn else { return }
        isOn = false
        timer?.invalidate()
        timer = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        watcher?.remove()
        watcher = nil
        dictation?.turnOff()
        permissions.forgetAsk()
        note = nil
    }

    func copyLast() {
        dictation?.copyLast()
    }

    // MARK: Shortcut and mode (DICT-11, DICT-12)

    /// Saves the combo and reinstalls the watcher at once (an active dictation is canceled).
    func setShortcut(_ new: DictationShortcut) {
        guard new.isValid else {
            DictationLog.logger.error("shortcut refused: \(new.displayName, privacy: .public)")
            return
        }
        Prefs.setDictationShortcut(new, in: defaults)
        guard new != shortcut else { return }
        shortcut = new
        DictationLog.logger.info("shortcut set: \(new.displayName, privacy: .public)")
        if let watcher {
            dictation?.interrupt("The shortcut changed; dictation canceled")
            watcher.remove()
            self.watcher = nil
        }
        installWatcherIfPossible()
    }

    /// Saves the mode; an active capture is canceled (its stop gesture would change under it).
    func setMode(_ new: DictationMode) {
        Prefs.setDictationMode(new, in: defaults)
        guard new != mode else { return }
        mode = new
        DictationLog.logger.info("mode set: \(new.rawValue, privacy: .public)")
        dictation?.interrupt("The dictation mode changed; dictation canceled")
        dictation?.mode = new
    }

    /// The Settings recorder opened or closed: pause the watcher so the keys pressed there do
    /// not start a dictation; on close the chord must be released before it starts again.
    func setRecorderActive(_ on: Bool) {
        recorderActive = on
        watcher?.isSuspended = on
    }

    // MARK: Widget (DICT-13)

    /// Capturing: stop and insert (the same as a release, or the second press in toggle mode).
    func stopFromWidget() {
        dictation?.stopFromWidget()
    }

    /// The same as Esc.
    func cancelFromWidget() {
        dictation?.cancelFromWidget()
    }

    /// Loudest sample since the last call while capturing (0 otherwise), for the wave.
    func takeLevel() -> Float {
        dictation?.takeLevel() ?? 0
    }

    var listeningSince: Date? { dictation?.listeningSince }

    // MARK: Menu

    var state: Dictation.State { dictation?.state ?? .off }
    var lastText: String? { dictation?.lastText }
    var message: String? { dictation?.message }

    /// Missing capabilities to name in the menu (only while on).
    var missing: [DictationCapability] { isOn ? permissions.capabilities.missing : [] }

    var statusText: String {
        guard isOn else { return "Dictation: off" }
        switch state {
        case .off: return "Dictation: off"
        case .idle:
            if !permissions.capabilities.listen { return "Dictation: needs Input Monitoring" }
            if !permissions.capabilities.microphone { return "Dictation: needs the microphone" }
            switch mode {
            case .hold: return "Dictation: hold \(shortcut.displayName)"
            case .toggle: return "Dictation: press \(shortcut.displayName) to start"
            }
        case .starting: return "Dictation: starting…"
        case .listening:
            switch mode {
            case .hold: return "Dictation: listening…"
            case .toggle: return "Dictation: listening… press \(shortcut.displayName) to stop"
            }
        case .transcribing: return "Dictation: transcribing…"
        case .inserting: return "Dictation: typing…"
        }
    }

    // MARK: Internals

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (DictationController) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, token))
    }

    private func installWatcherIfPossible() {
        guard isOn, watcher == nil, permissions.capabilities.listen else { return }
        let watcher = makeWatcher()
        watcher.shortcut = shortcut
        watcher.isSuspended = recorderActive
        watcher.onStart = { [weak self] in
            DictationLog.logger.info("chord start edge")
            self?.dictation?.pressEdge()
        }
        watcher.onStop = { [weak self] in
            DictationLog.logger.info("chord stop edge")
            self?.dictation?.releaseEdge()
        }
        watcher.onEscape = { [weak self] in self?.dictation?.escape() }
        watcher.onDisabled = { [weak self] reason in self?.dictation?.interrupt(reason) }
        if watcher.install() {
            self.watcher = watcher
            note = watcher.installWarning
        } else {
            note = "Could not watch the shortcut; check Input Monitoring"
            DictationLog.logger.error("tap install failed: Input Monitoring?")
        }
    }

    /// Every 2 s while on, when the app becomes active and after wake.
    func recheck() {
        guard isOn else { return }
        refreshOtherDictationApp()
        let caps = permissions.refresh()
        if !caps.listen {
            if let watcher {
                dictation?.interrupt("Input Monitoring was turned off; dictation canceled")
                watcher.remove()
                self.watcher = nil
            }
            return
        }
        guard let watcher else {
            installWatcherIfPossible()
            return
        }
        if let problem = watcher.checkHealth() {
            dictation?.interrupt(problem)
            note = problem
            if !watcher.isInstalled { self.watcher = nil }
        }
    }

    /// Sleep: cancel any dictation and clear the pressed keys.
    func willSleep() {
        dictation?.interrupt("The Mac went to sleep; dictation canceled")
        watcher?.reset(requireRelease: true)
    }

    /// Wake: re-check, recreate the tap, accept the chord only after a full release.
    func didWake() {
        guard isOn else { return }
        permissions.refresh()
        watcher?.remove()
        watcher = nil
        installWatcherIfPossible() // a new tap starts with requireRelease
    }
}
