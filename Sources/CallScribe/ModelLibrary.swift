import CallScribeKit
import Foundation

/// The state behind Settings > Model (DICT-17): which catalog files are here, downloads with
/// progress, delete, and the pick (Prefs.model). A new pick reloads the engine once it is idle.
@MainActor
final class ModelLibrary: ObservableObject {
    static let shared = ModelLibrary()

    @Published private(set) var files: [String: ModelFileState] = [:]
    @Published private(set) var downloading: [String: Double] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var checkingFile = false
    @Published private(set) var fileError: String?

    let catalog = ModelFiles.catalog
    private let store = ModelFiles.store
    private var hashing: Set<String> = []

    func rows(pick: ModelPick) -> [ModelRow] {
        ModelRow.rows(catalog: catalog, pick: pick, files: files, downloading: downloading, errors: errors)
    }

    /// Looks at the files again; files not checked yet get their sha256 checked in the background.
    func refresh() {
        for entry in catalog.models where downloading[entry.id] == nil {
            let quick = ModelFiles.quickState(of: entry)
            files[entry.id] = quick
            guard quick == .unchecked, !hashing.contains(entry.id) else { continue }
            hashing.insert(entry.id)
            Task {
                let checked = await ModelFiles.checkedState(of: entry)
                hashing.remove(entry.id)
                files[entry.id] = checked
            }
        }
    }

    func download(_ id: String) {
        guard downloading[id] == nil else { return }
        errors[id] = nil
        downloading[id] = 0
        Task {
            do {
                let url = try await store.download(id) { progress in
                    Task { @MainActor in
                        if ModelLibrary.shared.downloading[id] != nil { ModelLibrary.shared.downloading[id] = progress }
                    }
                }
                ModelFiles.markVerified(url)
                downloading[id] = nil
                files[id] = .verified(url)
            } catch {
                downloading[id] = nil
                if !Self.isCancel(error) { errors[id] = "Download failed: \(error.localizedDescription)" }
                refresh()
            }
        }
    }

    /// Stops a download; the next Download resumes it.
    func stop(_ id: String) {
        store.cancel(id)
    }

    func delete(_ id: String) {
        guard ModelPick(pref: Prefs.model) != .catalog(id) else { return }
        do {
            try store.delete(id)
            errors[id] = nil
        } catch {
            errors[id] = "Delete failed: \(error.localizedDescription)"
        }
        refresh()
    }

    func use(_ id: String) {
        guard case .verified = files[id] else { return }
        pick(.catalog(id))
    }

    /// "Use a model file…": only a GGUF the engine loads is picked; otherwise a plain error.
    func useFile(_ url: URL) {
        checkingFile = true
        fileError = nil
        Task {
            let problem = await ModelFileCheck.check(url) { path in try await SpeechEngine.shared.checkModel(at: path) }
            checkingFile = false
            if let problem {
                fileError = problem
            } else {
                pick(.custom(url.path))
            }
        }
    }

    private func pick(_ pick: ModelPick) {
        UserDefaults.standard.set(pick.prefValue, forKey: Prefs.Key.model)
        fileError = nil
        Task { await SpeechEngine.shared.reloadIfModelChanged() }
    }

    private static func isCancel(_ error: Error) -> Bool {
        (error as? URLError)?.code == .cancelled || (error as NSError).code == NSURLErrorCancelled || error is CancellationError
    }
}
