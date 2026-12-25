import XCTest

/// Notetaker crash loop (IOS-07): starts and stops "Record a note" NOTE_LOOP_RUNS times (default 10)
/// and counts the runs where the app died. NOTE_LOOP_RELAUNCH=1 starts a fresh process per run. Writes one line per run to NOTE_LOOP_OUT/note-loop.tsv.
final class NotetakerLoopTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var out: String { env["NOTE_LOOP_OUT"] ?? NSTemporaryDirectory() }
    private var runs: Int { Int(env["NOTE_LOOP_RUNS"] ?? "") ?? 0 }
    private var holdSeconds: Double { Double(env["NOTE_LOOP_HOLD"] ?? "") ?? 2 }
    /// 1: a fresh app process per run (the crash was on the first record after launch).
    private var relaunch: Bool { env["NOTE_LOOP_RELAUNCH"] == "1" }

    private func log(_ line: String) {
        let path = out + "/note-loop.tsv"
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write((line + "\n").data(using: .utf8)!); h.closeFile() }
    }

    private func launch(_ app: XCUIApplication) {
        app.launch()
        let tab = app.tabBars.buttons["Notetaker"]
        if tab.waitForExistence(timeout: 10) { tab.tap() }
    }

    func testRecordNoteLoop() throws {
        try XCTSkipIf(env["NOTE_LOOP_RUNS"] == nil, "Set TEST_RUNNER_NOTE_LOOP_RUNS to run the Notetaker crash loop")
        continueAfterFailure = true
        let app = XCUIApplication()
        launch(app)
        var crashes = 0
        for i in 1...runs {
            if relaunch && i > 1 { app.terminate(); launch(app) }
            let record = app.buttons["Record a note"]
            guard record.waitForExistence(timeout: 10) else {
                log("\(i)\tNO_RECORD_BUTTON\tstate=\(app.state.rawValue)")
                if app.state != .runningForeground { crashes += 1; launch(app) }
                continue
            }
            record.tap()
            let stop = app.buttons["Stop recording"]
            let started = stop.waitForExistence(timeout: 8)
            if app.state != .runningForeground {
                crashes += 1
                log("\(i)\tCRASH_ON_START")
                launch(app)
                continue
            }
            if !started {
                let alert = app.alerts.firstMatch
                let text = alert.exists ? alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ") : "no alert"
                log("\(i)\tNO_STOP_BUTTON\t\(text)")
                if alert.exists { alert.buttons.firstMatch.tap() }
                continue
            }
            Thread.sleep(forTimeInterval: holdSeconds)
            stop.tap()
            Thread.sleep(forTimeInterval: 1)
            if app.state != .runningForeground {
                crashes += 1
                log("\(i)\tCRASH_ON_STOP")
                launch(app)
                continue
            }
            log("\(i)\tOK")
        }
        log("TOTAL\truns=\(runs)\tcrashes=\(crashes)")
    }
}
