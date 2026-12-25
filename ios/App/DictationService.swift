import CallScribeEngine
import CallScribeKit
import Foundation

/// The app's side of a keyboard dictation (IOS-05): hears start, stop and cancel from the
/// keyboard, records through the listening session, transcribes with the active model, saves the
/// history entry and hands the text back. The single writer of the history file and of the
/// link's levels.json and result.json.
@MainActor
final class DictationService {
    static let shared = DictationService()

    let models = ModelStore()
    let history = HistoryStore()
    private let link = AppLinkServer()
    private let session = ListeningSession.shared
    private let engine = TranscribeEngine.shared
    private var openSeq: Int?
    private var openedAt: Date?
    private var levels: [Float] = []

    private init() {}

    func activate() {
        link.onRequest { request in
            Task { @MainActor in DictationService.shared.handle(request) }
        }
        session.onLevel = { [weak self] level in self?.publish(level: level) }
        // Load the model in the background so the first dictation does not wait for it.
        Task { try? await self.loadActiveModel() }
    }

    func handle(_ request: LinkRequest) {
        switch request.command {
        case .start:
            do {
                try session.beginDictation(seq: request.seq)
                openSeq = request.seq
                openedAt = Date()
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
            let text = try await engine.text(samples)
            // The keyboard inserts the text it gets; when it cannot, it shows it to copy.
            finish(LinkResult(seq: seq, text: text, outcome: text.isEmpty ? .nothingHeard : .typed, seconds: seconds), save: true)
        } catch {
            finish(LinkResult(seq: seq, text: "", outcome: .failed, seconds: seconds, error: error.localizedDescription), save: true)
        }
    }

    private func finish(_ result: LinkResult, save: Bool) {
        if save {
            do {
                try history.append(DictationEntry(date: result.date, text: result.text, seconds: result.seconds, outcome: result.outcome))
            } catch {
                NSLog("CallScribe: history append failed: \(error.localizedDescription)") // never the text
            }
        }
        do { try link.publish(result: result) } catch { NSLog("CallScribe: result publish failed: \(error.localizedDescription)") }
    }

    private func publish(level: Float) {
        guard let seq = openSeq else { return }
        levels.append(level)
        if levels.count > 40 { levels.removeFirst(levels.count - 40) }
        try? link.publish(levels: LinkLevels(seq: seq, levels: levels))
    }
}
