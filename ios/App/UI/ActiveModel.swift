import CallScribeKit
import Foundation

/// The model file the next transcription uses: a file the user picked with "Use a model file…"
/// (shared defaults key activeCustomModelPath), else ModelStore's active catalog model.
/// DictationService and the Notetaker both read it at each run.
enum ActiveModel {
    /// Writer: the app (Settings > Speech model). Absolute path of a user model file; absent = catalog model.
    static let customPathKey = "activeCustomModelPath"
    /// Writer: the app (Settings). DictationMode raw value for the keyboard's mic button.
    static let dictationModeKey = "dictationMode"

    static var customDirectory: URL { AppGroup.models.appendingPathComponent("Custom", isDirectory: true) }

    static func customPath(_ defaults: UserDefaults = AppGroup.defaults) -> URL? {
        guard let path = defaults.string(forKey: customPathKey), !path.isEmpty,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func url(store: ModelStore, defaults: UserDefaults = AppGroup.defaults) -> URL {
        customPath(defaults) ?? store.localURL(for: store.activeEntry)
    }

    static func name(store: ModelStore, defaults: UserDefaults = AppGroup.defaults) -> String {
        customPath(defaults).map { $0.deletingPathExtension().lastPathComponent } ?? store.activeEntry.name
    }

    /// True when the next transcription has a model file to load.
    static func isReady(store: ModelStore) -> Bool {
        FileManager.default.fileExists(atPath: url(store: store).path)
    }
}
