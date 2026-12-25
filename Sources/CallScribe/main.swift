import AppKit
import AVFoundation
import Foundation

func say(_ line: String) {
    print(line)
    fflush(stdout)
}

enum CLI {
    static let usage = """
    HyprVox — menu bar call recorder (executable: CallScribe)

      CallScribe                  run the menu bar app
      CallScribe --list           print Core Audio process objects and their input/output state
      CallScribe --test <secs>    record a global tap + mic for <secs>, then transcribe
                  [--clock-device <name|uid>]  clock the call audio from this device (default: output)
      CallScribe --transcribe <folder>   transcribe an existing recording folder again
      CallScribe --dictate-file <audio>  transcribe a clip as a dictation (through SpeechEngine)
      CallScribe --speech-bench <audio>  DICT-01 proof: model loads, 42 s chunk time, dictation wait
                                         behind call chunks, chunked call track, shutdown
      CallScribe --selftest-chunks       check the call chunk cut rules on synthetic audio
    """

    static func list() {
        let processes = CA.listProcesses().sorted { ($0.bundleID, $0.pid) < ($1.bundleID, $1.pid) }
        func row(_ cols: [String]) -> String {
            let widths: [Int] = [6, 7, 4, 4, 46]
            var line = ""
            for (index, col) in cols.enumerated() {
                if index < widths.count {
                    let width = max(widths[index], col.count + 1)
                    line += col.padding(toLength: width, withPad: " ", startingAt: 0)
                } else {
                    line += col
                }
            }
            return line
        }
        say(row(["OBJ", "PID", "IN", "OUT", "BUNDLE ID", "NAME"]))
        for p in processes {
            say(row([
                "\(p.objectID)", "\(p.pid)", p.isRunningInput ? "yes" : "-", p.isRunningOutput ? "yes" : "-",
                p.bundleID.isEmpty ? "(none)" : p.bundleID, p.name,
            ]))
        }
        let active = CallDetector.activeCall(in: processes)
        say("process objects: \(processes.count); call app holding the mic: \(active ?? "none")")
    }

    @MainActor
    static func test(seconds: Double, clockDevice: String?) async -> Int32 {
        Prefs.register()
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        say("mic permission: \(granted ? "granted" : "denied")")
        do {
            let session = try RecordingSession(
                appName: "Test", bundleID: nil, target: .globalExcluding(CallDetector.selfExclusion()),
                clockDevice: clockDevice
            )
            session.start { say($0) }
            say("recording \(Int(seconds)) s into \(session.folder.path)")
            let term = Lifecycle.terminateOnSIGTERM()
            let observer = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: nil
            ) { _ in
                MainActor.assumeIsolated {
                    let meta = session.stop()
                    say("terminated: recording closed, ended \(meta.ended.map { "\($0)" } ?? "-")")
                }
            }
            defer {
                term.cancel()
                NotificationCenter.default.removeObserver(observer)
            }
            let began = Date()
            var micHeard = began
            var warned = false
            for second in 1 ... max(1, Int(seconds)) {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let levels = session.takeLevels()
                if (levels.mic ?? 0) >= Meter.silence { micHeard = Date() }
                say("t=\(second)s call \(Meter.bar(levels.call)) mic \(levels.mic.map(Meter.bar) ?? "-")")
                let warning = MicCheck.warning(
                    inputName: session.micInputName, isAggregate: session.micIsAggregate,
                    silentFor: Date().timeIntervalSince(micHeard)
                )
                if let warning, !warned {
                    say("menu warning: \(warning)")
                    warned = true
                }
            }
            let meta = session.stop()
            let wall = Date().timeIntervalSince(began)
            for note in meta.notes { say(note) }
            say("call track: \(session.callFrames) frames, peak \(meta.callPeak)")
            let callURL = session.folder.appendingPathComponent(meta.callFile)
            if let audio = try? AVAudioFile(forReading: callURL) {
                let length = Double(audio.length) / audio.fileFormat.sampleRate
                say(String(format: "call.m4a: %.1f s of audio at %d Hz for %.1f s of wall clock", length, Int(audio.fileFormat.sampleRate), wall))
            }
            for segment in meta.micSegments {
                say("mic track: \(segment.file), peak \(segment.peak)")
            }
            return await transcribe(folder: session.folder)
        } catch {
            say("test failed: \(error.localizedDescription)")
            return 1
        }
    }

    static func transcribe(folder: URL) async -> Int32 {
        Prefs.register()
        do {
            let result = try await Output.process(folder: folder, writeNote: false) { say($0) }
            say("transcript: \(result.transcript.path)")
            say("----")
            say((try? String(contentsOf: result.transcript, encoding: .utf8)) ?? "")
            return 0
        } catch {
            say("transcription failed: \(error.localizedDescription)")
            return 1
        }
    }

    static func joined(_ segments: [Segment]) -> String {
        segments.map { Transcriber.clean($0.text) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func since(_ start: Date) -> String {
        String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000)
    }

    static func dictateFile(_ url: URL) async -> Int32 {
        Prefs.register()
        do {
            let pcm = try Transcriber.samples(of: url)
            let began = Date()
            let segments = try await SpeechEngine.shared.transcribe(pcm, priority: .dictation)
            say("time: \(since(began)) (includes the model load)")
            say(joined(segments))
            return 0
        } catch {
            say("dictation failed: \(error.localizedDescription)")
            return 1
        }
    }

    static func selftestChunks() -> Int32 {
        let failures = CallChunker.selfCheck()
        say("chunk rules self-check: \(failures.isEmpty ? "pass" : "FAIL")")
        failures.forEach { say("  \($0)") }
        return failures.isEmpty ? 0 : 1
    }

    actor FinishOrder {
        var names: [String] = []
        func add(_ name: String) { names.append(name) }
    }

    /// DICT-01 proof (spec p1-dictation Part 3 and Part 7): one model load, the time of one 42 s
    /// call chunk, the wait of a 5 s dictation queued behind call chunks, a chunked call track,
    /// and shutdown with a chunk in flight and one queued.
    static func speechBench(_ url: URL) async -> Int32 {
        Prefs.register()
        var failures = CallChunker.selfCheck()
        say("chunk rules self-check: \(failures.isEmpty ? "pass" : "FAIL")")
        func check(_ ok: Bool, _ line: String) {
            say("\(ok ? "PASS" : "FAIL") \(line)")
            if !ok { failures.append(line) }
        }
        let engine = SpeechEngine.shared
        let rate = SpeechEngine.sampleRate
        do {
            let pcm = try Transcriber.samples(of: url)
            say(String(format: "audio: %@, %.1f s at 16 kHz", url.lastPathComponent, Double(pcm.count) / rate))
            guard pcm.count >= Int(42 * rate) else {
                say("need at least 42 s of audio")
                return 2
            }
            let chunk42 = Array(pcm[0 ..< Int(42 * rate)])
            let dictation5 = Array(pcm[0 ..< Int(5 * rate)])

            var t = Date()
            async let firstLoad: Void = engine.load()
            async let secondLoad: Void = engine.load() // shares the load in flight
            _ = try await (firstLoad, secondLoad)
            say("model load (cold, two waiters): \(since(t)); readiness \(await engine.readiness)")

            t = Date()
            let idle = try await engine.transcribe(dictation5, priority: .dictation)
            say("5 s dictation, engine idle: \(since(t)) -> \"\(joined(idle))\"")

            t = Date()
            let alone = try await engine.transcribe(chunk42, priority: .call)
            let chunkTime = Date().timeIntervalSince(t)
            say("one 42 s call chunk: \(since(t)) -> \(alone.count) segments")

            // Call A runs, call B waits, then a dictation arrives: it must run before B.
            let order = FinishOrder()
            let callA = Task {
                _ = try await engine.transcribe(chunk42, priority: .call)
                await order.add("call A")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
            let callB = Task {
                _ = try await engine.transcribe(chunk42, priority: .call)
                await order.add("call B")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
            let waiting = await engine.queued
            t = Date()
            let behind = try await engine.transcribe(dictation5, priority: .dictation)
            let behindTime = Date().timeIntervalSince(t)
            await order.add("dictation")
            try await callA.value
            try await callB.value
            let finished = await order.names
            say("5 s dictation queued behind a running 42 s call chunk (call jobs waiting: \(waiting.call)): \(since(t)) -> \"\(joined(behind))\"")
            check(finished == ["call A", "dictation", "call B"], "finish order \(finished) (dictation before the waiting call chunk)")
            check(behindTime < chunkTime + 3, String(format: "dictation wait %.2f s within one chunk (%.2f s) + 3 s", behindTime, chunkTime))

            t = Date()
            let track = try await Transcriber.shared.transcribe(track: pcm) { say("  \($0)") }
            say("chunked call track: \(since(t)), \(track.count) segments")
            for segment in track {
                say(String(format: "  [%6.2f-%6.2f] %@", segment.start, segment.end, Transcriber.clean(segment.text)))
            }

            // Continuous path: a -30 dBFS noise floor leaves no quiet 0.3 s, so chunks overlap by 2 s
            // and the later chunk keeps only words after the cut. Words must match the clean run.
            var seed: UInt32 = 1
            let noisy = pcm.map { sample -> Float in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return sample + (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.06
            }
            t = Date()
            let overlapped = try await Transcriber.shared.transcribe(track: noisy) { say("  \($0)") }
            say("chunked call track with noise floor: \(since(t)), \(overlapped.count) segments")
            for segment in overlapped {
                say(String(format: "  [%6.2f-%6.2f] %@", segment.start, segment.end, Transcriber.clean(segment.text)))
            }
            func words(_ segments: [Segment]) -> [String] {
                joined(segments).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            }
            let clean = words(track)
            let overlapWords = words(overlapped)
            check(abs(clean.count - overlapWords.count) <= 3,
                  "overlapped chunks: \(overlapWords.count) words vs \(clean.count) clean (no words doubled or dropped, within 3)")

            let loads = await engine.loadCount
            check(loads == 1, "model load count \(loads) (must be 1)")

            // Shutdown: the chunk in flight finishes, the queued one is canceled, new jobs are refused.
            let inFlight = Task { try await engine.transcribe(chunk42, priority: .call) }
            try await Task.sleep(nanoseconds: 100_000_000)
            let queuedJob = Task { try await engine.transcribe(dictation5, priority: .call) }
            try await Task.sleep(nanoseconds: 100_000_000)
            t = Date()
            await engine.shutdown()
            say("shutdown with one chunk in flight and one queued: \(since(t))")
            let inFlightResult = await inFlight.result
            let queuedResult = await queuedJob.result
            check((try? inFlightResult.get()) != nil, "chunk in flight finished before the model was freed")
            if case .failure(let error) = queuedResult, error is CancellationError {
                check(true, "queued job got a cancel error")
            } else {
                check(false, "queued job got a cancel error")
            }
            let refused = (try? await engine.transcribe(dictation5, priority: .dictation)) == nil
            check(refused, "new job refused after shutdown")
            check(await engine.readiness == .idle, "readiness idle after shutdown")
        } catch {
            say("bench failed: \(error.localizedDescription)")
            return 1
        }
        say(failures.isEmpty ? "speech bench: all checks pass" : "speech bench: \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }
}

let args = CommandLine.arguments

func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

/// CLI runs exit through here: the speech engine is shut down first, so the model is freed and
/// no C call is in flight when the process exits.
func finish(_ code: Int32) async -> Never {
    await SpeechEngine.shared.shutdown()
    exit(code)
}

if args.contains("--help") || args.contains("-h") {
    say(CLI.usage)
    exit(0)
} else if args.contains("--selftest-chunks") {
    exit(CLI.selftestChunks())
} else if let path = value(after: "--speech-bench") ?? value(after: "--dictate-file") {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    Task {
        let code = args.contains("--speech-bench") ? await CLI.speechBench(url) : await CLI.dictateFile(url)
        await finish(code)
    }
    dispatchMain()
} else if args.contains(where: { $0.hasPrefix("--dict-proof") }) {
    // Capture and insert proofs (no permissions needed); pasteboard work needs a main run loop.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in await finish(await DictationProofs.run(args) ? 0 : 1) }
    app.run()
} else if args.contains("--list") {
    CLI.list()
    exit(0)
} else if args.contains("--test") || args.contains("--transcribe") {
    // Headless run, but inside NSApplication so permission prompts belong to this app.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // Quit and SIGTERM go through applicationShouldTerminate, which shuts the engine down.
    let cliDelegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = cliDelegate
    Task { @MainActor in
        let code: Int32
        if args.contains("--test") {
            code = await CLI.test(
                seconds: Double(value(after: "--test") ?? "10") ?? 10, clockDevice: value(after: "--clock-device")
            )
        } else if let path = value(after: "--transcribe") {
            code = await CLI.transcribe(folder: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } else {
            say(CLI.usage)
            code = 2
        }
        await finish(code)
    }
    app.run()
} else {
    LoginItem.followAppMove()
    CallScribeApp.main()
}
