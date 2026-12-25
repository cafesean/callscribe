import AppKit
import SwiftUI

// The Dictation History window (DICT-16): search, rows newest first with Copy, Delete from the
// row's context menu, Clear all with a confirm. Opened from the menu's "History…".

@MainActor
final class HistoryWindow {
    static let shared = HistoryWindow()
    private var window: NSWindow?

    /// Opens (or brings back) the window and activates the app, so it comes to the front.
    func show() {
        let window = self.window ?? make()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func make() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Dictation History"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 420, height: 280)
        window.contentView = NSHostingView(rootView: DictationHistoryView(history: .shared))
        window.center()
        window.setFrameAutosaveName("DictationHistory")
        return window
    }
}

struct DictationHistoryView: View {
    @ObservedObject var history: DictationHistory
    @State private var query = ""
    @State private var confirmClear = false

    var body: some View {
        let rows = DictationHistory.search(history.entries, query)
        VStack(spacing: 0) {
            HistorySearchField(text: $query)
                .padding(.horizontal, 20)
                .padding(.top, 12)
            if rows.isEmpty {
                Spacer()
                Text(history.entries.isEmpty ? "No dictations yet" : "No matches")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                Form {
                    Section {
                        ForEach(rows) { entry in
                            HistoryRow(entry: entry) { history.delete(entry.id) }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            HStack {
                Spacer()
                Button("Clear all…") { confirmClear = true }
                    .disabled(history.entries.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
            .padding(.top, rows.isEmpty ? 14 : 0)
        }
        .frame(minWidth: 420, minHeight: 280)
        .confirmationDialog("Clear all dictation history?", isPresented: $confirmClear) {
            Button("Clear All", role: .destructive) { history.clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every saved dictation on this Mac is deleted. This cannot be undone.")
        }
    }
}

private struct HistoryRow: View {
    let entry: DictationEntry
    let delete: () -> Void
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(DictationHistory.timeLabel(entry.date))
                Text(entry.appName).lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(width: 104, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(entry.text.isEmpty ? "No text" : entry.text)
                    .foregroundStyle(entry.text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                OutcomeBadge(outcome: entry.outcome)
            }
            Spacer(minLength: 8)
            Button(copied ? "Copied" : "Copy", action: copy)
                .disabled(entry.text.isEmpty)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Copy", action: copy).disabled(entry.text.isEmpty)
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
    }

    private func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(entry.text, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

private struct OutcomeBadge: View {
    let outcome: DictationOutcome

    var body: some View {
        Text(outcome.badge)
            .font(.caption2)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }

    private var color: Color {
        switch outcome {
        case .typed: return .green
        case .copiedOnly: return .orange
        case .failed: return .red
        case .nothingHeard: return .secondary
        }
    }
}

/// A native search field (NSSearchField) bound to text.
private struct HistorySearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        @objc func changed(_ field: NSSearchField) { text.wrappedValue = field.stringValue }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }
}
