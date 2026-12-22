import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Records what a set of processes (or the whole system) plays, using a Core Audio
/// process tap inside a private aggregate device, and writes it as mono AAC.
///
/// The I/O proc delivers tap audio at the aggregate device's sample rate, which follows its
/// clock (main sub-device). That rate is not the tap's own format rate: AirPods in call mode run
/// at 16 or 24 kHz while the tap reports 48 kHz. Every buffer is therefore labelled with the
/// device's current nominal rate and resampled to the file rate.
final class TapRecorder {
    enum Target {
        /// Mono mixdown of these process objects.
        case processes([AudioObjectID])
        /// Everything the system plays, except these process objects.
        case globalExcluding([AudioObjectID])
    }

    /// Wall-clock time of the first sample written.
    private(set) var startDate: Date?
    private(set) var framesWritten: AVAudioFramePosition = 0
    private(set) var peak: Float = 0
    /// Rate of call.m4a (the tap's own format rate).
    private(set) var sampleRate: Double = 0
    /// Nominal rate of the aggregate device when recording started.
    private(set) var deviceRate: Double = 0
    private(set) var clockDeviceName = ""

    private var tapID = CA.unknown
    private var aggregateID = CA.unknown
    private var procID: AudioDeviceIOProcID?
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var tapASBD = AudioStreamBasicDescription()
    // Owned by `queue`.
    private var currentRate: Double = 0
    private var inputFormat: AVAudioFormat?
    private var deviceFrames: Int64 = 0
    private var firstCallback: Date?
    private var lastCallback: Date?
    private var bufferCount: UInt32 = 0
    private var callbacks = 0
    /// Host time (seconds) where the next buffer should start; a later buffer means the tap
    /// skipped a silent stretch, which is filled with silence so the file keeps wall-clock time.
    private var expectedNext: Double?
    private var gapSeconds: Double = 0
    private var gapCount = 0
    private var events: [String] = []
    private var lastError: String?
    private let queue = DispatchQueue(label: "callscribe.tap", qos: .userInitiated)
    private let levelLock = NSLock()
    private var levelPeak: Float = 0

    /// - Parameter clockDeviceUID: device whose clock drives the aggregate; nil = default output.
    func start(target: Target, fileURL: URL, clockDeviceUID: String? = nil) throws {
        let description: CATapDescription
        switch target {
        case let .processes(ids):
            description = CATapDescription(monoMixdownOfProcesses: ids)
        case let .globalExcluding(ids):
            description = CATapDescription(monoGlobalTapButExcludeProcesses: ids)
        }
        description.uuid = UUID()
        description.name = "CallScribe tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = CA.unknown
        var err = AudioHardwareCreateProcessTap(description, &tap)
        guard err == noErr else { throw CallScribeError("Creating the process tap", err) }
        tapID = tap

        do {
            tapASBD = try CA.tapFormat(tap)
            sampleRate = tapASBD.mSampleRate > 0 ? tapASBD.mSampleRate : 48000

            let clockUID: String
            if let wanted = clockDeviceUID {
                guard let found = CA.devices().first(where: { $0.uid == wanted || $0.name == wanted }) else {
                    throw CallScribeError("No audio device named \(wanted)")
                }
                clockUID = found.uid
            } else {
                clockUID = try CA.defaultOutputDeviceUID()
            }
            clockDeviceName = CA.devices().first { $0.uid == clockUID }?.name ?? clockUID
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "CallScribe",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: clockUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: clockUID],
                ],
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapDriftCompensationKey: true,
                        kAudioSubTapUIDKey: description.uuid.uuidString,
                    ],
                ],
            ]
            var aggregateDevice = CA.unknown
            err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateDevice)
            guard err == noErr else { throw CallScribeError("Creating the aggregate device", err) }
            aggregateID = aggregateDevice

            deviceRate = CA.nominalRate(aggregateDevice) ?? sampleRate
            currentRate = deviceRate

            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: aacBitRate(sampleRate),
            ]
            file = try AVAudioFile(
                forWriting: fileURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
            )

            // The clock device can change rate mid-call (AirPods switch to call mode when an app
            // opens the mic). Re-read it on the I/O queue so buffers are always labelled right.
            var rateAddress = CA.address(kAudioDevicePropertyNominalSampleRate)
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, let rate = CA.nominalRate(self.aggregateID), rate != self.currentRate else { return }
                self.events.append("call audio: device rate changed \(Int(self.currentRate)) → \(Int(rate)) Hz")
                self.currentRate = rate
            }
            if AudioObjectAddPropertyListenerBlock(aggregateDevice, &rateAddress, queue, listener) == noErr {
                rateListener = listener
            }

            err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateDevice, queue) { [weak self] _, inputData, inputTime, _, _ in
                self?.write(inputData, at: inputTime.pointee)
            }
            guard err == noErr else { throw CallScribeError("Creating the device I/O proc", err) }

            err = AudioDeviceStart(aggregateDevice, procID)
            guard err == noErr else { throw CallScribeError("Starting the aggregate device", err) }
        } catch {
            stop()
            throw error
        }
    }

    /// The tap stream's format at the device's current rate.
    private func format(rate: Double) -> AVAudioFormat? {
        if let inputFormat, inputFormat.sampleRate == rate { return inputFormat }
        var asbd = tapASBD
        asbd.mSampleRate = rate
        let made = AVAudioFormat(streamDescription: &asbd)
        inputFormat = made
        converter = nil
        return made
    }

    /// Runs on `queue`, called by the HAL for each I/O cycle.
    private func write(_ data: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
        guard let file else { return }
        callbacks += 1
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
        bufferCount = UInt32(list.count)
        guard list.count > 0, let format = format(rate: currentRate) else { return }
        // Sub-device input streams come first; the single tap stream is the last buffer.
        var single = AudioBufferList(mNumberBuffers: 1, mBuffers: list[list.count - 1])
        guard let input = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: &single, deallocator: nil),
              input.frameLength > 0
        else { return }

        let now = Date()
        if firstCallback == nil { firstCallback = now }
        lastCallback = now
        deviceFrames += Int64(input.frameLength)
        if startDate == nil {
            startDate = now.addingTimeInterval(-Double(input.frameLength) / format.sampleRate)
        }
        let hostValid = time.mFlags.contains(.hostTimeValid)
        let bufferTime = hostValid ? Double(AudioConvertHostTimeToNanos(time.mHostTime)) / 1e9 : nil
        do {
            if let bufferTime, let expectedNext, bufferTime - expectedNext > 0.05 {
                try writeSilence(seconds: bufferTime - expectedNext, to: file)
            }
            if let bufferTime {
                expectedNext = bufferTime + Double(input.frameLength) / format.sampleRate
            }
            let buffer: AVAudioPCMBuffer
            if format == file.processingFormat {
                buffer = input
            } else {
                buffer = try convert(input, to: file.processingFormat)
            }
            guard buffer.frameLength > 0 else { return }
            try file.write(from: buffer)
            framesWritten += AVAudioFramePosition(buffer.frameLength)
            let p = Self.peak(of: buffer)
            peak = max(peak, p)
            levelLock.lock()
            levelPeak = max(levelPeak, p)
            levelLock.unlock()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Fills a stretch the tap skipped (nothing playing) so call.m4a stays on wall-clock time.
    private func writeSilence(seconds: Double, to file: AVAudioFile) throws {
        gapSeconds += seconds
        gapCount += 1
        var remaining = AVAudioFrameCount((seconds * file.processingFormat.sampleRate).rounded())
        let chunk: AVAudioFrameCount = 48000
        while remaining > 0 {
            let n = min(chunk, remaining)
            guard let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n) else { return }
            silence.frameLength = n
            if let data = silence.floatChannelData {
                for c in 0 ..< Int(silence.format.channelCount) { data[c].update(repeating: 0, count: Int(n)) }
            }
            try file.write(from: silence)
            framesWritten += AVAudioFramePosition(n)
            remaining -= n
        }
    }

    /// Resamples and downmixes one I/O buffer to the file format.
    private func convert(_ input: AVAudioPCMBuffer, to outFormat: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if converter == nil {
            converter = AVAudioConverter(from: input.format, to: outFormat)
            converter?.downmix = true
        }
        guard let converter else { throw CallScribeError("Cannot convert call audio from \(input.format)") }
        let ratio = outFormat.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else {
            throw CallScribeError("Cannot allocate a call audio buffer")
        }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return input
        }
        if status == .error { throw error ?? CallScribeError("Call audio conversion failed") }
        return out
    }

    /// Loudest sample since the last call (0 = silence), for the live meter.
    func takeLevel() -> Float {
        levelLock.lock()
        defer { levelLock.unlock() }
        let value = levelPeak
        levelPeak = 0
        return value
    }

    func stop() {
        if aggregateID != CA.unknown {
            if let rateListener {
                var rateAddress = CA.address(kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(aggregateID, &rateAddress, queue, rateListener)
            }
            rateListener = nil
            AudioDeviceStop(aggregateID, procID)
            if let procID {
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            procID = nil
        }
        // Drain the I/O queue, then close the file.
        queue.sync {
            file = nil
            converter = nil
        }
        if aggregateID != CA.unknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = CA.unknown
        }
        if tapID != CA.unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = CA.unknown
        }
    }

    var writeError: String? { queue.sync { lastError } }

    /// One line on how the call audio was clocked, for session notes: lets a wrong-speed file be
    /// traced to its cause.
    var clockReport: [String] {
        queue.sync {
            var lines = events
            var line = "call audio: clock \(clockDeviceName) at \(Int(deviceRate)) Hz, tap \(Int(tapASBD.mSampleRate)) Hz, file \(Int(sampleRate)) Hz, \(callbacks) I/O cycles, \(bufferCount) buffer(s) each"
            if let firstCallback, let lastCallback {
                let seconds = lastCallback.timeIntervalSince(firstCallback)
                if seconds > 1 {
                    line += ", measured \(Int(Double(deviceFrames) / seconds)) frames/s"
                }
            }
            if gapCount > 0 {
                line += String(format: ", filled %.1f s of silence in %d gap(s)", gapSeconds, gapCount)
            }
            lines.insert(line, at: 0)
            return lines
        }
    }

    static func peak(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        var result: Float = 0
        let frames = Int(buffer.frameLength)
        for c in 0 ..< Int(buffer.format.channelCount) {
            let samples = channels[c]
            for i in 0 ..< frames {
                result = max(result, abs(samples[i]))
            }
        }
        return result
    }
}
