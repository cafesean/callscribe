import CallScribeEngine
import CallScribeKit
import Foundation

/// State behind Settings > Speech model (IOS-02): downloads with progress (sha256 checked by
/// ModelStore), pick, delete, and user GGUF files.
@MainActor
final class ModelLibrary: ObservableObject {
    static let shared = ModelLibrary()

    let store: ModelStore
    private let defaults: UserDefaults
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var customFiles: [URL] = []
    @Published private(set) var importing = false
    @Published var message: String?
    /// Bumped after a change on disk, so rows re-read installed and active.
    @Published private(set) var revision = 0

    init(store: ModelStore = ModelStore(), defaults: UserDefaults = AppGroup.defaults) {
        self.store = store
        self.defaults = defaults
        reloadCustom()
    }

    var catalog: [ModelEntry] { store.catalog.models }
    var activeName: String { ActiveModel.name(store: store, defaults: defaults) }
    var activeCustom: URL? { ActiveModel.customPath(defaults) }

    func state(_ entry: ModelEntry) -> ModelRowState {
        _ = revision
        return ModelRowState.make(
            isActive: activeCustom == nil && store.activeModelID == entry.id,
            isInstalled: store.isInstalled(entry.id),
            downloadFraction: progress[entry.id],
            canResume: store.hasPartialDownload(entry.id)
        )
    }

    // MARK: Catalog models

    func download(_ entry: ModelEntry) {
        guard progress[entry.id] == nil else { return }
        progress[entry.id] = 0
        Task {
            do {
                try await store.download(entry.id) { [weak self] fraction in
                    Task { @MainActor in
                        // Ignore late progress after the download ended; publish only visible steps.
                        guard let self, let shown = self.progress[entry.id], fraction >= 1 || fraction - shown >= 0.005 else { return }
                        self.progress[entry.id] = fraction
                    }
                }
                progress[entry.id] = nil
                // The first model on the phone becomes the one in use.
                if !ActiveModel.isReady(store: store) || store.activeModelID == entry.id { use(entry) }
            } catch {
                progress[entry.id] = nil
                if (error as NSError).code != NSURLErrorCancelled { message = error.localizedDescription }
            }
            revision += 1
        }
    }

    func cancel(_ entry: ModelEntry) {
        store.cancel(entry.id)
        progress[entry.id] = nil
        revision += 1
    }

    func use(_ entry: ModelEntry) {
        store.activeModelID = entry.id
        defaults.removeObject(forKey: ActiveModel.customPathKey)
        revision += 1
    }

    func delete(_ entry: ModelEntry) {
        do { try store.delete(entry.id) } catch { message = error.localizedDescription }
        revision += 1
    }

    // MARK: User files

    /// "Use a model file…": only a GGUF file the engine loads is kept; anything else gets a plain error.
    func importFile(_ picked: URL) {
        importing = true
        Task {
            defer { importing = false }
            let scoped = picked.startAccessingSecurityScopedResource()
            defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
            let target = ActiveModel.customDirectory.appendingPathComponent(picked.lastPathComponent)
            do {
                try ModelPickerList.checkGGUF(picked)
                try FileManager.default.createDirectory(at: ActiveModel.customDirectory, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                try await Task.detached { try FileManager.default.copyItem(at: picked, to: target) }.value
            } catch {
                message = error.localizedDescription
                return
            }
            do {
                // The engine must load it, or it is no use (another kind of GGUF, a broken file).
                try await TranscribeEngine.shared.load(modelAt: target)
            } catch {
                try? FileManager.default.removeItem(at: target)
                message = "CallScribe cannot use \(picked.lastPathComponent): the speech engine could not load it. Pick a Parakeet, Whisper, Moonshine or Voxtral GGUF file."
                reloadCustom()
                return
            }
            useCustom(target)
            reloadCustom()
        }
    }

    func useCustom(_ url: URL) {
        defaults.set(url.path, forKey: ActiveModel.customPathKey)
        revision += 1
    }

    func deleteCustom(_ url: URL) {
        if activeCustom?.standardizedFileURL == url.standardizedFileURL { defaults.removeObject(forKey: ActiveModel.customPathKey) }
        try? FileManager.default.removeItem(at: url)
        reloadCustom()
    }

    func reloadCustom() {
        let files = (try? FileManager.default.contentsOfDirectory(at: ActiveModel.customDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        customFiles = files.filter { $0.pathExtension.lowercased() == "gguf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        revision += 1
    }

    static func sizeText(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}
