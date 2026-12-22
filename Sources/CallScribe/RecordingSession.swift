import Foundation

/// What a recording folder holds, saved as `session.json` next to the audio.
struct SessionMeta: Codable {
    var app: String
    var bundleID: String?
    var started: Date
    var ended: Date?
    var callFile: String = "call.m4a"
    var callStart: Date?
    var callPeak: Float = 0
    var micSegments: [MicRecorder.Segment] = []
    var myName: String
    var theirName: String
    var notes: [String] = []

    static func url(in folder: URL) -> URL { folder.appendingPathComponent("session.json") }

    static func load(from folder: URL) throws -> SessionMeta {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SessionMeta.self, from: Data(contentsOf: url(in: folder)))
    }

    func save(to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(in: folder), options: .atomic)
    }
}

/// One call: the process tap ("them") and the microphone ("me"), written into one folder.
final class RecordingSession {
    let folder: URL
    private(set) var meta: SessionMeta
    private let target: TapRecorder.Target
    private let tap = TapRecorder()
    private var mic: MicRecorder?
    private let clockDevice: String?

    init(appName: String, bundleID: String?, target: TapRecorder.Target, clockDevice: String? = nil) throws {
        self.clockDevice = clockDevice
        let started = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let slug = appName.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
        folder = Paths.recordings.appendingPathComponent("\(formatter.string(from: started))-\(slug)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.target = target
        meta = SessionMeta(
            app: appName, bundleID: bundleID, started: started,
            myName: Prefs.myName, theirName: Prefs.theirName
        )
    }

    func start(log: (String) -> Void) {
        do {
            try tap.start(target: target, fileURL: folder.appendingPathComponent(meta.callFile), clockDeviceUID: clockDevice)
            log("call audio: clock \(tap.clockDeviceName) at \(Int(tap.deviceRate)) Hz, file \(Int(tap.sampleRate)) Hz")
        } catch {
            meta.notes.append("call audio not recorded: \(error.localizedDescription)")
            log("call audio not recorded: \(error.localizedDescription)")
        }
        let recorder = MicRecorder(directory: folder)
        do {
            try recorder.start()
            mic = recorder
            log("mic: \(recorder.log.last ?? "running")")
        } catch {
            meta.notes.append("mic not recorded: \(error.localizedDescription)")
            log("mic not recorded: \(error.localizedDescription)")
        }
        try? meta.save(to: folder)
    }

    @discardableResult
    func stop() -> SessionMeta {
        tap.stop()
        mic?.stop()
        meta.ended = Date()
        meta.callStart = tap.startDate
        meta.callPeak = tap.peak
        meta.micSegments = mic?.segments ?? []
        meta.notes.append(contentsOf: tap.clockReport)
        if let err = tap.writeError { meta.notes.append("call audio write error: \(err)") }
        meta.notes.append(contentsOf: mic?.log ?? [])
        if tap.startDate == nil {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(meta.callFile))
        }
        try? meta.save(to: folder)
        return meta
    }

    var callFrames: Int64 { tap.framesWritten }

    /// Loudest call and mic samples since the last read; nil when that track is not recording.
    func takeLevels() -> (call: Float, mic: Float?) {
        (tap.takeLevel(), mic?.takeLevel())
    }

    var micInputName: String { mic?.inputName ?? "" }
    var micIsAggregate: Bool { mic?.inputIsAggregate ?? false }
    var micRecording: Bool { mic != nil }
}
