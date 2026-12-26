import AVFoundation
import CallScribeEngine
import CallScribeKit
import Foundation

/// The listening session (IOS-03): the app holds the microphone (through AudioCoordinator:
/// AVAudioSession playAndRecord, background mode audio) for the chosen length so the keyboard can
/// dictate without opening the app each time. The mic runs for the whole session (that keeps the
/// app alive in the background and shows the orange dot), but samples are kept only while a
/// dictation is open. The session ends by itself at the chosen length (after an open dictation).
///
/// Writer of the shared defaults key listeningState (ListeningState).
@MainActor
final class ListeningSession: ObservableObject {
    static let shared = ListeningSession()

    @Published private(set) var state: ListeningState {
        didSet {
            DictationSignal.transition(from: oldValue.recordingSeq != nil, to: state.recordingSeq != nil)
            DictationSignal.sessionTransition(from: oldValue.active, to: state.active)
        }
    }

    /// Called on the main actor about 20 times a second while a dictation is open.
    var onLevel: ((Float) -> Void)?
    /// Called when the session ends by itself (length reached, mic lost).
    var onEnded: (() -> Void)?

    private let audio = AudioCoordinator.shared
    private let capture = CaptureBuffer()
    private var sinkID: UUID?
    private var endTimer: Timer?
    private let defaults: UserDefaults
    private let testAudio = TestAudio.fromLaunchArguments()
    private var sessionQueryToken: DarwinNotifier.Token?

    init(defaults: UserDefaults = AppGroup.defaults) {
        self.defaults = defaults
        var saved = ListeningState.load(from: defaults)
        // A session (or note) from an earlier launch is gone: the mic stopped with that process.
        if saved.active || saved.recordingSeq != nil || saved.notetakerRecording {
            saved = ListeningState(length: saved.length)
            saved.save(to: defaults)
        }
        state = saved
        audio.onInterruptionBegan.append { [weak self] in
            if self?.isRecording == true { self?.cancelDictation() }
        }
        // HyprMux asks (on launch / foreground) whether a session is on: answer with the current state.
        sessionQueryToken = DarwinNotifier.shared.observe(DictationSignal.sessionQuery) {
            Task { @MainActor in
                DictationSignal.post(ListeningSession.shared.state.active ? DictationSignal.sessionOn : DictationSignal.sessionOff)
            }
        }
        audio.onLost.append { [weak self] in
            guard let self, self.isLive else { return }
            self.stop()
            self.onEnded?()
        }
    }

    var isLive: Bool { state.isLive() }
    var isRecording: Bool { state.recordingSeq != nil }

    // MARK: Session

    static func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Starts (or restarts with a new length) the session. Needs the app in front (iOS rule).
    func start(length: ListeningState.Length) throws {
        if sinkID == nil {
            do {
                try audio.acquire(.session)
                let capture = capture
                sinkID = audio.addSink { [weak self] buffer in
                    guard let level = capture.append(buffer) else { return }
                    Task { @MainActor in self?.onLevel?(level) }
                }
            } catch {
                // Simulator without a mic in the test lane: the test audio stands in for it.
                guard testAudio != nil else { throw error }
                NSLog("CallScribe: no microphone, using the test audio")
            }
        }
        let now = Date()
        var next = ListeningState(active: true, length: length, startedAt: now, endsAt: length.seconds.map { now.addingTimeInterval($0) })
        next.notetakerRecording = state.notetakerRecording
        write(next)
        scheduleEnd()
        NSLog("CallScribe: listening session on (\(length.rawValue))")
    }

    /// Ends the session: mic off (unless a note records), orange dot gone.
    func stop() {
        endTimer?.invalidate()
        endTimer = nil
        capture.close()
        if let sinkID { audio.removeSink(sinkID) }
        sinkID = nil
        audio.release(.session)
        write(ListeningState(length: state.length, notetakerRecording: state.notetakerRecording))
        NSLog("CallScribe: listening session off")
    }

    /// AudioCoordinator's Notetaker flag, shown by the keyboard.
    func setNotetakerRecording(_ on: Bool) {
        var next = state
        next.notetakerRecording = on
        write(next)
    }

    // MARK: Dictation

    /// Opens a dictation: from now on mic samples are kept (16 kHz mono).
    func beginDictation(seq: Int) throws {
        guard isLive else { throw KitError("The listening session is not on") }
        if state.notetakerRecording { throw KitError("Notetaker is recording") }
        if sinkID != nil { capture.open(format: audio.inputFormat) }
        testAudio?.begin { [weak self] level in self?.onLevel?(level) }
        var next = state
        next.recordingSeq = seq
        write(next)
    }

    /// Closes the dictation and returns its samples.
    func endDictation() -> [Float] {
        var samples = capture.close()
        if let testAudio { samples = testAudio.end() }
        var next = state
        next.recordingSeq = nil
        write(next)
        return samples
    }

    func cancelDictation() { _ = endDictation() }

    // MARK: Internals

    private func scheduleEnd() {
        endTimer?.invalidate()
        guard let endsAt = state.endsAt else { return }
        endTimer = Timer.scheduledTimer(withTimeInterval: max(0, endsAt.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.lengthReached() }
        }
    }

    /// The chosen length ran out. Mid-dictation: let the dictation finish, then end.
    private func lengthReached() {
        guard state.active else { return }
        if isRecording {
            endTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.lengthReached() }
            }
            return
        }
        NSLog("CallScribe: listening session reached its length")
        stop()
        onEnded?()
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
    private var format: AVAudioFormat?
    private var samples: [Float] = []

    func open(format: AVAudioFormat) {
        lock.lock()
        converter = Audio16k.Converter(from: format)
        self.format = format
        samples = []
        samples.reserveCapacity(16000 * 60)
        lock.unlock()
    }

    /// Keeps the buffer when a dictation is open; returns its level then, else nil.
    func append(_ buffer: AVAudioPCMBuffer) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        guard converter != nil else { return nil }
        if !buffer.format.isEqual(format) {
            // The mic's format changed mid-dictation (route change): keep what the old resampler
            // holds and go on with one made for the new format.
            if let tail = try? converter?.flush() { samples += tail }
            converter = Audio16k.Converter(from: buffer.format)
            format = buffer.format
        }
        guard let converted = try? converter?.convert(buffer) else { return nil }
        samples += converted
        return converted.withUnsafeBufferPointer { Audio16k.level($0) }
    }

    @discardableResult
    func close() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        if let converter, let tail = try? converter.flush() { samples += tail }
        converter = nil
        format = nil
        let result = samples
        samples = []
        return result
    }
}

/// Debug-only test lane: `-dictationTestAudio <wav>` makes every dictation return that file's
/// speech (and plays its levels as the wave), so the keyboard-to-app link is tested end to end
/// on a simulator with no one talking. Not in Release builds.
@MainActor
final class TestAudio {
    let samples: [Float]
    private var timer: Timer?

    init(samples: [Float]) { self.samples = samples }

    static func fromLaunchArguments() -> TestAudio? {
        #if DEBUG
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "-dictationTestAudio"), i + 1 < args.count else { return nil }
        let path = args[i + 1] == "bundled" ? Bundle.main.path(forResource: "selftest", ofType: "wav") : args[i + 1]
        guard let path, let samples = try? Audio16k.samples(of: URL(fileURLWithPath: path)) else {
            NSLog("CallScribe: test audio not readable")
            return nil
        }
        NSLog("CallScribe: test audio on (\(samples.count) samples)")
        return TestAudio(samples: samples)
        #else
        return nil
        #endif
    }

    func begin(onLevel: @escaping (Float) -> Void) {
        var offset = 0
        let samples = samples
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            let end = min(samples.count, offset + 800)
            let level: Float = offset < end ? samples[offset..<end].withUnsafeBufferPointer { Audio16k.level($0) } : 0
            offset = end
            MainActor.assumeIsolated { onLevel(level) }
        }
    }

    func end() -> [Float] {
        timer?.invalidate()
        timer = nil
        return samples
    }
}
