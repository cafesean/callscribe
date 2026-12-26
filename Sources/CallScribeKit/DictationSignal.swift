import Foundation

/// Public "the mic is open for speech" signals for other apps on the same device (HyprMux stops
/// reading aloud while the user dictates). Darwin notifications, no payload. Contract agreed with
/// HyprMux 2026-12-25: began when the mic opens for a dictation or a Notetaker recording, ended
/// when it closes (also on cancel or error).
public enum DictationSignal {
    public static let began = "com.hyprvox.dictation.began"
    public static let ended = "com.hyprvox.dictation.ended"
    /// The listening session (the app holds the mic between dictations) went on / off. HyprMux (2026-12-26, Sean: "the
    /// waves are not moving ... it's just spinning") keeps its AirPods audio session mixable while it is on, so it
    /// never interrupts this capture between dictations. sessionQuery asks the app to post its current state now.
    public static let sessionOn = "com.hyprvox.session.on"
    public static let sessionOff = "com.hyprvox.session.off"
    public static let sessionQuery = "com.hyprvox.session.query"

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

    /// Posts sessionOn or sessionOff for a change of the listening-session state; nothing when it did not change.
    public static func sessionTransition(from old: Bool, to new: Bool) {
        guard old != new else { return }
        post(new ? sessionOn : sessionOff)
    }
}
