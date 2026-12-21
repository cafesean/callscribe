import Foundation
import WhisperKit

struct TranscriptLine {
    var speaker: String
    var start: TimeInterval
    var end: TimeInterval
    var text: String
}

/// Local transcription with WhisperKit. The model is downloaded once into Application Support.
actor Transcriber {
    static let shared = Transcriber()

    /// Peak below this is treated as silence, so Whisper is not asked to invent words.
    private let silencePeak: Float = 0.0005

    private var kit: WhisperKit?
    private var loadedModel: String?

    private func whisper(model: String, log: @Sendable (String) -> Void) async throws -> WhisperKit {
        if let kit, loadedModel == model { return kit }
        try FileManager.default.createDirectory(at: Paths.models, withIntermediateDirectories: true)
        if !model.isEmpty {
            do {
                log("loading model \(model) (first run downloads it)")
                let loaded = try await WhisperKit(WhisperKitConfig(
                    model: model, downloadBase: Paths.models, verbose: false, logLevel: .error,
                    prewarm: true, load: true, download: true
                ))
                kit = loaded
                loadedModel = model
                return loaded
            } catch {
                log("model \(model) failed: \(error.localizedDescription); falling back to the default model")
            }
        }
        let loaded = try await WhisperKit(WhisperKitConfig(
            downloadBase: Paths.models, verbose: false, logLevel: .error, prewarm: true, load: true, download: true
        ))
        kit = loaded
        loadedModel = model
        return loaded
    }

    func transcribe(folder: URL, meta: SessionMeta, log: @escaping @Sendable (String) -> Void) async throws -> [TranscriptLine] {
        let whisper = try await whisper(model: Prefs.model, log: log)
        let language = Prefs.language
        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: language.isEmpty ? nil : language,
            detectLanguage: language.isEmpty,
            skipSpecialTokens: true,
            chunkingStrategy: .vad
        )

        var lines: [TranscriptLine] = []
        func run(_ file: String, speaker: String, offset: TimeInterval, peak: Float) async throws {
            let url = folder.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            guard peak >= silencePeak else {
                log("\(file): silent (peak \(peak)), skipped")
                return
            }
            log("transcribing \(file) as \(speaker)")
            let results = try await whisper.transcribe(audioPath: url.path, decodeOptions: options)
            for segment in results.flatMap(\.segments) {
                let text = Self.clean(segment.text)
                guard !text.isEmpty else { continue }
                lines.append(TranscriptLine(
                    speaker: speaker,
                    start: offset + TimeInterval(segment.start),
                    end: offset + TimeInterval(segment.end),
                    text: text
                ))
            }
        }

        if let callStart = meta.callStart {
            try await run(meta.callFile, speaker: meta.theirName, offset: callStart.timeIntervalSince(meta.started), peak: meta.callPeak)
        }
        for segment in meta.micSegments {
            try await run(segment.file, speaker: meta.myName, offset: segment.start.timeIntervalSince(meta.started), peak: segment.peak)
        }
        return lines.sorted { $0.start < $1.start }
    }

    static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let noise = ["[BLANK_AUDIO]", "(silence)", "[silence]", "[Music]", "(music)"]
        if noise.contains(where: { text.caseInsensitiveCompare($0) == .orderedSame }) { return "" }
        return text
    }
}
