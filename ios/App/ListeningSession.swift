import AVFoundation
import CallScribeEngine
import CallScribeKit
import Foundation

/// The listening session (IOS-03): the app holds the microphone (AVAudioSession playAndRecord,
/// background mode audio) for the chosen length so the keyboard can dictate without opening the
/// app each time. The mic runs for the whole session (that keeps the app alive in the background
/// and shows the orange dot), but samples are kept only while a dictation is open.
///
/// Writer of the shared defaults key listeningState (ListeningState).
@MainActor
final class ListeningSession: ObservableObject {
    static let shared = ListeningSession()

    @Published private(set) var state: ListeningState

    /// Called on the main actor about 20 times a second while a dictation is open.
    var onLevel: ((Float) -> Void)?
    /// Called when the session ends by itself (length reached, interruption failed).
    var onEnded: (() -> Void)?

    private let audio = AVAudioEngine()
    private let capture = CaptureBuffer()
    private var endTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = AppGroup.defaults) {
        self.defaults = defaults
        var saved = ListeningState.load(from: defaults)
        // A session from an earlier launch is gone: the mic stopped with that process.
        if saved.active {
            saved = ListeningState(length: saved.length)
            saved.save(to: defaults)
        }
        state = saved
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.interrupted(note) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAudio() }
        })
    }

    var isLive: Bool { state.isLive() }
    var isRecording: Bool { state.recordingSeq != nil }

    // MARK: Session

    static func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Starts (or restarts with a new length) the session. Needs the app in front (iOS rule).
    func start(length: ListeningState.Length) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)
        try startAudio()
        let now = Date()
        write(ListeningState(active: true, length: length, startedAt: now, endsAt: length.seconds.map { now.addingTimeInterval($0) }))
        scheduleEnd()
    }

    /// Ends the session: mic off, orange dot gone.
    func stop() {
        endTimer?.invalidate()
        endTimer = nil
        capture.close()
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        write(ListeningState(length: state.length))
    }

    // MARK: Dictation

    /// Opens a dictation: from now on mic samples are kept (16 kHz mono).
    func beginDictation(seq: Int) throws {
        guard isLive else { throw KitError("The listening session is not on") }
        capture.open(converter: Audio16k.Converter(from: audio.inputNode.outputFormat(forBus: 0)))
        var next = state
        next.recordingSeq = seq
        write(next)
    }

    /// Closes the dictation and returns its samples.
    func endDictation() -> [Float] {
        let samples = capture.close()
        var next = state
        next.recordingSeq = nil
        write(next)
        return samples
    }

    func cancelDictation() { _ = endDictation() }

    // MARK: Internals

    private func startAudio() throws {
        if audio.isRunning { return }
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw KitError("No microphone input") }
        input.removeTap(onBus: 0)
        let capture = capture
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 20), format: format) { [weak self] buffer, _ in
            guard let level = capture.append(buffer) else { return }
            Task { @MainActor in self?.onLevel?(level) }
        }
        audio.prepare()
        try audio.start()
    }

    private func restartAudio() {
        guard isLive else { return }
        audio.stop()
        do { try start(length: state.length) } catch {
            NSLog("CallScribe: session restart failed: \(error.localizedDescription)")
            stop()
            onEnded?()
        }
    }

    private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            if isRecording { cancelDictation() }
        case .ended:
            guard isLive else { return }
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try startAudio()
            } catch {
                NSLog("CallScribe: resume after interruption failed: \(error.localizedDescription)")
                stop()
                onEnded?()
            }
        @unknown default:
            break
        }
    }

    private func scheduleEnd() {
        endTimer?.invalidate()
        guard let endsAt = state.endsAt else { return }
        endTimer = Timer.scheduledTimer(withTimeInterval: max(0, endsAt.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isRecording { return self.scheduleEndAfterDictation() }
                self.stop()
                self.onEnded?()
            }
        }
    }

    /// The length ran out mid-dictation: let the dictation finish, then end.
    private func scheduleEndAfterDictation() {
        endTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, !self.isRecording else { return }
                timer.invalidate()
                self.stop()
                self.onEnded?()
            }
        }
    }

    private func write(_ next: ListeningState) {
        state = next
        next.save(to: defaults)
        DarwinNotifier.shared.post(LinkSignal.state.name)
    }
}

/// Mic samples kept while a dictation is open. Appended on the audio thread.
final class CaptureBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: Audio16k.Converter?
    private var samples: [Float] = []

    func open(converter: Audio16k.Converter) {
        lock.lock()
        self.converter = converter
        samples = []
        samples.reserveCapacity(16000 * 60)
        lock.unlock()
    }

    /// Keeps the buffer when a dictation is open; returns its level then, else nil.
    func append(_ buffer: AVAudioPCMBuffer) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        guard let converter, let converted = try? converter.convert(buffer) else { return nil }
        samples += converted
        return converted.withUnsafeBufferPointer { Audio16k.level($0) }
    }

    @discardableResult
    func close() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        if let converter, let tail = try? converter.flush() { samples += tail }
        converter = nil
        let result = samples
        samples = []
        return result
    }
}
