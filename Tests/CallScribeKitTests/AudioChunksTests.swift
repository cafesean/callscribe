@testable import CallScribeKit
import Foundation
import XCTest

final class AudioChunksTests: XCTestCase {
    func testLastWindowIsTakenWhole() {
        XCTAssertEqual(AudioChunks.cut(in: [Float](repeating: 0.5, count: 1000), sampleRate: 100, isLast: true), 1000)
    }

    func testCutsInQuietestFrameNearTheEnd() {
        // 30 s at 100 Hz, loud everywhere except 0.1 s of silence at 27.0 s.
        var window = [Float](repeating: 0.5, count: 3000)
        for i in 2700 ..< 2710 { window[i] = 0 }
        let cut = AudioChunks.cut(in: window, sampleRate: 100, isLast: false)
        XCTAssertEqual(cut, 2705)
    }

    func testRangesCoverEverySampleOnce() {
        let rate = 100
        let samples = (0 ..< 9500).map { i in Float(i % 37 == 0 ? 0 : 0.3) }
        let ranges = AudioChunks.ranges(count: samples.count, sampleRate: rate, maxSeconds: 30) { Array(samples[$0]) }
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, samples.count)
        for (a, b) in zip(ranges, ranges.dropFirst()) { XCTAssertEqual(a.upperBound, b.lowerBound) }
        XCTAssertTrue(ranges.allSatisfy { $0.count <= 3000 && !$0.isEmpty })
        XCTAssertGreaterThanOrEqual(ranges.count, 4)
    }
}
