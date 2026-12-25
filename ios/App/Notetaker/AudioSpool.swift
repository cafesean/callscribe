import Foundation

/// The Notetaker recording on disk while it runs: 16 kHz mono Float32 appended as it comes, so a
/// long meeting is never held in memory and a crash keeps what was recorded. Mode 0600.
final class AudioSpool: @unchecked Sendable {
    static let sampleRate = 16000
    let url: URL
    private let lock = NSLock()
    private var handle: FileHandle?
    private(set) var count = 0

    init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        handle = try FileHandle(forWritingTo: url)
        let end = try handle?.seekToEnd() ?? 0
        count = Int(end) / MemoryLayout<Float>.size
    }

    func append(_ samples: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        guard let handle, !samples.isEmpty else { return }
        samples.withUnsafeBufferPointer { try? handle.write(contentsOf: Data(buffer: $0)) }
        count += samples.count
    }

    var seconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(count) / Double(Self.sampleRate)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle?.close()
        handle = nil
    }

    // MARK: Reading back (after stop)

    static func sampleCount(_ url: URL) -> Int {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        return size / MemoryLayout<Float>.size
    }

    static func read(_ url: URL, _ range: Range<Int>) -> [Float] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(range.lowerBound * MemoryLayout<Float>.size))
        guard let data = try? handle.read(upToCount: range.count * MemoryLayout<Float>.size) else { return [] }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
