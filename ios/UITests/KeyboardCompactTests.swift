import XCTest

/// IOS-09 compact keyboard proof: adds the HyprVox keyboard with Full Access in Settings (once),
/// opens it in Reminders, prints every element frame per state to PARITY_OUT/<state>.json (the host
/// takes a simctl screenshot on <state>.ready and answers <state>.shot), then clicks every control
/// and writes PASS/FAIL lines to PARITY_OUT/clickthrough.tsv.
final class KeyboardCompactTests: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["PARITY_OUT"] ?? NSTemporaryDirectory() }
    private let wav = ProcessInfo.processInfo.environment["PARITY_WAV"] ?? ""
    private let kbAdded = ["-AppleKeyboards", "(\"com.cafesean.hyprvox.keyboard\")"]

    override func setUp() { continueAfterFailure = true }

    // MARK: helpers

    private func log(_ step: String, _ ok: Bool, _ detail: String = "") {
        let line = "\(ok ? "PASS" : "FAIL")\t\(step)\t\(detail.replacingOccurrences(of: "\n", with: "⏎"))\n"
        let path = out + "/clickthrough.tsv"
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
        else { FileManager.default.createFile(atPath: path, contents: line.data(using: .utf8)) }
        print("CLICK \(line)")
    }

    private func capture(_ app: XCUIApplication, _ state: String, settle: UInt32 = 2) {
        sleep(settle)
        var rows: [[String: Any]] = []
        if let snap = try? app.snapshot() {
            func walk(_ s: XCUIElementSnapshot, _ depth: Int) {
                let f = s.frame
                rows.append(["type": s.elementType.rawValue, "id": s.identifier, "label": s.label,
                             "value": (s.value as? String) ?? "", "x": f.minX, "y": f.minY, "w": f.width, "h": f.height,
                             "depth": depth])
                for c in s.children { walk(c, depth + 1) }
            }
            walk(snap, 0)
        }
        let data = try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted])
        FileManager.default.createFile(atPath: "\(out)/\(state).json", contents: data)
        FileManager.default.createFile(atPath: "\(out)/\(state).ready", contents: Data())
        let deadline = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: "\(out)/\(state).shot") && Date() < deadline { usleep(200_000) }
    }

    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    // MARK: setup: keyboard added, Full Access on (Settings, idempotent)

    func test00_setupKeyboard() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        sleep(1)
        /// A row whose label starts with name (cells and buttons first; the nav title is a static text).
        func row(_ name: String) -> XCUIElement {
            let p = NSPredicate(format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@", name, name + ",", name + " ")
            for q in [settings.cells, settings.buttons] {
                let m = q.matching(p).firstMatch
                if m.exists { return m }
            }
            return settings.staticTexts.matching(p).element(boundBy: max(0, settings.staticTexts.matching(p).count - 1))
        }
        func tapRow(_ name: String) -> Bool {
            var item = row(name)
            var tries = 0
            while !(item.exists && item.isHittable) && tries < 6 { settings.swipeUp(); tries += 1; item = row(name) }
            guard item.exists else { return false }
            item.tap(); sleep(1); return true
        }
        log("Setup step: General", tapRow("General"))
        log("Setup step: Keyboard", tapRow("Keyboard"))
        log("Setup step: Keyboards", tapRow("Keyboards"))
        capture(settings, "setup-keyboards", settle: 1)
        if !row("HyprVox").exists {
            log("Setup step: Add New Keyboard", tapRow("Add New Keyboard") || tapRow("Add New Keyboard…"))
            capture(settings, "setup-add", settle: 1)
            log("Setup step: pick HyprVox", tapRow("HyprVox"))
            sleep(1)
        }
        capture(settings, "setup-list", settle: 1)
        log("Setup: HyprVox keyboard added in Settings", row("HyprVox").exists)
        log("Setup step: open HyprVox", tapRow("HyprVox"))
        capture(settings, "setup-hyprvox", settle: 1)
        let sw = settings.switches.firstMatch
        if sw.waitForExistence(timeout: 3), (sw.value as? String) != "1" {
            sw.switches.firstMatch.exists ? sw.switches.firstMatch.tap() : sw.tap()
            sleep(1)
            let allow = settings.alerts.buttons["Allow"].firstMatch
            if allow.waitForExistence(timeout: 3) { allow.tap(); sleep(1) }
        }
        log("Setup: Allow Full Access on", (settings.switches.firstMatch.value as? String) == "1")
        settings.terminate()
    }

    // MARK: host

    private func startApp() {
        var args = ["-proofTab", "dictation", "-proofSession", "-proofSeedHistory", "-proofKeyboardOut", out + "/kb-state.json"] + kbAdded
        if !wav.isEmpty { args += ["-dictationTestAudio", wav] }
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        _ = app.switches["dict.session"].waitForExistence(timeout: 10)
        sleep(2)
    }

    private var statePath: String { out + "/kb-state.json" }

    private func kbState() -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: statePath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    /// The keyboard's input view (its height is the panel's 94 pt), found in the host's tree.
    private func panelOrigin(_ rem: XCUIApplication) -> CGPoint? {
        guard let snap = try? rem.snapshot() else { return nil }
        var found: CGPoint?
        func walk(_ s: XCUIElementSnapshot) {
            let f = s.frame
            if found == nil, abs(f.height - 94) < 0.5, f.minY > 500, f.width > 300 { found = f.origin }
            for c in s.children { walk(c) }
        }
        walk(snap)
        return found
    }

    private func frame(_ id: String) -> CGRect? {
        guard let frames = kbState()["frames"] as? [String: [Double]], let a = frames[id], a.count == 4, a[2] > 0 else { return nil }
        return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
    }

    private func has(_ id: String) -> Bool { frame(id) != nil }

    private func point(_ rem: XCUIApplication, _ id: String) -> XCUICoordinate? {
        guard let o = panelOrigin(rem), let f = frame(id) else { return nil }
        return rem.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: o.x + f.midX, dy: o.y + f.midY))
    }

    @discardableResult
    private func tap(_ rem: XCUIApplication, _ id: String, wait: UInt32 = 1) -> Bool {
        guard let p = point(rem, id) else { return false }
        p.tap(); sleep(wait); return true
    }

    private func str(_ key: String) -> String { (kbState()[key] as? String) ?? "" }
    private func bool(_ key: String) -> Bool { (kbState()[key] as? Bool) ?? false }

    private func openReminderField() -> XCUIApplication {
        let rem = XCUIApplication(bundleIdentifier: "com.apple.reminders")
        rem.terminate()
        rem.launch()
        sleep(2)
        for b in ["Not Now", "Continue", "Get Started"] where rem.buttons[b].exists { rem.buttons[b].tap(); sleep(1) }
        let newButton = rem.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'New Reminder' OR label == 'Add'")).firstMatch
        if newButton.exists { newButton.tap() } else { rem.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.88)).tap() }
        sleep(2)
        for b in ["Continue", "OK"] where rem.buttons[b].firstMatch.exists { rem.buttons[b].firstMatch.tap(); sleep(1) }
        // The first-use "Quickly Change Keyboards" card runs in the keyboard process: tap its Continue.
        if panelOrigin(rem) == nil { rem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.948)).tap(); sleep(2) }
        var tries = 0
        while panelOrigin(rem) == nil && tries < 5 {
            let next = rem.buttons["Next keyboard"].firstMatch
            if next.exists { next.tap() } else { break }
            sleep(1); tries += 1
        }
        sleep(1)
        return rem
    }

    private func fieldText(_ rem: XCUIApplication) -> String {
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        let tv = rem.textViews.matching(focused).firstMatch
        let f = tv.exists ? tv : rem.textFields.matching(focused).firstMatch
        return f.exists ? ((f.value as? String) ?? "") : ""
    }

    private func snapState(_ name: String) {
        if let data = FileManager.default.contents(atPath: statePath) {
            FileManager.default.createFile(atPath: "\(out)/\(name).kb.json", contents: data)
        }
    }

    // MARK: states + click-through

    func test01_compactKeyboard() {
        startApp()
        let rem = openReminderField()
        let origin = panelOrigin(rem)
        log("Keyboard: HyprVox compact panel shows in Reminders (94 pt input view)", origin != nil && has("kb.mic"), origin.map { "origin \($0.x),\($0.y)" } ?? "no panel")
        guard origin != nil, has("kb.mic") else { capture(rem, "kb-missing"); return }
        capture(rem, "kb-idle"); snapState("kb-idle")
        log("Top line: session label", str("session").hasPrefix("Session"), str("session"))
        log("Top line: status Tap or hold", str("status") == "Tap or hold", str("status"))
        log("Globe key hidden (the system strip has the globe)", !has("kb.globe") && !bool("showsGlobe"))

        // History: open, insert, closes
        tap(rem, "kb.history")
        log("History: tap opens the strip in place of the mic", bool("showsHistory") && has("kb.historyStrip"))
        capture(rem, "kb-history", settle: 1); snapState("kb-history")
        let before = fieldText(rem)
        tap(rem, "kb.historyEntry0")
        let afterInsert = fieldText(rem)
        log("History: tap an entry types it", afterInsert.count > before.count, afterInsert)
        log("History: strip closes after insert", !bool("showsHistory"))
        tap(rem, "kb.history"); tap(rem, "kb.history")
        log("History: tap again closes it", !bool("showsHistory"))

        // delete
        let len0 = fieldText(rem).count
        tap(rem, "kb.delete")
        log("Delete: removes one character", fieldText(rem).count == len0 - 1, "\(len0) -> \(fieldText(rem).count)")
        point(rem, "kb.delete")?.press(forDuration: 1.5); sleep(1)
        log("Delete: hold repeats", fieldText(rem).count < len0 - 3, "-> \(fieldText(rem).count)")

        // mic tap, recording state, ✓ types
        let t0 = fieldText(rem)
        tap(rem, "kb.mic", wait: 3)
        log("Mic tap: starts recording (Stop and type)", bool("recording") && str("micLabel") == "Stop and type", str("phase"))
        log("Recording: ✕ and ✓ replace History and delete", has("kb.cancel") && has("kb.done") && !has("kb.history") && !has("kb.delete"))
        log("Recording: status Tap ✓ to type", str("status") == "Tap ✓ to type", str("status"))
        capture(rem, "kb-recording", settle: 1); snapState("kb-recording")
        tap(rem, "kb.done", wait: 6)
        let t1 = fieldText(rem)
        log("✓: stops and types the text", t1.count > t0.count && !bool("recording"), String(t1.suffix(60)))

        // mic tap twice types
        tap(rem, "kb.mic", wait: 2)
        tap(rem, "kb.mic", wait: 6)
        let t2 = fieldText(rem)
        log("Mic tap again: stops and types", t2.count > t1.count && !bool("recording"), "\(t1.count) -> \(t2.count)")

        // ✕ drops
        tap(rem, "kb.mic", wait: 2)
        tap(rem, "kb.cancel", wait: 4)
        let t3 = fieldText(rem)
        log("✕: drops the recording, nothing typed", t3 == t2 && !bool("recording"), "\(t2.count) -> \(t3.count)")

        // hold to talk
        point(rem, "kb.mic")?.press(forDuration: 2.5); sleep(6)
        let t4 = fieldText(rem)
        log("Mic hold: types on release", t4.count > t3.count && !bool("recording"), "\(t3.count) -> \(t4.count)")

        // system globe switches away and back
        let next = rem.buttons["Next keyboard"].firstMatch
        if next.exists {
            next.tap(); sleep(1)
            let away = panelOrigin(rem) == nil
            var tries = 0
            while panelOrigin(rem) == nil && tries < 5 { rem.buttons["Next keyboard"].firstMatch.tap(); sleep(1); tries += 1 }
            log("Globe (system strip): switches keyboards and back", away && panelOrigin(rem) != nil)
        } else {
            log("Globe (system strip): switches keyboards and back", false, "no Next keyboard button")
        }
        // return
        let cellsBefore = rem.cells.count
        let textBefore = fieldText(rem)
        tap(rem, "kb.return", wait: 2)
        log("Return: Reminders commits the line and opens the next reminder", rem.cells.count > cellsBefore || fieldText(rem) != textBefore, "cells \(cellsBefore)->\(rem.cells.count)")

        rem.terminate()
    }
}
