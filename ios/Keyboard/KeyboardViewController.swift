import CallScribeKit
import UIKit

/// Plain placeholder keyboard (the real panel, IOS-04, is built from the approved mockup): a mic
/// key (tap to start, tap to stop), a cancel key and the globe key. Never touches the mic or the
/// model; it asks the app through KeyboardLinkClient and types the text it gets back.
final class KeyboardViewController: UIInputViewController {
    private let link = KeyboardLinkClient()
    private let mic = UIButton(type: .system)
    private let cancelKey = UIButton(type: .system)
    private let globe = UIButton(type: .system)
    private let status = UILabel()
    private var recordingSeq: Int?

    override func viewDidLoad() {
        super.viewDidLoad()
        mic.setTitle("Mic", for: .normal)
        mic.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        cancelKey.setTitle("Cancel", for: .normal)
        cancelKey.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textAlignment = .center
        let row = UIStackView(arrangedSubviews: [globe, cancelKey, mic])
        row.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [status, row])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            view.heightAnchor.constraint(equalToConstant: 160),
        ])
        link.onLevel { [weak self] levels in
            DispatchQueue.main.async { self?.status.text = "Listening " + String(repeating: "|", count: Int((levels.last ?? 0) * 20)) }
        }
        link.onResult { [weak self] result in
            DispatchQueue.main.async { self?.received(result) }
        }
        status.text = link.sessionLive ? "Ready" : "Tap Mic to start a listening session"
    }

    @objc private func micTapped() {
        if recordingSeq != nil {
            try? link.requestStop()
            recordingSeq = nil
            status.text = "Transcribing..."
            return
        }
        guard link.sessionLive else {
            openApp(KeyboardLinkClient.startSessionURL)
            return
        }
        recordingSeq = try? link.requestStart(mode: .toggle)
        status.text = "Listening"
    }

    @objc private func cancelTapped() {
        guard recordingSeq != nil else { return }
        try? link.cancel()
        recordingSeq = nil
        status.text = "Ready"
    }

    private func received(_ result: LinkResult) {
        switch result.outcome {
        case .typed, .copiedOnly:
            textDocumentProxy.insertText(result.text)
            status.text = "Ready"
        case .nothingHeard:
            status.text = "Nothing heard"
        case .failed:
            status.text = result.error ?? "Could not transcribe"
        }
    }

    /// A keyboard cannot call UIApplication.shared; the app object is found up the responder chain.
    private func openApp(_ url: URL) {
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
        status.text = "Open CallScribe to start a session"
    }
}
