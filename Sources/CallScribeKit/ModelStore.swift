import CryptoKit
import Foundation

/// Downloaded models in the shared container: download with progress (resumable), sha256 check,
/// delete, and the active model id in the shared defaults.
///
/// Files (writer: this store, in the app only):
///   <directory>/<file>.gguf        a verified model
///   <directory>/<file>.gguf.resume URLSession resume data of a stopped download
public final class ModelStore: NSObject, @unchecked Sendable {
    public let catalog: ModelCatalog
    public let directory: URL
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var session: URLSession!
    private var running: [Int: Download] = [:] // task id -> download
    private var byModel: [String: URLSessionDownloadTask] = [:]

    private final class Download {
        let entry: ModelEntry
        let progress: @Sendable (Double) -> Void
        let continuation: CheckedContinuation<URL, Error>
        init(entry: ModelEntry, progress: @escaping @Sendable (Double) -> Void, continuation: CheckedContinuation<URL, Error>) {
            self.entry = entry
            self.progress = progress
            self.continuation = continuation
        }
    }

    public init(
        catalog: ModelCatalog = .builtIn, directory: URL = AppGroup.models, defaults: UserDefaults = AppGroup.defaults,
        configuration: URLSessionConfiguration = .default
    ) {
        self.catalog = catalog
        self.directory = directory
        self.defaults = defaults
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    // MARK: Active model

    /// The model the next transcription uses. Falls back to the default for unknown ids.
    public var activeModelID: String {
        get {
            let id = defaults.string(forKey: SharedKey.activeModelID) ?? catalog.defaultID
            return catalog.entry(id) == nil ? catalog.defaultID : id
        }
        set { defaults.set(newValue, forKey: SharedKey.activeModelID) }
    }

    public var activeEntry: ModelEntry { catalog.entry(activeModelID) ?? catalog.defaultEntry }

    // MARK: Files

    public func localURL(for entry: ModelEntry) -> URL { directory.appendingPathComponent(entry.fileName) }
    private func resumeURL(for entry: ModelEntry) -> URL { directory.appendingPathComponent(entry.fileName + ".resume") }

    public func isInstalled(_ id: String) -> Bool {
        guard let entry = catalog.entry(id) else { return false }
        return FileManager.default.fileExists(atPath: localURL(for: entry).path)
    }

    /// True when a stopped download can be resumed.
    public func hasPartialDownload(_ id: String) -> Bool {
        guard let entry = catalog.entry(id) else { return false }
        return FileManager.default.fileExists(atPath: resumeURL(for: entry).path)
    }

    /// Deletes the model file and any partial download. The active model goes back to the default
    /// when the deleted one was active.
    public func delete(_ id: String) throws {
        guard let entry = catalog.entry(id) else { throw KitError("Unknown model \(id)") }
        cancel(id, keepPartial: false)
        for url in [localURL(for: entry), resumeURL(for: entry)] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        if activeModelID == id { activeModelID = catalog.defaultID }
    }

    /// Streams the file through SHA-256 (models are hundreds of MB).
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Download

    /// Downloads a model (resuming a stopped download), checks its sha256 and moves it in place.
    /// Returns at once when the model is already installed.
    @discardableResult
    public func download(_ id: String, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let entry = catalog.entry(id) else { throw KitError("Unknown model \(id)") }
        let target = localURL(for: entry)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            defer { lock.unlock() }
            if byModel[id] != nil {
                continuation.resume(throwing: KitError("\(entry.name) is already downloading"))
                return
            }
            let task: URLSessionDownloadTask
            if let data = try? Data(contentsOf: resumeURL(for: entry)) {
                try? FileManager.default.removeItem(at: resumeURL(for: entry))
                task = session.downloadTask(withResumeData: data)
            } else {
                task = session.downloadTask(with: entry.url)
            }
            running[task.taskIdentifier] = Download(entry: entry, progress: progress, continuation: continuation)
            byModel[id] = task
            task.resume()
        }
    }

    /// Stops a download; by default keeps what was fetched so the next download resumes.
    public func cancel(_ id: String, keepPartial: Bool = true) {
        lock.lock()
        let task = byModel[id]
        lock.unlock()
        guard let task else { return }
        if keepPartial, let entry = catalog.entry(id) {
            let resume = resumeURL(for: entry)
            task.cancel(byProducingResumeData: { data in if let data { try? data.write(to: resume) } })
        } else {
            task.cancel()
        }
    }

    private func finish(_ task: URLSessionTask) -> Download? {
        lock.lock()
        defer { lock.unlock() }
        guard let download = running.removeValue(forKey: task.taskIdentifier) else { return nil }
        byModel[download.entry.id] = nil
        return download
    }

    /// Checks the sha256 of a fetched file and moves it to the model's place.
    func install(_ fetched: URL, as entry: ModelEntry) throws -> URL {
        let digest = try Self.sha256(of: fetched)
        guard digest == entry.sha256.lowercased() else {
            try? FileManager.default.removeItem(at: fetched)
            throw KitError("\(entry.name) failed its checksum (got \(digest.prefix(12)))")
        }
        let target = localURL(for: entry)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: fetched, to: target)
        return target
    }
}

extension ModelStore: URLSessionDownloadDelegate {
    public func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let download = running[downloadTask.taskIdentifier]
        lock.unlock()
        guard let download else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : download.entry.sizeBytes
        download.progress(total > 0 ? min(1, Double(totalBytesWritten) / Double(total)) : 0)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file at location is removed when this returns: move it now, check it after.
        guard let download = finish(downloadTask) else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            download.continuation.resume(throwing: KitError("Download of \(download.entry.name) failed: HTTP \(http.statusCode)"))
            return
        }
        let staged = directory.appendingPathComponent(download.entry.fileName + ".part")
        do {
            if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
            try FileManager.default.moveItem(at: location, to: staged)
            download.progress(1)
            download.continuation.resume(returning: try install(staged, as: download.entry))
        } catch {
            download.continuation.resume(throwing: error)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let download = finish(task) else { return }
        // Keep resume data from a failed transfer (network lost) so the next try resumes.
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? data.write(to: resumeURL(for: download.entry))
        }
        download.continuation.resume(throwing: error)
    }
}
