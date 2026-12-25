import AVFoundation
import Foundation

/// Audio to what the engine takes: 16 kHz mono Float32.
public enum Audio16k {
    public static var format: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: TranscribeEngine.sampleRate, channels: 1, interleaved: false)!
    }

    /// Decodes an audio file (WAV, m4a, ...) to 16 kHz mono samples.
    public static func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let converter = Converter(from: file.processingFormat)
        guard converter.ready else { throw ConvertError(url.lastPathComponent) }
        let chunk: AVAudioFrameCount = 65536
        var result: [Float] = []
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
            try file.read(into: buffer, frameCount: min(chunk, AVAudioFrameCount(file.length - file.framePosition)))
            if buffer.frameLength == 0 { break }
            result += try converter.convert(buffer)
        }
        result += try converter.flush()
        return result
    }

    struct ConvertError: LocalizedError {
        let name: String
        init(_ name: String) { self.name = name }
        var errorDescription: String? { "Cannot convert \(name) to 16 kHz" }
    }

    /// Streams buffers of one input format (the mic's) to 16 kHz mono samples.
    public final class Converter {
        private let input: AVAudioFormat
        private let converter: AVAudioConverter?

        public init(from input: AVAudioFormat) {
            self.input = input
            converter = AVAudioConverter(from: input, to: Audio16k.format)
            converter?.downmix = true
        }

        var ready: Bool { converter != nil }

        /// Converts one buffer; keeps resampler state between calls.
        public func convert(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
            try run(buffer, end: false)
        }

        /// What the resampler still holds, at the end of a recording.
        public func flush() throws -> [Float] {
            defer { converter?.reset() }
            return try run(nil, end: true)
        }

        private func run(_ buffer: AVAudioPCMBuffer?, end: Bool) throws -> [Float] {
            guard let converter else { throw ConvertError("audio") }
            let ratio = Audio16k.format.sampleRate / input.sampleRate
            let frames = AVAudioFrameCount(Double(buffer?.frameLength ?? 4096) * ratio) + 1024
            var given = false
            var result: [Float] = []
            while true {
                guard let out = AVAudioPCMBuffer(pcmFormat: Audio16k.format, frameCapacity: frames) else { break }
                var error: NSError?
                let status = converter.convert(to: out, error: &error) { _, inputStatus in
                    if let buffer, !given {
                        given = true
                        inputStatus.pointee = .haveData
                        return buffer
                    }
                    inputStatus.pointee = end ? .endOfStream : .noDataNow
                    return nil
                }
                if status == .error { throw error ?? ConvertError("audio") }
                if let data = out.floatChannelData, out.frameLength > 0 {
                    result.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
                }
                if status != .haveData { break }
            }
            return result
        }
    }

    /// Loudness of a buffer for the voice wave, 0...1 (RMS on a dB scale, -50 dB = 0).
    public static func level(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        let rms = (sum / Float(samples.count)).squareRoot()
        let db = 20 * log10(max(rms, 1e-7))
        return min(1, max(0, (db + 50) / 50))
    }
}
