import CallScribeEngine
import CallScribeKit
import Foundation

/// Hidden debug launch argument (IOS-01 proof):
///   -selftest [<wav>] [-model <gguf>]
/// Transcribes the WAV (default: the bundled say-generated selftest.wav) with the model (default:
/// the default catalog model in Documents or in the App Group Models folder), prints one line
/// "CallScribe selftest: <text>" and exits.
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("-selftest") }

    static func run() async -> Never {
        let args = CommandLine.arguments
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count, !args[i + 1].hasPrefix("-") else { return nil }
            return args[i + 1]
        }
        let wav = value(after: "-selftest").map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.url(forResource: "selftest", withExtension: "wav")!
        let file = ModelCatalog.builtIn.defaultEntry.fileName
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let model = value(after: "-model").map { URL(fileURLWithPath: $0) }
            ?? [documents.appendingPathComponent(file), AppGroup.models.appendingPathComponent(file)]
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let model else { report("FAILED no model (\(file) in Documents or App Group Models)", code: 2) }
        do {
            let started = Date()
            let engine = TranscribeEngine()
            try await engine.load(modelAt: model)
            let loaded = Date()
            let samples = try Audio16k.samples(of: wav)
            let text = try await engine.text(samples)
            let done = Date()
            await engine.unload()
            report(String(format: "%@ [%@, transcribe.cpp %@, %.1f s audio, load %.2f s, run %.2f s]",
                          text, model.lastPathComponent, TranscribeEngine.version, Double(samples.count) / 16000,
                          loaded.timeIntervalSince(started), done.timeIntervalSince(loaded)), code: text.isEmpty ? 1 : 0)
        } catch {
            report("FAILED \(error.localizedDescription)", code: 1)
        }
    }

    private static func report(_ line: String, code: Int32) -> Never {
        print("CallScribe selftest: \(line)")
        NSLog("CallScribe selftest: %@", line)
        fflush(stdout)
        exit(code)
    }
}
