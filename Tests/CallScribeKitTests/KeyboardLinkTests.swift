@testable import CallScribeKit
import Foundation
import XCTest

final class KeyboardLinkTests: XCTestCase {
    var dir: URL!
    var defaults: UserDefaults!
    let suite = "callscribe.tests.link"

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        defaults.removePersistentDomain(forName: suite)
    }

    func testMessagesRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_000)
        let request = LinkRequest(seq: 3, command: .start, mode: .hold, date: date)
        XCTAssertEqual(try LinkCoding.decode(LinkRequest.self, from: LinkCoding.encode(request)), request)
        let levels = LinkLevels(seq: 3, levels: [0, 0.5, 1])
        XCTAssertEqual(try LinkCoding.decode(LinkLevels.self, from: LinkCoding.encode(levels)), levels)
        let result = LinkResult(seq: 3, text: "hello", outcome: .typed, seconds: 2.5, date: date)
        XCTAssertEqual(try LinkCoding.decode(LinkResult.self, from: LinkCoding.encode(result)), result)
        let state = ListeningState(active: true, length: .oneHour, startedAt: date, endsAt: date.addingTimeInterval(3600))
        XCTAssertEqual(try LinkCoding.decode(ListeningState.self, from: LinkCoding.encode(state)), state)
    }

    func testRequestWireFormat() throws {
        let json = String(decoding: try LinkCoding.encode(LinkRequest(seq: 1, command: .stop, mode: .toggle, date: Date(timeIntervalSince1970: 0))), as: UTF8.self)
        XCTAssertEqual(json, #"{"command":"stop","date":"1970-01-01T00:00:00Z","mode":"toggle","seq":1}"#)
    }

    func testSignalNamesAreUnique() {
        XCTAssertEqual(Set(LinkSignal.allCases.map(\.name)).count, LinkSignal.allCases.count)
        XCTAssertTrue(LinkSignal.start.name.hasPrefix("io.github.cafesean.callscribe."))
    }

    func testSessionLiveness() {
        let now = Date()
        XCTAssertFalse(ListeningState().isLive(at: now))
        XCTAssertTrue(ListeningState(active: true, length: .always).isLive(at: now))
        XCTAssertFalse(ListeningState(active: true, length: .fiveMinutes, endsAt: now.addingTimeInterval(-1)).isLive(at: now))
        XCTAssertEqual(ListeningState.Length.fiveMinutes.seconds, 300)
        XCTAssertNil(ListeningState.Length.always.seconds)
        let state = ListeningState(active: true, length: .always, startedAt: now)
        state.save(to: defaults)
        XCTAssertTrue(ListeningState.load(from: defaults).isLive())
    }

    /// Keyboard and app in one process: request -> app, result -> keyboard, over Darwin notifications.
    func testRoundTripOverDarwinNotifications() throws {
        let files = LinkFiles(directory: dir)
        let app = AppLinkServer(files: files)
        let keyboard = KeyboardLinkClient(files: files, defaults: defaults)
        let gotRequests = expectation(description: "app hears start and stop")
        gotRequests.expectedFulfillmentCount = 2
        let gotLevels = expectation(description: "keyboard hears levels")
        let gotResult = expectation(description: "keyboard hears result")
        let box = RequestBox()
        app.onRequest { request in
            box.add(request)
            gotRequests.fulfill()
            if request.command == .start { try? app.publish(levels: LinkLevels(seq: request.seq, levels: [0.25])) }
            if request.command == .stop { try? app.publish(result: LinkResult(seq: request.seq, text: "hello world", outcome: .typed, seconds: 1)) }
        }
        keyboard.onLevel { levels in
            XCTAssertEqual(levels, [0.25])
            gotLevels.fulfill()
        }
        keyboard.onResult { result in
            XCTAssertEqual(result.text, "hello world")
            gotResult.fulfill()
        }
        let start = try keyboard.requestStart(mode: .hold)
        wait(for: [gotLevels], timeout: 5)
        let stop = try keyboard.requestStop()
        wait(for: [gotRequests, gotResult], timeout: 5)
        XCTAssertEqual(box.all.map(\.command), [.start, .stop])
        XCTAssertEqual(box.all.map(\.seq), [start, stop])
        XCTAssertEqual(box.all.first?.mode, .hold)
    }

    /// The keyboard acks a result; the app hears each ack once; history changes reach the keyboard.
    func testAckAndHistorySignal() throws {
        let files = LinkFiles(directory: dir)
        let app = AppLinkServer(files: files)
        let keyboard = KeyboardLinkClient(files: files, defaults: defaults)
        let gotAck = expectation(description: "app hears the ack")
        let gotHistory = expectation(description: "keyboard hears history")
        app.onAck { ack in
            XCTAssertEqual(ack.seq, 7)
            XCTAssertEqual(ack.outcome, .typed)
            gotAck.fulfill()
        }
        keyboard.onHistory { gotHistory.fulfill() }
        try keyboard.acknowledge(LinkResult(seq: 7, text: "hi", outcome: .typed, seconds: 1), outcome: .typed)
        wait(for: [gotAck], timeout: 5)
        app.publishHistoryChanged()
        wait(for: [gotHistory], timeout: 5)
        let ack = try LinkAck(seq: 2, outcome: .copiedOnly, date: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(try LinkCoding.decode(LinkAck.self, from: LinkCoding.encode(ack)), ack)
    }

    func testStateFromAnOlderBuildStillLoads() throws {
        let old = #"{"active":true,"length":"oneHour","startedAt":"1970-01-01T00:00:00Z"}"#
        let state = try LinkCoding.decode(ListeningState.self, from: Data(old.utf8))
        XCTAssertTrue(state.active)
        XCTAssertFalse(state.notetakerRecording)
        var note = state
        note.notetakerRecording = true
        XCTAssertEqual(try LinkCoding.decode(ListeningState.self, from: LinkCoding.encode(note)), note)
    }

    func testStartSessionURL() {
        XCTAssertEqual(KeyboardLinkClient.startSessionURL.absoluteString, "callscribe://start-session")
    }
}

final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LinkRequest] = []
    func add(_ r: LinkRequest) { lock.lock(); items.append(r); lock.unlock() }
    var all: [LinkRequest] { lock.lock(); defer { lock.unlock() }; return items }
}
