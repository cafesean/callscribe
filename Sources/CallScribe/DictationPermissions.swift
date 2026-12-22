import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics

/// What dictation needs from macOS (spec Part 2 "Permissions and capability states").
enum DictationCapability: CaseIterable {
    /// Microphone: capture (already granted for calls).
    case microphone
    /// Input Monitoring: the shortcut.
    case listen
    /// Accessibility: typing the text. Without it dictation runs copy-only.
    case post

    /// Menu text naming what is missing.
    var missingText: String {
        switch self {
        case .microphone: return "Microphone access is off: dictation cannot hear you"
        case .listen: return "Input Monitoring is off: the shortcut is not watched"
        case .post: return "Accessibility is off: text is copied, not typed"
        }
    }

    var fixTitle: String {
        switch self {
        case .microphone: return "Open Microphone Settings…"
        case .listen: return "Open Input Monitoring Settings…"
        case .post: return "Open Accessibility Settings…"
        }
    }

    /// The System Settings pane that grants it.
    var settingsURL: URL {
        let anchor: String
        switch self {
        case .microphone: anchor = "Privacy_Microphone"
        case .listen: anchor = "Privacy_ListenEvent"
        case .post: anchor = "Privacy_Accessibility"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

struct DictationCapabilities: Equatable {
    var microphone = false
    var listen = false
    var post = false

    var missing: [DictationCapability] {
        DictationCapability.allCases.filter { !has($0) }
    }

    func has(_ capability: DictationCapability) -> Bool {
        switch capability {
        case .microphone: return microphone
        case .listen: return listen
        case .post: return post
        }
    }
}

/// Reads and requests the permissions; a fake in tests, so no test ever prompts.
@MainActor
protocol PermissionProbing: AnyObject {
    func read() -> DictationCapabilities
    /// Shows the system ask for each missing capability (Input Monitoring, Accessibility).
    func ask(missing: [DictationCapability])
}

/// The real checks. Reading never prompts; ask() is called only when dictation is turned on.
@MainActor
final class SystemPermissionProbe: PermissionProbing {
    func read() -> DictationCapabilities {
        DictationCapabilities(
            microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            listen: CGPreflightListenEventAccess(),
            post: AXIsProcessTrusted()
        )
    }

    func ask(missing: [DictationCapability]) {
        for capability in missing {
            switch capability {
            case .microphone:
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .audio) { _ in }
                }
            case .listen:
                _ = CGRequestListenEventAccess()
            case .post:
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            }
        }
    }
}

/// Capability state for the menu and the state machine. The controller re-reads it when the app
/// becomes active, after wake, every 2 s while dictation is on, and right before capture and paste.
@MainActor
final class DictationPermissions: ObservableObject {
    @Published private(set) var capabilities = DictationCapabilities()
    private let probe: PermissionProbing
    private var asked = false

    init(probe: PermissionProbing) {
        self.probe = probe
    }

    @discardableResult
    func refresh() -> DictationCapabilities {
        let now = probe.read()
        if now != capabilities { capabilities = now }
        return now
    }

    /// Asks once per turn-on for whatever is missing. Never called while dictation is off.
    func askIfNeeded() {
        guard !asked else { return }
        asked = true
        let missing = refresh().missing
        if !missing.isEmpty { probe.ask(missing: missing) }
    }

    /// Dictation turned off: the next turn-on may ask again.
    func forgetAsk() {
        asked = false
    }

    func openSettings(for capability: DictationCapability) {
        NSWorkspace.shared.open(capability.settingsURL)
    }
}
