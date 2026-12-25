import CallScribeKit
import SwiftUI
import UIKit

/// One note: editable title, date and length, Transcript | My thoughts, Copy, Share.
struct NoteDetailView: View {
    let id: UUID
    @ObservedObject private var recorder = NoteRecorder.shared
    @State private var title = ""
    @State private var thoughts = ""
    @State private var tab = Tab.transcript
    @State private var copied = false
    @FocusState private var thoughtsFocused: Bool

    enum Tab: String, CaseIterable { case transcript = "Transcript", thoughts = "My thoughts" }

    private var note: Note? { recorder.notes.first { $0.id == id } }

    var body: some View {
        Group {
            if let note {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        TextField("Title", text: $title, axis: .vertical)
                            .font(.title2.bold())
                            .submitLabel(.done)
                            .onSubmit { recorder.save(id, title: title) }
                        Text("\(note.date.formatted(date: .abbreviated, time: .shortened)) · \(NoteStore.lengthText(note.seconds))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Picker("Show", selection: $tab) {
                            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        content(note)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("note.body")
                        HStack(spacing: 10) {
                            Button(copied ? "Copied" : "Copy") { copy(note) }
                                .buttonStyle(.bordered)
                                .disabled(shareText(note).isEmpty)
                            ShareLink(item: shareText(note), subject: Text(title)) { Text("Share") }
                                .buttonStyle(.bordered)
                                .disabled(shareText(note).isEmpty)
                        }
                    }
                    .padding()
                }
                .background(Color(.systemGroupedBackground))
                .scrollDismissesKeyboard(.interactively)
            } else {
                ContentUnavailableView("Note deleted", systemImage: "trash")
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if thoughtsFocused {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { thoughtsFocused = false } }
            }
        }
        .onAppear {
            title = note?.title ?? ""
            thoughts = note?.thoughts ?? ""
        }
        .onChange(of: thoughts) { _, value in recorder.save(id, thoughts: value) }
        .onDisappear { if !title.isEmpty, title != note?.title { recorder.save(id, title: title) } }
        .recordingBanner()
    }

    @ViewBuilder private func content(_ note: Note) -> some View {
        switch tab {
        case .transcript:
            switch note.status {
            case .ready:
                Text(note.transcript.isEmpty ? "Nothing was heard in this recording." : note.transcript)
                    .foregroundStyle(note.transcript.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
            case .transcribing, .recording:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(note.status == .recording ? "Recording…" : "Making the transcript on this iPhone… \(Int((recorder.transcribing[note.id] ?? 0) * 100))%")
                        .foregroundStyle(.secondary)
                }
            case .failed:
                VStack(alignment: .leading, spacing: 10) {
                    Text(note.error ?? "The transcript could not be made.").foregroundStyle(.secondary)
                    Button("Try again") { recorder.retry(note.id) }.buttonStyle(.bordered)
                }
            }
        case .thoughts:
            TextField("Your own notes on this meeting", text: $thoughts, axis: .vertical)
                .lineLimit(6 ... 40)
                .focused($thoughtsFocused)
        }
    }

    private func shareText(_ note: Note) -> String {
        switch tab {
        case .transcript: return note.status == .ready ? note.transcript : ""
        case .thoughts: return thoughts
        }
    }

    private func copy(_ note: Note) {
        UIPasteboard.general.string = shareText(note)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
