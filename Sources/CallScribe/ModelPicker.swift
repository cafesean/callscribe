import CallScribeKit
import Foundation

// Settings > Model (DICT-17): the model catalog shared with the iPhone (CallScribeKit), downloads
// only from each model's pinned URL with its sha256 checked, or a GGUF file from Finder that the
// engine has loaded once. Dictation and call transcripts both use the pick.

/// What Settings > Model picked, saved in Prefs.model as the catalog id or the file path.
enum ModelPick: Equatable {
    case catalog(String)
    case custom(String)

    /// Maps every value Prefs.model has held: "" (the built-in default), a catalog id, a file path
    /// (a catalog file name in the Models or Handy folder is that catalog model) or an https URL
    /// (a catalog URL or file name is that model; any other URL is the default, since downloads
    /// come only from pinned URLs). Anything else is the default.
    init(pref: String, catalog: ModelCatalog = ModelFiles.catalog, folders: [URL] = ModelFiles.folders) {
        let value = pref.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            self = .catalog(catalog.defaultID)
        } else if catalog.entry(value) != nil {
            self = .catalog(value)
        } else if let url = URL(string: value), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            let match = catalog.models.first { $0.url == url || $0.fileName == url.lastPathComponent }
            self = .catalog(match?.id ?? catalog.defaultID)
        } else if case let path = (value as NSString).expandingTildeInPath, path.hasPrefix("/") {
            let file = URL(fileURLWithPath: path).standardizedFileURL
            let folder = file.deletingLastPathComponent().path
            if folders.contains(where: { $0.standardizedFileURL.path == folder }),
               let entry = catalog.models.first(where: { $0.fileName == file.lastPathComponent }) {
                self = .catalog(entry.id)
            } else {
                self = .custom(path)
            }
        } else {
            self = .catalog(catalog.defaultID)
        }
    }

    var prefValue: String {
        switch self {
        case .catalog(let id): return id
        case .custom(let path): return path
        }
    }
}

/// A catalog model's file on this Mac.
enum ModelFileState: Equatable {
    case missing
    /// On disk, sha256 not checked yet.
    case unchecked
    case verified(URL)
    /// In the Models folder but its sha256 is not the catalog's.
    case mismatch
}

/// One row of Settings > Model.
struct ModelRow: Equatable, Identifiable {
    enum State: Equatable { case notDownloaded, checking, downloading(Double), downloaded, inUse, mismatch }

    let id: String
    let name: String
    /// "English · 731.4 MB": languages and size, shown before any download.
    let detail: String
    let state: State
    /// The file is ours (Models folder) and not in use, so the context menu offers Delete.
    let deletable: Bool
    /// The last download error, in plain words.
    let note: String?

    static func rows(
        catalog: ModelCatalog, pick: ModelPick, files: [String: ModelFileState],
        downloading: [String: Double] = [:], errors: [String: String] = [:], modelsFolder: URL = Paths.models
    ) -> [ModelRow] {
        catalog.models.map { entry in
            let file = files[entry.id] ?? .missing
            let state: State
            if let progress = downloading[entry.id] {
                state = .downloading(progress)
            } else {
                switch file {
                case .missing: state = .notDownloaded
                case .unchecked: state = .checking
                case .mismatch: state = .mismatch
                case .verified: state = pick == .catalog(entry.id) ? .inUse : .downloaded
                }
            }
            let ours: Bool
            switch file {
            case .verified(let url): ours = url.deletingLastPathComponent().standardizedFileURL.path == modelsFolder.standardizedFileURL.path
            case .mismatch: ours = true
            case .missing, .unchecked: ours = false
            }
            return ModelRow(
                id: entry.id, name: entry.name, detail: "\(languagesText(entry.languages)) · \(entry.sizeText)",
                state: state, deletable: ours && state != .inUse && downloading[entry.id] == nil, note: errors[entry.id]
            )
        }
    }

    /// "English" for one language, "25 languages" for many, "Many languages" for "multi".
    static func languagesText(_ codes: [String]) -> String {
        if codes == ["multi"] { return "Many languages" }
        if codes.count == 1 { return Locale(identifier: "en").localizedString(forLanguageCode: codes[0]) ?? codes[0] }
        return "\(codes.count) languages"
    }
}

/// The plain error texts of "Use a model file…".
enum ModelFileCheck {
    static let notGGUF = "CallScribe can't use this file: it is not a GGUF model. Choose a .gguf speech model file."
    static let unreadable = "CallScribe can't read this file. Choose a .gguf speech model file you can open."

    static func engineFailed(_ name: String) -> String {
        "CallScribe can't use \(name): the speech engine could not load it. Choose a GGUF speech model (Parakeet, Whisper, Moonshine or Voxtral)."
    }

    /// The problem with a picked file before the engine tries it (name and first bytes), or nil.
    static func problem(name: String, header: Data?) -> String? {
        guard let header else { return unreadable }
        guard (name as NSString).pathExtension.lowercased() == "gguf", header.starts(with: Data("GGUF".utf8)) else { return notGGUF }
        return nil
    }

    static func header(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) ?? Data()
    }

    /// nil when the file is a GGUF the engine loads; else the plain error text.
    static func check(_ url: URL, load: (String) async throws -> Void) async -> String? {
        if let problem = problem(name: url.lastPathComponent, header: header(of: url)) { return problem }
        do {
            try await load(url.path)
            return nil
        } catch {
            return engineFailed(url.lastPathComponent)
        }
    }
}

/// Catalog model files on this Mac: ~/Library/Application Support/CallScribe/Models, plus Handy's
/// copy of a catalog file. A file found by name counts only once its sha256 matches the catalog;
/// the check runs once per file (remembered by size and date), so the Parakeet file already there
/// is used without downloading it again.
enum ModelFiles {
    static let catalog = ModelCatalog.builtIn
    static let store = ModelStore(catalog: catalog, directory: Paths.models, defaults: .standard)
    private static let verifiedKey = "verifiedModelFiles"

    static var handy: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.pais.handy/models", isDirectory: true)
    }

    /// Folders searched for catalog files, ours first.
    static var folders: [URL] { [Paths.models, handy] }

    private static func stamp(_ url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, let date = attributes[.modificationDate] as? Date
        else { return nil }
        return "\(size.int64Value)-\(Int(date.timeIntervalSince1970))"
    }

    private static func isMarked(_ url: URL, defaults: UserDefaults) -> Bool {
        guard let stamp = stamp(url) else { return false }
        return (defaults.dictionary(forKey: verifiedKey)?[url.path] as? String) == stamp
    }

    static func markVerified(_ url: URL, defaults: UserDefaults = .standard) {
        guard let stamp = stamp(url) else { return }
        var marks = defaults.dictionary(forKey: verifiedKey) ?? [:]
        marks[url.path] = stamp
        defaults.set(marks, forKey: verifiedKey)
    }

    /// Without hashing: verified when checked before, unchecked when a file waits for its check.
    static func quickState(of entry: ModelEntry, folders: [URL] = folders, defaults: UserDefaults = .standard) -> ModelFileState {
        var waiting = false
        for folder in folders {
            let url = folder.appendingPathComponent(entry.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if isMarked(url, defaults: defaults) { return .verified(url) }
            waiting = true
        }
        return waiting ? .unchecked : .missing
    }

    /// Hashes files not checked before (hundreds of MB: call off the main thread). A file in our
    /// folder that does not match is a mismatch; one in Handy's folder is skipped.
    static func state(of entry: ModelEntry, folders: [URL] = folders, defaults: UserDefaults = .standard) -> ModelFileState {
        for (index, folder) in folders.enumerated() {
            let url = folder.appendingPathComponent(entry.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if isMarked(url, defaults: defaults) { return .verified(url) }
            if (try? ModelStore.sha256(of: url)) == entry.sha256.lowercased() {
                markVerified(url, defaults: defaults)
                return .verified(url)
            }
            if index == 0 { return .mismatch }
        }
        return .missing
    }

    static func checkedState(of entry: ModelEntry) async -> ModelFileState {
        await Task.detached(priority: .utility) { state(of: entry) }.value
    }
}
