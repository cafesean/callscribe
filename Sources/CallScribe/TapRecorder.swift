import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Records what a set of processes (or the whole system) plays, using a Core Audio
/// process tap inside a private aggregate device, and writes it as mono AAC.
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
    private(set) var sampleRate: Double = 0

    private var tapID = CA.unknown
    private var aggregateID = CA.unknown
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var lastError: String?
    private let queue = DispatchQueue(label: "callscribe.tap", qos: .userInitiated)

    func start(target: Target, fileURL: URL) throws {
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
            var asbd = try CA.tapFormat(tap)
            guard let inputFormat = AVAudioFormat(streamDescription: &asbd) else {
                throw CallScribeError("The tap reported an unreadable audio format")
            }
            sampleRate = inputFormat.sampleRate

            let outputUID = try CA.defaultOutputDeviceUID()
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "CallScribe",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: outputUID],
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

            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: inputFormat.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64000,
            ]
            let output = try AVAudioFile(
                forWriting: fileURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
            )
            file = output
            if inputFormat != output.processingFormat {
                converter = AVAudioConverter(from: inputFormat, to: output.processingFormat)
                converter?.downmix = true
            }

            err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateDevice, queue) { [weak self] _, inputData, _, _, _ in
                self?.write(inputData, format: inputFormat)
            }
            guard err == noErr else { throw CallScribeError("Creating the device I/O proc", err) }

            err = AudioDeviceStart(aggregateDevice, procID)
            guard err == noErr else { throw CallScribeError("Starting the aggregate device", err) }
        } catch {
            stop()
            throw error
        }
    }

    /// Runs on `queue`, called by the HAL for each I/O cycle.
    private func write(_ data: UnsafePointer<AudioBufferList>, format: AVAudioFormat) {
        guard let file else { return }
        guard let input = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: data, deallocator: nil),
              input.frameLength > 0
        else { return }
        if startDate == nil {
            startDate = Date().addingTimeInterval(-Double(input.frameLength) / format.sampleRate)
        }
        do {
            let buffer: AVAudioPCMBuffer
            if let converter {
                guard let out = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: input.frameLength) else {
                    return
                }
                try converter.convert(to: out, from: input)
                buffer = out
            } else {
                buffer = input
            }
            try file.write(from: buffer)
            framesWritten += AVAudioFramePosition(buffer.frameLength)
            peak = max(peak, Self.peak(of: buffer))
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        if aggregateID != CA.unknown {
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
