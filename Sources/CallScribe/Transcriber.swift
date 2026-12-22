import AVFoundation
import Foundation

struct TranscriptLine {
    var speaker: String
    var start: TimeInterval
    var end: TimeInterval
    var text: String
}

/// Where the speech model comes from. The default is NVIDIA Parakeet Unified English 0.6B as GGUF
/// (Q8_0), the model Handy uses; Handy's copy is reused when it is installed.
enum SpeechModel {
    static let defaultFile = "parakeet-unified-en-0.6b-Q8_0.gguf"
    static let defaultURL = URL(string:
        "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/main/\(defaultFile)")!

    /// Folders checked for the default model before downloading it.
    static var searchFolders: [URL] {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return [Paths.models, support.appendingPathComponent("com.pais.handy/models", isDirectory: true)]
    }

    /// A local GGUF path: the setting when it names a file, else the default model, downloaded once.
    static func resolve(log: @Sendable (String) -> Void) async throws -> URL {
        let setting = (Prefs.model as NSString).expandingTildeInPath
        if !setting.isEmpty {
            if FileManager.default.fileExists(atPath: setting) { return URL(fileURLWithPath: setting) }
            if let remote = URL(string: setting), remote.scheme == "https" {
                return try await download(remote, log: log)
            }
            log("model \(setting) not found; using \(defaultFile)")
        }
        for folder in searchFolders {
            let candidate = folder.appendingPathComponent(defaultFile)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return try await download(defaultURL, log: log)
    }

    private static func download(_ remote: URL, log: @Sendable (String) -> Void) async throws -> URL {
        let target = Paths.models.appendingPathComponent(remote.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        try FileManager.default.createDirectory(at: Paths.models, withIntermediateDirectories: true)
        log("downloading \(remote.lastPathComponent) (first run only)")
        let (temp, response) = try await URLSession.shared.download(from: remote)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw CallScribeError("Model download failed: HTTP \(http.statusCode)")
        }
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }
}

/// Call transcription: each track is decoded, cut into chunks at silence and every chunk runs
/// through SpeechEngine with call priority, so dictation never waits for more than one chunk
/// (spec p1-dictation Part 3, "One model, one compute queue").
struct Transcriber: Sendable {
    static let shared = Transcriber()

    /// Peak below this is treated as silence, so the model is not asked to invent words.
    static let silencePeak: Float = 0.0005
    static let modelRate: Double = SpeechEngine.sampleRate

    var engine: SpeechEngine = .shared

    /// Decodes an audio file to mono float samples at 16 kHz.
    static func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: modelRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target)
        else { throw CallScribeError("Cannot convert \(url.lastPathComponent) to 16 kHz") }
        converter.downmix = true
        let chunk: AVAudioFrameCount = 65536
        var result: [Float] = []
        result.reserveCapacity(Int(Double(file.length) * modelRate / source.sampleRate) + 1024)
        var done = false
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: chunk) else { break }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { count, inputStatus in
                if done {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: count) else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do { try file.read(into: buffer, frameCount: count) } catch { buffer.frameLength = 0 }
                if buffer.frameLength == 0 {
                    done = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return buffer
            }
            if status == .error { throw error ?? CallScribeError("Decoding \(url.lastPathComponent) failed") }
            if let data = out.floatChannelData, out.frameLength > 0 {
                result.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
            }
            if status == .endOfStream || (done && out.frameLength == 0) { break }
        }
        return result
    }

    /// One track's segments, with times in seconds from the start of the track. Silent chunks are
    /// skipped (checked on the samples actually sent); from a chunk that overlaps the one before,
    /// only words starting at or after the cut are kept.
    func transcribe(track pcm: [Float], log: @Sendable (String) -> Void = { _ in }) async throws -> [Segment] {
        let chunks = CallChunker.plan(pcm)
        if chunks.count > 1 { log("\(chunks.count) chunks: \(CallChunker.describe(chunks))") }
        var result: [Segment] = []
        for chunk in chunks {
            let slice = Array(pcm[chunk.range])
            guard CallChunker.peak(slice) >= Self.silencePeak else {
                log(String(format: "chunk at %.1f s: silent, skipped", Double(chunk.range.lowerBound) / Self.modelRate))
                continue
            }
            let offset = Double(chunk.range.lowerBound) / Self.modelRate
            let keepFrom = Double(chunk.keepFrom - chunk.range.lowerBound) / Self.modelRate
            for segment in try await engine.transcribe(slice, priority: .call, keepFrom: keepFrom) {
                result.append(Segment(start: offset + segment.start, end: offset + segment.end, text: segment.text))
            }
        }
        return result
    }

    func transcribe(folder: URL, meta: SessionMeta, log: @escaping @Sendable (String) -> Void) async throws -> [TranscriptLine] {
        await SpeechEngine.shared.reloadIfModelChanged()
        var lines: [TranscriptLine] = []
        func track(_ file: String, speaker: String, offset: TimeInterval) async throws {
            let url = folder.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            log("transcribing \(file) as \(speaker)")
            let pcm = try Self.samples(of: url)
            for segment in try await transcribe(track: pcm, log: log) {
                let text = Self.clean(segment.text)
                guard !text.isEmpty else { continue }
                lines.append(TranscriptLine(
                    speaker: speaker, start: offset + segment.start, end: offset + segment.end, text: text
                ))
            }
        }

        if let callStart = meta.callStart {
            try await track(meta.callFile, speaker: meta.theirName, offset: callStart.timeIntervalSince(meta.started))
        }
        for segment in meta.micSegments {
            try await track(segment.file, speaker: meta.myName, offset: segment.start.timeIntervalSince(meta.started))
        }
        return lines.sorted { $0.start < $1.start }
    }

    static func clean(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Where a call track is cut into compute chunks (spec p1-dictation Part 3). A cut goes in the
/// middle of the first 0.3 s stretch between 20 s and 40 s into the chunk whose peak is below
/// -40 dBFS. Without one (continuous speech) the chunk ends at 40 s and the next starts 2 s
/// earlier; from that later chunk only segments starting after the cut are kept. A remainder of
/// at most 42 s is one chunk, so a track under 35 s is always one chunk.
enum CallChunker {
    struct Chunk: Equatable {
        /// Samples sent to the model.
        var range: Range<Int>
        /// Absolute sample index: segments starting before it belong to the previous chunk.
        var keepFrom: Int
    }

    static let searchFrom = 20.0
    static let searchTo = 40.0
    static let window = 0.3
    static let quiet: Float = 0.01 // -40 dBFS
    static let overlap = 2.0
    static let maxChunk = 42.0
    static let hop = 0.01

    static func plan(_ pcm: [Float], rate: Double = SpeechEngine.sampleRate) -> [Chunk] {
        func samples(_ seconds: Double) -> Int { Int((seconds * rate).rounded()) }
        let count = pcm.count
        var chunks: [Chunk] = []
        var start = 0
        var keepFrom = 0
        while start < count {
            if count - start <= samples(maxChunk) {
                chunks.append(Chunk(range: start ..< count, keepFrom: keepFrom))
                break
            }
            if let cut = quietCut(pcm, from: start + samples(searchFrom), to: start + samples(searchTo), rate: rate) {
                chunks.append(Chunk(range: start ..< cut, keepFrom: keepFrom))
                start = cut
                keepFrom = cut
            } else {
                let cut = start + samples(searchTo)
                chunks.append(Chunk(range: start ..< cut, keepFrom: keepFrom))
                start = cut - samples(overlap)
                keepFrom = cut
            }
        }
        return chunks
    }

    /// Middle of the first `window` stretch inside [from, to) whose peak is below `quiet`,
    /// searched in 10 ms steps.
    static func quietCut(_ pcm: [Float], from: Int, to: Int, rate: Double) -> Int? {
        let block = max(1, Int((hop * rate).rounded()))
        let needed = Int((window / hop).rounded())
        let end = min(to, pcm.count)
        var run = 0
        var index = from
        while index + block <= end {
            run = peak(pcm[index ..< index + block]) < quiet ? run + 1 : 0
            if run == needed {
                let windowStart = index + block - needed * block
                return windowStart + needed * block / 2
            }
            index += block
        }
        return nil
    }

    static func peak<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        samples.reduce(0) { max($0, abs($1)) }
    }

    static func describe(_ chunks: [Chunk], rate: Double = SpeechEngine.sampleRate) -> String {
        chunks.map { String(format: "%.2f-%.2f", Double($0.range.lowerBound) / rate, Double($0.range.upperBound) / rate) }
            .joined(separator: ", ")
    }

    /// Checks the cut rules on synthetic tracks; returns one line per failure (empty = pass).
    static func selfCheck() -> [String] {
        let rate = SpeechEngine.sampleRate
        func tone(_ seconds: Double) -> [Float] { (0 ..< Int(seconds * rate)).map { 0.3 * sin(Float($0) * 0.07) } }
        func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * rate)) }
        func secs(_ chunks: [Chunk]) -> [(Double, Double, Double)] {
            chunks.map { (Double($0.range.lowerBound) / rate, Double($0.range.upperBound) / rate, Double($0.keepFrom) / rate) }
        }
        var failures: [String] = []
        func expect(_ name: String, _ got: [Chunk], _ want: [(Double, Double, Double)]) {
            let have = secs(got)
            let ok = have.count == want.count && zip(have, want).allSatisfy {
                abs($0.0 - $1.0) < 0.02 && abs($0.1 - $1.1) < 0.02 && abs($0.2 - $1.2) < 0.02
            }
            if !ok { failures.append("\(name): got \(have), want \(want)") }
        }
        expect("short track is one chunk", plan(tone(34)), [(0, 34, 0)])
        expect("empty track has no chunk", plan([]), [])
        expect("42 s is one chunk", plan(tone(42)), [(0, 42, 0)])
        // Continuous speech: 40 s chunks, next starts 2 s earlier, keeps from the cut.
        expect("continuous 100 s", plan(tone(100)), [(0, 40, 0), (38, 78, 40), (76, 100, 78)])
        // A 1 s pause at 25 s: cut in the middle of the first quiet 0.3 s (25.00-25.30 -> 25.15).
        expect("pause at 25 s", plan(tone(25) + silence(1) + tone(40)), [(0, 25.15, 0), (25.15, 66, 25.15)])
        // A pause before 20 s is not a cut point; one at 30 s is.
        expect("pause at 10 s ignored", plan(tone(10) + silence(1) + tone(19) + silence(1) + tone(30)),
               [(0, 30.15, 0), (30.15, 61, 30.15)])
        // A 0.2 s gap is too short to cut.
        expect("0.2 s gap too short", plan(tone(25) + silence(0.2) + tone(55)), [(0, 40, 0), (38, 78, 40), (76, 80.2, 78)])
        return failures
    }
}
