import CallScribeEngine
import CallScribeKit
import Foundation

/// Debug-only launch arguments that put a screen in a given state for simulator screenshots
/// (there is no tapping from the command line). Release builds ignore them.
///   -proofTab dictation|notetaker|history|settings   open that tab
///   -proofModelPicker                                 open Settings > Speech model
///   -proofDownload <model id>                         start that download
///   -proofSeedHistory                                 add sample dictations when History is empty
///   -proofNoteFromSelftest                            make a note from the bundled selftest.wav (real transcript)
///   -proofOpenNote                                    open the newest note
///   -proofRecord                                      start a Notetaker recording
///   -proofImportFile <path>                           run "Use a model file…" on that file
///   -proofStopAfter <seconds>                         stop that recording after so long and open its note
///   -proofSession                                     start the listening session (saved length)
///   -proofKeyboardOut <path>                         the keyboard writes its state and element frames there (IOS-09 proof)
///   -proofSessionCycle <n>                            then turn it off and on n times (-proofCycleWait s apart, 2 by default)
///   -proofOpenURL <url>                               handle that URL as if opened (callscribe://start-session shows
///                                                     Go back; on a simulator with an older CallScribe install the
///                                                     scheme opens that app instead)
enum ProofLaunch {
    #if DEBUG
    private static let args = ProcessInfo.processInfo.arguments
    #else
    private static let args: [String] = []
    #endif

    private static func has(_ flag: String) -> Bool { args.contains(flag) }
    private static func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static var tab: RootTab? {
        if has("-proofModelPicker") { return .settings }
        return value("-proofTab").flatMap(RootTab.init(rawValue:))
    }

    static var openModelPicker: Bool { has("-proofModelPicker") }

    /// Runs before the first screen loads, so the screens read the seeded rows at once.
    @MainActor
    static func prepare() {
        guard !prepared else { return }
        prepared = true
        if has("-proofSeedHistory") { seedHistory() }
    }

    @MainActor private static var prepared = false

    @MainActor
    static func run(openNote: (UUID) -> Void) async {
        guard !args.isEmpty else { return }
        if let id = value("-proofDownload"), let entry = ModelLibrary.shared.store.catalog.entry(id) {
            ModelLibrary.shared.download(entry)
        }
        if let path = value("-proofKeyboardOut") { AppGroup.defaults.set(path, forKey: "proofKeyboardOut") }
        if let path = value("-proofImportFile") { ModelLibrary.shared.importFile(URL(fileURLWithPath: path)) }
        if has("-proofNoteFromSelftest"), let wav = Bundle.main.url(forResource: "selftest", withExtension: "wav") {
            if let samples = try? Audio16k.samples(of: wav) {
                _ = try? NoteRecorder.shared.addNote(samples: samples, title: "Self-test recording")
            }
        }
        if has("-proofOpenNote"), let newest = NoteRecorder.shared.notes.first { openNote(newest.id) }
        if has("-proofSession") { AppServices.shared.startSession(length: .saved) }
        if let n = value("-proofSessionCycle").flatMap(Int.init) {
            for i in 1 ... max(1, n) {
                try? await Task.sleep(for: .seconds(value("-proofCycleWait").flatMap(Double.init) ?? 2))
                AppServices.shared.stopSession()
                try? await Task.sleep(for: .seconds(1))
                AppServices.shared.startSession(length: .saved)
                NSLog("CallScribe: proof session cycle \(i) of \(n)")
            }
        }
        if let s = value("-proofOpenURL"), let url = URL(string: s) { AppServices.shared.handle(url: url) }
        if has("-proofRecord") { await NoteRecorder.shared.start() }
        if let seconds = value("-proofStopAfter").flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(seconds))
            if let id = NoteRecorder.shared.stop() { openNote(id) }
        }
    }

    @MainActor
    private static func seedHistory() {
        // Always the same rows (a run of the keyboard proof adds its own), newest three as in the mockup.
        let store = HistoryStore()
        try? store.clear()
        let now = Date()
        let samples: [(TimeInterval, String?, String, DictationOutcome)] = [
            (-26 * 3600, "Mail", "Thanks, I'll send the deck tonight.", .typed),
            (-60 * 60, nil, "Search for flights to Bali next Friday", .failed),
            (-30 * 60, "Notes", "Buy milk, eggs and coffee", .typed),
            (-5 * 60, "Slack", "Ship it after the review", .copiedOnly),
            (-3 * 60, "Messages", "Yes, I'll book a table for four", .typed),
        ]
        for (offset, app, text, outcome) in samples {
            try? store.append(DictationEntry(date: now.addingTimeInterval(offset), appName: app, text: text, seconds: 2.5, outcome: outcome))
        }
    }
}
