import AVFoundation
import CallScribeEngine
import CallScribeKit
import Foundation

/// The single owner of AVAudioSession and of the one AVAudioEngine input tap. The listening
/// session (keyboard dictation) and the Notetaker both take the microphone through it, so the
/// category, activation, interruptions and media resets are handled in one place.
///
/// Rule: a Notetaker recording and a dictation never run at once. beginNotetaker fails with a
/// plain message while a dictation is open, and a keyboard start is refused while a note records
/// (the keyboard shows "Notetaker is recording" from ListeningState.notetakerRecording).
@MainActor
final class AudioCoordinator {
    static let shared = AudioCoordinator()

    enum Owner: Hashable { case session, notetaker }

    /// A Notetaker capture: samples arrive 16 kHz mono Float on an audio thread.
    struct NotetakerCapture {
        static let sampleRate = 16_000.0
        let startedAt: Date
    }

    /// Made fresh whenever the mic is taken from idle or the media services reset: an engine kept
    /// across an audio session deactivation can hold the old hardware format, and its tap then
    /// fails (or the converter gets buffers of a format it was not made for).
    private var engine = AVAudioEngine()
    /// True once `engine.inputNode` was touched. Reading inputNode makes the engine's AURemoteIO,
    /// so an engine nobody used is dropped without touching it (see acquire).
    private var engineUsed = false
    private let sinks = SinkList()
    private var owners: Set<Owner> = []
    private var notetakerSinkID: UUID?
    private var notetakerConverter: NotetakerConverter?
    private var observers: [NSObjectProtocol] = []

    /// Interruption began (a call, Siri): open recordings are dropped by their owners.
    var onInterruptionBegan: [() -> Void] = []
    /// The mic could not be got back after an interruption or reset; every owner is released.
    var onLost: [() -> Void] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated { self?.interrupted(raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart(freshEngine: true) }
        })
        // A route or hardware format change (AirPods, a call, another app's audio) stops the engine
        // and leaves the tap on the old format: without this the mic went dead until the session
        // was turned off and on (seen on the simulator by switching its audio input).
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            let changed = note.object as AnyObject?
            MainActor.assumeIsolated {
                guard let self, changed === self.engine else { return }
                NSLog("CallScribe: audio configuration changed, restarting the mic")
                self.restart(freshEngine: true)
            }
        })
    }

    var isRunning: Bool { engine.isRunning }
    var notetakerRecording: Bool { owners.contains(.notetaker) }

    /// The input format of the mic (valid once acquired).
    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    // MARK: Owners

    /// Takes the mic for an owner: session category playAndRecord, engine running.
    /// Needs the app in front the first time (iOS starts input only from the foreground).
    func acquire(_ owner: Owner) throws {
        if owners.isEmpty || !engine.isRunning {
            // A stopped engine can hold the format of an old route; installTap on it raises an
            // Objective-C exception that Swift cannot catch (TF build 2 crash, Notetaker start
            // with the listening session open). Always start from a fresh engine.
            //
            // Order matters (sim crash, AURemoteIO "RPC timeout. Apparently deadlocked"): the
            // session is set to playAndRecord and made active BEFORE any engine makes its IO unit.
            // Reading inputNode of the launch-time engine made an AURemoteIO against the idle
            // session (err -10851, 0 Hz), which started the default output; activating input then
            // rebuilt that device under it and the next AURemoteIO deadlocked on the main thread.
            dropEngine()
            try activateSession()
            engine = AVAudioEngine()
            try startEngine()
        }
        owners.insert(owner)
    }

    /// Gives the mic back; the last owner stops the engine (orange dot gone).
    func release(_ owner: Owner) {
        owners.remove(owner)
        guard owners.isEmpty else { return }
        dropEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Gets every buffer of the mic (audio thread) until removed.
    @discardableResult
    func addSink(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> UUID { sinks.add(sink) }
    func removeSink(_ id: UUID) { sinks.remove(id) }

    // MARK: Notetaker

    /// Starts a Notetaker capture. `onSamples` gets 16 kHz mono Float on an audio thread.
    func beginNotetaker(onSamples: @escaping @Sendable ([Float]) -> Void) throws -> NotetakerCapture {
        if ListeningSession.shared.isRecording {
            throw KitError("A dictation is running. Finish it, then start the note.")
        }
        if notetakerRecording { throw KitError("A note is already recording.") }
        try acquire(.notetaker)
        let converter = NotetakerConverter(format: inputFormat, onSamples: onSamples)
        notetakerConverter = converter
        notetakerSinkID = addSink { buffer in converter.append(buffer) }
        ListeningSession.shared.setNotetakerRecording(true)
        DictationSignal.post(DictationSignal.began)
        return NotetakerCapture(startedAt: Date())
    }

    /// Ends the Notetaker capture (the converter's tail is delivered before this returns).
    func endNotetaker() {
        guard notetakerRecording else { return }
        if let id = notetakerSinkID { removeSink(id) }
        notetakerSinkID = nil
        notetakerConverter?.flush()
        notetakerConverter = nil
        release(.notetaker)
        ListeningSession.shared.setNotetakerRecording(false)
        DictationSignal.post(DictationSignal.ended)
    }

    // MARK: Internals

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)
    }

    /// Stops the engine and removes its tap, without making an IO unit for an engine never used.
    private func dropEngine() {
        guard engineUsed else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engineUsed = false
    }

    private func startEngine() throws {
        if engine.isRunning { return }
        engineUsed = true
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let route = AVAudioSession.sharedInstance().currentRoute.inputs.map { "\($0.portType.rawValue)" }.joined(separator: ",")
        NSLog("CallScribe: mic start, input \(route.isEmpty ? "none" : route), \(Int(format.sampleRate)) Hz \(format.channelCount) ch, hardware \(Int(input.inputFormat(forBus: 0).sampleRate)) Hz")
        guard format.sampleRate > 0, format.channelCount > 0 else { throw KitError("No microphone input") }
        // installTap raises (uncatchable) when the tap format does not match the hardware input.
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate == format.sampleRate else {
            throw KitError("The microphone changed. Try again.")
        }
        input.removeTap(onBus: 0)
        let sinks = sinks
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 20), format: format) { buffer, _ in
            sinks.send(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    private func restart(freshEngine: Bool) {
        guard !owners.isEmpty else { return }
        if freshEngine { dropEngine() } else { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        do {
            try activateSession()
            if freshEngine { engine = AVAudioEngine() }
            try startEngine()
        } catch {
            NSLog("CallScribe: audio restart failed: \(error.localizedDescription)")
            lost()
        }
    }

    private func interrupted(_ type: AVAudioSession.InterruptionType?) {
        switch type {
        case .began:
            for handler in onInterruptionBegan { handler() }
        case .ended:
            guard !owners.isEmpty else { return }
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try startEngine()
            } catch {
                NSLog("CallScribe: resume after interruption failed: \(error.localizedDescription)")
                lost()
            }
        default:
            break
        }
    }

    private func lost() {
        if notetakerRecording { endNotetaker() }
        owners.removeAll()
        release(.session)
        for handler in onLost { handler() }
    }
}

/// The tap's listeners. Called on the audio thread.
final class SinkList: @unchecked Sendable {
    private let lock = NSLock()
    private var sinks: [UUID: @Sendable (AVAudioPCMBuffer) -> Void] = [:]

    func add(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        sinks[id] = sink
        lock.unlock()
        return id
    }

    func remove(_ id: UUID) {
        lock.lock()
        sinks[id] = nil
        lock.unlock()
    }

    func send(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let list = Array(sinks.values)
        lock.unlock()
        for sink in list { sink(buffer) }
    }
}

/// Converts Notetaker buffers to 16 kHz mono and hands them on.
final class NotetakerConverter: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: Audio16k.Converter?
    private var format: AVAudioFormat
    private let onSamples: @Sendable ([Float]) -> Void

    init(format: AVAudioFormat, onSamples: @escaping @Sendable ([Float]) -> Void) {
        self.converter = Audio16k.Converter(from: format)
        self.format = format
        self.onSamples = onSamples
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        var samples: [Float] = []
        if converter != nil, !buffer.format.isEqual(format) {
            // The mic's format changed (route change): finish the old resampler, start a new one.
            samples += (try? converter?.flush()) ?? []
            converter = Audio16k.Converter(from: buffer.format)
            format = buffer.format
        }
        samples += (try? converter?.convert(buffer)) ?? []
        lock.unlock()
        if !samples.isEmpty { onSamples(samples) }
    }

    func flush() {
        lock.lock()
        let tail = try? converter?.flush()
        converter = nil
        lock.unlock()
        if let tail, !tail.isEmpty { onSamples(tail) }
    }
}
