import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Settings tabs for v1.1 (DICT-11, DICT-14, DICT-15): native grouped forms, plain words,
// sub-settings only when their switch is on, nothing to type that a picker can do.

/// A row label with a title and a smaller line under it.
private struct RowLabel: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: Dictation

struct DictationSettingsTab: View {
    @ObservedObject private var dictation = DictationController.shared
    @StateObject private var recorder = ShortcutRecorder()
    @AppStorage(DictationKey.historyDays) private var historyDays = HistoryKeep.defaultDays

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { dictation.isOn }, set: { dictation.setEnabled($0) })) {
                    RowLabel(title: "Dictation", detail: "Speak and the words are typed where your cursor is.")
                }
                .toggleStyle(.switch)
                if let note = dictation.note {
                    Label(note, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            if dictation.isOn {
                Section("Shortcut") {
                    LabeledContent {
                        shortcutButton
                    } label: {
                        RowLabel(
                            title: "Shortcut",
                            detail: recorder.isRecording ? "Press the keys now… Esc cancels." : "Click, then press the keys you want. Esc cancels."
                        )
                    }
                    if let other = dictation.otherDictationApp {
                        Label(other, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let hint = recorder.hint {
                        Label(hint, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Picker("How the shortcut works", selection: Binding(get: { dictation.mode }, set: { dictation.setMode($0) })) {
                        Text("Hold to talk").tag(DictationMode.hold)
                        Text("Press to start / stop").tag(DictationMode.toggle)
                    }
                    .pickerStyle(.segmented)
                    Text(modeExplanation)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section("Permissions") {
                    ForEach(DictationCapability.allCases, id: \.self) { capability in
                        permissionRow(capability)
                    }
                }
                Section("History") {
                    Picker(selection: $historyDays) {
                        ForEach(HistoryKeep.choices, id: \.days) { choice in
                            Text(choice.title).tag(choice.days)
                        }
                    } label: {
                        RowLabel(title: "Keep history for", detail: "Kept on this Mac only.")
                    }
                    .pickerStyle(.menu)
                    LabeledContent {
                        Button("Show History…") { HistoryWindow.shared.show() }
                    } label: {
                        RowLabel(title: "History", detail: "Every dictation, also when it could not be typed.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            recorder.onRecorded = { DictationController.shared.setShortcut($0) }
            if dictation.isOn { dictation.permissions.refresh() }
        }
        .onDisappear { recorder.cancel() }
    }

    private var modeExplanation: String {
        switch dictation.mode {
        case .hold: return "Hold to talk: hold the keys while you speak, let go to type."
        case .toggle: return "Press to start / stop: press once to start, press again (or close the bubble) to type. Stops by itself after 10 minutes."
        }
    }

    private var shortcutButton: some View {
        Button {
            if recorder.isRecording { recorder.cancel() } else { recorder.start() }
        } label: {
            Text(recorder.isRecording ? (recorder.preview?.displayName ?? "Press keys…") : dictation.shortcut.displayName)
                .fontWeight(.medium)
                .frame(minWidth: 90)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(recorder.isRecording ? 1 : 0)
                .allowsHitTesting(false)
        )
        .accessibilityLabel(recorder.isRecording ? "Recording shortcut" : "Shortcut \(dictation.shortcut.displayName)")
    }

    private func permissionRow(_ capability: DictationCapability) -> some View {
        let info: (String, String) = {
            switch capability {
            case .microphone: return ("Microphone", "To hear you.")
            case .listen: return ("Input Monitoring", "To see your shortcut.")
            case .post: return ("Accessibility", "To type the words into the app.")
            }
        }()
        return LabeledContent {
            if dictation.permissions.capabilities.has(capability) {
                Text("✓ Allowed").foregroundStyle(.green)
            } else {
                Button("Allow…") { dictation.permissions.openSettings(for: capability) }
            }
        } label: {
            RowLabel(title: info.0, detail: info.1)
        }
    }
}

// MARK: Calls

struct CallsSettingsTab: View {
    @AppStorage(Prefs.Key.autoRecord) private var autoRecord = true
    @AppStorage(Prefs.Key.allowlist) private var allowlist = Prefs.defaultAllowlist
    @AppStorage(Prefs.Key.ignoreList) private var ignoreList = Prefs.defaultIgnoreList
    @AppStorage(Prefs.Key.startAfterSeconds) private var startAfter = 3.0
    @AppStorage(Prefs.Key.stopAfterSeconds) private var stopAfter = 20.0

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $autoRecord) {
                    RowLabel(title: "Record calls automatically", detail: "Starts when a call app uses the microphone.")
                }
                .toggleStyle(.switch)
            }
            if autoRecord {
                Section("Call apps") {
                    AppListEditor(text: $allowlist, addTitle: "Add call apps")
                }
                Section("Never record these apps") {
                    AppListEditor(text: $ignoreList, addTitle: "Add apps never to record")
                }
                Section {
                    Picker("Start after the mic is in use for", selection: $startAfter) {
                        ForEach(DelayChoices.options(DelayChoices.start, including: startAfter), id: \.self) {
                            Text(DelayChoices.label($0)).tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                    Picker("Stop after the mic is free for", selection: $stopAfter) {
                        ForEach(DelayChoices.options(DelayChoices.stop, including: stopAfter), id: \.self) {
                            Text(DelayChoices.label($0)).tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// One entry of an app list as a row: the app's icon and name, or the raw entry when no app
/// matches (a name fragment such as "superwhisper", or an app that is not installed).
struct AppRow: Identifiable {
    let entry: String
    let name: String
    let icon: NSImage?
    var id: String { entry }

    private static var cache: [String: (String, NSImage?)] = [:]

    @MainActor
    static func resolve(_ entry: String) -> AppRow {
        if let hit = cache[entry] { return AppRow(entry: entry, name: hit.0, icon: hit.1) }
        var name = entry
        var icon: NSImage?
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry) {
            name = displayName(of: url)
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else if let known = knownNames[entry.lowercased()] {
            name = known + " (not installed)"
        } else if let url = appNamed(entry) {
            icon = NSWorkspace.shared.icon(forFile: url.path) // the text stays the saved fragment
        }
        cache[entry] = (name, icon)
        return AppRow(entry: entry, name: name, icon: icon)
    }

    /// Names for the entries CallScribe ships in its default lists, so an app that is not
    /// installed on this Mac still reads as a name, not an ID.
    static let knownNames: [String: String] = [
        "com.google.chrome": "Google Chrome",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams (classic)",
        "us.zoom.xos": "Zoom",
        "net.whatsapp.whatsapp": "WhatsApp",
        "com.apple.facetime": "FaceTime",
        "company.thebrowser.browser": "Arc",
        "com.brave.browser": "Brave Browser",
        "com.apple.safari": "Safari",
        "hyperwhisper": "HyperWhisper",
        "superwhisper": "superwhisper",
    ]

    static func displayName(of url: URL) -> String {
        let info = Bundle(url: url)?.localizedInfoDictionary ?? [:]
        let base = Bundle(url: url)?.infoDictionary ?? [:]
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = (info[key] ?? base[key]) as? String, !name.isEmpty { return name }
        }
        let shown = FileManager.default.displayName(atPath: url.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    /// An app in /Applications whose name is the entry (case does not matter), for fragments.
    private static func appNamed(_ entry: String) -> URL? {
        guard !entry.contains(".") else { return nil }
        let dir = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let apps = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return apps.first { $0.pathExtension == "app" && $0.deletingPathExtension().lastPathComponent.lowercased() == entry.lowercased() }
    }
}

/// A list of apps with + (Finder picker of apps) and - (remove the selected rows) (DICT-14).
/// The text binding keeps the Prefs format: one entry per line.
struct AppListEditor: View {
    @Binding var text: String
    let addTitle: String
    @State private var selection = Set<String>()

    private static let rowHeight: CGFloat = 26

    var body: some View {
        let rows = AppList.entries(text).map(AppRow.resolve)
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(rows) { row in
                    HStack(spacing: 8) {
                        if let icon = row.icon {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "app.dashed").frame(width: 18, height: 18).foregroundStyle(.secondary)
                        }
                        Text(row.name).lineLimit(1)
                    }
                    .help(row.entry)
                    .tag(row.entry)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(height: Self.rowHeight * CGFloat(min(max(rows.count, 2), 8)) + 6)
            .onDeleteCommand { removeSelected() }
            Divider()
            HStack(spacing: 0) {
                Button { add() } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    .help(addTitle)
                    .accessibilityLabel(addTitle)
                Divider().frame(height: 16)
                Button { removeSelected() } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selection.isEmpty)
                    .help("Remove the selected apps")
                    .accessibilityLabel("Remove the selected apps")
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.title = addTitle
        panel.prompt = "Add"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        text = AppList.adding(ids, to: text)
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        text = AppList.removing(selection, from: text)
        selection = []
    }
}

// MARK: Notes

struct NotesSettingsTab: View {
    @AppStorage(Prefs.Key.myName) private var myName = "Me"
    @AppStorage(Prefs.Key.theirName) private var theirName = "Them"
    @AppStorage(Prefs.Key.notesFolder) private var notesFolder = ""
    @AppStorage(Prefs.Key.noteNameTemplate) private var noteNameTemplate = "{date} {app} call {time}"
    @AppStorage(Prefs.Key.noteTags) private var noteTags = "call"
    @AppStorage(Prefs.Key.noteFrontmatter) private var noteFrontmatter = ""
    @State private var editingFrontmatter = false

    var body: some View {
        Form {
            Section("Names in the transcript") {
                TextField("Your name", text: $myName, prompt: Text("Me"))
                TextField("The other side", text: $theirName, prompt: Text("Them"))
            }
            Section("Notes") {
                Toggle("Save a note for each call", isOn: Binding(
                    get: { NotesSwitch.isOn(folder: notesFolder) },
                    set: { notesFolder = NotesSwitch.folder(afterSetting: $0, current: notesFolder, pick: chooseFolder) }
                ))
                .toggleStyle(.switch)
                if NotesSwitch.isOn(folder: notesFolder) {
                    LabeledContent("Folder") {
                        Button {
                            if let path = chooseFolder() { notesFolder = path }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "folder")
                                Text(NotesSwitch.folderName(notesFolder))
                                Text("▸ Choose…").foregroundStyle(.secondary)
                            }
                        }
                        .help(notesFolder)
                    }
                    TextField(text: $noteNameTemplate, prompt: Text("{date} {app} call {time}")) {
                        RowLabel(title: "File name", detail: "{date} {time} {app}")
                    }
                    TextField("Tags", text: $noteTags, prompt: Text("call"))
                    LabeledContent("Extra frontmatter…") {
                        Button("Edit…") { editingFrontmatter = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $editingFrontmatter) {
            FrontmatterSheet(text: $noteFrontmatter)
        }
    }

    /// The folder picker; nil when canceled.
    private func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Folder for call notes"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if NotesSwitch.isOn(folder: notesFolder) {
            panel.directoryURL = URL(fileURLWithPath: (notesFolder as NSString).expandingTildeInPath, isDirectory: true)
        }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// Extra YAML lines added to each note's frontmatter.
private struct FrontmatterSheet: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Extra frontmatter").font(.headline)
            Text("YAML lines added to the top of each note, for example: project: calls")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: Model

/// Settings > Model (DICT-17): the catalog shared with the iPhone, then "Use a model file…".
struct ModelSettingsTab: View {
    @AppStorage(Prefs.Key.model) private var model = Prefs.defaultModel
    @ObservedObject private var library = ModelLibrary.shared

    var body: some View {
        let pick = ModelPick(pref: model)
        Form {
            Section {
                ForEach(library.rows(pick: pick)) { row in
                    ModelRowView(row: row, library: library)
                }
                fileRow(pick)
            } footer: {
                Text("Runs on this Mac; nothing is sent anywhere. Sizes are shown before you download. Right-click a downloaded model to delete it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear { library.refresh() }
    }

    @ViewBuilder private func fileRow(_ pick: ModelPick) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if case .custom(let path) = pick {
                    RowLabel(title: (path as NSString).lastPathComponent, detail: path)
                        .textSelection(.enabled)
                } else {
                    RowLabel(title: "Use a model file…", detail: "Any GGUF speech model file from Finder.")
                }
                Spacer()
                if library.checkingFile {
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                } else {
                    if case .custom = pick { InUseLabel() }
                    Button("Choose…") { choose() }
                }
            }
            if let error = library.fileError {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose a speech model file"
        panel.prompt = "Use"
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            library.useFile(url)
        }
    }
}

private struct InUseLabel: View {
    var body: some View {
        Label("In use", systemImage: "checkmark").foregroundStyle(.green)
    }
}

private struct ModelRowView: View {
    let row: ModelRow
    let library: ModelLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                RowLabel(title: row.name, detail: row.detail)
                Spacer()
                trailing
            }
            if let note = row.note {
                Text(note).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contextMenu {
            if row.deletable {
                Button("Delete \(row.name)", role: .destructive) { library.delete(row.id) }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch row.state {
        case .inUse:
            InUseLabel()
        case .downloaded:
            Button("Use") { library.use(row.id) }
        case .notDownloaded:
            Button("Download") { library.download(row.id) }
        case .downloading(let progress):
            ProgressView(value: progress).frame(width: 60)
            Button("Downloading \(Int(progress * 100))%") { library.stop(row.id) }
                .help("Click to stop; Download again resumes it.")
        case .checking:
            ProgressView().controlSize(.small)
            Text("Checking…").foregroundStyle(.secondary)
        case .mismatch:
            Text("File damaged").foregroundStyle(.orange)
            Button("Delete") { library.delete(row.id) }
        }
    }
}
