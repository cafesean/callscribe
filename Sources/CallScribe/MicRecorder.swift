import AVFoundation
import CoreAudio
import Foundation

/// Records the default input device to mono AAC segments. A new segment starts each time the
/// audio engine's configuration changes (for example, AirPods connect mid-call).
final class MicRecorder {
    struct Segment: Codable {
        var file: String
        var start: Date
        var peak: Float
    }

    private let directory: URL
    private var engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var converter: AVAudioConverter?
    private var current: Segment?
    private var finished: [Segment] = []
    private var counter = 0
    private var running = false
    private var levelPeak: Float = 0
    private var convertErrorLogged = false
    private(set) var log: [String] = []
    /// Name of the input device and whether it is an aggregate device (often silent).
    private(set) var inputName = ""
    private(set) var inputIsAggregate = false

    init(directory: URL) {
        self.directory = directory
    }

    var segments: [Segment] {
        lock.lock()
        defer { lock.unlock() }
        return finished + (current.map { [$0] } ?? [])
    }

    func start() throws {
        running = true
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, (note.object as? AVAudioEngine) === self.engine else { return }
            self.restart(attempt: 0)
        }
        try beginSegment()
    }

    private func beginSegment() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw CallScribeError("No usable microphone input")
        }
        if let device = CA.defaultInputDevice() {
            inputName = (try? CA.readString(device, kAudioObjectPropertyName)) ?? ""
            inputIsAggregate = CA.transportType(device) == kAudioDeviceTransportTypeAggregate
        }
        let number = counter + 1
        let url = directory.appendingPathComponent("mic-\(number).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: inputFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: aacBitRate(inputFormat.sampleRate),
        ]
        let output = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
        )
        guard let conv = AVAudioConverter(from: inputFormat, to: output.processingFormat) else {
            throw CallScribeError("Cannot convert microphone format \(inputFormat)")
        }
        conv.downmix = true

        lock.lock()
        file = output
        fileURL = url
        converter = conv
        current = nil
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.write(buffer)
        }
        engine.prepare()
        try engine.start()
        counter = number
        log.append("mic segment \(number): \(inputName), \(inputFormat.channelCount) ch @ \(Int(inputFormat.sampleRate)) Hz\(inputIsAggregate ? " (aggregate device)" : "")")
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let file, let converter, let fileURL, buffer.frameLength > 0 else { return }
        guard let out = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: buffer.frameLength) else {
            return
        }
        do {
            try converter.convert(to: out, from: buffer)
            try file.write(from: out)
        } catch {
            if !convertErrorLogged {
                convertErrorLogged = true
                log.append("mic write error: \(error.localizedDescription)")
            }
            return
        }
        let peak = TapRecorder.peak(of: out)
        levelPeak = max(levelPeak, peak)
        if current == nil {
            let start = Date().addingTimeInterval(-Double(buffer.frameLength) / buffer.format.sampleRate)
            current = Segment(file: fileURL.lastPathComponent, start: start, peak: peak)
        } else {
            let previous = current?.peak ?? 0
            current?.peak = max(previous, peak)
        }
    }

    /// Loudest sample since the last call (0 = silence), for the live meter.
    func takeLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        let value = levelPeak
        levelPeak = 0
        return value
    }

    /// Closes the open segment; deletes it when no audio arrived.
    private func closeSegment() {
        lock.lock()
        defer { lock.unlock() }
        if let current {
            finished.append(current)
        } else if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        current = nil
        file = nil
        fileURL = nil
        converter = nil
    }

    private func restart(attempt: Int) {
        guard running else { return }
        if attempt == 0 {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            closeSegment()
            log.append("audio configuration changed; starting a new mic segment")
        }
        do {
            try beginSegment()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            // The new device often needs a moment before it reports a format.
            guard attempt < 10 else {
                log.append("mic restart failed: \(error.localizedDescription)")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.restart(attempt: attempt + 1)
            }
        }
    }

    func stop() {
        running = false
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        closeSegment()
    }
}
