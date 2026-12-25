import CallScribeKit
import SwiftUI

@main
struct CallScribeApp: App {
    @StateObject private var session = ListeningSession.shared

    init() {
        if SelfTest.requested {
            Task.detached { await SelfTest.run() }
            return
        }
        DictationService.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            PlaceholderView()
                .environmentObject(session)
                .onOpenURL { url in
                    // callscribe://session/start from the keyboard: start the session, then the
                    // user goes back with the system "< Back" link.
                    guard url.host == "session", url.path == "/start" else { return }
                    Task { await PlaceholderView.startSession(session) }
                }
        }
    }
}

/// Plain placeholder until the screens are built from the approved mockup.
struct PlaceholderView: View {
    @EnvironmentObject var session: ListeningSession
    @State private var length: ListeningState.Length = .fifteenMinutes
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Listening session") {
                    Text(session.isLive ? "On" : "Off")
                    Picker("Length", selection: $length) {
                        ForEach(ListeningState.Length.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Button(session.isLive ? "Stop" : "Start") {
                        if session.isLive { session.stop() } else { Task { message = await Self.startSession(session, length: length) } }
                    }
                }
                Section("Model") {
                    let store = DictationService.shared.models
                    ForEach(store.catalog.models) { model in
                        Text("\(model.name), \(model.sizeText)\(store.isInstalled(model.id) ? ", downloaded" : "")\(store.activeModelID == model.id ? ", active" : "")")
                    }
                }
                if !message.isEmpty { Text(message) }
            }
            .navigationTitle("CallScribe")
        }
    }

    @MainActor
    @discardableResult
    static func startSession(_ session: ListeningSession, length: ListeningState.Length? = nil) async -> String {
        guard await ListeningSession.requestMicrophone() else { return "Microphone access is off (Settings > CallScribe)." }
        do {
            try session.start(length: length ?? session.state.length)
            return ""
        } catch {
            return error.localizedDescription
        }
    }
}
