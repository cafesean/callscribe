import CallScribeEngine
import CallScribeKit
import Foundation
import XCTest

/// Runs transcribe.cpp on the bundled say-generated WAV. Needs a model file (never in git):
/// CALLSCRIBE_MODEL=<gguf> or the default Parakeet in the usual places; skipped when none is found.
/// CALLSCRIBE_MODELS_DIR=<dir> also loads and runs every catalog model found in that folder.
final class EngineTests: XCTestCase {
    var wav: URL {
        #if SWIFT_PACKAGE
        Bundle.module.url(forResource: "selftest", withExtension: "wav", subdirectory: "Resources")!
        #else
        Bundle(for: Self.self).url(forResource: "selftest", withExtension: "wav")!
        #endif
    }

    static func defaultModel() -> URL? {
        let env = ProcessInfo.processInfo.environment
        if let path = env["CALLSCRIBE_MODEL"] { return URL(fileURLWithPath: path) }
        let file = ModelCatalog.builtIn.defaultEntry.fileName
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ["CallScribe/Models", "com.pais.handy/models"].map { support.appendingPathComponent($0).appendingPathComponent(file) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func testDecodesWavTo16k() throws {
        let samples = try Audio16k.samples(of: wav)
        XCTAssertGreaterThan(samples.count, 16000 * 2)
        XCTAssertLessThan(samples.count, 16000 * 10)
    }

    func testTranscribesWithDefaultModel() async throws {
        guard let model = Self.defaultModel() else { throw XCTSkip("no Parakeet model on this machine") }
        let engine = TranscribeEngine()
        try await engine.load(modelAt: model)
        let text = try await engine.text(Audio16k.samples(of: wav))
        print("transcript [\(model.lastPathComponent), transcribe.cpp \(TranscribeEngine.version)]: \(text)")
        XCTAssertTrue(text.lowercased().contains("quick brown fox"), text)
        await engine.unload()
        let none = await engine.loadedPath
        XCTAssertNil(none)
    }

    func testEveryCatalogModelInFolderLoads() async throws {
        guard let dir = ProcessInfo.processInfo.environment["CALLSCRIBE_MODELS_DIR"] else { throw XCTSkip("CALLSCRIBE_MODELS_DIR not set") }
        let samples = try Audio16k.samples(of: wav)
        let engine = TranscribeEngine()
        var ran = 0
        for entry in ModelCatalog.builtIn.models {
            let file = URL(fileURLWithPath: dir).appendingPathComponent(entry.fileName)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            try await engine.load(modelAt: file) // frees the one before
            let text = try await engine.text(samples)
            print("catalog model \(entry.id): \(text)")
            XCTAssertTrue(text.lowercased().contains("fox"), "\(entry.id): \(text)")
            ran += 1
        }
        await engine.unload()
        XCTAssertGreaterThan(ran, 0)
    }
}
