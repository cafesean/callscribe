import CallScribeKit
import XCTest
@testable import CallScribe

final class ModelPickerTests: XCTestCase {
    let catalog = ModelCatalog.builtIn
    let models = URL(fileURLWithPath: "/Users/u/Library/Application Support/CallScribe/Models", isDirectory: true)
    let handy = URL(fileURLWithPath: "/Users/u/Library/Application Support/com.pais.handy/models", isDirectory: true)
    var folders: [URL] { [models, handy] }
    let parakeet = "parakeet-unified-en-0.6b"

    private func pick(_ pref: String) -> ModelPick { ModelPick(pref: pref, catalog: catalog, folders: folders) }

    // MARK: Old Prefs.model values

    func testOldPrefValuesMapToCatalogOrFile() {
        XCTAssertEqual(pick(""), .catalog(parakeet), "empty was the built-in Parakeet")
        XCTAssertEqual(pick("  \n"), .catalog(parakeet))
        XCTAssertEqual(pick("whisper-large-v3-turbo"), .catalog("whisper-large-v3-turbo"))
        // The Parakeet file already in our Models folder or Handy's is the catalog entry, not a custom file.
        XCTAssertEqual(pick(models.appendingPathComponent("parakeet-unified-en-0.6b-Q8_0.gguf").path), .catalog(parakeet))
        XCTAssertEqual(pick(handy.appendingPathComponent("parakeet-unified-en-0.6b-Q8_0.gguf").path), .catalog(parakeet))
        XCTAssertEqual(pick(models.appendingPathComponent("moonshine-base-Q8_0.gguf").path), .catalog("moonshine-base"))
        // Any other file stays the user's own file.
        XCTAssertEqual(pick("/m/ggml-large.gguf"), .custom("/m/ggml-large.gguf"))
        XCTAssertEqual(pick("/Downloads/parakeet-unified-en-0.6b-Q8_0.gguf"), .custom("/Downloads/parakeet-unified-en-0.6b-Q8_0.gguf"))
        XCTAssertEqual(pick("~/m/x.gguf"), .custom(("~/m/x.gguf" as NSString).expandingTildeInPath))
        // URLs: a pinned catalog URL or file name is that model; any other URL is not downloaded.
        XCTAssertEqual(pick(catalog.entry("parakeet-tdt-0.6b-v3")!.url.absoluteString), .catalog("parakeet-tdt-0.6b-v3"))
        XCTAssertEqual(pick("https://mirror.example/whisper-large-v3-turbo-Q8_0.gguf"), .catalog("whisper-large-v3-turbo"))
        XCTAssertEqual(pick("https://h.example/models/p.gguf"), .catalog(parakeet))
        XCTAssertEqual(pick("no-such-model"), .catalog(parakeet))
    }

    func testPickSavesIdOrPath() {
        XCTAssertEqual(ModelPick.catalog("moonshine-base").prefValue, "moonshine-base")
        XCTAssertEqual(ModelPick.custom("/m/x.gguf").prefValue, "/m/x.gguf")
        for value in ["moonshine-base", "/m/x.gguf"] { XCTAssertEqual(pick(pick(value).prefValue).prefValue, value) }
    }

    // MARK: Catalog to rows

    func testCatalogToRows() {
        let ours = models.appendingPathComponent("parakeet-unified-en-0.6b-Q8_0.gguf")
        let theirs = handy.appendingPathComponent("moonshine-base-Q8_0.gguf")
        let rows = ModelRow.rows(
            catalog: catalog, pick: .catalog(parakeet),
            files: [parakeet: .verified(ours), "moonshine-base": .verified(theirs), "parakeet-tdt-0.6b-v3": .unchecked],
            downloading: ["whisper-large-v3-turbo": 0.42], errors: ["whisper-large-v3-turbo": "Download failed: offline"],
            modelsFolder: models
        )
        XCTAssertEqual(rows.map(\.id), catalog.models.map(\.id), "one row per catalog model, in catalog order")
        XCTAssertEqual(rows.map(\.state), [.inUse, .checking, .downloading(0.42), .downloaded])
        XCTAssertEqual(rows.map(\.deletable), [false, false, false, false], "in use, unchecked, downloading, Handy's file")
        XCTAssertEqual(rows[0].name, "Parakeet English")
        XCTAssertEqual(rows[0].detail, "English · \(catalog.models[0].sizeText)")
        XCTAssertEqual(rows[1].detail, "25 languages · \(catalog.models[1].sizeText)")
        XCTAssertEqual(rows[2].detail, "Many languages · \(catalog.models[2].sizeText)")
        XCTAssertEqual(rows[2].note, "Download failed: offline")
    }

    func testRowsForCustomPickAndOurFiles() {
        let moon = models.appendingPathComponent("moonshine-base-Q8_0.gguf")
        let rows = ModelRow.rows(
            catalog: catalog, pick: .custom("/m/x.gguf"),
            files: [parakeet: .mismatch, "moonshine-base": .verified(moon)], modelsFolder: models
        )
        XCTAssertEqual(rows.map(\.state), [.mismatch, .notDownloaded, .notDownloaded, .downloaded], "nothing in use for a custom file")
        XCTAssertEqual(rows.map(\.deletable), [true, false, false, true])
    }

    func testFileStateNeedsMatchingSha256() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-models-\(UUID().uuidString)", isDirectory: true)
        let mine = dir.appendingPathComponent("mine", isDirectory: true)
        let other = dir.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "cs-models-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bytes = Data("GGUF small test model".utf8)
        var entry = catalog.models[3]
        entry.sha256 = try { let f = dir.appendingPathComponent("x"); try bytes.write(to: f); return try ModelStore.sha256(of: f) }()
        let folders = [mine, other]

        XCTAssertEqual(ModelFiles.state(of: entry, folders: folders, defaults: defaults), .missing)
        try Data("not it".utf8).write(to: other.appendingPathComponent(entry.fileName))
        XCTAssertEqual(ModelFiles.state(of: entry, folders: folders, defaults: defaults), .missing, "a wrong file elsewhere is skipped")
        try Data("not it".utf8).write(to: mine.appendingPathComponent(entry.fileName))
        XCTAssertEqual(ModelFiles.quickState(of: entry, folders: folders, defaults: defaults), .unchecked)
        XCTAssertEqual(ModelFiles.state(of: entry, folders: folders, defaults: defaults), .mismatch)
        try bytes.write(to: mine.appendingPathComponent(entry.fileName))
        let url = mine.appendingPathComponent(entry.fileName)
        XCTAssertEqual(ModelFiles.state(of: entry, folders: folders, defaults: defaults), .verified(url))
        XCTAssertEqual(ModelFiles.quickState(of: entry, folders: folders, defaults: defaults), .verified(url), "checked once, then remembered")
    }

    /// Opt-in (CALLSCRIBE_MODEL_PROOF=1): the Parakeet file already on this Mac (ours or Handy's)
    /// matches the catalog sha256 and the engine loads it, so nothing is downloaded again.
    func testExistingParakeetIsUsedWithoutDownload() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CALLSCRIBE_MODEL_PROOF"] == "1", "set CALLSCRIBE_MODEL_PROOF=1")
        let suite = "cs-models-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let entry = catalog.defaultEntry
        guard case .verified(let url) = ModelFiles.state(of: entry, defaults: defaults) else {
            return XCTFail("no matching \(entry.fileName) in \(ModelFiles.folders.map(\.path))")
        }
        print("model proof: \(entry.name) verified by sha256 at \(url.path)")
        try await SpeechEngine().checkModel(at: url.path)
        print("model proof: engine loaded \(url.lastPathComponent)")
    }

    // MARK: "Use a model file…" errors

    func testValidationErrorText() {
        let gguf = Data("GGUF".utf8) + Data([3, 0, 0, 0])
        XCTAssertNil(ModelFileCheck.problem(name: "model.gguf", header: gguf))
        XCTAssertNil(ModelFileCheck.problem(name: "MODEL.GGUF", header: gguf))
        XCTAssertEqual(ModelFileCheck.problem(name: "model.bin", header: gguf), ModelFileCheck.notGGUF)
        XCTAssertEqual(ModelFileCheck.problem(name: "model.gguf", header: Data("PK\u{3}\u{4}".utf8)), ModelFileCheck.notGGUF)
        XCTAssertEqual(ModelFileCheck.problem(name: "model.gguf", header: Data()), ModelFileCheck.notGGUF)
        XCTAssertEqual(ModelFileCheck.problem(name: "model.gguf", header: nil), ModelFileCheck.unreadable)
        XCTAssertEqual(ModelFileCheck.notGGUF, "CallScribe can't use this file: it is not a GGUF model. Choose a .gguf speech model file.")
        XCTAssertEqual(
            ModelFileCheck.engineFailed("llama.gguf"),
            "CallScribe can't use llama.gguf: the speech engine could not load it. Choose a GGUF speech model (Parakeet, Whisper, Moonshine or Voxtral)."
        )
    }

    /// A file that starts like GGUF but is not a model: the real engine refuses it, plain error.
    func testEngineRefusesFakeGGUF() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString).gguf")
        try (Data("GGUF".utf8) + Data(repeating: 0, count: 64)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = SpeechEngine()
        let problem = await ModelFileCheck.check(url) { try await engine.checkModel(at: $0) }
        XCTAssertEqual(problem, ModelFileCheck.engineFailed(url.lastPathComponent))
        let text = url.deletingPathExtension().appendingPathExtension("txt")
        try Data("hello".utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: text) }
        let notModel = await ModelFileCheck.check(text) { _ in XCTFail("not loaded") }
        XCTAssertEqual(notModel, ModelFileCheck.notGGUF)
    }
}
