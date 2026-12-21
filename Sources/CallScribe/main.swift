import AppKit
import AVFoundation
import Foundation

func say(_ line: String) {
    print(line)
    fflush(stdout)
}

enum CLI {
    static let usage = """
    CallScribe — menu bar call recorder

      CallScribe                  run the menu bar app
      CallScribe --list           print Core Audio process objects and their input/output state
      CallScribe --test <secs>    record a global tap + mic for <secs>, then transcribe
      CallScribe --transcribe <folder>   transcribe an existing recording folder again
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
    static func test(seconds: Double) async -> Int32 {
        Prefs.register()
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        say("mic permission: \(granted ? "granted" : "denied")")
        do {
            let session = try RecordingSession(
                appName: "Test", bundleID: nil, target: .globalExcluding(CallDetector.selfExclusion())
            )
            session.start { say($0) }
            say("recording \(Int(seconds)) s into \(session.folder.path)")
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            let meta = session.stop()
            say("call track: \(session.callFrames) frames, peak \(meta.callPeak)")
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
}

let args = CommandLine.arguments

func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

if args.contains("--help") || args.contains("-h") {
    say(CLI.usage)
    exit(0)
} else if args.contains("--list") {
    CLI.list()
    exit(0)
} else if args.contains("--test") || args.contains("--transcribe") {
    // Headless run, but inside NSApplication so permission prompts belong to this app.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        let code: Int32
        if args.contains("--test") {
            code = await CLI.test(seconds: Double(value(after: "--test") ?? "10") ?? 10)
        } else if let path = value(after: "--transcribe") {
            code = await CLI.transcribe(folder: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } else {
            say(CLI.usage)
            code = 2
        }
        exit(code)
    }
    app.run()
} else {
    CallScribeApp.main()
}
