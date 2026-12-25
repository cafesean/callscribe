import CallScribeKit
import SwiftUI

/// The Notetaker tab (IOS-07): big record button, the recording card while recording, notes
/// newest first by day.
struct NotetakerView: View {
    @ObservedObject private var recorder = NoteRecorder.shared
    @Binding var path: [UUID]

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    if recorder.isRecording {
                        RecordingCard()
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    } else {
                        RecordButton { Task { await recorder.start() } }
                            .listRowBackground(Color.clear)
                    }
                }
                ForEach(NoteStore.sections(recorder.notes), id: \.title) { section in
                    Section {
                        ForEach(section.notes) { note in
                            NavigationLink(value: note.id) { NoteRow(note: note, progress: recorder.transcribing[note.id]) }
                                .swipeActions(edge: .trailing) {
                                    if note.status != .recording {
                                        Button("Delete", role: .destructive) { recorder.delete(note.id) }
                                    }
                                }
                        }
                    } header: {
                        SectionTitle(section.title)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(HistoryRow.cardGap)
            .navigationTitle("Notetaker")
            .navigationDestination(for: UUID.self) { id in NoteDetailView(id: id) }
            .alert("Notetaker", isPresented: Binding(get: { recorder.message != nil }, set: { if !$0 { recorder.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(recorder.message ?? "")
            }
        }
    }
}

private struct RecordButton: View {
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Button(action: action) {
                ZStack {
                    Circle().fill(Color.red.opacity(0.18)).frame(width: 112, height: 112)
                    Circle().fill(Color.red).frame(width: 84, height: 84)
                    Image(systemName: "mic.fill").font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Record a note")
            Text("Record a meeting").font(.headline)
            Text("Uses this iPhone's mic and keeps going when the screen is off. The transcript is made on the phone after you stop.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

private struct NoteRow: View {
    let note: Note
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(caption).font(.footnote).foregroundStyle(note.status == .failed ? Color.orange : Color.secondary)
            Text(note.title).lineLimit(1)
        }
    }

    private var caption: String {
        let time = note.date.formatted(date: .omitted, time: .shortened)
        switch note.status {
        case .recording: return "\(time) · recording"
        case .transcribing:
            let percent = progress.map { " \(Int($0 * 100))%" } ?? ""
            return "\(time) · \(NoteStore.lengthText(note.seconds)) · transcribing\(percent)"
        case .failed: return "\(time) · \(NoteStore.lengthText(note.seconds)) · no transcript"
        case .ready: return "\(time) · \(NoteStore.lengthText(note.seconds))"
        }
    }
}
