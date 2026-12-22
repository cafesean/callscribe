import AVFoundation
import CTranscribe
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

/// Local transcription with transcribe.cpp (Metal on Apple silicon).
actor Transcriber {
    static let shared = Transcriber()

    /// Peak below this is treated as silence, so the model is not asked to invent words.
    private let silencePeak: Float = 0.0005
    /// transcribe.cpp takes mono float PCM at this rate.
    static let modelRate: Double = 16000

    private var session: OpaquePointer?
    private var loadedPath: String?

    private func open(log: @Sendable (String) -> Void) async throws -> OpaquePointer {
        let url = try await SpeechModel.resolve(log: log)
        if let session, loadedPath == url.path { return session }
        if let session { transcribe_session_free(session) }
        session = nil
        log("loading model \(url.lastPathComponent)")
        var opened: OpaquePointer?
        let status = transcribe_open(url.path, nil, nil, &opened)
        guard status == TRANSCRIBE_OK, let opened else {
            throw CallScribeError("Loading \(url.lastPathComponent) failed: \(String(cString: transcribe_status_string(Int32(status.rawValue))))")
        }
        session = opened
        loadedPath = url.path
        return opened
    }

    /// Frees the model. Call before the process exits: ggml's Metal device asserts when it is torn
    /// down at exit with a session still open.
    func close() {
        if let session { transcribe_session_free(session) }
        session = nil
        loadedPath = nil
    }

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

    /// One track's segments, with times in seconds from the start of the track.
    private func run(_ session: OpaquePointer, pcm: [Float]) throws -> [(start: Double, end: Double, text: String)] {
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.timestamps = TRANSCRIBE_TIMESTAMPS_AUTO
        let status = pcm.withUnsafeBufferPointer { buf in
            transcribe_run(session, buf.baseAddress, Int32(buf.count), &params)
        }
        guard status == TRANSCRIBE_OK else {
            throw CallScribeError("Transcription failed: \(String(cString: transcribe_status_string(Int32(status.rawValue))))")
        }
        var segments: [(Double, Double, String)] = []
        let count = transcribe_n_segments(session)
        for i in 0 ..< count {
            var segment = transcribe_segment()
            transcribe_segment_init(&segment)
            guard transcribe_get_segment(session, i, &segment) == TRANSCRIBE_OK, let text = segment.text else { continue }
            segments.append((Double(segment.t0_ms) / 1000, Double(segment.t1_ms) / 1000, String(cString: text)))
        }
        if segments.isEmpty, let full = transcribe_full_text(session) {
            segments.append((0, Double(pcm.count) / Self.modelRate, String(cString: full)))
        }
        return segments
    }

    func transcribe(folder: URL, meta: SessionMeta, log: @escaping @Sendable (String) -> Void) async throws -> [TranscriptLine] {
        let session = try await open(log: log)
        var lines: [TranscriptLine] = []
        func track(_ file: String, speaker: String, offset: TimeInterval, peak: Float) throws {
            let url = folder.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            guard peak >= silencePeak else {
                log("\(file): silent (peak \(peak)), skipped")
                return
            }
            log("transcribing \(file) as \(speaker)")
            let pcm = try Self.samples(of: url)
            guard !pcm.isEmpty else { return }
            for segment in try run(session, pcm: pcm) {
                let text = Self.clean(segment.text)
                guard !text.isEmpty else { continue }
                lines.append(TranscriptLine(
                    speaker: speaker, start: offset + segment.start, end: offset + segment.end, text: text
                ))
            }
        }

        if let callStart = meta.callStart {
            try track(meta.callFile, speaker: meta.theirName, offset: callStart.timeIntervalSince(meta.started), peak: meta.callPeak)
        }
        for segment in meta.micSegments {
            try track(segment.file, speaker: meta.myName, offset: segment.start.timeIntervalSince(meta.started), peak: segment.peak)
        }
        return lines.sorted { $0.start < $1.start }
    }

    static func clean(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
