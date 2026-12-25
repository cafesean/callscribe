import CallScribeKit
import Foundation

extension SessionLength {
    var uiTitle: String {
        switch self {
        case .fiveMinutes: return "5 minutes"
        case .fifteenMinutes: return "15 minutes"
        case .oneHour: return "1 hour"
        case .always: return "Always"
        }
    }

    /// The length saved in the shared defaults ("sessionLength"), 15 minutes until one is picked.
    static var saved: SessionLength {
        SessionLength(rawValue: AppGroup.defaults.string(forKey: "sessionLength") ?? "") ?? .fifteenMinutes
    }
}

extension DictationMode {
    var uiTitle: String {
        switch self {
        case .hold: return "Hold to talk"
        case .toggle: return "Tap to start / stop"
        }
    }
}
