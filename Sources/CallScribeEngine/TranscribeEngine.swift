import CallScribeKit
import CTranscribe
import Foundation

/// A piece of text with times in seconds from the start of the samples.
public struct TranscriptSegment: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
}

/// The speech engine for the iPhone app (and later the Mac): transcribe.cpp v0.6.0, the same C
/// calls the Mac's SpeechEngine makes. One model loaded at a time; every C call (load, run with
/// result extraction, free) runs on one serial queue, so a load never frees a model a run uses.
/// Nothing outside this file touches a transcribe.cpp pointer.
public final class TranscribeEngine: @unchecked Sendable {
    public static let shared = TranscribeEngine()

    /// transcribe.cpp takes mono float PCM at this rate.
    public static let sampleRate: Double = 16000

    /// Only touched on `compute`.
    private struct Loaded {
        let path: String
        let model: OpaquePointer
        let session: OpaquePointer
    }

    private let compute = DispatchQueue(label: "callscribe.engine.compute", qos: .userInitiated)
    private var loaded: Loaded?

    public init() {}

    public static var version: String { String(cString: transcribe_version()) }

    /// The loaded model file, if any.
    public var loadedPath: String? {
        get async { await onQueue { self.loaded?.path } }
    }

    /// Loads the model file, freeing the one loaded before. No-op when it is already loaded.
    public func load(modelAt url: URL) async throws {
        try await onCompute { try self.loadOnQueue(url.path) }
    }

    public func unload() async {
        await onQueue { self.freeOnQueue() }
    }

    /// Transcribes 16 kHz mono samples with the loaded model.
    public func transcribe(_ samples: [Float]) async throws -> [TranscriptSegment] {
        if samples.isEmpty { return [] }
        return try await onCompute {
            guard let loaded = self.loaded else { throw KitError("No speech model loaded") }
            return try Self.run(samples, session: loaded.session)
        }
    }

    /// The text of all segments, trimmed and joined.
    public func text(_ samples: [Float]) async throws -> String {
        try await transcribe(samples).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Compute queue

    private func onCompute<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            compute.async { continuation.resume(with: Result { try body() }) }
        }
    }

    private func onQueue<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            compute.async { continuation.resume(returning: body()) }
        }
    }

    private static func status(_ status: transcribe_status) -> String {
        String(cString: transcribe_status_string(Int32(status.rawValue)))
    }

    private func loadOnQueue(_ path: String) throws {
        if loaded?.path == path { return }
        freeOnQueue()
        let name = (path as NSString).lastPathComponent
        guard FileManager.default.fileExists(atPath: path) else { throw KitError("Model file \(name) not found") }
        var model: OpaquePointer?
        var loadParams = transcribe_model_load_params()
        transcribe_model_load_params_init(&loadParams)
        #if os(iOS)
        // iOS refuses GPU (Metal) work from an app in the background, and dictation runs while the
        // user is in another app: the run then fails with TRANSCRIBE_ERR_BACKEND (seen on the
        // owner's iPhone, TestFlight 0.1.0 (1)). Use the CPU (with Accelerate when present).
        loadParams.backend = TRANSCRIBE_BACKEND_CPU_ACCEL
        #endif
        var status = transcribe_model_load_file(path, &loadParams, &model)
        guard status == TRANSCRIBE_OK, let model else {
            throw KitError("Loading \(name) failed: \(Self.status(status))")
        }
        var session: OpaquePointer?
        status = transcribe_session_init(model, nil, &session)
        guard status == TRANSCRIBE_OK, let session else {
            transcribe_model_free(model)
            throw KitError("Opening \(name) failed: \(Self.status(status))")
        }
        loaded = Loaded(path: path, model: model, session: session)
    }

    private func freeOnQueue() {
        guard let current = loaded else { return }
        loaded = nil
        transcribe_session_free(current.session)
        transcribe_model_free(current.model)
    }

    /// One run and its result extraction in the same compute step: the session's text pointers
    /// are only valid until its next run.
    private static func run(_ pcm: [Float], session: OpaquePointer) throws -> [TranscriptSegment] {
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.timestamps = TRANSCRIBE_TIMESTAMPS_AUTO
        let status = pcm.withUnsafeBufferPointer { buf in
            transcribe_run(session, buf.baseAddress, Int32(buf.count), &params)
        }
        guard status == TRANSCRIBE_OK else { throw KitError("Transcription failed: \(Self.status(status))") }
        var segments: [TranscriptSegment] = []
        for i in 0 ..< transcribe_n_segments(session) {
            var segment = transcribe_segment()
            transcribe_segment_init(&segment)
            guard transcribe_get_segment(session, i, &segment) == TRANSCRIBE_OK, let text = segment.text else { continue }
            segments.append(TranscriptSegment(start: Double(segment.t0_ms) / 1000, end: Double(segment.t1_ms) / 1000, text: String(cString: text)))
        }
        if segments.isEmpty, let full = transcribe_full_text(session) {
            let text = String(cString: full)
            if !text.isEmpty { segments.append(TranscriptSegment(start: 0, end: Double(pcm.count) / sampleRate, text: text)) }
        }
        return segments
    }
}
