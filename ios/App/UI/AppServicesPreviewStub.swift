// Stand-in for the keyboard builder's AppServices and AudioCoordinator (ios/kb owns the real
// ones, ios/App/AppServices.swift and ios/App/AudioCoordinator.swift). Compiled ONLY when the
// build passes PREVIEW (SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG PREVIEW" on the xcodebuild
// line) so the screens build and run before those files land. Delete once they are in.
#if DEBUG && PREVIEW
import AVFoundation
import CallScribeEngine
import CallScribeKit
import Foundation

enum SessionLength: String, CaseIterable {
    case fiveMinutes, fifteenMinutes, oneHour, always
}

@MainActor
final class AppServices: ObservableObject {
    static let shared = AppServices()

    @Published var sessionOn = false
    @Published var sessionEndsAt: Date?
    private let session = ListeningSession.shared
    private var poll: Timer?

    func start() {
        DictationService.shared.activate()
        refresh()
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func handle(url: URL) {
        guard url.host == "session", url.path == "/start" else { return }
        let raw = AppGroup.defaults.string(forKey: "sessionLength") ?? SessionLength.fifteenMinutes.rawValue
        startSession(length: SessionLength(rawValue: raw) ?? .fifteenMinutes)
    }

    func startSession(length: SessionLength) {
        AppGroup.defaults.set(length.rawValue, forKey: "sessionLength")
        Task {
            guard await ListeningSession.requestMicrophone() else { return }
            try? session.start(length: ListeningState.Length(rawValue: length.rawValue) ?? .fifteenMinutes)
            refresh()
        }
    }

    func stopSession() {
        session.stop()
        refresh()
    }

    private func refresh() {
        if sessionOn != session.isLive { sessionOn = session.isLive }
        let ends = session.isLive ? session.state.endsAt : nil
        if sessionEndsAt != ends { sessionEndsAt = ends }
    }
}

/// Single owner of the mic for the Notetaker in this stand-in: an AVAudioEngine tap converted to
/// 16 kHz mono.
final class AudioCoordinator: @unchecked Sendable {
    static let shared = AudioCoordinator()
    private let engine = AVAudioEngine()
    private var running = false

    func beginNotetaker(onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        guard !running else { throw KitError("Notetaker is already recording") }
        if MainActor.assumeIsolated({ ListeningSession.shared.isRecording }) { throw KitError("A dictation is running. Try again when it ends.") }
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth])
        try audio.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let converter = Audio16k.Converter(from: format)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            if let samples = try? converter.convert(buffer), !samples.isEmpty { onSamples(samples) }
        }
        engine.prepare()
        try engine.start()
        running = true
    }

    func endNotetaker() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        if !MainActor.assumeIsolated({ ListeningSession.shared.isLive }) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
#endif
