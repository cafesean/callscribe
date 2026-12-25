import CallScribeKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings > Speech model (IOS-02), built to the approved mockup.
struct ModelPickerView: View {
    @ObservedObject var library = ModelLibrary.shared
    @State private var confirm: ModelEntry?
    @State private var picking = false

    var body: some View {
        List {
            Section {
                ForEach(library.catalog) { entry in
                    ModelRow(entry: entry, state: library.state(entry), library: library, confirm: $confirm)
                        .swipeActions(edge: .trailing) {
                            if library.state(entry).canDelete {
                                Button("Delete", role: .destructive) { library.delete(entry) }
                            }
                        }
                }
            } footer: {
                Text("Runs on this phone; nothing is sent anywhere. Swipe left on a downloaded model to delete it.")
            }

            // The approved frame has the dictation options under the model list.
            Section {
                DictationSettingsRows()
            } header: {
                // Approved frame: a small gray semibold title (12 px at 300 px wide, footnote on the phone).
                Text("Dictation").font(.footnote.weight(.semibold)).foregroundStyle(Color.secondary).textCase(nil)
            }

            Section {
                ForEach(library.customFiles, id: \.self) { url in
                    CustomFileRow(url: url, library: library)
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) { library.deleteCustom(url) }
                        }
                }
                Button { picking = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use a model file…").foregroundStyle(Color.accentColor)
                            Text("A GGUF speech model from Files.").font(.footnote).foregroundStyle(Color(.secondaryLabel))
                        }
                        Spacer()
                        if library.importing { ProgressView() }
                    }
                }
                .disabled(library.importing)
            } header: {
                if !library.customFiles.isEmpty { Text("Your files") }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Speech model")
        .confirmationDialog(
            confirm.map { "Download \($0.name)?" } ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
            titleVisibility: .visible, presenting: confirm
        ) { entry in
            Button("Download \(entry.sizeText)") { library.download(entry) }
        } message: { entry in
            Text("\(entry.sizeText) will be downloaded once and kept on this iPhone.")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data]) { result in
            switch result {
            case .success(let url): library.importFile(url)
            case .failure(let error): library.message = error.localizedDescription
            }
        }
        .alert("Speech model", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.message ?? "")
        }
    }
}

private struct ModelRow: View {
    let entry: ModelEntry
    let state: ModelRowState
    let library: ModelLibrary
    @Binding var confirm: ModelEntry?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(ModelPickerList.subtitle(entry)).font(.footnote).foregroundStyle(.secondary)
                if case .notInstalled(selected: true, _) = state {
                    Text("Selected, not downloaded yet").font(.footnote).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trailing: some View {
        switch state {
        case .inUse:
            InUseBadge()
        case .installed:
            Button("Use") { library.use(entry) }.modifier(GrayButton())
        case .notInstalled:
            Button(state.title) { confirm = entry }.modifier(GrayButton())
        case .downloading:
            // Approved frame: the button reads "Downloading 42%"; tapping it stops the download.
            Button { library.cancel(entry) } label: { Text(state.title).monospacedDigit() }
                .modifier(GrayButton())
                .accessibilityHint("Stops the download")
                .accessibilityIdentifier("model.stopDownload")
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct CustomFileRow: View {
    let url: URL
    @ObservedObject var library: ModelLibrary

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(url.deletingPathExtension().lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text("Your file · \(ModelLibrary.sizeText(url))").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if library.activeCustom?.standardizedFileURL == url.standardizedFileURL {
                InUseBadge()
            } else {
                Button("Use") { library.useCustom(url) }.modifier(GrayButton())
            }
        }
    }
}

private struct InUseBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
            Text("In use")
        }
        .foregroundStyle(.green)
    }
}

/// The gray row button of the approved frames (Download, Use, Copy, Share).
struct GrayButton: ViewModifier {
    func body(content: Content) -> some View {
        content.buttonStyle(.bordered).controlSize(.small).tint(.gray).foregroundStyle(.primary)
    }
}
