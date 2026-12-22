import Foundation

/// AAC bit rate the encoder accepts at this sample rate: 64 kbps fails below 24 kHz
/// (AirPods microphones run at 16 kHz in call mode).
func aacBitRate(_ sampleRate: Double) -> Int {
    sampleRate >= 24000 ? 64000 : 32000
}

/// Turns a peak sample into a short text meter for the menu and the CLI.
enum Meter {
    static let bars = Array("▁▂▃▄▅▆▇█")

    /// Below this the track counts as silent (about -66 dBFS).
    static let silence: Float = 0.0005

    /// One bar character: · for silence, then -60 dBFS ... 0 dBFS over eight steps.
    static func bar(_ peak: Float) -> String {
        guard peak >= silence else { return "·" }
        let db = 20 * log10(Double(peak))
        let step = Int(((db + 60) / 60 * Double(bars.count - 1)).rounded())
        return String(bars[min(bars.count - 1, max(0, step))])
    }

    /// The last levels as a rolling strip, newest on the right.
    static func strip(_ history: [Float]) -> String {
        history.map(bar).joined()
    }
}
