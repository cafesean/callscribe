import XCTest
@testable import CallScribe

final class AppListTests: XCTestCase {
    func testEntriesSplitLinesAndCommas() {
        XCTAssertEqual(AppList.entries(" a.b \n\nc.d, e \n"), ["a.b", "c.d", "e"])
    }

    func testAddSkipsDuplicatesAnyCase() {
        let text = "com.apple.Safari\nsuperwhisper"
        let out = AppList.adding(["com.apple.safari", "us.zoom.xos", "us.zoom.xos", " ", "SuperWhisper"], to: text)
        XCTAssertEqual(out, "com.apple.Safari\nsuperwhisper\nus.zoom.xos")
    }

    func testAddToEmpty() {
        XCTAssertEqual(AppList.adding(["a.b"], to: ""), "a.b")
    }

    func testRemoveSelected() {
        let text = "a.b\nc.d\nhyperwhisper"
        XCTAssertEqual(AppList.removing(["c.d", "hyperwhisper"], from: text), "a.b")
        XCTAssertEqual(AppList.removing([], from: text), text)
    }

    func testFormatStillReadsAsPrefsLines() {
        // Prefs.lines splits on newlines and commas; the editor writes newline-separated text.
        let out = AppList.adding(["x.y"], to: Prefs.defaultIgnoreList)
        XCTAssertEqual(out, "hyperwhisper\nsuperwhisper\nx.y")
    }
}

final class NotesSwitchTests: XCTestCase {
    func testOnWhenFolderSet() {
        XCTAssertFalse(NotesSwitch.isOn(folder: ""))
        XCTAssertFalse(NotesSwitch.isOn(folder: "  "))
        XCTAssertTrue(NotesSwitch.isOn(folder: "~/Notes"))
    }

    func testTurningOnPicksAFolder() {
        XCTAssertEqual(NotesSwitch.folder(afterSetting: true, current: "", pick: { "/x/Triage" }), "/x/Triage")
    }

    func testTurningOnCanceledStaysOff() {
        let out = NotesSwitch.folder(afterSetting: true, current: "", pick: { nil })
        XCTAssertFalse(NotesSwitch.isOn(folder: out))
    }

    func testTurningOffClears() {
        var asked = false
        XCTAssertEqual(NotesSwitch.folder(afterSetting: false, current: "/x", pick: { asked = true; return "/y" }), "")
        XCTAssertFalse(asked)
    }

    func testFolderName() {
        XCTAssertEqual(NotesSwitch.folderName("/Users/me/Vault/Triage"), "Triage")
        XCTAssertEqual(NotesSwitch.folderName(""), "")
    }
}

final class SettingsChoiceTests: XCTestCase {
    func testDelayOptionsKeepSavedValue() {
        XCTAssertEqual(DelayChoices.options(DelayChoices.start, including: 3), DelayChoices.start)
        XCTAssertEqual(DelayChoices.options(DelayChoices.stop, including: 25), [5, 10, 20, 25, 30, 60, 120])
        XCTAssertEqual(DelayChoices.label(1), "1 second")
        XCTAssertEqual(DelayChoices.label(20), "20 seconds")
    }

    func testModelChoice() {
        XCTAssertEqual(ModelChoice(pref: ""), .builtIn)
        XCTAssertEqual(ModelChoice(pref: " ").title, "Parakeet English (built in)")
        XCTAssertEqual(ModelChoice(pref: "/m/ggml-large.gguf").title, "ggml-large.gguf")
        XCTAssertEqual(ModelChoice(pref: "https://h.example/models/p.gguf").title, "p.gguf")
    }
}

final class BubbleTests: XCTestCase {
    func testWaveBufferRollsAndShapes() {
        var wave = WaveBuffer(capacity: 3)
        XCTAssertEqual(wave.levels, [0, 0, 0])
        wave.push(0.4)
        wave.push(10)
        wave.push(-1)
        XCTAssertEqual(wave.levels, [1, 1, 0])
        wave.push(.nan)
        XCTAssertEqual(wave.levels.count, 3)
        XCTAssertEqual(wave.levels.last, 0)
        XCTAssertGreaterThan(WaveBuffer.shape(0.05), 0.3, "quiet speech still moves the bars")
        wave.reset()
        XCTAssertEqual(wave.levels, [0, 0, 0])
    }

    func testPlacementBottomCentreAboveDock() {
        let visible = CGRect(x: 1440, y: 70, width: 1920, height: 1010)
        let origin = BubblePlacement.origin(size: CGSize(width: 260, height: 52), visibleFrame: visible)
        XCTAssertEqual(origin, CGPoint(x: 1440 + 960 - 130, y: 150))
    }

    func testPlacementPicksScreenWithPointer() {
        let a = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let b = (frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1440, y: 60, width: 1920, height: 995))
        XCTAssertEqual(BubblePlacement.visibleFrame(containing: CGPoint(x: 2000, y: 500), screens: [a, b]), b.visible)
        XCTAssertEqual(BubblePlacement.visibleFrame(containing: CGPoint(x: -50, y: 500), screens: [a, b]), a.visible)
        XCTAssertNil(BubblePlacement.visibleFrame(containing: .zero, screens: []))
    }

    func testElapsed() {
        XCTAssertEqual(BubblePlacement.elapsed(42.7), "0:42")
        XCTAssertEqual(BubblePlacement.elapsed(600), "10:00")
        XCTAssertEqual(BubblePlacement.elapsed(-3), "0:00")
    }

    func testPhases() {
        func next(_ old: (Dictation.State, String?), _ new: (Dictation.State, String?), _ mode: DictationMode = .hold, _ cur: BubblePhase = .hidden) -> BubblePhase {
            BubblePhase.next(from: (old.0, old.1), to: (new.0, new.1), mode: mode, current: cur)
        }
        XCTAssertEqual(next((.idle, nil), (.starting, nil)), .listening(showsTime: false))
        XCTAssertEqual(next((.idle, nil), (.listening, nil), .toggle), .listening(showsTime: true))
        XCTAssertEqual(next((.listening, nil), (.transcribing, nil)), .typing)
        XCTAssertEqual(next((.transcribing, nil), (.inserting, nil)), .typing)
        XCTAssertEqual(next((.inserting, nil), (.idle, nil), .hold, .typing), .hidden, "a plain paste hides")
        XCTAssertEqual(next((.listening, nil), (.idle, "Nothing heard")), .message("Nothing heard"))
        XCTAssertEqual(next((.transcribing, "Nothing heard"), (.idle, "Nothing heard")), .message("Nothing heard"), "the same failure twice shows again")
        XCTAssertEqual(next((.idle, nil), (.idle, "Input Monitoring is off: the shortcut cannot be watched")),
                       .message("Input Monitoring is off: the shortcut cannot be watched"))
        XCTAssertEqual(next((.idle, "x"), (.idle, "x"), .hold, .hidden), .hidden, "an old message does not come back")
        XCTAssertEqual(next((.idle, "x"), (.idle, "x"), .hold, .message("x")), .message("x"), "kept until its timer")
        XCTAssertEqual(next((.listening, nil), (.off, nil), .hold, .listening(showsTime: false)), .hidden)
        XCTAssertEqual(next((.inserting, nil), (.idle, "Stopped after 10 minutes; typed what was heard"), .toggle),
                       .message("Stopped after 10 minutes; typed what was heard"))
    }
}
