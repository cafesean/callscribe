import Foundation

/// Splits a long recording (a Notetaker meeting) into pieces the speech model takes one at a time,
/// cutting in the quietest moment near the end of each piece so no word is cut in half.
public enum AudioChunks {
    /// Where to cut a window of samples: the window's end when it is the last one, else the start
    /// of its quietest 100 ms frame inside the last searchSeconds.
    public static func cut(in window: [Float], sampleRate: Int, isLast: Bool, searchSeconds: Double = 5) -> Int {
        if isLast || window.isEmpty { return window.count }
        let frame = max(1, sampleRate / 10)
        let searchStart = max(0, window.count - Int(searchSeconds * Double(sampleRate)))
        var best = window.count
        var bestEnergy = Float.greatestFiniteMagnitude
        var start = searchStart
        while start + frame <= window.count {
            var energy: Float = 0
            for i in start ..< start + frame { energy += window[i] * window[i] }
            // Later frames win ties, so pieces stay long.
            if energy <= bestEnergy {
                bestEnergy = energy
                best = start + frame / 2
            }
            start += frame
        }
        return max(1, best)
    }

    /// The ranges a whole recording of count samples is cut into (for tests and progress).
    public static func ranges(count: Int, sampleRate: Int, maxSeconds: Double = 30, read: (Range<Int>) -> [Float]) -> [Range<Int>] {
        let window = Int(maxSeconds * Double(sampleRate))
        var result: [Range<Int>] = []
        var offset = 0
        while offset < count {
            let end = min(count, offset + window)
            let samples = read(offset ..< end)
            let length = cut(in: samples, sampleRate: sampleRate, isLast: end == count)
            result.append(offset ..< offset + length)
            offset += length
        }
        return result
    }
}
