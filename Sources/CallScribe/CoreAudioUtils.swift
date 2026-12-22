import AppKit
import AudioToolbox
import CoreAudio
import Foundation

struct CallScribeError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    init(_ what: String, _ status: OSStatus) {
        self.message = "\(what) failed: \(CA.describe(status))"
    }

    var errorDescription: String? { message }
}

/// One process object from the Core Audio HAL (`kAudioHardwarePropertyProcessObjectList`).
struct AudioProcessInfo {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let isRunningInput: Bool
    let isRunningOutput: Bool
    let name: String
}

/// Thin helpers over the Core Audio property API.
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    /// Renders an OSStatus as a four-char code when it is one.
    static func describe(_ status: OSStatus) -> String {
        let n = UInt32(bitPattern: status)
        let bytes: [UInt8] = [
            UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF),
            UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF),
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "'\(String(decoding: bytes, as: UTF8.self))' (\(status))"
        }
        return "\(status)"
    }

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T) throws -> T {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, ptr)
        }
        guard err == noErr else { throw CallScribeError("Reading audio property", err) }
        return value
    }

    static func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, ptr)
        }
        guard err == noErr else { throw CallScribeError("Reading audio string property", err) }
        return (value?.takeRetainedValue() as String?) ?? ""
    }

    static func readObjectList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size)
        guard err == noErr else { throw CallScribeError("Reading audio object list size", err) }
        let stride = MemoryLayout<AudioObjectID>.stride
        let count = Int(size) / stride
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: unknown, count: count)
        err = ids.withUnsafeMutableBufferPointer { buf in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buf.baseAddress!)
        }
        guard err == noErr else { throw CallScribeError("Reading audio object list", err) }
        return Array(ids.prefix(Int(size) / stride))
    }

    /// The HAL process object for a pid, if that process has touched audio.
    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var object = unknown
        let err = AudioObjectGetPropertyData(
            system, &addr, UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object
        )
        guard err == noErr, object != unknown else { return nil }
        return object
    }

    /// The device calls play through. Not `DefaultSystemOutputDevice`, which is the alert-sound
    /// device and can be a different (virtual) device.
    static func defaultOutputDeviceUID() throws -> String {
        let device: AudioDeviceID = try read(system, kAudioHardwarePropertyDefaultOutputDevice, initial: unknown)
        guard device != unknown else { throw CallScribeError("No default output device") }
        return try readString(device, kAudioDevicePropertyDeviceUID)
    }

    static func defaultInputDevice() -> AudioDeviceID? {
        let device: AudioDeviceID = (try? read(system, kAudioHardwarePropertyDefaultInputDevice, initial: unknown)) ?? unknown
        return device == unknown ? nil : device
    }

    static func nominalRate(_ device: AudioObjectID) -> Double? {
        guard device != unknown,
              let rate: Float64 = try? read(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0)),
              rate > 0
        else { return nil }
        return rate
    }

    static func transportType(_ device: AudioDeviceID) -> UInt32 {
        (try? read(device, kAudioDevicePropertyTransportType, initial: UInt32(0))) ?? 0
    }

    /// Every audio device as (id, uid, name).
    static func devices() -> [(id: AudioDeviceID, uid: String, name: String)] {
        let ids = (try? readObjectList(system, kAudioHardwarePropertyDevices)) ?? []
        return ids.map { id in
            (id, (try? readString(id, kAudioDevicePropertyDeviceUID)) ?? "", (try? readString(id, kAudioObjectPropertyName)) ?? "")
        }
    }

    /// A device by UID, or by exact name.
    static func device(uid: String) -> AudioDeviceID? {
        devices().first { $0.uid == uid || $0.name == uid }?.id
    }

    static func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription {
        try read(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
    }

    static func listProcesses() -> [AudioProcessInfo] {
        guard let ids = try? readObjectList(system, kAudioHardwarePropertyProcessObjectList) else { return [] }
        return ids.map { id in
            let pid: pid_t = (try? read(id, kAudioProcessPropertyPID, initial: pid_t(-1))) ?? -1
            let bundleID = (try? readString(id, kAudioProcessPropertyBundleID)) ?? ""
            let input: UInt32 = (try? read(id, kAudioProcessPropertyIsRunningInput, initial: UInt32(0))) ?? 0
            let output: UInt32 = (try? read(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0
            return AudioProcessInfo(
                objectID: id,
                pid: pid,
                bundleID: bundleID,
                isRunningInput: input != 0,
                isRunningOutput: output != 0,
                name: processName(pid)
            )
        }
    }

    static func processName(_ pid: pid_t) -> String {
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return name
        }
        var buf = [CChar](repeating: 0, count: 256)
        let len = proc_name(pid, &buf, UInt32(buf.count))
        return len > 0 ? String(cString: buf) : "?"
    }
}
