import Foundation

/// The keyboard panel's state and its mic gestures (IOS-04), kept free of UIKit so it is tested
/// on the Mac. The keyboard view renders `phase` and runs the returned actions.
///
/// Mic key: a short tap starts a dictation that stays open (tap mode: tap the mic or ✓ to type,
/// ✕ to drop it); holding it past `holdThreshold` is hold-to-talk (release types).
public struct KeyboardPanel: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Session on, ready to record.
        case ready
        /// No listening session: a mic tap opens the app to start one.
        case noSession
        /// The keyboard has no Full Access, so it cannot reach the app's shared folder.
        case needsFullAccess
        /// A Notetaker recording holds the microphone.
        case notetakerRecording
        /// Recording; `holding` while the mic key is held (hold-to-talk).
        case listening(seq: Int, holding: Bool)
        /// Stop sent, waiting for the text.
        case transcribing(seq: Int)
    }

    public enum Action: Equatable, Sendable {
        case openAppToStartSession
        case start(mode: DictationMode)
        case stop
        case cancel
    }

    public static let holdThreshold: TimeInterval = 0.35

    public private(set) var phase: Phase
    /// Shown under the wave for a few seconds: "Nothing heard", an error, "Copied: ...".
    public var message: String?
    private var pressedAt: Date?
    private var pressStarted = false

    public init(phase: Phase = .ready) { self.phase = phase }

    /// The phase when nothing is being recorded, from the shared state.
    public static func restingPhase(state: ListeningState, fullAccess: Bool, now: Date = Date()) -> Phase {
        if !fullAccess { return .needsFullAccess }
        if state.notetakerRecording { return .notetakerRecording }
        return state.isLive(at: now) ? .ready : .noSession
    }

    public var isRecording: Bool {
        if case .listening = phase { return true }
        return false
    }

    public var recordingSeq: Int? {
        switch phase {
        case .listening(let seq, _), .transcribing(let seq): return seq
        default: return nil
        }
    }

    /// The shared state changed (session on or off, Notetaker started). Never interrupts a dictation.
    public mutating func refresh(state: ListeningState, fullAccess: Bool, now: Date = Date()) {
        switch phase {
        case .listening, .transcribing:
            // The session ended under us (length reached, mic lost): the dictation is gone.
            if !state.isLive(at: now) && state.recordingSeq == nil, case .listening = phase {
                phase = Self.restingPhase(state: state, fullAccess: fullAccess, now: now)
                message = "The listening session ended"
            }
        default:
            phase = Self.restingPhase(state: state, fullAccess: fullAccess, now: now)
        }
    }

    // MARK: Mic key

    /// Finger down on the mic key.
    public mutating func micDown(at now: Date = Date()) -> Action? {
        pressedAt = now
        pressStarted = false
        switch phase {
        case .ready:
            pressStarted = true
            message = nil
            return .start(mode: .hold)
        case .noSession:
            return .openAppToStartSession
        default:
            return nil
        }
    }

    /// The link answered a start with its seq.
    public mutating func started(seq: Int) {
        phase = .listening(seq: seq, holding: pressedAt != nil)
    }

    /// Finger up on the mic key.
    public mutating func micUp(at now: Date = Date()) -> Action? {
        defer { pressedAt = nil; pressStarted = false }
        guard case .listening(let seq, _) = phase else { return nil }
        let held = pressedAt.map { now.timeIntervalSince($0) } ?? 0
        if pressStarted && held < Self.holdThreshold {
            // A tap that started recording: stay open until the next tap or ✓.
            phase = .listening(seq: seq, holding: false)
            return nil
        }
        // Released after holding, or a second tap: type it.
        phase = .transcribing(seq: seq)
        return .stop
    }

    /// ✓: stop and type.
    public mutating func done() -> Action? {
        guard case .listening(let seq, _) = phase else { return nil }
        phase = .transcribing(seq: seq)
        return .stop
    }

    /// ✕: drop the recording.
    public mutating func cancel(state: ListeningState, fullAccess: Bool, now: Date = Date()) -> Action? {
        guard isRecording else { return nil }
        phase = Self.restingPhase(state: state, fullAccess: fullAccess, now: now)
        return .cancel
    }

    /// The text (or an error) for the open dictation arrived.
    public mutating func finished(_ result: LinkResult, state: ListeningState, fullAccess: Bool, now: Date = Date()) {
        phase = Self.restingPhase(state: state, fullAccess: fullAccess, now: now)
        switch result.outcome {
        case .typed, .copiedOnly: message = nil
        case .nothingHeard: message = "Nothing heard"
        case .failed: message = result.error ?? "Could not turn that into text"
        }
    }

    // MARK: Labels

    /// The centre label of the top bar.
    public var title: String {
        switch phase {
        case .ready: return "Hold or tap"
        case .noSession: return "Tap to start"
        case .needsFullAccess: return "Full Access needed"
        case .notetakerRecording: return "Notetaker is recording"
        case .listening: return "Listening"
        case .transcribing: return "Typing…"
        }
    }

    /// The compact keyboard's top-bar status (IOS-09): short enough for one line beside the
    /// session label. A message ("Nothing heard", an error) shows here while not recording.
    public var status: String {
        switch phase {
        case .listening(_, let holding): return holding ? "Release to type" : "Tap ✓ to type"
        case .transcribing: return "Typing…"
        default: break
        }
        if let message { return message }
        switch phase {
        case .ready: return "Tap or hold"
        case .noSession: return "Tap the mic to start"
        case .needsFullAccess: return "Allow Full Access in Settings"
        case .notetakerRecording: return "Notetaker is recording"
        case .listening, .transcribing: return ""
        }
    }

    /// The line under the mic when not recording.
    public var hint: String {
        if let message { return message }
        switch phase {
        case .ready: return "Tap to talk, tap again to type. Or hold."
        case .noSession: return "Opens HyprVox once to start a listening session"
        case .needsFullAccess: return "Settings > General > Keyboard > Keyboards > HyprVox > Allow Full Access"
        case .notetakerRecording: return "Stop the note in HyprVox to dictate"
        case .listening: return "Listening"
        case .transcribing: return "Typing…"
        }
    }
}
