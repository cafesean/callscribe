import Foundation

/// What a row of the speech model picker shows (IOS-02). Pure, so the tests check the same rules
/// the screen uses.
public enum ModelRowState: Equatable, Sendable {
    /// Downloaded and used by the next transcription.
    case inUse
    /// Downloaded; "Use" makes it the active model.
    case installed
    /// Not downloaded. selected: it is the active model all the same (the default before any download).
    case notInstalled(selected: Bool, canResume: Bool)
    case downloading(fraction: Double)
    /// Download done, sha256 being checked.
    case checking

    public static func make(
        isActive: Bool, isInstalled: Bool, downloadFraction: Double?, canResume: Bool = false
    ) -> ModelRowState {
        if let fraction = downloadFraction { return fraction >= 1 ? .checking : .downloading(fraction: max(0, fraction)) }
        if isInstalled { return isActive ? .inUse : .installed }
        return .notInstalled(selected: isActive, canResume: canResume)
    }

    /// "Downloading 42%".
    public var title: String {
        switch self {
        case .inUse: return "In use"
        case .installed: return "Use"
        case .notInstalled(_, let canResume): return canResume ? "Resume" : "Download"
        case .downloading(let fraction): return "Downloading \(Int((fraction * 100).rounded(.down)))%"
        case .checking: return "Checking"
        }
    }

    /// Swipe to delete is offered only for a model on the phone.
    public var canDelete: Bool {
        switch self {
        case .inUse, .installed: return true
        default: return false
        }
    }
}

public enum ModelPickerList {
    /// "English", "25 languages", "99 languages" (Whisper's "multi").
    public static func languagesText(_ codes: [String], locale: Locale = Locale(identifier: "en")) -> String {
        if codes == ["multi"] { return "99 languages" }
        if codes.count == 1, let name = locale.localizedString(forLanguageCode: codes[0]) { return name }
        return "\(codes.count) languages"
    }

    /// "English · 731 MB", the row's second line (the size is shown before any download).
    public static func subtitle(_ entry: ModelEntry, locale: Locale = Locale(identifier: "en")) -> String {
        "\(languagesText(entry.languages, locale: locale)) · \(entry.sizeText)"
    }

    /// A file the user picked passes only when it is a GGUF file: the .gguf extension and the
    /// "GGUF" magic at the start. (The app then loads it with the engine before using it.)
    public static func checkGGUF(_ url: URL) throws {
        guard url.pathExtension.lowercased() == "gguf" else {
            throw KitError("That file is not a GGUF model. Pick a .gguf speech model file (Parakeet, Whisper, Moonshine or Voxtral).")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 4) ?? Data()
        guard head == Data("GGUF".utf8) else {
            throw KitError("\(url.lastPathComponent) is not a GGUF model file (its contents do not start like one).")
        }
    }
}
