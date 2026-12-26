import CallScribeKit
import SwiftUI
import UIKit

/// The CallScribe keyboard (IOS-04): a dictation panel in place of letter keys. It never touches
/// the microphone or the model; it asks the app through the App Group link (IOS-05) and types the
/// text it gets back with textDocumentProxy.insertText.
final class KeyboardViewController: UIInputViewController {
    private var model: KeyboardModel!
    private var host: UIHostingController<KeyboardPanelView>!

    override func viewDidLoad() {
        super.viewDidLoad()
        model = KeyboardModel(controller: self)
        host = UIHostingController(rootView: KeyboardPanelView(model: model))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        // IOS-09: compact, about half the old 286 pt (the system's globe strip sits below it).
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardPanelView.Metrics.height)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.appeared()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        model.showsGlobe = needsInputModeSwitchKey
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.returnTitle = Self.returnTitle(textDocumentProxy.returnKeyType)
    }

    /// A keyboard cannot call UIApplication.shared; the app object is found up the responder chain.
    func openApp(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private static func returnTitle(_ type: UIReturnKeyType?) -> String {
        switch type {
        case .go: return "go"
        case .search, .google, .yahoo: return "search"
        case .send: return "send"
        case .done: return "done"
        case .next: return "next"
        default: return "return"
        }
    }
}

/// The panel's state, shared by the SwiftUI view and the link callbacks (main thread only).
@MainActor
final class KeyboardModel: ObservableObject {
    @Published private(set) var panel = KeyboardPanel() { didSet { writeProof() } }
    @Published private(set) var levels: [Float] = []
    @Published private(set) var sessionLabel = "No session"
    @Published private(set) var recent: [DictationEntry] = []
    @Published var showsHistory = false { didSet { writeProof() } }
    @Published var showsGlobe = true
    @Published var returnTitle = "return"
    /// When the open dictation started (the top line's ● m:ss).
    @Published private(set) var recordingSince: Date?
    /// Debug proof: element frames in the panel (see ProofFrames).
    var proofFrames: [String: CGRect] = [:] { didSet { writeProof() } }
    private var proofPending = false

    private weak var controller: KeyboardViewController?
    private let link = KeyboardLinkClient()
    private let history = HistoryStore()
    private var state = ListeningState()
    private var clock: Timer?
    private var messageTimer: Timer?

    init(controller: KeyboardViewController) {
        self.controller = controller
        link.onLevel { levels in
            DispatchQueue.main.async { [weak self] in self?.received(levels: levels) }
        }
        link.onResult { result in
            DispatchQueue.main.async { [weak self] in self?.received(result) }
        }
        link.onState { _ in
            DispatchQueue.main.async { [weak self] in self?.reloadState() }
        }
        link.onHistory {
            DispatchQueue.main.async { [weak self] in self?.reloadHistory() }
        }
    }

    var fullAccess: Bool { controller?.hasFullAccess ?? false }
    var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    func appeared() {
        reloadState()
        reloadHistory()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadState() }
        }
    }

    // MARK: Gestures

    func micDown() { run(panel.micDown()) }
    func micUp() { run(panel.micUp()) }
    func done() { run(panel.done()) }
    func cancel() { run(panel.cancel(state: state, fullAccess: fullAccess)) }

    func insert(_ entry: DictationEntry) {
        guard let proxy else { return }
        proxy.insertText(Self.spaced(entry.text, after: proxy.documentContextBeforeInput))
        showsHistory = false
    }

    func space() { proxy?.insertText(" ") }
    func newline() { proxy?.insertText("\n") }
    func deleteBackward() { proxy?.deleteBackward() }

    private func run(_ action: KeyboardPanel.Action?) {
        guard let action else { return }
        do {
            switch action {
            case .openAppToStartSession:
                // Auto-return: ask which app this keyboard types in; HyprMux answers when in front, and HyprVox then
                // switches straight back to it after starting the session.
                let answered = HostAnswer()
                let token = DarwinNotifier.shared.observe(HostReturn.hyprmux) { answered.app = "hyprmux" }
                DictationSignal.post(HostReturn.query)
                DispatchQueue.main.asyncAfter(deadline: .now() + HostReturn.waitSeconds) { [weak self] in
                    DarwinNotifier.shared.remove(token)
                    let url = KeyboardLinkClient.startSessionURL(returnTo: answered.app)
                    if self?.controller?.openApp(url) != true {
                        self?.show("Open HyprVox and turn on the listening session")
                    }
                }
            case .start(let mode):
                levels = []
                showsHistory = false
                let seq = try link.requestStart(mode: mode)
                panel.started(seq: seq)
                recordingSince = Date()
            case .stop:
                try link.requestStop()
            case .cancel:
                try link.cancel()
                levels = []
            }
        } catch {
            show(error.localizedDescription)
            panel.refresh(state: state, fullAccess: fullAccess)
        }
    }

    // MARK: Link

    private func received(levels: [Float]) {
        guard panel.isRecording else { return }
        self.levels = levels
    }

    private func received(_ result: LinkResult) {
        guard let seq = panel.recordingSeq, result.seq >= seq else { return }
        var outcome = result.outcome
        if (outcome == .typed || outcome == .copiedOnly), !result.text.isEmpty {
            if let proxy {
                proxy.insertText(Self.spaced(result.text, after: proxy.documentContextBeforeInput))
                outcome = .typed
            } else {
                UIPasteboard.general.string = result.text
                outcome = .copiedOnly
            }
            try? link.acknowledge(result, outcome: outcome)
        }
        panel.finished(result, state: state, fullAccess: fullAccess)
        levels = []
        if panel.message != nil { scheduleMessageClear() }
    }

    /// A space before the text when it follows a word.
    static func spaced(_ text: String, after before: String?) -> String {
        guard let last = before?.last, !last.isWhitespace, !text.hasPrefix(" ") else { return text }
        return " " + text
    }

    private func reloadState() {
        state = ListeningState.load()
        sessionLabel = state.sessionLabel()
        panel.refresh(state: state, fullAccess: fullAccess)
        if panel.message != nil { scheduleMessageClear() }
    }

    private func reloadHistory() {
        guard fullAccess else { recent = []; return }
        recent = Array(history.read().sorted { $0.date > $1.date }.filter { !$0.text.isEmpty }.prefix(3))
    }

    private func show(_ message: String) {
        panel.message = message
        scheduleMessageClear()
    }

    private func scheduleMessageClear() {
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.message = nil }
        }
    }

    /// Debug only: the panel's state and element frames as JSON at the path the app stored
    /// (-proofKeyboardOut), for the simulator pixel proof and click-through.
    private func writeProof() {
        #if DEBUG
        guard !proofPending, let path = AppGroup.defaults.string(forKey: "proofKeyboardOut") else { return }
        proofPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.proofPending = false
            var frames: [String: [Double]] = [:]
            for (id, r) in self.proofFrames { frames[id] = [r.minX, r.minY, r.width, r.height].map { Double($0) } }
            let view = self.controller?.view
            let origin = view.map { $0.convert(CGPoint.zero, to: nil) } ?? .zero
            let body: [String: Any] = [
                "phase": String(describing: self.panel.phase), "recording": self.panel.isRecording,
                "micLabel": self.panel.isRecording ? "Stop and type" : "Dictate",
                "status": self.panel.status, "session": self.sessionLabel, "showsHistory": self.showsHistory,
                "showsGlobe": self.showsGlobe, "recent": self.recent.count, "levels": self.levels.count,
                "viewHeight": Double(view?.bounds.height ?? 0), "viewInWindow": [Double(origin.x), Double(origin.y)],
                "frames": frames, "at": Date().timeIntervalSince1970,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
        #endif
    }

    func handleInputModeList(from view: UIView, with event: UIEvent) {
        controller?.handleInputModeList(from: view, with: event)
    }
}

/// The host query's answer, written by the Darwin callback (main run loop) and read after the wait on main.
private final class HostAnswer: @unchecked Sendable {
    var app: String?
}
