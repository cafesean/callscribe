import AVFoundation
import CoreAudio
import Foundation

/// Turns live input buffers (any rate, any channel count, Float32) into 16 kHz mono Float samples.
/// Channels are averaged, then one stateful sample-rate converter runs across all buffers, so
/// there are no seams between buffers; finish() flushes what the converter still holds.
/// Not thread-safe: CaptureSink serialises access.
final class Mono16kConverter {
    static let rate: Double = 16000

    let inputRate: Double
    let maxSamples: Int
    private let monoFormat: AVAudioFormat
    private let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private(set) var samples: [Float] = []
    /// True once the memory cap dropped samples.
    private(set) var reachedCap = false
    private var finished = false

    /// - Parameter maxSeconds: memory guard; samples past it are dropped (10 min = about 38 MB).
    init(inputRate: Double, maxSeconds: Double) throws {
        guard inputRate > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false)
        else { throw CallScribeError("Cannot convert microphone audio at \(inputRate) Hz") }
        self.inputRate = inputRate
        maxSamples = max(0, Int(maxSeconds * Self.rate))
        monoFormat = mono
        targetFormat = target
        if inputRate == Self.rate {
            converter = nil
        } else {
            guard let conv = AVAudioConverter(from: mono, to: target) else {
                throw CallScribeError("Cannot convert microphone audio at \(inputRate) Hz")
            }
            converter = conv
        }
        samples.reserveCapacity(min(maxSamples, Int(Self.rate) * 30))
    }

    /// Converts one input buffer. Returns its peak (before conversion) for the level meter.
    @discardableResult
    func append(_ buffer: AVAudioPCMBuffer) -> Float {
        guard !finished, buffer.frameLength > 0, let mono = downmix(buffer) else { return 0 }
        let peak = Self.peak(mono)
        guard !reachedCap else { return peak }
        guard let converter else {
            store(mono)
            return peak
        }
        var fed = false
        drain(converter) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return mono
        }
        return peak
    }

    /// Flushes the converter and returns every sample. Later appends are ignored.
    func finish() -> [Float] {
        guard !finished else { return samples }
        finished = true
        if let converter, !reachedCap {
            drain(converter) { _, status in
                status.pointee = .endOfStream
                return nil
            }
            converter.reset()
        }
        return samples
    }

    private func drain(_ converter: AVAudioConverter, input: @escaping AVAudioConverterInputBlock) {
        let capacity = AVAudioFrameCount(4096)
        while !reachedCap {
            guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var error: NSError?
            let status = converter.convert(to: out, error: &error, withInputFrom: input)
            if out.frameLength > 0 { store(out) }
            // .haveData means the output filled up and more is waiting.
            guard status == .haveData, out.frameLength > 0 else { return }
        }
    }

    private func store(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let room = maxSamples - samples.count
        let count = Int(buffer.frameLength)
        if count > room { reachedCap = true }
        let take = max(0, min(count, room))
        samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: take))
    }

    /// Averages all channels into one mono buffer at the input rate.
    private func downmix(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.commonFormat == .pcmFormatFloat32,
              let src = buffer.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = mono.floatChannelData?[0]
        else { return nil }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let stride = buffer.stride
        let scale = 1 / Float(channels)
        if buffer.format.isInterleaved {
            let base = src[0]
            for i in 0 ..< frames {
                var sum: Float = 0
                for c in 0 ..< channels { sum += base[i * stride + c] }
                dst[i] = sum * scale
            }
        } else if channels == 1 {
            dst.update(from: src[0], count: frames)
        } else {
            for i in 0 ..< frames {
                var sum: Float = 0
                for c in 0 ..< channels { sum += src[c][i] }
                dst[i] = sum * scale
            }
        }
        mono.frameLength = buffer.frameLength
        return mono
    }

    static func peak(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        var peak: Float = 0
        for i in 0 ..< Int(buffer.frameLength) { peak = max(peak, abs(data[i])) }
        return peak
    }
}

/// The audio-thread side of one capture: converts under a lock and reports the first buffer once.
/// A closed sink drops late buffers, so a stopped or canceled operation never grows.
final class CaptureSink: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: Mono16kConverter
    private let firstBuffer: @Sendable () -> Void
    private var gotFirst = false
    private var closed = false
    private var level: Float = 0

    init(converter: Mono16kConverter, firstBuffer: @escaping @Sendable () -> Void) {
        self.converter = converter
        self.firstBuffer = firstBuffer
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        level = max(level, converter.append(buffer))
        let first = !gotFirst
        gotFirst = true
        lock.unlock()
        if first { firstBuffer() }
    }

    func takeLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        let value = level
        level = 0
        return value
    }

    /// Closes the sink; flushes and returns the samples when keep is true.
    func close(keep: Bool) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        return keep ? converter.finish() : []
    }

    var reachedCap: Bool {
        lock.lock()
        defer { lock.unlock() }
        return converter.reachedCap
    }
}

/// Live microphone capture for one dictation (DICT-03). Its own AVAudioEngine, bound to the input
/// device with kAudioOutputUnitProperty_CurrentDevice (the system default input is read, never
/// changed). The call's MicRecorder is not touched.
@MainActor
final class DictationCapture: AudioCapturing {
    var onReady: (() -> Void)?
    var onFailure: ((String) -> Void)?
    /// What the last start bound to, for logs and the menu.
    private(set) var inputName = ""
    /// True when the last capture hit the memory cap and dropped audio.
    private(set) var reachedCap = false

    private var engine: AVAudioEngine?
    private var sink: CaptureSink?
    private var configObserver: NSObjectProtocol?
    private var aliveDevice: AudioDeviceID?
    private var aliveBlock: AudioObjectPropertyListenerBlock?
    /// Bumped on every start, stop and cancel; callbacks from an older operation are dropped.
    private var generation = 0
    private var readyFired = false

    init() {}

    func start(inputUID: String?, maxSeconds: Double) throws {
        teardown(keep: false)
        generation += 1
        let gen = generation
        readyFired = false
        reachedCap = false

        let device: AudioDeviceID
        if let uid = inputUID, !uid.isEmpty {
            guard let found = CA.device(uid: uid) else { throw CallScribeError("Microphone \(uid) is not connected") }
            device = found
        } else {
            guard let found = CA.defaultInputDevice() else { throw CallScribeError("No microphone input") }
            device = found
        }
        inputName = (try? CA.readString(device, kAudioObjectPropertyName)) ?? ""

        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let unit = input.audioUnit else { throw CallScribeError("No microphone input unit") }
        var bound = device
        let status = AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
            &bound, UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { throw CallScribeError("Selecting the microphone", status) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CallScribeError("No usable microphone input")
        }
        let converter = try Mono16kConverter(inputRate: format.sampleRate, maxSeconds: maxSeconds)
        let sink = CaptureSink(converter: converter) { [weak self] in
            Task { @MainActor in self?.firstBuffer(gen) }
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            sink.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw CallScribeError("Starting the microphone failed: \(error.localizedDescription)")
        }
        self.engine = engine
        self.sink = sink
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged(gen, bound: format) }
        }
        watchAlive(device, gen: gen)
    }

    func stop() -> [Float] {
        let samples = teardown(keep: true)
        generation += 1
        return samples
    }

    func cancel() {
        teardown(keep: false)
        generation += 1
    }

    func takeLevel() -> Float {
        sink?.takeLevel() ?? 0
    }

    private func firstBuffer(_ gen: Int) {
        guard gen == generation, engine != nil, !readyFired else { return }
        readyFired = true
        onReady?()
    }

    /// Binding the device makes the engine post one configuration change right after start while
    /// it keeps running in the same format; only a stopped engine or a new format ends capture.
    private func configurationChanged(_ gen: Int, bound: AVAudioFormat) {
        guard gen == generation, let engine else { return }
        let now = engine.inputNode.outputFormat(forBus: 0)
        guard !engine.isRunning || now.sampleRate != bound.sampleRate || now.channelCount != bound.channelCount else { return }
        fail(gen, "The microphone changed; dictation stopped")
    }

    private func fail(_ gen: Int, _ message: String) {
        guard gen == generation, engine != nil else { return }
        teardown(keep: false)
        generation += 1
        onFailure?(message)
    }

    private func watchAlive(_ device: AudioDeviceID, gen: Int) {
        var address = CA.address(kAudioDevicePropertyDeviceIsAlive)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            let alive: UInt32 = (try? CA.read(device, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))) ?? 0
            guard alive == 0 else { return }
            MainActor.assumeIsolated { self?.fail(gen, "The microphone was disconnected; dictation stopped") }
        }
        if AudioObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block) == noErr {
            aliveDevice = device
            aliveBlock = block
        }
    }

    @discardableResult
    private func teardown(keep: Bool) -> [Float] {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        if let aliveDevice, let aliveBlock {
            var address = CA.address(kAudioDevicePropertyDeviceIsAlive)
            AudioObjectRemovePropertyListenerBlock(aliveDevice, &address, DispatchQueue.main, aliveBlock)
        }
        aliveDevice = nil
        aliveBlock = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        let samples = sink?.close(keep: keep) ?? []
        if keep, sink?.reachedCap == true { reachedCap = true }
        sink = nil
        return samples
    }
}
