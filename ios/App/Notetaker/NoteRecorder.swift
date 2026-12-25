import AVFoundation
import CallScribeEngine
import CallScribeKit
import Foundation

/// The Notetaker (IOS-07): records the phone mic through AudioCoordinator (keeps going with the
/// screen off: background audio), then transcribes with the active model, piece by piece, and
/// keeps the note in NoteStore.
@MainActor
final class NoteRecorder: ObservableObject {
    static let shared = NoteRecorder()

    struct Recording: Equatable {
        let noteID: UUID
        let startedAt: Date
    }

    @Published private(set) var recording: Recording?
    /// The last levels for the wave, 0...1, oldest first.
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: NoteRecorder.waveBars)
    @Published private(set) var notes: [Note] = []
    /// Transcription progress per note, 0...1.
    @Published private(set) var transcribing: [UUID: Double] = [:]
    @Published var message: String?

    /// 44 bars, as the mocked wave (iphone-device-size.html rec.wave).
    static let waveBars = 44
    let store: NoteStore
    private var spool: AudioSpool?
    private var queue: [UUID] = []
    private var worker: Task<Void, Never>?

    init(store: NoteStore = NoteStore()) {
        self.store = store
        reload()
    }

    var isRecording: Bool { recording != nil }

    func reload() { notes = store.all() }

    // MARK: Record

    func start() async {
        guard recording == nil else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Microphone access is off. Turn it on in Settings > HyprVox > Microphone."
            return
        }
        let now = Date()
        let note = Note(title: NoteStore.defaultTitle(now), date: now, status: .recording)
        do {
            try store.save(note)
            let spool = try AudioSpool(url: store.audioURL(for: note.id))
            try AudioCoordinator.shared.beginNotetaker(onSamples: { [weak self] samples in
                spool.append(samples)
                let level = NoteRecorder.waveLevel(samples)
                Task { @MainActor in self?.push(level) }
            })
            self.spool = spool
            levels = Array(repeating: 0, count: Self.waveBars)
            recording = Recording(noteID: note.id, startedAt: now)
        } catch {
            try? store.delete(note.id)
            message = error.localizedDescription
        }
        reload()
    }

    /// Stops the mic and starts the transcript. Returns the note's id.
    @discardableResult
    func stop() -> UUID? {
        guard let current = recording else { return nil }
        AudioCoordinator.shared.endNotetaker()
        let seconds = spool?.seconds ?? Date().timeIntervalSince(current.startedAt)
        spool?.close()
        spool = nil
        recording = nil
        try? store.update(current.noteID) {
            $0.seconds = seconds
            $0.status = .transcribing
        }
        reload()
        enqueue(current.noteID)
        return current.noteID
    }

    /// Loudness for the wave, 0...1: RMS on a dB scale from -60 dB, so speech across a table moves it.
    nonisolated static func waveLevel(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        let db = 20 * log10(max((sum / Float(samples.count)).squareRoot(), 1e-7))
        return min(1, max(0, (db + 60) / 50))
    }

    private func push(_ level: Float) {
        guard recording != nil else { return }
        levels.removeFirst()
        levels.append(level)
    }

    // MARK: Transcribe

    /// After a relaunch: a note whose recording was cut off (the app was closed) is transcribed
    /// from what was recorded; a transcript that was running is run again.
    func resumePending() {
        for note in store.all() where note.status == .recording || note.status == .transcribing {
            if note.status == .recording, note.id != recording?.noteID {
                let seconds = Double(AudioSpool.sampleCount(store.audioURL(for: note.id))) / Double(AudioSpool.sampleRate)
                try? store.update(note.id) {
                    $0.seconds = seconds
                    $0.status = .transcribing
                }
                enqueue(note.id)
            } else if note.status == .transcribing {
                enqueue(note.id)
            }
        }
        reload()
    }

    /// Runs the transcript again (a failed note, or after picking another model).
    func retry(_ id: UUID) {
        try? store.update(id) {
            $0.status = .transcribing
            $0.error = nil
        }
        reload()
        enqueue(id)
    }

    /// Makes a note from samples already recorded (used by the debug proof launch).
    func addNote(samples: [Float], title: String) throws -> UUID {
        let note = Note(title: title, date: Date(), seconds: Double(samples.count) / Double(AudioSpool.sampleRate), status: .transcribing)
        try store.save(note)
        let spool = try AudioSpool(url: store.audioURL(for: note.id))
        spool.append(samples)
        spool.close()
        reload()
        enqueue(note.id)
        return note.id
    }

    func delete(_ id: UUID) {
        guard recording?.noteID != id else { return }
        queue.removeAll { $0 == id }
        try? store.delete(id)
        reload()
    }

    func save(_ id: UUID, title: String? = nil, thoughts: String? = nil) {
        try? store.update(id) {
            if let title { $0.title = title }
            if let thoughts { $0.thoughts = thoughts }
        }
        reload()
    }

    private func enqueue(_ id: UUID) {
        if !queue.contains(id) { queue.append(id) }
        transcribing[id] = transcribing[id] ?? 0
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let next = self.queue.first {
                await self.transcribe(next)
                self.queue.removeAll { $0 == next }
            }
            self?.worker = nil
        }
    }

    private func transcribe(_ id: UUID) async {
        let library = ModelLibrary.shared
        let modelURL = ActiveModel.url(store: library.store)
        let modelName = library.activeName
        let audio = store.audioURL(for: id)
        defer { transcribing[id] = nil }
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            fail(id, "No speech model on this iPhone yet. Download one in Settings > Speech model, then tap Try again.")
            return
        }
        do {
            let engine = TranscribeEngine.shared
            try await engine.load(modelAt: modelURL)
            let rate = AudioSpool.sampleRate
            let count = AudioSpool.sampleCount(audio)
            var offset = 0
            var parts: [String] = []
            // Pieces of up to 30 s, cut at a quiet moment.
            while offset < count {
                let end = min(count, offset + 30 * rate)
                let window = await Task.detached { AudioSpool.read(audio, offset ..< end) }.value
                let length = AudioChunks.cut(in: window, sampleRate: rate, isLast: end == count)
                let text = try await engine.text(Array(window.prefix(length)))
                if !text.isEmpty { parts.append(text) }
                offset += length
                transcribing[id] = Double(offset) / Double(max(1, count))
                if store.note(id) == nil { return } // deleted meanwhile
            }
            try store.update(id) {
                $0.transcript = parts.joined(separator: " ")
                $0.status = .ready
                $0.error = nil
                $0.modelName = modelName
            }
        } catch {
            fail(id, error.localizedDescription)
        }
        reload()
    }

    private func fail(_ id: UUID, _ text: String) {
        try? store.update(id) {
            $0.status = .failed
            $0.error = text
        }
        reload()
    }
}
