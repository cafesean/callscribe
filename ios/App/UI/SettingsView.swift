import CallScribeKit
import SwiftUI

/// Settings: speech model, dictation options, history keep-for.
struct SettingsView: View {
    @ObservedObject private var library = ModelLibrary.shared
    @ObservedObject private var services = AppServices.shared
    @AppStorage("sessionLength", store: AppGroup.defaults) private var lengthRaw = SessionLength.fifteenMinutes.rawValue
    @AppStorage(ActiveModel.dictationModeKey, store: AppGroup.defaults) private var modeRaw = DictationMode.toggle.rawValue
    @AppStorage(SharedKey.historyKeepDays, store: AppGroup.defaults) private var keepDays = HistoryKeep.defaultDays
    @State private var path: [String] = ProofLaunch.openModelPicker ? ["models"] : []

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    NavigationLink(value: "models") {
                        LabeledContent("Speech model", value: library.activeName)
                    }
                } footer: {
                    Text("Dictation and Notetaker use this model. It runs on this iPhone; nothing is sent anywhere.")
                }

                Section("Dictation") {
                    Picker("Listening session", selection: Binding(
                        get: { SessionLength(rawValue: lengthRaw) ?? .fifteenMinutes },
                        set: { next in
                            lengthRaw = next.rawValue
                            if services.sessionOn { services.startSession(length: next) }
                        }
                    )) {
                        ForEach(SessionLength.allCases, id: \.self) { Text($0.uiTitle).tag($0) }
                    }
                    Picker("How the mic button works", selection: $modeRaw) {
                        ForEach([DictationMode.toggle, .hold], id: \.self) { Text($0.uiTitle).tag($0.rawValue) }
                    }
                }

                Section {
                    Picker("Keep history for", selection: $keepDays) {
                        ForEach(HistoryKeep.choices, id: \.days) { Text($0.title).tag($0.days) }
                    }
                } header: {
                    Text("History")
                } footer: {
                    Text("Kept on this iPhone only.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: String.self) { _ in ModelPickerView() }
            .recordingBanner()
        }
    }
}
