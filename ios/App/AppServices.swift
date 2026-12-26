import CallScribeKit
import Combine
import SwiftUI
import UIKit

/// The app's services in one place (the screens call these; they never touch the mic or the link
/// directly). Call start() once from the App's init and handle(url:) from .onOpenURL.
@MainActor
final class AppServices: ObservableObject {
    static let shared = AppServices()

    /// How long a listening session keeps the mic (setting key "sessionLength" in the shared defaults).
    enum SessionLength: String, CaseIterable, Identifiable, Sendable {
        case fiveMinutes, fifteenMinutes, oneHour, always

        var id: String { rawValue }
        var title: String { listening.title }

        var listening: ListeningState.Length {
            switch self {
            case .fiveMinutes: return .fiveMinutes
            case .fifteenMinutes: return .fifteenMinutes
            case .oneHour: return .oneHour
            case .always: return .always
            }
        }
    }

    static let sessionLengthKey = "sessionLength"

    @Published private(set) var sessionOn = false
    /// nil while off or when the session runs until stopped.
    @Published private(set) var sessionEndsAt: Date?
    /// The saved choice; startSession(length:) updates it.
    @Published private(set) var sessionLength: SessionLength
    /// A Notetaker recording holds the mic (dictation is refused meanwhile).
    @Published private(set) var notetakerRecording = false
    /// The last start failure, in plain words ("Microphone access is off ...").
    @Published private(set) var sessionError: String?

    private let session = ListeningSession.shared
    private let defaults: UserDefaults
    private var started = false
    private var cancellables: Set<AnyCancellable> = []
    private var backWindow: UIWindow?

    private init(defaults: UserDefaults = AppGroup.defaults) {
        self.defaults = defaults
        sessionLength = defaults.string(forKey: Self.sessionLengthKey).flatMap(SessionLength.init(rawValue:)) ?? .fifteenMinutes
    }

    /// Once, from the App's init: the keyboard link, the model preload, the session state.
    func start() {
        guard !started else { return }
        started = true
        DictationService.shared.activateLink()
        session.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in self?.apply(state) }
            .store(in: &cancellables)
        apply(session.state)
    }

    /// callscribe://start-session (from the keyboard; callscribe://session/start also works):
    /// start the session and show "Go back to your app" over whatever screen is open.
    func handle(url: URL) {
        guard url.scheme == "callscribe" else { return }
        let route = ([url.host].compactMap { $0 } + url.pathComponents.filter { $0 != "/" }).joined(separator: "/")
        NSLog("CallScribe: open url route \(route)")
        switch route {
        case "start-session", "session/start":
            start()
            let back = HostReturn.returnApp(in: url).flatMap(HostReturn.backURL)
            Task {
                guard await self.startSessionNow(length: self.sessionLength) else { return }
                // Auto-return (Sean 2026-12-26): the keyboard's app answered the host query: switch back to it at once.
                if let back {
                    NSLog("CallScribe: auto-return to \(back.scheme ?? "?")")
                    UIApplication.shared.open(back) { ok in if !ok { Task { @MainActor in self.showGoBack() } } }
                } else {
                    self.showGoBack()
                }
            }
        default:
            break
        }
    }

    func startSession(length: SessionLength) {
        start()
        Task { await self.startSessionNow(length: length) }
    }

    func stopSession() {
        session.stop()
        hideGoBack()
    }

    // MARK: Internals

    @discardableResult
    private func startSessionNow(length: SessionLength) async -> Bool {
        defaults.set(length.rawValue, forKey: Self.sessionLengthKey)
        sessionLength = length
        guard await ListeningSession.requestMicrophone() else {
            sessionError = "Microphone access is off. Turn it on in Settings > HyprVox > Microphone."
            return false
        }
        do {
            try session.start(length: length.listening)
            sessionError = nil
            return true
        } catch {
            sessionError = error.localizedDescription
            return false
        }
    }

    private func apply(_ state: ListeningState) {
        sessionOn = state.isLive()
        sessionEndsAt = sessionOn ? state.endsAt : nil
        notetakerRecording = state.notetakerRecording
        if !sessionOn { hideGoBack() }
    }

    /// iOS shows its own "< App" back link in the status bar after the keyboard opened us; this
    /// card points at it. It is a window over the app's screens, so it needs no screen's help.
    private func showGoBack() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        hideGoBack()
        // A window only as tall as the card: taps on the card (its close button) land here, taps
        // below it reach the app. (A full-screen pass-through window dropped every tap, close
        // button included, because SwiftUI draws the whole card in one view: owner, 2026-12-25.)
        let window = UIWindow(windowScene: scene)
        let bounds = scene.coordinateSpace.bounds
        let top = scene.windows.first?.safeAreaInsets.top ?? 59
        window.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 230)
        window.windowLevel = .alert
        window.backgroundColor = .clear
        let host = UIHostingController(rootView: GoBackCard(length: sessionLength) { [weak self] in self?.hideGoBack() })
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        backWindow = window
        NSLog("CallScribe: showing Go back to your app")
        // Gone once the user leaves (they went back) or after a while.
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .first()
            .sink { [weak self] _ in self?.hideGoBack() }
            .store(in: &cancellables)
        Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window, self.backWindow === window else { return }
                self.hideGoBack()
            }
        }
    }

    private func hideGoBack() {
        backWindow?.isHidden = true
        backWindow = nil
    }
}

/// The card shown after the keyboard opened the app to start a session.
struct GoBackCard: View {
    let length: AppServices.SessionLength
    let dismiss: () -> Void

    var body: some View {
        VStack {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.up.left")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Go back to your app")
                        .font(.headline)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Close")
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("app.goBack")
            Spacer()
        }
    }

    private var detail: String {
        let span = length == .always ? "until you stop it" : "for \(length.title)"
        return "Listening session on \(span). Tap the back link at the top left, then tap the mic on the HyprVox keyboard."
    }
}

/// The session length type at file scope for the screens (contract name SessionLength).
typealias SessionLength = AppServices.SessionLength
