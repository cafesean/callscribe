import AppKit
import AVFoundation
import CoreAudio
import Foundation
import ServiceManagement

/// Finds call apps that hold the microphone.
enum CallDetector {
    /// Whether a process object belongs to an allowlisted app. Chrome's audio runs in
    /// `com.google.Chrome.helper`, so the bundle ID is matched as a prefix. Safari's audio runs in
    /// `com.apple.WebKit.GPU`, which every WebKit app shares, so that one is matched by its name
    /// ("Safari Graphics and Media").
    static func matches(_ process: AudioProcessInfo, base: String) -> Bool {
        if process.bundleID.hasPrefix(base) { return true }
        if base == "com.apple.Safari", process.bundleID == "com.apple.WebKit.GPU" {
            return process.name.hasPrefix("Safari")
        }
        return false
    }

    static func ignored(_ process: AudioProcessInfo) -> Bool {
        let bundle = process.bundleID.lowercased()
        let name = process.name.lowercased()
        return Prefs.ignoreList.contains { bundle.contains($0) || name.contains($0) }
    }

    /// The first allowlisted app that has a process holding the mic, if any.
    static func activeCall(in processes: [AudioProcessInfo]) -> String? {
        let me = getpid()
        let holders = processes.filter { $0.isRunningInput && $0.pid != me && !ignored($0) }
        return Prefs.allowlist.first { base in holders.contains { matches($0, base: base) } }
    }

    static func tapTargets(for base: String, in processes: [AudioProcessInfo]) -> [AudioObjectID] {
        let me = getpid()
        return processes.filter { $0.pid != me && matches($0, base: base) }.map(\.objectID)
    }

    static func appName(for base: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: base) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return base.split(separator: ".").last.map(String.init) ?? base
    }

    static func selfExclusion() -> [AudioObjectID] {
        CA.processObject(for: getpid()).map { [$0] } ?? []
    }
}

/// Quit path (spec p1-dictation Part 3, Shutdown): runs `beforeQuit` (AppState closes the
/// recording), awaits SpeechEngine.shutdown() so no C call is in flight and the model is freed
/// (ggml's Metal teardown asserts otherwise), then lets AppKit quit. SIGTERM arrives here too,
/// through Lifecycle.terminateOnSIGTERM.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var beforeQuit: [() -> Void] = []
    private var quitting = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A second quit request while the first is still shutting down: the first one replies.
        guard !quitting else { return .terminateCancel }
        quitting = true
        for step in Self.beforeQuit { step() }
        Task { @MainActor in
            await SpeechEngine.shared.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    /// The app bundle path Start at Login was last registered for (UserDefaults).
    static let pathKey = "loginItemBundlePath"

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            UserDefaults.standard.set(on ? Bundle.main.bundlePath : nil, forKey: pathKey)
        } catch {
            NSLog("CallScribe: login item change failed: \(error.localizedDescription)")
        }
    }

    /// The app was renamed (CallScribe.app to HyprVox.app) or moved: when Start at Login is on and
    /// the bundle it was registered for is gone or unknown, register again so login opens this copy.
    static func followAppMove() {
        let recorded = UserDefaults.standard.string(forKey: pathKey)
        let current = Bundle.main.bundlePath
        guard needsRegisterAgain(
            enabled: enabled, recordedPath: recorded, currentPath: current,
            recordedPathExists: recorded.map { FileManager.default.fileExists(atPath: $0) } ?? false
        ) else { return }
        try? SMAppService.mainApp.unregister()
        set(true)
    }

    /// A recorded path that still exists is another copy (a dev build, say): leave it alone.
    static func needsRegisterAgain(enabled: Bool, recordedPath: String?, currentPath: String,
                                   recordedPathExists: Bool) -> Bool {
        guard enabled, recordedPath != currentPath else { return false }
        return recordedPath == nil || !recordedPathExists
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var recordingApp: String?
    @Published private(set) var transcribing = 0
    @Published private(set) var message = "Idle"
    @Published private(set) var lastTranscript: URL?
    /// Rolling level history while recording (newest last), shown as live meters.
    @Published private(set) var callLevels: [Float] = []
    @Published private(set) var micLevels: [Float] = []
    /// Set when your side of the call is not being heard.
    @Published private(set) var micWarning: String?
    private var meterTimer: Timer?
    private var micHeardAt: Date?
    private var recordingSince: Date?
    static let meterLength = 16

    private var session: RecordingSession?
    /// Bundle ID of the app that started an automatic recording; nil for a manual one.
    private var autoBase: String?
    private var heldSince: Date?
    private var heldBase: String?
    private var lastSeen = Date()
    private var timer: Timer?
    private var pipeline: Task<Void, Never>?
    private var termSource: DispatchSourceSignal?

    init() {
        Prefs.register()
        if let path = UserDefaults.standard.string(forKey: Prefs.Key.lastTranscript),
           FileManager.default.fileExists(atPath: path) {
            lastTranscript = URL(fileURLWithPath: path)
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        Task { @MainActor [weak self] in self?.transcribePending() }
        // On quit or SIGTERM: close the recording's files so the call is kept (it is transcribed at
        // the next launch); AppDelegate then frees the speech engine before the process exits.
        termSource = Lifecycle.terminateOnSIGTERM()
        AppDelegate.beforeQuit.append { [weak self] in self?.closeForQuit() }
        // Dictation (spec p1-dictation): one engine shared with call transcripts; off until turned on.
        DictationHistory.shared.load() // prunes past the keep-for window (DICT-16)
        DictationController.shared.configure(
            engine: SpeechEngine.shared, makeCapture: { DictationCapture() }, inserter: TextInserter(),
            history: DictationHistory.shared
        )
        DictationController.shared.applySavedPreference()
        RecordingBubble.shared.install(controller: DictationController.shared) // DICT-13
        AppDelegate.beforeQuit.insert({ DictationController.shared.stop() }, at: 0)
        if UserDefaults.standard.bool(forKey: DictationKey.enabled) {
            // Load the model now so the first dictation does not wait for it.
            Task { try? await SpeechEngine.shared.load() }
        }
        // Fallback when no AppDelegate is installed: the recording is still closed.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeForQuit() }
        }
    }

    /// Closes the running recording's files without transcribing (done at the next launch).
    private func closeForQuit() {
        guard let current = session else { return }
        session = nil
        _ = current.stop()
    }

    var isRecording: Bool { recordingApp != nil }

    /// Recordings that ended without a transcript (app quit mid-call or during transcription).
    func transcribePending() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: Paths.recordings, includingPropertiesForKeys: nil
        )) ?? []
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            let hasMeta = FileManager.default.fileExists(atPath: SessionMeta.url(in: folder).path)
            let hasTranscript = FileManager.default.fileExists(atPath: folder.appendingPathComponent("transcript.md").path)
            // Only calls cut off by a kill (no end time); --test runs are not calls.
            guard hasMeta, !hasTranscript, var meta = try? SessionMeta.load(from: folder),
                  meta.ended == nil, meta.app != "Test"
            else { continue }
            meta.ended = Date()
            meta.notes.append("recording was interrupted; files may be incomplete")
            try? meta.save(to: folder)
            enqueue(folder)
        }
    }

    var statusLine: String {
        if let recordingApp { return "Recording \(recordingApp)…" }
        if transcribing > 0 { return "Transcribing…" }
        return message
    }

    private func tick() {
        let processes = CA.listProcesses()
        let active = CallDetector.activeCall(in: processes)
        let now = Date()

        if session != nil {
            guard let autoBase else { return } // manual recordings stop only by hand
            if CallDetector.activeCall(in: processes.filter { CallDetector.matches($0, base: autoBase) }) != nil {
                lastSeen = now
            } else if now.timeIntervalSince(lastSeen) >= Prefs.stopAfter {
                stop()
            }
            return
        }

        guard Prefs.autoRecord, let active else {
            heldBase = nil
            heldSince = nil
            return
        }
        if heldBase != active {
            heldBase = active
            heldSince = now
        }
        if let heldSince, now.timeIntervalSince(heldSince) >= Prefs.startAfter {
            let targets = CallDetector.tapTargets(for: active, in: processes)
            let target: TapRecorder.Target = targets.isEmpty
                ? .globalExcluding(CallDetector.selfExclusion())
                : .processes(targets)
            begin(app: CallDetector.appName(for: active), bundleID: active, target: target, auto: active)
        }
    }

    func startManual() {
        guard session == nil else { return }
        begin(app: "Call", bundleID: nil, target: .globalExcluding(CallDetector.selfExclusion()), auto: nil)
    }

    private func begin(app: String, bundleID: String?, target: TapRecorder.Target, auto: String?) {
        do {
            let new = try RecordingSession(appName: app, bundleID: bundleID, target: target)
            new.start { NSLog("CallScribe: \($0)") }
            session = new
            autoBase = auto
            startMeters(new)
            lastSeen = Date()
            recordingApp = app
        } catch {
            message = "Could not start: \(error.localizedDescription)"
        }
        heldBase = nil
        heldSince = nil
    }

    func stop() {
        guard let current = session else { return }
        current.stop()
        stopMeters()
        session = nil
        autoBase = nil
        recordingApp = nil
        enqueue(current.folder)
    }

    private func enqueue(_ folder: URL) {
        transcribing += 1
        let previous = pipeline
        pipeline = Task { [weak self] in
            await previous?.value
            do {
                let result = try await Output.process(folder: folder, writeNote: true) { NSLog("CallScribe: \($0)") }
                await MainActor.run {
                    self?.finished(result.note ?? result.transcript, transcript: result.transcript)
                }
            } catch {
                await MainActor.run { self?.failed(error) }
            }
        }
    }

    private func finished(_ open: URL, transcript: URL) {
        transcribing -= 1
        lastTranscript = open
        UserDefaults.standard.set(open.path, forKey: Prefs.Key.lastTranscript)
        message = "Last transcript ready"
    }

    private func failed(_ error: Error) {
        transcribing -= 1
        message = "Transcription failed: \(error.localizedDescription)"
    }

    private func startMeters(_ session: RecordingSession) {
        callLevels = []
        micLevels = []
        micWarning = nil
        micHeardAt = nil
        recordingSince = Date()
        micWarning = MicCheck.warning(inputName: session.micInputName, isAggregate: session.micIsAggregate, silentFor: 0)
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.meterTick() }
        }
    }

    private func meterTick() {
        guard let session else { return }
        let levels = session.takeLevels()
        callLevels = Array((callLevels + [levels.call]).suffix(Self.meterLength))
        micLevels = Array((micLevels + [levels.mic ?? 0]).suffix(Self.meterLength))
        let now = Date()
        if (levels.mic ?? 0) >= Meter.silence { micHeardAt = now }
        let since = micHeardAt ?? recordingSince ?? now
        micWarning = MicCheck.warning(
            inputName: session.micInputName, isAggregate: session.micIsAggregate,
            silentFor: now.timeIntervalSince(since)
        )
    }

    private func stopMeters() {
        meterTimer?.invalidate()
        meterTimer = nil
        callLevels = []
        micLevels = []
        micWarning = nil
    }

    func openLastTranscript() {
        if let lastTranscript { NSWorkspace.shared.open(lastTranscript) }
    }
}
