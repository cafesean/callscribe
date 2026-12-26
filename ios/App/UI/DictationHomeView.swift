import CallScribeKit
import SwiftUI
import UIKit

/// The Dictation tab, as in the approved mockup (history-and-iphone.png, right phone): the
/// listening session switch with its one-line status, then the latest dictations. Keyboard setup
/// shows only until the HyprVox keyboard is added. The session length lives in Settings.
struct DictationHomeView: View {
    @ObservedObject private var services = AppServices.shared
    @StateObject private var history = HistoryModel()
    @AppStorage("sessionLength", store: AppGroup.defaults) private var lengthRaw = SessionLength.fifteenMinutes.rawValue
    @State private var copied: UUID?

    private var length: SessionLength { SessionLength(rawValue: lengthRaw) ?? .fifteenMinutes }

    var body: some View {
        NavigationStack {
            Form {
                // Approved frame: the title line with the switch, then the status line under it, full width.
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Listening session", isOn: Binding(
                            get: { services.sessionOn },
                            set: { $0 ? services.startSession(length: length) : services.stopSession() }
                        ))
                        .accessibilityIdentifier("dict.session")
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(Self.sessionText(on: services.sessionOn, endsAt: services.sessionEndsAt, length: length, now: context.date))
                                .font(.footnote).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("dict.sessionText")
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("dict.sessionCard")
                }

                if !Self.keyboardAdded {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Add the HyprVox keyboard")
                            Text("Settings › General › Keyboard › Keyboards › Add New Keyboard › HyprVox, then tap it and turn on Allow Full Access.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                }

                Section {
                    let recent = Array(history.rows("").prefix(3))
                    if recent.isEmpty {
                        Text("Your dictations show here.").foregroundStyle(.secondary)
                    } else {
                        ForEach(recent) { entry in
                            HistoryRow(entry: entry, copied: copied == entry.id) { copy(entry) }
                        }
                    }
                } header: {
                    SectionTitle("History")
                }
            }
            .listRowSpacing(HistoryRow.cardGap)
            .navigationTitle("HyprVox")
            .recordingBanner()
            .onAppear { history.reload() }
        }
    }

    private func copy(_ entry: DictationEntry) {
        UIPasteboard.general.string = entry.text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation { copied = entry.id }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { if copied == entry.id { copied = nil } }
        }
    }

    /// The keyboard shows in the system keyboard list once the user added it.
    static var keyboardAdded: Bool {
        let list = UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String] ?? []
        return list.contains { $0.hasPrefix("com.cafesean.hyprvox.keyboard") }
    }

    static func sessionText(on: Bool, endsAt: Date?, length: SessionLength, now: Date) -> String {
        guard on else {
            return "Off. Turn it on and the keyboard records at once for \(length == .always ? "as long as it stays on" : length.uiTitle)."
        }
        guard let endsAt else { return "On until you turn it off. The keyboard records at once. Orange dot shows while on." }
        let minutes = max(1, Int((endsAt.timeIntervalSince(now) / 60).rounded(.up)))
        return "On for \(minutes) more min (until \(endsAt.formatted(date: .omitted, time: .shortened))). The keyboard records at once. Orange dot shows while on."
    }
}
