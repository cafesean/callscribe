import XCTest

/// UI parity pass (pixel proof): puts the app in each mocked state, prints every element frame
/// (accessibilityIdentifier, label, type, frame in points) to PARITY_OUT/<state>.json, then waits
/// for the host to take its simctl screenshot. Also drives the click-through and logs PASS/FAIL.
final class ParityFramesTests: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["PARITY_OUT"] ?? NSTemporaryDirectory() }
    private let wav = ProcessInfo.processInfo.environment["PARITY_WAV"] ?? ""
    private let kbAdded = ["-AppleKeyboards", "(\"com.cafesean.hyprvox.keyboard\")"]

    override func setUp() { continueAfterFailure = true }

    // MARK: helpers

    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        return app
    }

    private func log(_ step: String, _ ok: Bool, _ detail: String = "") {
        let line = "\(ok ? "PASS" : "FAIL")\t\(step)\t\(detail)\n"
        let path = out + "/clickthrough.tsv"
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
        else { FileManager.default.createFile(atPath: path, contents: line.data(using: .utf8)) }
        print("CLICK \(line)")
    }

    private static func typeName(_ t: XCUIElement.ElementType) -> String {
        switch t {
        case .application: return "Application"; case .window: return "Window"; case .other: return "Other"
        case .staticText: return "StaticText"; case .button: return "Button"; case .cell: return "Cell"
        case .switch: return "Switch"; case .toggle: return "Toggle"; case .textField: return "TextField"
        case .textView: return "TextView"; case .image: return "Image"; case .navigationBar: return "NavigationBar"
        case .tabBar: return "TabBar"; case .segmentedControl: return "SegmentedControl"; case .collectionView: return "CollectionView"
        case .table: return "Table"; case .scrollView: return "ScrollView"; case .searchField: return "SearchField"
        case .popUpButton: return "PopUpButton"; case .progressIndicator: return "ProgressIndicator"; case .link: return "Link"
        case .keyboard: return "Keyboard"; case .key: return "Key"; case .sheet: return "Sheet"; case .alert: return "Alert"
        default: return "T\(t.rawValue)"
        }
    }

    /// Writes all element frames, then waits for the host screenshot (<state>.shot).
    private func capture(_ app: XCUIApplication, _ state: String, settle: Double = 1.5) {
        sleep(UInt32(settle.rounded(.up)))
        var rows: [[String: Any]] = []
        if let snap = try? app.snapshot() {
            func walk(_ s: XCUIElementSnapshot, _ depth: Int) {
                let f = s.frame
                rows.append(["type": Self.typeName(s.elementType), "id": s.identifier, "label": s.label,
                             "value": (s.value as? String) ?? "", "x": f.minX, "y": f.minY, "w": f.width, "h": f.height,
                             "depth": depth, "selected": s.isSelected])
                for c in s.children { walk(c, depth + 1) }
            }
            walk(snap, 0)
        }
        let data = try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted])
        FileManager.default.createFile(atPath: "\(out)/\(state).json", contents: data)
        FileManager.default.createFile(atPath: "\(out)/\(state).ready", contents: Data())
        let deadline = Date().addingTimeInterval(45)
        while !FileManager.default.fileExists(atPath: "\(out)/\(state).shot") && Date() < deadline { usleep(200_000) }
    }

    private func tab(_ app: XCUIApplication, _ name: String) {
        app.tabBars.buttons[name].firstMatch.tap()
    }

    // MARK: states (alphabetical order = run order)

    func test01_dictationOff() {
        let app = launch(["-proofTab", "dictation", "-proofSeedHistory"] + kbAdded)
        _ = app.switches["dict.session"].waitForExistence(timeout: 10)
        let sw = app.switches["dict.session"].firstMatch
        if (sw.value as? String) == "1" { sw.switches.firstMatch.exists ? sw.switches.firstMatch.tap() : sw.tap() }
        capture(app, "dictation-off")
        app.terminate()
        let app2 = launch(["-proofTab", "dictation"])
        _ = app2.switches["dict.session"].waitForExistence(timeout: 10)
        capture(app2, "dictation-off-kb-not-added")
    }

    func test02_dictationOn() {
        let app = launch(["-proofTab", "dictation", "-proofSession", "-proofSeedHistory"] + kbAdded)
        _ = app.switches["dict.session"].waitForExistence(timeout: 10)
        sleep(2)
        capture(app, "dictation-on")
        // click: session switch off and on
        let sw = app.switches["dict.session"].firstMatch
        let before = sw.value as? String ?? ""
        sw.switches.firstMatch.exists ? sw.switches.firstMatch.tap() : sw.tap()
        sleep(1)
        let off = app.staticTexts["dict.sessionText"].label
        log("Dictation: session switch off", before == "1" && (sw.value as? String) == "0" && off.hasPrefix("Off"), off)
        sw.switches.firstMatch.exists ? sw.switches.firstMatch.tap() : sw.tap()
        sleep(1)
        let on = app.staticTexts["dict.sessionText"].label
        log("Dictation: session switch on", (sw.value as? String) == "1" && on.hasPrefix("On"), on)
        // copy from the Dictation tab
        // Sean 2026-12-26: copy is the row's copy icon; it turns into a checkmark in place (the text never moves).
        let copyBtn = app.buttons.matching(identifier: "row.copy").firstMatch
        if copyBtn.exists { copyBtn.tap(); sleep(1) }
        log("Dictation: copy icon copies (icon shows Copied)", app.buttons.matching(NSPredicate(format: "identifier == 'row.copy' AND label == 'Copied'")).count > 0)
        let shown = app.staticTexts.matching(identifier: "row.text").count
        log("Dictation: the newest 3 dictations show (as mocked, no See all)", shown == 3 && !app.buttons["See all"].exists, "rows \(shown)")
        app.terminate()
        let app3 = launch(["-proofTab", "dictation", "-proofSession"] + kbAdded)
        _ = app3.switches["dict.session"].waitForExistence(timeout: 10)
        let sw3 = app3.switches["dict.session"].firstMatch
        if (sw3.value as? String) == "1" { sw3.switches.firstMatch.exists ? sw3.switches.firstMatch.tap() : sw3.tap() }
        app3.terminate()
    }

    func test03_history() {
        let app = launch(["-proofTab", "history", "-proofSeedHistory"])
        _ = app.navigationBars["History"].waitForExistence(timeout: 10)
        capture(app, "history-filled")
        // tabs
        for (name, title) in [("Dictation", "HyprVox"), ("Notetaker", "Notetaker"), ("Settings", "Settings"), ("History", "History")] {
            tab(app, name); sleep(1)
            log("Tab bar: \(name)", app.navigationBars[title].exists, "nav title \(title)")
        }
        // copy
        let texts = app.staticTexts.matching(identifier: "row.text")
        let n0 = texts.count
        let frameBefore = texts.element(boundBy: 0).frame
        app.buttons.matching(identifier: "row.copy").element(boundBy: 0).tap(); sleep(1)
        log("History: copy icon copies (icon shows Copied)", app.buttons.matching(NSPredicate(format: "identifier == 'row.copy' AND label == 'Copied'")).count > 0, "rows \(n0)")
        log("History: the text does not move on copy", texts.element(boundBy: 0).frame == frameBefore)
        // search
        let search = app.searchFields.firstMatch
        if search.exists {
            search.tap(); search.typeText("milk"); sleep(1)
            let n = app.staticTexts.matching(identifier: "row.text").count
            log("History: search filters", n == 1, "rows for milk: \(n)")
        } else { log("History: search filters", false, "no search field") }
        app.terminate()
        app.launchArguments = ["-proofTab", "history"]
        app.launch()
        _ = app.navigationBars["History"].waitForExistence(timeout: 10)
        sleep(1)
        // delete by swipe
        let cell = app.staticTexts.matching(identifier: "row.text").element(boundBy: 0)
        cell.swipeLeft(); sleep(1)
        let del = app.buttons["Delete"].firstMatch
        if del.exists { del.tap(); sleep(1) }
        let n1 = app.staticTexts.matching(identifier: "row.text").count
        log("History: swipe Delete removes a row", n1 == n0 - 1, "\(n0) -> \(n1)")
        // clear confirm
        app.buttons["Clear all"].firstMatch.tap(); sleep(1)
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Clear all '")).firstMatch
        let shown = confirm.waitForExistence(timeout: 3)
        log("History: Clear all asks to confirm", shown, shown ? confirm.label : "")
        if shown { confirm.tap(); sleep(1) }
        log("History: confirm clears all", app.staticTexts["No dictations yet"].waitForExistence(timeout: 3))
        capture(app, "history-empty")
    }

    func test04_settings() {
        let app = launch(["-proofTab", "settings"])
        _ = app.navigationBars["Settings"].waitForExistence(timeout: 10)
        capture(app, "settings")
        /// Picks choice in a menu picker, logs it, then picks restore again.
        func pick(_ picker: String, _ choice: String, restore: String) {
            let b = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", picker)).firstMatch
            guard b.exists else { log("Settings: picker \(picker)", false, "not found"); return }
            b.tap(); sleep(1)
            let options = app.buttons.allElementsBoundByIndex.map(\.label)
            let opt = app.buttons[choice].firstMatch
            if opt.exists { opt.tap() } else if let alt = app.collectionViews.buttons.allElementsBoundByIndex.last { alt.tap() }
            sleep(1)
            let after = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", picker)).firstMatch.label
            log("Settings: picker \(picker)", after.contains(choice), "now: \(after) | menu: \(options.suffix(6).joined(separator: ","))")
            b.tap(); sleep(1)
            let back = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", restore)).firstMatch
            if back.exists { back.tap() } else { app.tap() }
            sleep(1)
        }
        // Settings main: the dictation options live on Speech model only (lead ruling, pass 1)
        log("Settings: no dictation options on the main page (as mocked)",
            !app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Listening session'")).firstMatch.exists)
        pick("Keep history for", "30 days", restore: "90 days")
        let model = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Speech model'")).firstMatch
        model.tap(); sleep(1)
        log("Settings: Speech model opens the picker", app.navigationBars["Speech model"].waitForExistence(timeout: 3))
        pick("Listening session", "1 hour", restore: "15 min")
        pick("How the mic button works", "Hold to talk", restore: "Tap")
        let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Use a model file'")).firstMatch
        if !file.isHittable { app.swipeUp(); sleep(1) }
        log("Speech model: Use a model file… is the bottom row", file.exists && file.frame.minY > app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'How the mic button works'")).firstMatch.frame.maxY, "")
    }

    func test05_modelInUse() {
        let app = launch(["-proofModelPicker"])
        _ = app.navigationBars["Speech model"].waitForExistence(timeout: 10)
        capture(app, "model-in-use")
        // download (a big one so the progress can be shot), then stop it
        let cell = app.cells.containing(NSPredicate(format: "label BEGINSWITH 'Parakeet English'")).firstMatch
        let row = cell.exists ? cell : app.cells.element(boundBy: 0)
        let dl = row.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download'")).firstMatch
        if dl.exists { dl.tap() } else { app.buttons.matching(NSPredicate(format: "label == 'Download'")).firstMatch.tap() }
        sleep(1)
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download '")).firstMatch
        let asked = confirm.waitForExistence(timeout: 3)
        log("Speech model: Download asks to confirm with size", asked, asked ? confirm.label : "")
        if asked { confirm.tap() }
        let progress = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Downloading'")).firstMatch
        let started = progress.waitForExistence(timeout: 8)
        log("Speech model: download shows progress", started, started ? progress.label : "")
        if started {
            sleep(3)
            capture(app, "model-downloading", settle: 0)
            let stop = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Downloading'")).firstMatch
            if stop.exists { stop.tap(); sleep(2) }
            let after = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Downloading'")).count
            log("Speech model: tap Downloading stops the download", after == 0 && app.buttons.matching(NSPredicate(format: "label == 'Download' OR label == 'Resume'")).count >= 3, "downloading buttons after tap: \(after)")
        }
        // delete a downloaded model (Moonshine, downloaded and in use): swipe left, Delete
        let moon = app.cells.containing(NSPredicate(format: "label CONTAINS 'Moonshine'")).firstMatch
        if moon.exists && moon.staticTexts["In use"].exists {
            moon.swipeLeft(); sleep(1)
            let del = app.buttons["Delete"].firstMatch
            let offered = del.exists
            if offered { del.tap(); sleep(2) }
            log("Speech model: swipe Delete removes a downloaded model", offered && moon.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download'")).count > 0, offered ? "" : "no Delete action")
            // download it again so the rest of the run has a model; checks download to In use
            moon.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download'")).firstMatch.tap(); sleep(1)
            let c2 = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download '")).firstMatch
            if c2.waitForExistence(timeout: 3) { c2.tap() }
            log("Speech model: download finishes and is in use", moon.staticTexts["In use"].waitForExistence(timeout: 240))
        }
    }

    func test06_notetaker() {
        let app = launch(["-proofTab", "notetaker"])
        _ = app.navigationBars["Notetaker"].waitForExistence(timeout: 10)
        if app.cells.count < 3 {
            app.terminate()
            let seed = launch(["-proofTab", "notetaker", "-proofNoteFromSelftest"])
            _ = seed.navigationBars["Notetaker"].waitForExistence(timeout: 10)
            sleep(20)
            seed.terminate()
        }
        let app2 = launch(["-proofTab", "notetaker"])
        _ = app2.navigationBars["Notetaker"].waitForExistence(timeout: 10)
        capture(app2, "notetaker-list")
        // record and stop
        let rec = app2.buttons["Record a note"].firstMatch
        rec.tap()
        let card = app2.otherElements["rec.card"].firstMatch
        let shown = app2.buttons["Stop recording"].waitForExistence(timeout: 6)
        log("Notetaker: Record starts (card with stop)", shown)
        if shown {
            sleep(3)
            capture(app2, "notetaker-recording", settle: 1)
            tab(app2, "History"); sleep(1)
            log("Notetaker: banner shows on other tabs while recording", app2.otherElements["rec.banner"].exists || app2.buttons["Stop recording"].exists)
            capture(app2, "history-recording-banner", settle: 1)
            tab(app2, "Notetaker"); sleep(1)
            app2.buttons["Stop recording"].firstMatch.tap(); sleep(2)
            log("Notetaker: Stop ends the recording", !app2.buttons["Stop recording"].exists && app2.buttons["Record a note"].exists)
        }
        _ = card
    }

    func test07_note() {
        let app = launch(["-proofTab", "notetaker", "-proofNoteFromSelftest", "-proofOpenNote"])
        let seg = app.segmentedControls.firstMatch
        _ = seg.waitForExistence(timeout: 10)
        let copyReady = NSPredicate(format: "isEnabled == true")
        let w = expectation(for: copyReady, evaluatedWith: app.buttons["Copy"].firstMatch)
        _ = XCTWaiter.wait(for: [w], timeout: 60)
        sleep(1)
        capture(app, "note-transcript")
        let copy = app.buttons["Copy"].firstMatch
        if copy.exists && copy.isEnabled { copy.tap(); sleep(1) }
        log("Note: Copy (label turns Copied)", app.buttons["Copied"].exists, copy.isEnabled ? "" : "Copy disabled")
        seg.buttons["My thoughts"].tap(); sleep(1)
        log("Note: My thoughts tab", seg.buttons["My thoughts"].isSelected)
        seg.buttons["Transcript"].tap(); sleep(1)
        let share = app.buttons["Share"].firstMatch
        if share.exists && share.isEnabled { share.tap(); sleep(2) }
        let sheet = app.otherElements["ActivityListView"].waitForExistence(timeout: 3) || app.navigationBars["UIActivityContentView"].exists || app.buttons["Close"].exists || app.cells.matching(NSPredicate(format: "label == 'Copy'")).count > 0 || app.collectionViews.count > 1
        if sheet { capture(app, "note-share-sheet", settle: 1) }
        log("Note: Share opens the share sheet", sheet)
        if app.buttons["Close"].exists { app.buttons["Close"].tap() }
        // iOS 26 share sheet has no Close button: tap above it to dismiss
        if app.navigationBars.buttons["BackButton"].firstMatch.isHittable == false {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        }
        sleep(1)
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        (back.exists ? back : app.navigationBars.buttons.firstMatch).tap(); sleep(1)
        log("Note: back to Notetaker", app.navigationBars["Notetaker"].exists)
        // swipe delete a note (the newest, made by test06 record)
        let noteRows = app.buttons.matching(NSPredicate(format: "label CONTAINS ' · '"))
        let before = noteRows.count
        let gone = noteRows.element(boundBy: 0).label
        noteRows.element(boundBy: 0).swipeLeft(); sleep(1)
        let del = app.buttons["Delete"].firstMatch
        if del.exists { del.tap(); sleep(1) }
        // the list only builds the rows in view, so check the row itself is gone
        log("Notetaker: swipe Delete removes a note", before > 0 && !app.buttons[gone].exists, gone)
    }

    func test08_goBack() {
        // callscribe:// opens an older CallScribe install on this simulator, so the route runs in-app.
        let app = launch(["-proofTab", "dictation", "-proofOpenURL", "callscribe://start-session"] + kbAdded)
        _ = app.switches["dict.session"].waitForExistence(timeout: 10)
        let card = app.descendants(matching: .any)["app.goBack"].firstMatch
        let shown = card.waitForExistence(timeout: 8)
        log("Go back card shows after callscribe://start-session (route run in-app)", shown)
        if shown {
            capture(app, "go-back-card", settle: 1)
            let closeSeparate = app.buttons["Close"].firstMatch.exists
            log("Go back card: Close is its own accessibility element", closeSeparate, "card is one combined element: \(card.label)")
            let f = card.frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.maxX - 32, dy: f.minY + 30)).tap(); sleep(1)
            log("Go back card: tap the close (x) hides it", !app.descendants(matching: .any)["app.goBack"].exists)
        }
        let sw = app.switches["dict.session"].firstMatch
        if (sw.value as? String) == "1" { sw.switches.firstMatch.exists ? sw.switches.firstMatch.tap() : sw.tap() }
    }

    // Keyboard: host Reminders, the HyprVox keyboard (already added on this simulator).
    private func openReminderField() -> XCUIApplication {
        let rem = XCUIApplication(bundleIdentifier: "com.apple.reminders")
        rem.launch()
        sleep(2)
        if rem.buttons["Not Now"].exists { rem.buttons["Not Now"].tap(); sleep(1) }
        if rem.buttons["Continue"].exists { rem.buttons["Continue"].tap(); sleep(1) }
        let newButton = rem.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'New Reminder' OR label == 'Add'")).firstMatch
        if newButton.exists { newButton.tap() } else { rem.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.88)).tap() }
        sleep(2)
        var tries = 0
        while !rem.descendants(matching: .any)["kb.mic"].exists && tries < 3 {
            let next = rem.keyboards.buttons["Next keyboard"].firstMatch
            if next.exists { next.tap() } else { break }
            sleep(1); tries += 1
        }
        return rem
    }

    func test09_keyboard() {
        // session on, with the test audio standing in for the mic
        var args = ["-proofTab", "dictation", "-proofSession"] + kbAdded
        if !wav.isEmpty { args += ["-dictationTestAudio", wav] }
        let first = launch(args)
        _ = first.switches["dict.session"].waitForExistence(timeout: 10)
        sleep(2)
        let rem = openReminderField()
        let mic = rem.descendants(matching: .any)["kb.mic"].firstMatch
        log("Keyboard: HyprVox panel shows in Reminders", mic.waitForExistence(timeout: 5))
        capture(rem, "kb-idle-session")
        if mic.exists {
            mic.tap(); sleep(3)
            capture(rem, "kb-recording", settle: 1)
            log("Keyboard: mic tap starts recording", rem.descendants(matching: .any)["kb.mic"].label == "Stop and type")
            rem.descendants(matching: .any)["kb.mic"].tap(); sleep(4)
            log("Keyboard: tap again stops and types", rem.descendants(matching: .any)["kb.mic"].label == "Dictate")
        }
        rem.terminate()
        // no session
        let app = launch(["-proofTab", "dictation"] + kbAdded)
        let sw = app.switches["dict.session"].firstMatch
        _ = sw.waitForExistence(timeout: 5)
        if (sw.value as? String) == "1" { sw.switches.firstMatch.exists ? sw.switches.firstMatch.tap() : sw.tap() }
        sleep(1)
        let rem2 = openReminderField()
        _ = rem2.descendants(matching: .any)["kb.mic"].waitForExistence(timeout: 5)
        capture(rem2, "kb-no-session")
        rem2.terminate()
    }
}
