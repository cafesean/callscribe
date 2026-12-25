import CallScribeKit
import SwiftUI
import UIKit

/// The Dictation tab: the listening session (IOS-03) and keyboard setup.
struct DictationHomeView: View {
    @ObservedObject private var services = AppServices.shared
    @AppStorage("sessionLength", store: AppGroup.defaults) private var lengthRaw = SessionLength.fifteenMinutes.rawValue

    private var length: SessionLength { SessionLength(rawValue: lengthRaw) ?? .fifteenMinutes }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { services.sessionOn },
                        set: { $0 ? services.startSession(length: length) : services.stopSession() }
                    )) {
                        Text("Listening session")
                    }
                    Picker("Length", selection: Binding(
                        get: { length },
                        set: { next in
                            lengthRaw = next.rawValue
                            if services.sessionOn { services.startSession(length: next) }
                        }
                    )) {
                        ForEach(SessionLength.allCases, id: \.self) { Text($0.uiTitle).tag($0) }
                    }
                } footer: {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(Self.sessionText(on: services.sessionOn, endsAt: services.sessionEndsAt, length: length, now: context.date))
                    }
                }

                Section {
                    SetupStep(number: 1, title: "Add the keyboard",
                              detail: "Settings > General > Keyboard > Keyboards > Add New Keyboard > CallScribe.")
                    SetupStep(number: 2, title: "Allow Full Access",
                              detail: "Tap CallScribe in that list and turn on Allow Full Access. The keyboard needs it to reach this app; your words stay on this iPhone.")
                    SetupStep(number: 3, title: "Dictate",
                              detail: "In any app, hold the globe key, pick CallScribe and tap the mic.")
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label("Open Settings", systemImage: "gear")
                    }
                } header: {
                    Text("Keyboard setup")
                }
            }
            .navigationTitle("CallScribe")
            .recordingBanner()
        }
    }

    static func sessionText(on: Bool, endsAt: Date?, length: SessionLength, now: Date) -> String {
        guard on else {
            return "Off. Turn it on and the keyboard records at once for \(length == .always ? "as long as it stays on" : length.uiTitle). iOS needs this app open to start it."
        }
        guard let endsAt else { return "On until you turn it off. The keyboard records at once. Orange dot shows while on." }
        let minutes = max(1, Int((endsAt.timeIntervalSince(now) / 60).rounded(.up)))
        return "On for \(minutes) more min (until \(endsAt.formatted(date: .omitted, time: .shortened))). The keyboard records at once. Orange dot shows while on."
    }
}

private struct SetupStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "\(number).circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
