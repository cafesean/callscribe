import AppKit
import SwiftUI

struct CallScribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(state)
        } label: {
            MenuBarLabel(state: state)
        }
        Settings {
            SettingsView()
        }
    }
}

/// The menu bar icon: call meters while recording, otherwise the dictation or transcription state.
struct MenuBarLabel: View {
    @ObservedObject var state: AppState
    @ObservedObject private var dictation = DictationController.shared

    var body: some View {
        switch dictation.state {
        case .starting, .listening:
            Image(systemName: "mic.fill")
        case .transcribing, .inserting:
            Image(systemName: "text.cursor")
        case .off, .idle:
            if state.isRecording {
                // Live proof that sound is arriving: the last call and mic levels.
                let call = Meter.bar(state.callLevels.last ?? 0)
                let mic = Meter.bar(state.micLevels.last ?? 0)
                Text("\(state.micWarning == nil ? "●" : "⚠︎") \(call)\(mic)")
            } else {
                Image(systemName: state.transcribing > 0 ? "ellipsis.circle" : "waveform")
            }
        }
    }
}

/// Dictation lines in the menu: state, what is missing with a button to fix it, the last outcome,
/// Copy Last Dictation and History….
struct DictationMenuSection: View {
    @ObservedObject private var dictation = DictationController.shared

    var body: some View {
        Text(dictation.statusText)
        if dictation.isOn {
            ForEach(dictation.missing, id: \.self) { capability in
                Text("⚠︎ \(capability.missingText)")
                Button(capability.fixTitle) { dictation.permissions.openSettings(for: capability) }
            }
            if let note = dictation.note { Text("⚠︎ \(note)") }
            if let other = dictation.otherDictationApp { Text("⚠︎ \(other)") }
            if let message = dictation.message { Text(message) }
            Button("Copy Last Dictation") { dictation.copyLast() }
                .disabled(dictation.lastText == nil)
        } else if let note = dictation.note {
            Text("⚠︎ \(note)")
        }
        Button("History…") { HistoryWindow.shared.show() } // DICT-16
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
        DictationMenuSection()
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

/// Settings (DICT-15): Dictation, Calls, Notes and Model, each a native grouped form. The window
/// takes each tab's size; a tab taller than that scrolls rather than clipping.
struct SettingsView: View {
    @ObservedObject private var dictation = DictationController.shared
    @AppStorage(Prefs.Key.autoRecord) private var autoRecord = true
    @AppStorage(Prefs.Key.notesFolder) private var notesFolder = ""

    static let width: CGFloat = 540

    var body: some View {
        TabView {
            DictationSettingsTab()
                .frame(width: Self.width, height: dictation.isOn ? 580 : 150)
                .tabItem { Label("Dictation", systemImage: "mic") }
            CallsSettingsTab()
                .frame(width: Self.width, height: autoRecord ? 640 : 150)
                .tabItem { Label("Calls", systemImage: "phone") }
            NotesSettingsTab()
                .frame(width: Self.width, height: NotesSwitch.isOn(folder: notesFolder) ? 440 : 280)
                .tabItem { Label("Notes", systemImage: "note.text") }
            ModelSettingsTab()
                .frame(width: Self.width, height: 420)
                .tabItem { Label("Model", systemImage: "waveform") }
        }
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }
}
