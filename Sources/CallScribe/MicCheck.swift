import AppKit
import Foundation

enum Lifecycle {
    /// Turns SIGTERM (pkill, logout, an installer) into a normal quit, so willTerminate handlers
    /// close the recording's files instead of the process dying mid-write.
    static func terminateOnSIGTERM() -> DispatchSourceSignal {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        return source
    }
}

/// Decides when to warn that your side of the call is not being recorded.
enum MicCheck {
    /// Seconds without any mic sound before the warning shows.
    static let silentAfter: TimeInterval = 30

    /// The warning text, or nil when the mic looks fine.
    /// - Parameters:
    ///   - silentFor: seconds since the mic last had sound (or since recording started).
    static func warning(inputName: String, isAggregate: Bool, silentFor: TimeInterval) -> String? {
        let input = inputName.isEmpty ? "" : " (input is \(inputName)"
        if isAggregate {
            return "Your mic is silent: pick a real microphone" + (input.isEmpty ? "" : input + ", an aggregate device)")
        }
        if silentFor >= silentAfter {
            return "Your mic is silent: pick a real microphone" + (input.isEmpty ? "" : input + ")")
        }
        return nil
    }
}
