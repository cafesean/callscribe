@testable import CallScribeKit
import Foundation
import XCTest

final class ModelPickerListTests: XCTestCase {
    func testRowStates() {
        XCTAssertEqual(ModelRowState.make(isActive: true, isInstalled: true, downloadFraction: nil), .inUse)
        XCTAssertEqual(ModelRowState.make(isActive: false, isInstalled: true, downloadFraction: nil), .installed)
        XCTAssertEqual(ModelRowState.make(isActive: true, isInstalled: false, downloadFraction: nil), .notInstalled(selected: true, canResume: false))
        XCTAssertEqual(ModelRowState.make(isActive: false, isInstalled: false, downloadFraction: 0.423), .downloading(fraction: 0.423))
        XCTAssertEqual(ModelRowState.make(isActive: false, isInstalled: false, downloadFraction: 1), .checking)
        XCTAssertEqual(ModelRowState.downloading(fraction: 0.429).title, "Downloading 42%")
        XCTAssertEqual(ModelRowState.notInstalled(selected: false, canResume: true).title, "Resume")
        XCTAssertTrue(ModelRowState.inUse.canDelete)
        XCTAssertTrue(ModelRowState.installed.canDelete)
        XCTAssertFalse(ModelRowState.downloading(fraction: 0.1).canDelete)
        XCTAssertFalse(ModelRowState.notInstalled(selected: false, canResume: false).canDelete)
    }

    func testSubtitlesShowLanguagesAndSizeBeforeDownload() {
        let catalog = ModelCatalog.builtIn
        let lines = catalog.models.map { ModelPickerList.subtitle($0) }
        XCTAssertTrue(lines[0].hasPrefix("English · "), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("25 languages · "), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("99 languages · "), lines[2])
        for (line, entry) in zip(lines, catalog.models) { XCTAssertTrue(line.hasSuffix(entry.sizeText), line) }
    }

    func testCheckGGUF() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gguf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = dir.appendingPathComponent("model.gguf")
        try Data("GGUF\u{3}\u{0}rest".utf8).write(to: good)
        XCTAssertNoThrow(try ModelPickerList.checkGGUF(good))
        let wrongExt = dir.appendingPathComponent("model.bin")
        try Data("GGUF".utf8).write(to: wrongExt)
        XCTAssertThrowsError(try ModelPickerList.checkGGUF(wrongExt)) { XCTAssertTrue("\($0.localizedDescription)".contains("not a GGUF model")) }
        let fake = dir.appendingPathComponent("fake.gguf")
        try Data("PK\u{3}\u{4}zip".utf8).write(to: fake)
        XCTAssertThrowsError(try ModelPickerList.checkGGUF(fake)) { XCTAssertTrue("\($0.localizedDescription)".contains("not a GGUF model file")) }
    }
}
