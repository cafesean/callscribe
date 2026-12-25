import Foundation

/// One speech model transcribe.cpp v0.6.0 can load (GGUF). Every URL and sha256 here was checked
/// against the Hugging Face file (LFS sha256) and the file was loaded and run by transcribe.cpp.
public struct ModelEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Family: String, Codable, Sendable { case parakeet, whisper, moonshine, voxtral }

    public var id: String
    public var name: String
    public var sizeBytes: Int64
    /// BCP 47 codes; "multi" for many languages.
    public var languages: [String]
    public var url: URL
    public var sha256: String
    public var family: Family

    public init(id: String, name: String, sizeBytes: Int64, languages: [String], url: URL, sha256: String, family: Family) {
        self.id = id
        self.name = name
        self.sizeBytes = sizeBytes
        self.languages = languages
        self.url = url
        self.sha256 = sha256
        self.family = family
    }

    /// The local file name (the last path part of the URL).
    public var fileName: String { url.lastPathComponent }

    /// "731 MB", for the picker.
    public var sizeText: String { ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) }
}

/// The models offered in Settings > Model, on the Mac and on the iPhone.
public struct ModelCatalog: Codable, Equatable, Sendable {
    public var defaultID: String
    public var models: [ModelEntry]

    public init(defaultID: String, models: [ModelEntry]) {
        self.defaultID = defaultID
        self.models = models
    }

    public func entry(_ id: String) -> ModelEntry? { models.first { $0.id == id } }
    public var defaultEntry: ModelEntry { entry(defaultID) ?? models[0] }

    public static func decode(_ data: Data) throws -> ModelCatalog {
        let catalog = try JSONDecoder().decode(ModelCatalog.self, from: data)
        guard !catalog.models.isEmpty, catalog.entry(catalog.defaultID) != nil else {
            throw KitError("Model catalog has no default model")
        }
        return catalog
    }

    /// The built-in catalog (checked 2026-12-25; sizes and sha256 from huggingface.co/handy-computer).
    public static let builtIn: ModelCatalog = {
        do { return try decode(Data(builtInJSON.utf8)) } catch { fatalError("built-in model catalog: \(error)") }
    }()

    static let builtInJSON = """
    {
      "defaultID": "parakeet-unified-en-0.6b",
      "models": [
        {
          "id": "parakeet-unified-en-0.6b",
          "name": "Parakeet English",
          "sizeBytes": 731357568,
          "languages": ["en"],
          "url": "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/main/parakeet-unified-en-0.6b-Q8_0.gguf",
          "sha256": "4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795",
          "family": "parakeet"
        },
        {
          "id": "parakeet-tdt-0.6b-v3",
          "name": "Parakeet Multilingual",
          "sizeBytes": 739508576,
          "languages": ["bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it", "lt", "lv", "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk"],
          "url": "https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf/resolve/main/parakeet-tdt-0.6b-v3-Q8_0.gguf",
          "sha256": "5859f77944efcd8eafa23a6350731960b2b55b2203df51f319665c807d802cc7",
          "family": "parakeet"
        },
        {
          "id": "whisper-large-v3-turbo",
          "name": "Whisper Turbo",
          "sizeBytes": 886381728,
          "languages": ["multi"],
          "url": "https://huggingface.co/handy-computer/whisper-large-v3-turbo-gguf/resolve/main/whisper-large-v3-turbo-Q8_0.gguf",
          "sha256": "257aa7ec9121c22c167d5e2c49e3e76b4ba0e6e27ebc13074eba0a80f8190220",
          "family": "whisper"
        },
        {
          "id": "moonshine-base",
          "name": "Moonshine Base (small, fast)",
          "sizeBytes": 77476480,
          "languages": ["en"],
          "url": "https://huggingface.co/handy-computer/moonshine-base-gguf/resolve/main/moonshine-base-Q8_0.gguf",
          "sha256": "7f0027dfd857d310b63a85ef57cadf183da712cc374f85a648f8bc18aaa2efc8",
          "family": "moonshine"
        }
      ]
    }
    """
}
