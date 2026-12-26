import Foundation

/// Auto-return after a session start (Sean 2026-12-26: "I find it really inconvenient to need to jump back over to
/// HyprVox to start another session ... is there something we can do"). iOS does not tell a keyboard which app it types
/// in, so the keyboard asks: it posts `query` and an app that knows the contract and is in front answers with its own
/// name. HyprVox then starts the session and opens that app's back link at once, instead of "tap the back link".
/// Darwin notifications, no payload. Contract with HyprMux 2026-12-26 (HyprMux PhononTTSModule HyprVoxDictation).
public enum HostReturn {
    public static let query = "com.hyprvox.host.query"
    public static let hyprmux = "com.hyprvox.host.hyprmux"
    /// How long the keyboard waits for an answer before it opens HyprVox without a return (one Darwin round trip on the
    /// same device is a few ms; LIMITS row "HyprVox host query wait").
    public static let waitSeconds: TimeInterval = 0.25

    /// The back link of an app that answered; nil for any other name (never an arbitrary URL from the query string).
    public static func backURL(_ app: String) -> URL? {
        switch app {
        case "hyprmux": return URL(string: "hyprmux://back")
        default: return nil
        }
    }

    /// The `return` app named in a start URL (callscribe://start-session?return=hyprmux), when it is a known one.
    public static func returnApp(in url: URL) -> String? {
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "return" }?.value
        guard let value, backURL(value) != nil else { return nil }
        return value
    }
}
