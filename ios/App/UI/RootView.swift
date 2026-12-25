import SwiftUI

enum RootTab: String, Hashable {
    case dictation, notetaker, history, settings
}

/// The tab bar from the approved mockup: Dictation, Notetaker, History, Settings.
struct RootView: View {
    @State private var tab = ProofLaunch.tab ?? .dictation
    @State private var notePath: [UUID] = []

    init() { ProofLaunch.prepare() }

    var body: some View {
        TabView(selection: $tab) {
            DictationHomeView()
                .tabItem { Label("Dictation", systemImage: "mic") }
                .tag(RootTab.dictation)
            NotetakerView(path: $notePath)
                .tabItem { Label("Notetaker", systemImage: "waveform") }
                .tag(RootTab.notetaker)
            HistoryView()
                .tabItem { Label("History", systemImage: "clock") }
                .tag(RootTab.history)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(RootTab.settings)
        }
        .environment(\.openNotetaker, { tab = .notetaker })
        .task {
            NoteRecorder.shared.resumePending()
            await ProofLaunch.run(openNote: { notePath = [$0] })
        }
    }
}
