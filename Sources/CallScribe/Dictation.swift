import AppKit
import Combine
import Foundation

/// The dictation state machine (spec p1-dictation Part 4, hold-only v1). It knows only the
/// protocols in DictationContracts.swift, so tests drive it with fakes.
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

    @Published private(set) var state: State = .off
    /// The last dictated text, memory only; cleared when dictation is turned off.
    @Published private(set) var lastText: String?
    /// What the last operation ended with when it was not a plain paste (nothing heard, copy-only,
    /// a failure). Cleared when the next dictation starts.
    @Published private(set) var message: String?

    /// Longest capture; a memory guard only (v1 has no toggle mode).
    static let maxCaptureSeconds = 600.0

    private let engine: SpeechTranscribing
    private let makeCapture: () -> AudioCapturing
    private let inserter: TextInserting
    private let startTimeout: TimeInterval
    private let frontmostPID: () -> pid_t
    private let canListen: () -> Bool
    private let canPost: () -> Bool

    private var capture: AudioCapturing?
    /// Current operation id; bumping it drops every late callback or result of older operations.
    private var op = 0
    private var startTimer: Timer?
    /// The transcription or insertion in flight (tests await it).
    private(set) var pending: Task<Void, Never>?

    init(
        engine: SpeechTranscribing,
        makeCapture: @escaping () -> AudioCapturing,
        inserter: TextInserting,
        startTimeout: TimeInterval = 2,
        frontmostPID: @escaping () -> pid_t,
        canListen: @escaping () -> Bool,
        canPost: @escaping () -> Bool
    ) {
        self.engine = engine
        self.makeCapture = makeCapture
        self.inserter = inserter
        self.startTimeout = startTimeout
        self.frontmostPID = frontmostPID
        self.canListen = canListen
        self.canPost = canPost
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

    /// The chord became active (Idle -> Starting). Busy states ignore it.
    func chordActive() {
        guard state == .idle else { return }
        guard canListen() else {
            message = "Input Monitoring is off: the shortcut cannot be watched"
            return
        }
        op += 1
        let id = op
        message = nil
        let capture = self.capture ?? makeCapture()
        self.capture = capture
        capture.onReady = { [weak self] in self?.captureReady(id) }
        capture.onFailure = { [weak self] reason in self?.captureFailed(id, reason) }
        state = .starting
        do {
            try capture.start(inputUID: nil, maxSeconds: Self.maxCaptureSeconds)
        } catch {
            captureFailed(id, "Microphone did not start: \(error.localizedDescription)")
            return
        }
        guard op == id, state == .starting else { return } // onReady may have fired inside start
        startTimer = Timer.scheduledTimer(withTimeInterval: startTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startTimedOut(id) }
        }
    }

    /// The chord became inactive: Starting/Listening -> Transcribing.
    func chordInactive() {
        guard isCapturing, let capture else { return }
        let id = op
        startTimer?.invalidate()
        startTimer = nil
        let pid = frontmostPID()
        let samples = capture.stop()
        guard !samples.isEmpty else {
            finish(message: "Nothing heard")
            return
        }
        state = .transcribing
        let engine = self.engine
        pending = Task { [weak self] in
            let result: Result<[Segment], Error>
            do {
                result = .success(try await engine.transcribe(samples, priority: .dictation))
            } catch {
                result = .failure(error)
            }
            await self?.transcribed(id, result, pid: pid)
        }
    }

    /// Esc: cancels while capturing, transcribing or inserting. While inserting, the insert task
    /// is canceled: before Cmd+V is posted the inserter restores the clipboard and types nothing;
    /// once Cmd+V is posted it cannot be taken back.
    func escape() {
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
    }

    private func captureFailed(_ id: Int, _ reason: String) {
        guard id == op, isCapturing else { return }
        capture?.cancel()
        finish(message: reason)
    }

    private func startTimedOut(_ id: Int) {
        guard id == op, state == .starting else { return }
        capture?.cancel()
        finish(message: "Microphone did not start within \(Int(startTimeout)) s")
    }

    private func transcribed(_ id: Int, _ result: Result<[Segment], Error>, pid: pid_t) async {
        guard id == op, state == .transcribing else { return } // canceled or turned off meanwhile
        let text: String
        switch result {
        case .failure(let error):
            finish(message: "Dictation failed: \(error.localizedDescription)")
            return
        case .success(let segments):
            text = segments.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        guard !text.isEmpty else {
            finish(message: "Nothing heard")
            return
        }
        state = .inserting
        lastText = text
        let outcome = await inserter.insert(text, expectedPID: pid, canPost: canPost())
        guard id == op, state == .inserting else { return }
        switch outcome {
        case .pasted:
            finish(message: nil)
        case .copiedOnly(let why):
            finish(message: "Copied to the clipboard, not typed: \(why)")
        case .failed(let why):
            finish(message: "Could not insert the text (use Copy Last Dictation): \(why)")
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
        pending = nil
    }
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
        forwarding.append(permissions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
    }

    /// Gives the controller the engine, capture and inserter. Call once at launch, before
    /// applySavedPreference().
    func configure(
        engine: SpeechTranscribing,
        makeCapture: @escaping () -> AudioCapturing,
        inserter: TextInserting,
        startTimeout: TimeInterval = 2,
        frontmostPID: @escaping () -> pid_t = { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
    ) {
        let wasOn = isOn
        if wasOn { stop() }
        let dictation = Dictation(
            engine: engine, makeCapture: makeCapture, inserter: inserter, startTimeout: startTimeout,
            frontmostPID: frontmostPID,
            canListen: { [weak self] in self?.permissions.refresh().listen ?? false },
            canPost: { [weak self] in self?.permissions.refresh().post ?? false }
        )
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
            return "Dictation: hold Right Shift + Right Command"
        case .starting: return "Dictation: starting…"
        case .listening: return "Dictation: listening…"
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
        watcher.onStart = { [weak self] in self?.dictation?.chordActive() }
        watcher.onStop = { [weak self] in self?.dictation?.chordInactive() }
        watcher.onEscape = { [weak self] in self?.dictation?.escape() }
        watcher.onDisabled = { [weak self] reason in self?.dictation?.interrupt(reason) }
        if watcher.install() {
            self.watcher = watcher
            note = nil
        } else {
            note = "Could not watch the shortcut; check Input Monitoring"
        }
    }

    /// Every 2 s while on, when the app becomes active and after wake.
    func recheck() {
        guard isOn else { return }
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
