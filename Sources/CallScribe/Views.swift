import AppKit
import SwiftUI

struct CallScribeApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(state)
        } label: {
            if state.isRecording {
                // Live proof that sound is arriving: the last call and mic levels.
                let call = Meter.bar(state.callLevels.last ?? 0)
                let mic = Meter.bar(state.micLevels.last ?? 0)
                Text("\(state.micWarning == nil ? "●" : "⚠︎") \(call)\(mic)")
            } else {
                Image(systemName: state.transcribing > 0 ? "ellipsis.circle" : "waveform")
            }
        }
        Settings {
            SettingsView()
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject var state: AppState
    @AppStorage(Prefs.Key.autoRecord) private var autoRecord = true
    @State private var login = LoginItem.enabled

    var body: some View {
        Text(state.statusLine)
        if state.isRecording {
            Text("Call  \(Meter.strip(state.callLevels))")
                .font(.system(.body, design: .monospaced))
            Text("Mic   \(Meter.strip(state.micLevels))")
                .font(.system(.body, design: .monospaced))
            if let warning = state.micWarning {
                Text("⚠︎ \(warning)")
            }
        }
        Divider()
        if state.isRecording {
            Button("Stop Recording") { state.stop() }
        } else {
            Button("Start Recording") { state.startManual() }
        }
        Toggle("Auto-record Calls", isOn: $autoRecord)
        Divider()
        Button("Open Last Transcript") { state.openLastTranscript() }
            .disabled(state.lastTranscript == nil)
        Button("Open Recordings Folder") {
            try? FileManager.default.createDirectory(at: Paths.recordings, withIntermediateDirectories: true)
            NSWorkspace.shared.open(Paths.recordings)
        }
        Divider()
        Toggle("Start at Login", isOn: Binding(
            get: { login },
            set: { LoginItem.set($0); login = LoginItem.enabled }
        ))
        SettingsLink { Text("Settings…") }
        Button("Quit CallScribe") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct SettingsView: View {
    @AppStorage(Prefs.Key.myName) private var myName = "Me"
    @AppStorage(Prefs.Key.theirName) private var theirName = "Them"
    @AppStorage(Prefs.Key.notesFolder) private var notesFolder = ""
    @AppStorage(Prefs.Key.noteNameTemplate) private var noteNameTemplate = "{date} {app} call {time}"
    @AppStorage(Prefs.Key.noteTags) private var noteTags = "call"
    @AppStorage(Prefs.Key.noteFrontmatter) private var noteFrontmatter = ""
    @AppStorage(Prefs.Key.model) private var model = Prefs.defaultModel
    @AppStorage(Prefs.Key.language) private var language = "en"
    @AppStorage(Prefs.Key.allowlist) private var allowlist = Prefs.defaultAllowlist
    @AppStorage(Prefs.Key.ignoreList) private var ignoreList = Prefs.defaultIgnoreList
    @AppStorage(Prefs.Key.startAfterSeconds) private var startAfter = 3.0
    @AppStorage(Prefs.Key.stopAfterSeconds) private var stopAfter = 20.0

    var body: some View {
        TabView {
            Form {
                TextField("Your name (mic track)", text: $myName)
                TextField("Other side (call track)", text: $theirName)
                HStack {
                    TextField("Notes folder (empty = off)", text: $notesFolder)
                    Button("Choose…") { chooseFolder() }
                }
                TextField("Note file name", text: $noteNameTemplate)
                Text("Tokens: {date} {time} {app}").font(.caption).foregroundStyle(.secondary)
                TextField("Note tags (comma separated)", text: $noteTags)
                VStack(alignment: .leading) {
                    Text("Extra frontmatter lines (YAML)")
                    TextEditor(text: $noteFrontmatter).font(.system(.body, design: .monospaced)).frame(height: 60)
                }
            }
            .tabItem { Label("Output", systemImage: "doc.text") }

            Form {
                TextField("WhisperKit model", text: $model)
                TextField("Language (empty = detect)", text: $language)
                Text("Models download to ~/Library/Application Support/CallScribe/Models.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .tabItem { Label("Transcription", systemImage: "waveform") }

            Form {
                VStack(alignment: .leading) {
                    Text("Call apps (bundle IDs, one per line)")
                    TextEditor(text: $allowlist).font(.system(.body, design: .monospaced)).frame(height: 140)
                }
                VStack(alignment: .leading) {
                    Text("Ignore (dictation apps; name or bundle ID fragments)")
                    TextEditor(text: $ignoreList).font(.system(.body, design: .monospaced)).frame(height: 50)
                }
                Stepper("Start after mic held \(Int(startAfter)) s", value: $startAfter, in: 0 ... 30)
                Stepper("Stop after mic free \(Int(stopAfter)) s", value: $stopAfter, in: 5 ... 120, step: 5)
            }
            .tabItem { Label("Detection", systemImage: "phone") }
        }
        .padding()
        .frame(width: 520, height: 380)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            notesFolder = url.path
        }
    }
}
