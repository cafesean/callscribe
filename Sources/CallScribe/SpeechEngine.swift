import CTranscribe
import Foundation

/// The one speech engine (spec p1-dictation Part 3, "One model, one compute queue"; Part 5 API).
///
/// transcribe.cpp 0.6 allows many sessions per model but only one run in flight across all of
/// them, so the model is loaded once, gets two sessions (dictation, call), and every C call
/// (load, run with result extraction, free) goes through one serial dispatch queue off the main
/// actor. Waiting dictation jobs always run before waiting call chunks, so a dictation waits at
/// most for the chunk already in flight. Nothing outside this file touches a transcribe.cpp pointer.
actor SpeechEngine: SpeechTranscribing {
    static let shared = SpeechEngine()

    /// transcribe.cpp takes mono float PCM at this rate.
    static let sampleRate: Double = 16000

    private(set) var readiness: SpeechReadiness = .idle
    /// How many times a model file was loaded in this process (one per model setting).
    private(set) var loadCount = 0

    /// A loaded model and its two sessions. Only used on the compute queue.
    private struct Loaded: @unchecked Sendable {
        let path: String
        let model: OpaquePointer
        let dictation: OpaquePointer
        let call: OpaquePointer
    }

    private struct Job {
        let id: UInt64
        let pcm: [Float]
        let priority: SpeechPriority
        let keepFrom: Double
        let continuation: CheckedContinuation<[Segment], Error>
    }

    private let compute = DispatchQueue(label: "callscribe.speech.compute", qos: .userInitiated)
    private var loaded: Loaded?
    private var loading: Task<Loaded, Error>?
    private var dictationJobs: [Job] = []
    private var callJobs: [Job] = []
    private var worker: Task<Void, Never>?
    private var nextID: UInt64 = 0
    private var accepting = true

    // MARK: Jobs

    /// Transcribes 16 kHz mono samples. Segment times are seconds from the start of `pcm16k`.
    /// Throws CancellationError when the job is canceled while queued or the engine shuts down.
    func transcribe(_ pcm16k: [Float], priority: SpeechPriority) async throws -> [Segment] {
        try await transcribe(pcm16k, priority: priority, keepFrom: 0)
    }

    /// Same, keeping only words that start at or after `keepFrom` seconds (the cut of an
    /// overlapping call chunk), so no word is doubled or dropped across the cut.
    func transcribe(_ pcm16k: [Float], priority: SpeechPriority, keepFrom: Double) async throws -> [Segment] {
        guard accepting else { throw CallScribeError("The speech engine is shut down") }
        if pcm16k.isEmpty { return [] }
        nextID += 1
        let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Segment], Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let job = Job(id: id, pcm: pcm16k, priority: priority, keepFrom: keepFrom, continuation: continuation)
                switch priority {
                case .dictation: dictationJobs.append(job)
                case .call: callJobs.append(job)
                }
                startWorker()
            }
        } onCancel: {
            Task { await self.cancelQueued(id) }
        }
    }

    /// Loads the model now (shared with every other waiter) so the first job does not pay for it.
    func load() async throws {
        guard accepting else { throw CallScribeError("The speech engine is shut down") }
        _ = try await ensureLoaded()
    }

    /// Jobs waiting (not counting the one running), for menus and proofs.
    var queued: (dictation: Int, call: Int) { (dictationJobs.count, callJobs.count) }

    private func cancelQueued(_ id: UInt64) {
        if let index = dictationJobs.firstIndex(where: { $0.id == id }) {
            dictationJobs.remove(at: index).continuation.resume(throwing: CancellationError())
        } else if let index = callJobs.firstIndex(where: { $0.id == id }) {
            callJobs.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { await self.drain() }
    }

    /// Dictation first, then call chunks, in arrival order within each.
    private func takeNext() -> Job? {
        guard accepting else { return nil }
        if !dictationJobs.isEmpty { return dictationJobs.removeFirst() }
        if !callJobs.isEmpty { return callJobs.removeFirst() }
        return nil
    }

    private func drain() async {
        while let job = takeNext() {
            do {
                let model = try await ensureLoaded()
                let pcm = job.pcm
                let keepFrom = job.keepFrom
                let dictation = job.priority == .dictation
                let segments = try await onCompute {
                    try Self.run(pcm, session: dictation ? model.dictation : model.call, keepFrom: keepFrom)
                }
                job.continuation.resume(returning: segments)
            } catch {
                job.continuation.resume(throwing: error)
            }
        }
        worker = nil
    }

    // MARK: Model

    private func ensureLoaded() async throws -> Loaded {
        if let loaded { return loaded }
        if let loading { return try await loading.value }
        return try await startLoad(freeing: nil).value
    }

    /// One async load shared by every waiter. State changes happen inside the task, so a waiter
    /// that resumes later (shutdown, say) never sees a half-updated engine.
    @discardableResult
    private func startLoad(freeing old: Loaded?, path: String? = nil) -> Task<Loaded, Error> {
        readiness = .loading
        let task = Task { () throws -> Loaded in
            do {
                if let old { try await onCompute { Self.free(old) } }
                var file = path
                if file == nil { file = try await SpeechModel.resolve { NSLog("CallScribe: \($0)") }.path }
                guard let file else { throw CallScribeError("No speech model") }
                let value = try await onCompute { try Self.open(path: file) }
                loaded = value
                loadCount += 1
                readiness = .ready
                loading = nil
                return value
            } catch {
                readiness = .failed(error.localizedDescription)
                loading = nil
                throw error
            }
        }
        loading = task
        return task
    }

    /// Reloads when the model setting now names another file. Waits until no job is running or
    /// queued, so nothing is in flight while the old model is freed.
    func reloadIfModelChanged() async {
        guard accepting, let current = loaded,
              let wanted = try? await SpeechModel.resolve(log: { NSLog("CallScribe: \($0)") }),
              wanted.path != current.path
        else { return }
        while let running = worker { await running.value }
        guard accepting, loading == nil, let current = loaded, current.path != wanted.path else { return }
        loaded = nil
        startLoad(freeing: current, path: wanted.path)
    }

    /// Loads a model file once and frees it (Settings > Model, "Use a model file…"), on the compute
    /// queue so it never overlaps a run. Throws when transcribe.cpp cannot load it.
    func checkModel(at path: String) async throws {
        try await onCompute { Self.free(try Self.open(path: path)) }
    }

    /// Stops accepting jobs, cancels queued ones (their callers get CancellationError), waits for
    /// the load or run in flight (a running C call cannot be canceled), then frees both sessions
    /// and the model. Safe to call more than once.
    func shutdown() async {
        accepting = false
        let canceled = dictationJobs + callJobs
        dictationJobs = []
        callJobs = []
        for job in canceled { job.continuation.resume(throwing: CancellationError()) }
        if let worker { await worker.value }
        if let loading { _ = try? await loading.value }
        if let current = loaded {
            loaded = nil
            try? await onCompute { Self.free(current) }
        }
        readiness = .idle
    }

    // MARK: Compute queue (the only place C calls happen)

    private func onCompute<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            compute.async { continuation.resume(with: Result { try body() }) }
        }
    }

    private static func status(_ status: transcribe_status) -> String {
        String(cString: transcribe_status_string(Int32(status.rawValue)))
    }

    private static func open(path: String) throws -> Loaded {
        let name = (path as NSString).lastPathComponent
        var model: OpaquePointer?
        var status = transcribe_model_load_file(path, nil, &model)
        guard status == TRANSCRIBE_OK, let model else {
            throw CallScribeError("Loading \(name) failed: \(Self.status(status))")
        }
        var dictation: OpaquePointer?
        status = transcribe_session_init(model, nil, &dictation)
        guard status == TRANSCRIBE_OK, let dictation else {
            transcribe_model_free(model)
            throw CallScribeError("Opening \(name) failed: \(Self.status(status))")
        }
        var call: OpaquePointer?
        status = transcribe_session_init(model, nil, &call)
        guard status == TRANSCRIBE_OK, let call else {
            transcribe_session_free(dictation)
            transcribe_model_free(model)
            throw CallScribeError("Opening \(name) failed: \(Self.status(status))")
        }
        return Loaded(path: path, model: model, dictation: dictation, call: call)
    }

    private static func free(_ loaded: Loaded) {
        transcribe_session_free(loaded.dictation)
        transcribe_session_free(loaded.call)
        transcribe_model_free(loaded.model)
    }

    /// One run and its result extraction, in the same compute step: the session's text pointers
    /// are only valid until its next run. With `keepFrom` > 0, a segment that starts before it
    /// keeps only its words that start at or after it.
    private static func run(_ pcm: [Float], session: OpaquePointer, keepFrom: Double) throws -> [Segment] {
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.timestamps = TRANSCRIBE_TIMESTAMPS_AUTO
        let status = pcm.withUnsafeBufferPointer { buf in
            transcribe_run(session, buf.baseAddress, Int32(buf.count), &params)
        }
        guard status == TRANSCRIBE_OK else {
            throw CallScribeError("Transcription failed: \(Self.status(status))")
        }
        var segments: [Segment] = []
        for i in 0 ..< transcribe_n_segments(session) {
            var segment = transcribe_segment()
            transcribe_segment_init(&segment)
            guard transcribe_get_segment(session, i, &segment) == TRANSCRIBE_OK, let text = segment.text else { continue }
            let start = Double(segment.t0_ms) / 1000
            let end = Double(segment.t1_ms) / 1000
            if start >= keepFrom {
                segments.append(Segment(start: start, end: end, text: String(cString: text)))
                continue
            }
            guard end > keepFrom else { continue }
            var words: [String] = []
            var firstKept: Double?
            for w in segment.first_word ..< segment.first_word + segment.n_words {
                var word = transcribe_word()
                transcribe_word_init(&word)
                guard transcribe_get_word(session, Int32(w), &word) == TRANSCRIBE_OK, let wordText = word.text else { continue }
                let wordStart = Double(word.t0_ms) / 1000
                guard wordStart >= keepFrom else { continue }
                firstKept = firstKept ?? wordStart
                words.append(String(cString: wordText).trimmingCharacters(in: .whitespaces))
            }
            if let firstKept, !words.isEmpty {
                segments.append(Segment(start: firstKept, end: end, text: words.joined(separator: " ")))
            }
        }
        if keepFrom <= 0, segments.isEmpty, let full = transcribe_full_text(session) {
            let text = String(cString: full)
            if !text.isEmpty { segments.append(Segment(start: 0, end: Double(pcm.count) / sampleRate, text: text)) }
        }
        return segments
    }
}
