@testable import CallScribeKit
import Foundation
import XCTest

final class ModelCatalogTests: XCTestCase {
    func testBuiltInDecodes() {
        let catalog = ModelCatalog.builtIn
        XCTAssertEqual(catalog.defaultID, "parakeet-unified-en-0.6b")
        XCTAssertEqual(catalog.defaultEntry.fileName, "parakeet-unified-en-0.6b-Q8_0.gguf")
        XCTAssertEqual(Set(catalog.models.map(\.id)).count, catalog.models.count, "ids are unique")
        for model in catalog.models {
            XCTAssertEqual(model.sha256.count, 64, model.id)
            XCTAssertEqual(model.url.scheme, "https", model.id)
            XCTAssertTrue(model.fileName.hasSuffix(".gguf"), model.id)
            XCTAssertGreaterThan(model.sizeBytes, 10_000_000, model.id)
            XCTAssertFalse(model.languages.isEmpty, model.id)
        }
    }

    func testRoundTrip() throws {
        let data = try JSONEncoder().encode(ModelCatalog.builtIn)
        XCTAssertEqual(try ModelCatalog.decode(data), ModelCatalog.builtIn)
    }

    func testRejectsMissingDefault() {
        let json = #"{"defaultID":"nope","models":[{"id":"a","name":"A","sizeBytes":1,"languages":["en"],"url":"https://x/a.gguf","sha256":"00","family":"whisper"}]}"#
        XCTAssertThrowsError(try ModelCatalog.decode(Data(json.utf8)))
    }

    func testRejectsUnknownFamily() {
        let json = #"{"defaultID":"a","models":[{"id":"a","name":"A","sizeBytes":1,"languages":["en"],"url":"https://x/a.gguf","sha256":"00","family":"nope"}]}"#
        XCTAssertThrowsError(try ModelCatalog.decode(Data(json.utf8)))
    }
}

final class ModelStoreTests: XCTestCase {
    var dir: URL!
    var defaults: UserDefaults!
    let suite = "callscribe.tests.modelstore"

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ms-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        defaults.removePersistentDomain(forName: suite)
    }

    /// A one-model catalog served from a local file.
    func catalog(for source: URL, sha: String) -> ModelCatalog {
        ModelCatalog(defaultID: "parakeet-unified-en-0.6b", models: ModelCatalog.builtIn.models + [
            ModelEntry(id: "tiny", name: "Tiny", sizeBytes: 3000, languages: ["en"], url: source, sha256: sha, family: .whisper),
        ])
    }

    func makeSource() throws -> (URL, String) {
        let source = dir.appendingPathComponent("src/tiny.gguf")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 3000).write(to: source)
        return (source, try ModelStore.sha256(of: source))
    }

    func testSha256() throws {
        let file = dir.appendingPathComponent("abc")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try ModelStore.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testDownloadChecksAndDeletes() async throws {
        let (source, sha) = try makeSource()
        let store = ModelStore(catalog: catalog(for: source, sha: sha), directory: dir.appendingPathComponent("Models"), defaults: defaults)
        XCTAssertFalse(store.isInstalled("tiny"))
        let progress = ProgressBox()
        let url = try await store.download("tiny") { progress.add($0) }
        XCTAssertTrue(store.isInstalled("tiny"))
        XCTAssertEqual(try ModelStore.sha256(of: url), sha)
        XCTAssertEqual(progress.last, 1)
        store.activeModelID = "tiny"
        XCTAssertEqual(store.activeModelID, "tiny")
        try store.delete("tiny")
        XCTAssertFalse(store.isInstalled("tiny"))
        XCTAssertEqual(store.activeModelID, "parakeet-unified-en-0.6b", "deleting the active model falls back to the default")
    }

    func testBadChecksumIsRejected() async throws {
        let (source, _) = try makeSource()
        let store = ModelStore(catalog: catalog(for: source, sha: String(repeating: "0", count: 64)), directory: dir.appendingPathComponent("Models"), defaults: defaults)
        do {
            try await store.download("tiny")
            XCTFail("expected checksum failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("checksum"), error.localizedDescription)
        }
        XCTAssertFalse(store.isInstalled("tiny"))
    }

    /// Real download of the small model from Hugging Face: stop part way, resume, check sha256.
    /// Opt in with CALLSCRIBE_NETWORK_TESTS=1 (77 MB).
    func testResumableDownloadFromHuggingFace() async throws {
        guard ProcessInfo.processInfo.environment["CALLSCRIBE_NETWORK_TESTS"] == "1" else { throw XCTSkip("network test off") }
        let store = ModelStore(directory: dir.appendingPathComponent("Models"), defaults: defaults)
        let id = "moonshine-base"
        let progress = ProgressBox()
        let first = Task { try await store.download(id) { progress.add($0) } }
        while (progress.last ?? 0) < 0.3 { try await Task.sleep(nanoseconds: 50_000_000) }
        store.cancel(id)
        _ = try? await first.value
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(store.hasPartialDownload(id), "a stopped download keeps resume data")
        let resumed = ProgressBox()
        let url = try await store.download(id) { resumed.add($0) }
        XCTAssertGreaterThan(resumed.first ?? 0, 0.25, "resumed, not restarted")
        XCTAssertEqual(try ModelStore.sha256(of: url), store.catalog.entry(id)!.sha256)
        XCTAssertFalse(store.hasPartialDownload(id))
        try store.delete(id)
    }

    func testUnknownActiveFallsBack() {
        let store = ModelStore(directory: dir, defaults: defaults)
        defaults.set("gone", forKey: SharedKey.activeModelID)
        XCTAssertEqual(store.activeModelID, ModelCatalog.builtIn.defaultID)
    }
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
    var last: Double? { lock.lock(); defer { lock.unlock() }; return values.last }
    var first: Double? { lock.lock(); defer { lock.unlock() }; return values.first }
}
