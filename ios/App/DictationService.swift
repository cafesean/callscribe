import CallScribeEngine
import CallScribeKit
import Foundation
import UIKit

/// The app's side of a keyboard dictation (IOS-05): hears start, stop and cancel from the
/// keyboard, records through the listening session, transcribes with the active model, hands the
/// text back and writes the history entry with what the keyboard did with it. The single writer
/// of the link's levels.json and result.json, and of keyboard dictations in History.
@MainActor
final class DictationService {
    static let shared = DictationService()

    /// How long the keyboard has to say it typed the text before the app copies it instead.
    static let ackTimeout: TimeInterval = 4

    let models = ModelStore()
    let history = HistoryStore()
    private let link = AppLinkServer()
    private let session = ListeningSession.shared
    private let engine = TranscribeEngine.shared
    private var openSeq: Int?
    private var levels: [Float] = []
    private var pending: [Int: (entry: DictationEntry, timer: Timer)] = [:]
    private var activated = false

    private init() {}

    /// Old entry point; AppServices.start() is the one the app calls.
    func activate() { AppServices.shared.start() }

    /// Starts listening to the keyboard (once).
    func activateLink() {
        guard !activated else { return }
        activated = true
        link.onRequest { request in
            Task { @MainActor in DictationService.shared.handle(request) }
        }
        link.onAck { ack in
            Task { @MainActor in DictationService.shared.handle(ack) }
        }
        session.onLevel = { [weak self] level in self?.publish(level: level) }
        // Load the model in the background so the first dictation does not wait for it.
        Task { try? await self.loadActiveModel() }
    }

    func handle(_ request: LinkRequest) {
        NSLog("CallScribe: keyboard \(request.command.rawValue) seq \(request.seq)")
        switch request.command {
        case .start:
            do {
                if AudioCoordinator.shared.notetakerRecording { throw KitError("Notetaker is recording") }
                try session.beginDictation(seq: request.seq)
                openSeq = request.seq
                levels = []
            } catch {
                finish(LinkResult(seq: request.seq, text: "", outcome: .failed, seconds: 0, error: error.localizedDescription), save: false)
            }
        case .stop:
            guard let seq = openSeq else { return }
            openSeq = nil
            let samples = session.endDictation()
            Task { await self.transcribe(samples, seq: seq) }
        case .cancel:
            guard openSeq != nil else { return }
            openSeq = nil
            session.cancelDictation()
        }
    }

    /// The keyboard typed the text (or could only copy it): now it goes in History.
    func handle(_ ack: LinkAck) {
        guard let item = pending.removeValue(forKey: ack.seq) else { return }
        item.timer.invalidate()
        var entry = item.entry
        entry.outcome = ack.outcome
        save(entry)
    }

    /// The model file the next transcription uses (IOS-02: the picked model).
    func loadActiveModel() async throws {
        let entry = models.activeEntry
        let url = models.localURL(for: entry)
        guard FileManager.default.fileExists(atPath: url.path) else { throw KitError("\(entry.name) is not downloaded yet") }
        try await engine.load(modelAt: url)
    }

    private func transcribe(_ samples: [Float], seq: Int) async {
        let seconds = Double(samples.count) / TranscribeEngine.sampleRate
        do {
            try await loadActiveModel()
            let text = try await engine.text(samples).trimmingCharacters(in: .whitespacesAndNewlines)
            NSLog("CallScribe: dictation seq \(seq) done, \(text.count) characters")
            finish(LinkResult(seq: seq, text: text, outcome: text.isEmpty ? .nothingHeard : .typed, seconds: seconds), save: true)
        } catch {
            finish(LinkResult(seq: seq, text: "", outcome: .failed, seconds: seconds, error: error.localizedDescription), save: true)
        }
    }

    private func finish(_ result: LinkResult, save: Bool) {
        do { try link.publish(result: result) } catch { NSLog("CallScribe: result publish failed: \(error.localizedDescription)") }
        guard save else { return }
        let entry = DictationEntry(date: result.date, text: result.text, seconds: result.seconds, outcome: result.outcome)
        guard result.outcome == .typed else { return self.save(entry) }
        // Wait for the keyboard to say it typed it; if it does not (keyboard gone), copy the text.
        let seq = result.seq
        let timer = Timer.scheduledTimer(withTimeInterval: Self.ackTimeout, repeats: false) { _ in
            MainActor.assumeIsolated { DictationService.shared.ackTimedOut(seq) }
        }
        pending[seq] = (entry, timer)
    }

    private func ackTimedOut(_ seq: Int) {
        guard var entry = pending.removeValue(forKey: seq)?.entry else { return }
        UIPasteboard.general.string = entry.text
        entry.outcome = .copiedOnly
        NSLog("CallScribe: keyboard did not type seq \(seq), copied instead")
        save(entry)
    }

    private func save(_ entry: DictationEntry) {
        do {
            try history.append(entry)
            link.publishHistoryChanged()
        } catch {
            NSLog("CallScribe: history append failed: \(error.localizedDescription)") // never the text
        }
    }

    private func publish(level: Float) {
        guard let seq = openSeq else { return }
        levels.append(level)
        if levels.count > 40 { levels.removeFirst(levels.count - 40) }
        try? link.publish(levels: LinkLevels(seq: seq, levels: levels))
    }
}
