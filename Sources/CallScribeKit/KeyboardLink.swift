import Foundation

// The keyboard-to-app link (IOS-05). An iOS keyboard may not use the microphone, so the app holds
// it in a listening session and the keyboard asks it. Darwin notifications say "something
// changed" (they carry no data); the data is in small JSON files in the App Group.
//
// Files in <App Group>/Link/, each with ONE writer:
//   request.json  writer: the keyboard. The latest LinkRequest (start, stop, cancel).
//   levels.json   writer: the app.      The latest LinkLevels (voice wave while recording).
//   result.json   writer: the app.      The latest LinkResult (text for a request).
//   ack.json      writer: the keyboard. The latest LinkAck (what the keyboard did with a result).
// The app writes the history entry once the keyboard acks (typed) or does not ack in time
// (copiedOnly: the app puts the text on the pasteboard), then posts "history".
// Shared defaults key listeningState: writer the app (ListeningSession), see ListeningState.

/// Darwin notification names. Posted by the writer right after it wrote its file.
public enum LinkSignal: String, CaseIterable, Sendable {
    case start, stop, cancel, ack // posted by the keyboard
    case levels, result, state, history // posted by the app

    public var name: String { "com.cafesean.hyprvox.link.\(rawValue)" }
}

public enum DictationMode: String, Codable, Sendable {
    /// Hold the mic key to talk, release to stop.
    case hold
    /// Tap to start, tap again to stop.
    case toggle
}

public struct LinkRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable { case start, stop, cancel }

    /// Grows by one with every request from this keyboard; results answer one seq.
    public var seq: Int
    public var command: Command
    public var mode: DictationMode
    public var date: Date

    public init(seq: Int, command: Command, mode: DictationMode = .toggle, date: Date = Date()) {
        self.seq = seq
        self.command = command
        self.mode = mode
        self.date = date
    }

    var signal: LinkSignal {
        switch command {
        case .start: return .start
        case .stop: return .stop
        case .cancel: return .cancel
        }
    }
}

public struct LinkLevels: Codable, Equatable, Sendable {
    /// The request (start) these levels belong to.
    public var seq: Int
    /// Newest last, 0...1, about 20 per second.
    public var levels: [Float]

    public init(seq: Int, levels: [Float]) {
        self.seq = seq
        self.levels = levels
    }
}

public struct LinkResult: Codable, Equatable, Sendable {
    /// The start request this text answers.
    public var seq: Int
    public var text: String
    public var outcome: DictationOutcome
    public var seconds: Double
    /// Set when outcome is failed.
    public var error: String?
    public var date: Date

    public init(seq: Int, text: String, outcome: DictationOutcome, seconds: Double, error: String? = nil, date: Date = Date()) {
        self.seq = seq
        self.text = text
        self.outcome = outcome
        self.seconds = seconds
        self.error = error
        self.date = date
    }
}

/// The keyboard's answer to a result: what it did with the text (typed, or copiedOnly when it
/// could not reach a field).
public struct LinkAck: Codable, Equatable, Sendable {
    /// The result's seq.
    public var seq: Int
    public var outcome: DictationOutcome
    public var date: Date

    public init(seq: Int, outcome: DictationOutcome, date: Date = Date()) {
        self.seq = seq
        self.outcome = outcome
        self.date = date
    }
}

/// The listening session as the keyboard sees it. Writer: the app (ListeningSession).
public struct ListeningState: Codable, Equatable, Sendable {
    public enum Length: String, Codable, CaseIterable, Sendable {
        case fiveMinutes, fifteenMinutes, oneHour, always

        /// nil = until stopped.
        public var seconds: TimeInterval? {
            switch self {
            case .fiveMinutes: return 5 * 60
            case .fifteenMinutes: return 15 * 60
            case .oneHour: return 60 * 60
            case .always: return nil
            }
        }

        public var title: String {
            switch self {
            case .fiveMinutes: return "5 min"
            case .fifteenMinutes: return "15 min"
            case .oneHour: return "1 hour"
            case .always: return "Always"
            }
        }
    }

    public var active: Bool
    public var length: Length
    public var startedAt: Date?
    /// nil while active = until stopped.
    public var endsAt: Date?
    /// The start seq being recorded now, if any.
    public var recordingSeq: Int?
    /// A Notetaker recording holds the mic: the keyboard shows "Notetaker is recording".
    public var notetakerRecording: Bool

    public init(active: Bool = false, length: Length = .fifteenMinutes, startedAt: Date? = nil, endsAt: Date? = nil, recordingSeq: Int? = nil, notetakerRecording: Bool = false) {
        self.active = active
        self.length = length
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.recordingSeq = recordingSeq
        self.notetakerRecording = notetakerRecording
    }

    private enum CodingKeys: String, CodingKey { case active, length, startedAt, endsAt, recordingSeq, notetakerRecording }

    /// Tolerates state saved by an older build (no notetakerRecording key).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = try c.decode(Bool.self, forKey: .active)
        length = try c.decode(Length.self, forKey: .length)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        endsAt = try c.decodeIfPresent(Date.self, forKey: .endsAt)
        recordingSeq = try c.decodeIfPresent(Int.self, forKey: .recordingSeq)
        notetakerRecording = try c.decodeIfPresent(Bool.self, forKey: .notetakerRecording) ?? false
    }

    /// Whole minutes left (rounded up), nil when the session runs until stopped or is off.
    public func minutesLeft(at now: Date = Date()) -> Int? {
        guard isLive(at: now), let endsAt else { return nil }
        return max(1, Int((endsAt.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// The keyboard's top-right label: "Session 58 min", "Session on" or "No session".
    public func sessionLabel(at now: Date = Date()) -> String {
        guard isLive(at: now) else { return "No session" }
        guard let minutes = minutesLeft(at: now) else { return "Session on" }
        return minutes >= 60 && minutes % 60 == 0 ? "Session \(minutes / 60) h" : "Session \(minutes) min"
    }

    /// Active and not past its end (the app may have been killed without writing "ended").
    public func isLive(at now: Date = Date()) -> Bool {
        guard active else { return false }
        if let endsAt { return now < endsAt }
        return true
    }

    public static func load(from defaults: UserDefaults = AppGroup.defaults) -> ListeningState {
        guard let data = defaults.data(forKey: SharedKey.listeningState),
              let state = try? LinkCoding.decoder.decode(ListeningState.self, from: data)
        else { return ListeningState() }
        return state
    }

    public func save(to defaults: UserDefaults = AppGroup.defaults) {
        if let data = try? LinkCoding.encoder.encode(self) { defaults.set(data, forKey: SharedKey.listeningState) }
    }
}

public enum LinkCoding {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data { try encoder.encode(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try decoder.decode(type, from: data) }
}

/// The link's files in one folder (the App Group's Link folder by default).
public struct LinkFiles: Sendable {
    public let directory: URL
    public init(directory: URL = AppGroup.link) { self.directory = directory }

    public var request: URL { directory.appendingPathComponent("request.json") }
    public var levels: URL { directory.appendingPathComponent("levels.json") }
    public var result: URL { directory.appendingPathComponent("result.json") }
    public var ack: URL { directory.appendingPathComponent("ack.json") }

    func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try LinkCoding.encode(value).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? LinkCoding.decode(type, from: data)
    }
}

/// Darwin notify center with closures. Handlers run on the thread that delivers the notification
/// (the main thread for apps); hop to the main actor before touching UI.
public final class DarwinNotifier: @unchecked Sendable {
    public static let shared = DarwinNotifier()

    public struct Token: Hashable, Sendable {
        let name: String
        let id: UUID
    }

    private let lock = NSLock()
    private var handlers: [String: [UUID: @Sendable () -> Void]] = [:]

    private init() {}

    public func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    @discardableResult
    public func observe(_ name: String, _ handler: @escaping @Sendable () -> Void) -> Token {
        let token = Token(name: name, id: UUID())
        lock.lock()
        let first = handlers[name] == nil
        handlers[name, default: [:]][token.id] = handler
        lock.unlock()
        if first {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, name, _, _ in
                    guard let observer, let name else { return }
                    Unmanaged<DarwinNotifier>.fromOpaque(observer).takeUnretainedValue().fire(name.rawValue as String)
                },
                name as CFString, nil, .deliverImmediately
            )
        }
        return token
    }

    public func remove(_ token: Token) {
        lock.lock()
        handlers[token.name]?[token.id] = nil
        let last = handlers[token.name]?.isEmpty ?? true
        if last { handlers[token.name] = nil }
        lock.unlock()
        if last {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(token.name as CFString), nil
            )
        }
    }

    private func fire(_ name: String) {
        lock.lock()
        let list = handlers[name].map { Array($0.values) } ?? []
        lock.unlock()
        for handler in list { handler() }
    }
}

/// The keyboard's side. Never touches the microphone or the model.
public final class KeyboardLinkClient: @unchecked Sendable {
    public let files: LinkFiles
    private let defaults: UserDefaults
    private let notifier = DarwinNotifier.shared
    private var tokens: [DarwinNotifier.Token] = []
    private let lock = NSLock()
    private var seq: Int
    private var lastResultSeq = 0

    /// Opens the app to start a listening session (the keyboard opens it through its responder chain).
    public static let startSessionURL = URL(string: "callscribe://start-session")!
    /// Auto-return (Sean 2026-12-26: "really inconvenient to need to jump back over to HyprVox"): the same start with the
    /// app the keyboard types in, when that app answered the host query (only HyprMux answers today).
    public static func startSessionURL(returnTo app: String?) -> URL {
        guard let app, HostReturn.backURL(app) != nil else { return startSessionURL }
        return URL(string: "callscribe://start-session?return=\(app)")!
    }

    public init(files: LinkFiles = LinkFiles(), defaults: UserDefaults = AppGroup.defaults) {
        self.files = files
        self.defaults = defaults
        // Continue after the last request on disk, so the app never sees a seq go backwards.
        seq = files.read(LinkRequest.self, from: files.request)?.seq ?? 0
    }

    deinit { for token in tokens { notifier.remove(token) } }

    /// The app holds the mic now; when false, the keyboard opens startSessionURL first.
    public var sessionLive: Bool { ListeningState.load(from: defaults).isLive() }

    /// Asks the app to start recording. Returns the request's seq (results answer it).
    @discardableResult
    public func requestStart(mode: DictationMode) throws -> Int { try send(.start, mode: mode) }

    /// Asks the app to stop and transcribe.
    @discardableResult
    public func requestStop() throws -> Int { try send(.stop, mode: .toggle) }

    /// Asks the app to drop the recording.
    @discardableResult
    public func cancel() throws -> Int { try send(.cancel, mode: .toggle) }

    /// Voice levels while recording (0...1, newest last).
    public func onLevel(_ handler: @escaping @Sendable ([Float]) -> Void) {
        let files = files
        observe(.levels) {
            if let levels = files.read(LinkLevels.self, from: files.levels) { handler(levels.levels) }
        }
    }

    /// The text for a stop (each result is delivered once).
    public func onResult(_ handler: @escaping @Sendable (LinkResult) -> Void) {
        observe(.result) { [weak self] in
            guard let self, let result = self.files.read(LinkResult.self, from: self.files.result) else { return }
            self.lock.lock()
            let fresh = result.seq > self.lastResultSeq
            if fresh { self.lastResultSeq = result.seq }
            self.lock.unlock()
            if fresh { handler(result) }
        }
    }

    /// The session started, ended or a recording began.
    public func onState(_ handler: @escaping @Sendable (ListeningState) -> Void) {
        observe(.state) { [weak self] in
            guard let self else { return }
            handler(ListeningState.load(from: self.defaults))
        }
    }

    /// Tells the app what happened to a result's text (it writes the history entry).
    public func acknowledge(_ result: LinkResult, outcome: DictationOutcome) throws {
        try files.write(LinkAck(seq: result.seq, outcome: outcome), to: files.ack)
        notifier.post(LinkSignal.ack.name)
    }

    /// The history file changed (the app appended or removed entries).
    public func onHistory(_ handler: @escaping @Sendable () -> Void) { observe(.history, handler) }

    private func observe(_ signal: LinkSignal, _ handler: @escaping @Sendable () -> Void) {
        let token = notifier.observe(signal.name, handler)
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    private func send(_ command: LinkRequest.Command, mode: DictationMode) throws -> Int {
        lock.lock()
        seq += 1
        let request = LinkRequest(seq: seq, command: command, mode: mode)
        lock.unlock()
        try files.write(request, to: files.request)
        notifier.post(request.signal.name)
        return request.seq
    }
}

/// The app's side: hears the keyboard's requests, publishes levels, results and state.
public final class AppLinkServer: @unchecked Sendable {
    public let files: LinkFiles
    private let notifier = DarwinNotifier.shared
    private var tokens: [DarwinNotifier.Token] = []
    private let lock = NSLock()
    private var lastSeq = 0
    private var lastAckSeq = 0

    public init(files: LinkFiles = LinkFiles()) {
        self.files = files
        lastSeq = files.read(LinkRequest.self, from: files.request)?.seq ?? 0
        lastAckSeq = files.read(LinkAck.self, from: files.ack)?.seq ?? 0
    }

    deinit { for token in tokens { notifier.remove(token) } }

    /// Each new request (start, stop or cancel) once, in seq order as the files show them.
    public func onRequest(_ handler: @escaping @Sendable (LinkRequest) -> Void) {
        for signal in [LinkSignal.start, .stop, .cancel] {
            let token = notifier.observe(signal.name) { [weak self] in
                guard let self, let request = self.files.read(LinkRequest.self, from: self.files.request) else { return }
                self.lock.lock()
                let fresh = request.seq > self.lastSeq
                if fresh { self.lastSeq = request.seq }
                self.lock.unlock()
                if fresh { handler(request) }
            }
            lock.lock()
            tokens.append(token)
            lock.unlock()
        }
    }

    public func publish(levels: LinkLevels) throws {
        try files.write(levels, to: files.levels)
        notifier.post(LinkSignal.levels.name)
    }

    public func publish(result: LinkResult) throws {
        try files.write(result, to: files.result)
        notifier.post(LinkSignal.result.name)
    }

    /// The keyboard's ack for a result (each seq once).
    public func onAck(_ handler: @escaping @Sendable (LinkAck) -> Void) {
        let token = notifier.observe(LinkSignal.ack.name) { [weak self] in
            guard let self, let ack = self.files.read(LinkAck.self, from: self.files.ack) else { return }
            self.lock.lock()
            let fresh = ack.seq > self.lastAckSeq
            if fresh { self.lastAckSeq = ack.seq }
            self.lock.unlock()
            if fresh { handler(ack) }
        }
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    /// Call after ListeningState.save.
    public func publishStateChanged() { notifier.post(LinkSignal.state.name) }

    /// Call after a history append, so the keyboard's strip refreshes.
    public func publishHistoryChanged() { notifier.post(LinkSignal.history.name) }
}
