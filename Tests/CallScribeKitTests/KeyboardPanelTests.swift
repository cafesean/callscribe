@testable import CallScribeKit
import Foundation
import XCTest

final class KeyboardPanelTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 10_000)
    var live: ListeningState { ListeningState(active: true, length: .oneHour, startedAt: t0, endsAt: t0.addingTimeInterval(3600)) }

    func testTapStartsAndStaysOpenThenTapTypes() {
        var panel = KeyboardPanel(phase: .ready)
        XCTAssertEqual(panel.micDown(at: t0), .start(mode: .hold))
        panel.started(seq: 4)
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(0.1)), nil, "a short tap leaves it open")
        XCTAssertEqual(panel.phase, .listening(seq: 4, holding: false))
        XCTAssertEqual(panel.title, "Listening")
        XCTAssertNil(panel.micDown(at: t0.addingTimeInterval(3)))
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(3.1)), .stop, "the second tap types")
        XCTAssertEqual(panel.phase, .transcribing(seq: 4))
        XCTAssertEqual(panel.recordingSeq, 4)
    }

    func testHoldToTalkTypesOnRelease() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0)
        panel.started(seq: 1)
        XCTAssertEqual(panel.phase, .listening(seq: 1, holding: true))
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(2)), .stop)
        XCTAssertEqual(panel.phase, .transcribing(seq: 1))
    }

    func testDoneAndCancel() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 2); _ = panel.micUp(at: t0)
        XCTAssertEqual(panel.done(), .stop)
        XCTAssertNil(panel.done(), "✓ only while listening")

        var other = KeyboardPanel(phase: .ready)
        _ = other.micDown(at: t0); other.started(seq: 3); _ = other.micUp(at: t0)
        XCTAssertEqual(other.cancel(state: live, fullAccess: true, now: t0), .cancel)
        XCTAssertEqual(other.phase, .ready)
        XCTAssertNil(other.cancel(state: live, fullAccess: true))
    }

    func testNoSessionTapOpensTheApp() {
        var panel = KeyboardPanel(phase: KeyboardPanel.restingPhase(state: ListeningState(), fullAccess: true))
        XCTAssertEqual(panel.phase, .noSession)
        XCTAssertEqual(panel.micDown(at: t0), .openAppToStartSession)
        XCTAssertNil(panel.micUp(at: t0))
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .ready, "session on: taps record at once")
    }

    func testRestingPhases() {
        XCTAssertEqual(KeyboardPanel.restingPhase(state: live, fullAccess: false, now: t0), .needsFullAccess)
        var note = live
        note.notetakerRecording = true
        XCTAssertEqual(KeyboardPanel.restingPhase(state: note, fullAccess: true, now: t0), .notetakerRecording)
        var panel = KeyboardPanel(phase: .notetakerRecording)
        XCTAssertNil(panel.micDown(at: t0), "mic does nothing while a note records")
        XCTAssertEqual(panel.title, "Notetaker is recording")
        XCTAssertEqual(KeyboardPanel.restingPhase(state: live, fullAccess: true, now: t0.addingTimeInterval(3601)), .noSession, "past its length")
    }

    func testCompactStatus() {
        var panel = KeyboardPanel(phase: .ready)
        XCTAssertEqual(panel.status, "Tap or hold")
        _ = panel.micDown(at: t0); panel.started(seq: 9)
        XCTAssertEqual(panel.status, "Release to type", "held")
        _ = panel.micUp(at: t0.addingTimeInterval(0.1))
        XCTAssertEqual(panel.status, "Tap ✓ to type", "tap mode")
        panel.message = "Nothing heard"
        XCTAssertEqual(panel.status, "Tap ✓ to type", "a message never hides the recording hint")
        XCTAssertEqual(KeyboardPanel(phase: .noSession).status, "Tap the mic to start")
        XCTAssertEqual(KeyboardPanel(phase: .needsFullAccess).status, "Allow Full Access in Settings")
        var idle = KeyboardPanel(phase: .ready)
        idle.message = "Nothing heard"
        XCTAssertEqual(idle.status, "Nothing heard")
    }

    func testResultMessages() {
        var panel = KeyboardPanel(phase: .transcribing(seq: 5))
        panel.finished(LinkResult(seq: 5, text: "", outcome: .nothingHeard, seconds: 1), state: live, fullAccess: true)
        XCTAssertEqual(panel.message, "Nothing heard")
        XCTAssertEqual(panel.hint, "Nothing heard")
        panel = KeyboardPanel(phase: .transcribing(seq: 6))
        panel.finished(LinkResult(seq: 6, text: "", outcome: .failed, seconds: 0, error: "Notetaker is recording"), state: live, fullAccess: true)
        XCTAssertEqual(panel.message, "Notetaker is recording")
        panel = KeyboardPanel(phase: .transcribing(seq: 7))
        panel.finished(LinkResult(seq: 7, text: "hi", outcome: .typed, seconds: 1), state: ListeningState(), fullAccess: true)
        XCTAssertNil(panel.message)
        XCTAssertEqual(panel.phase, .noSession)
    }

    func testSessionEndingMidDictationDropsIt() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 8); _ = panel.micUp(at: t0)
        panel.refresh(state: ListeningState(), fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession)
        XCTAssertEqual(panel.message, "The listening session ended")
        // A refresh while transcribing keeps waiting for the text.
        var busy = KeyboardPanel(phase: .transcribing(seq: 9))
        busy.refresh(state: ListeningState(), fullAccess: true, now: t0)
        XCTAssertEqual(busy.phase, .transcribing(seq: 9))
    }

    func testSessionLabel() {
        XCTAssertEqual(live.sessionLabel(at: t0.addingTimeInterval(2 * 60 + 5)), "Session 58 min")
        XCTAssertEqual(live.sessionLabel(at: t0), "Session 1 h")
        XCTAssertEqual(ListeningState(active: true, length: .always, startedAt: t0).sessionLabel(at: t0), "Session on")
        XCTAssertEqual(ListeningState().sessionLabel(at: t0), "No session")
        XCTAssertEqual(live.minutesLeft(at: t0.addingTimeInterval(3599)), 1)
    }
}
