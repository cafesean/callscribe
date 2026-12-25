import Foundation

/// Public "the mic is open for speech" signals for other apps on the same device (HyprMux stops
/// reading aloud while the user dictates). Darwin notifications, no payload. Contract agreed with
/// HyprMux 2026-12-25: began when the mic opens for a dictation or a Notetaker recording, ended
/// when it closes (also on cancel or error).
public enum DictationSignal {
    public static let began = "com.hyprvox.dictation.began"
    public static let ended = "com.hyprvox.dictation.ended"

    public static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true
        )
    }

    /// Posts began or ended for a change of the "mic open for speech" state; nothing when it did not change.
    public static func transition(from old: Bool, to new: Bool) {
        guard old != new else { return }
        post(new ? began : ended)
    }
}
