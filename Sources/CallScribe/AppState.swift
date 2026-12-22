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

enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("CallScribe: login item change failed: \(error.localizedDescription)")
        }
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
        // Free the speech model before exit; ggml's Metal teardown asserts otherwise.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await Transcriber.shared.close()
                done.signal()
            }
            _ = done.wait(timeout: .now() + 3)
        }
    }

    var isRecording: Bool { recordingApp != nil }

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
        let folder = current.folder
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
