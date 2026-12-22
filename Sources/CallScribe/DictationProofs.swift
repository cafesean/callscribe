import AppKit
import AVFoundation
import Foundation

/// Self-checks for dictation capture and insertion that need no permission and post no events.
///   --dict-proof-insert    pasteboard snapshot, write and restore on a private pasteboard
///   --dict-proof-capture   16 kHz mono conversion of synthetic buffers; live mic only when
///                          microphone access is already granted (never prompts)
@MainActor
enum DictationProofs {
    static let flags = ["--dict-proof-insert", "--dict-proof-capture"]

    /// Runs the proofs named in args (both when none is named). True when every check passed.
    static func run(_ args: [String]) async -> Bool {
        let wanted = flags.filter(args.contains)
        var ok = true
        if wanted.isEmpty || wanted.contains("--dict-proof-insert") { ok = await insertProof() && ok }
        if wanted.isEmpty || wanted.contains("--dict-proof-capture") { ok = await captureProof() && ok }
        out("dict proof: \(ok ? "PASS" : "FAIL")")
        return ok
    }

    private static func out(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private static func check(_ name: String, _ pass: Bool, _ detail: String = "") -> Bool {
        out("\(pass ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
        return pass
    }

    // MARK: Insert

    private final class Unpromised: NSObject, NSPasteboardItemDataProvider {
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {}
    }

    private static func pngData() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
        rep.setColor(NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), atX: 2, y: 1)
        return rep.representation(using: .png, properties: [:])!
    }

    /// A private pasteboard holding text + an image (one item) and a second item with RTF.
    private static func seeded() -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("callscribe.proof.\(UUID().uuidString)"))
        pb.clearContents()
        let first = NSPasteboardItem()
        first.setString("clipboard before dictation", forType: .string)
        first.setData(pngData(), forType: .png)
        let second = NSPasteboardItem()
        second.setData(Data("{\\rtf1 second item}".utf8), forType: .rtf)
        pb.writeObjects([first, second])
        return pb
    }

    private static func fake(pid: pid_t = 42, held: Bool = false, onPost: @escaping @MainActor () -> Void = {}) -> (TextInserter.System, () -> Int) {
        var posts = 0
        let system = TextInserter.System(
            frontmostPID: { pid },
            modifiersHeld: { held },
            postPaste: {
                posts += 1
                onPost()
                return true
            }
        )
        return (system, { posts })
    }

    static func insertProof() async -> Bool {
        var ok = true
        let text = "dictated words"

        // 1. Round trip: text + image restored exactly; during the paste the board holds our text,
        //    marked transient.
        do {
            let pb = seeded()
            let before = PasteboardSnapshot.take(pb)
            var seenText: String?
            var seenTransient = false
            let (system, posts) = fake(onPost: {
                seenText = pb.string(forType: .string)
                seenTransient = pb.types?.contains(TextInserter.transientType) ?? false
            })
            let inserter = TextInserter(pasteboard: pb, system: system)
            inserter.restoreDelay = 0.05
            let outcome = await inserter.insert(text, expectedPID: 42, canPost: true)
            let after = PasteboardSnapshot.take(pb)
            let types = before.items.map { $0.map(\.type.rawValue).joined(separator: ",") }.joined(separator: " | ")
            ok = check("snapshot complete with \(before.items.count) items", before.complete && before.items.count == 2, types) && ok
            ok = check("outcome pasted, one Cmd+V", outcome == .pasted && posts() == 1, "\(outcome)") && ok
            ok = check("during paste: our text, transient marker", seenText == text && seenTransient) && ok
            ok = check("after: clipboard equals original (text + image + rtf)", after == before && inserter.lastNote == nil) && ok
            pb.releaseGlobally()
        }

        // 2. The user copies something new before the restore: it is kept.
        do {
            let pb = seeded()
            let (system, _) = fake(onPost: {
                pb.clearContents()
                pb.setString("copied after dictation", forType: .string)
            })
            let inserter = TextInserter(pasteboard: pb, system: system)
            inserter.restoreDelay = 0.05
            let outcome = await inserter.insert(text, expectedPID: 42, canPost: true)
            ok = check("newer copy is not overwritten", outcome == .pasted && pb.string(forType: .string) == "copied after dictation",
                       inserter.lastNote ?? "no note") && ok
            pb.releaseGlobally()
        }

        // 3. Promised data that never arrives: snapshot incomplete, clipboard left as is.
        do {
            let pb = NSPasteboard(name: NSPasteboard.Name("callscribe.proof.\(UUID().uuidString)"))
            pb.clearContents()
            let provider = Unpromised()
            let item = NSPasteboardItem()
            item.setString("readable", forType: .string)
            item.setDataProvider(provider, forTypes: [NSPasteboard.PasteboardType("com.example.promised")])
            pb.writeObjects([item])
            let snap = PasteboardSnapshot.take(pb)
            let (system, _) = fake()
            let inserter = TextInserter(pasteboard: pb, system: system)
            inserter.restoreDelay = 0.05
            _ = await inserter.insert(text, expectedPID: 42, canPost: true)
            ok = check("promised type marks snapshot incomplete; not restored",
                       !snap.complete && pb.string(forType: .string) == text, inserter.lastNote ?? "no note") && ok
            withExtendedLifetime(provider) {}
            pb.releaseGlobally()
        }

        // 4. Copy-only paths never post: no permission, other app frontmost, a modifier still held.
        for (name, pid, held, canPost) in [("canPost false", pid_t(42), false, false),
                                           ("other app frontmost", pid_t(7), false, true),
                                           ("modifier held past the wait", pid_t(42), true, true)] {
            let pb = seeded()
            let (system, posts) = fake(pid: pid, held: held)
            let inserter = TextInserter(pasteboard: pb, system: system)
            inserter.modifierWait = 0.1
            let outcome = await inserter.insert(text, expectedPID: 42, canPost: canPost)
            var copied = false
            if case .copiedOnly = outcome { copied = true }
            ok = check("copy-only when \(name)", copied && posts() == 0 && pb.string(forType: .string) == text, "\(outcome)") && ok
            pb.releaseGlobally()
        }

        // 5. Two insertions at once run one after the other: the second snapshot is the original,
        //    so the original is what ends up back on the clipboard.
        do {
            let pb = seeded()
            let before = PasteboardSnapshot.take(pb)
            let (system, posts) = fake()
            let inserter = TextInserter(pasteboard: pb, system: system)
            inserter.restoreDelay = 0.05
            async let a = inserter.insert("first", expectedPID: 42, canPost: true)
            async let b = inserter.insert("second", expectedPID: 42, canPost: true)
            let outcomes = await [a, b]
            ok = check("one insertion at a time", outcomes == [.pasted, .pasted] && posts() == 2 && PasteboardSnapshot.take(pb) == before) && ok
            pb.releaseGlobally()
        }
        return ok
    }

    // MARK: Capture

    private static func sine(rate: Double, channels: AVAudioChannelCount, seconds: Double, amplitude: Float, hz: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for c in 0 ..< Int(channels) {
            let data = buffer.floatChannelData![c]
            for i in 0 ..< Int(frames) { data[i] = amplitude * Float(sin(2 * Double.pi * hz * Double(i) / rate)) }
        }
        return buffer
    }

    /// Feeds the buffer in tap-sized slices, as AVAudioEngine would.
    private static func feed(_ source: AVAudioPCMBuffer, into converter: Mono16kConverter, slice: Int = 4800) {
        let total = Int(source.frameLength)
        var offset = 0
        while offset < total {
            let n = min(slice, total - offset)
            let part = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: AVAudioFrameCount(n))!
            part.frameLength = AVAudioFrameCount(n)
            for c in 0 ..< Int(source.format.channelCount) {
                part.floatChannelData![c].update(from: source.floatChannelData![c] + offset, count: n)
            }
            converter.append(part)
            offset += n
        }
    }

    private static func crossings(_ s: [Float]) -> Int {
        zip(s, s.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
    }

    static func captureProof() async -> Bool {
        var ok = true
        for (rate, channels) in [(48000.0, AVAudioChannelCount(2)), (44100, 1), (16000, 1)] {
            do {
                let converter = try Mono16kConverter(inputRate: rate, maxSeconds: 600)
                feed(sine(rate: rate, channels: channels, seconds: 1, amplitude: 0.5, hz: 440), into: converter)
                let s = converter.finish()
                let peak = s.map(abs).max() ?? 0
                let zc = crossings(s)
                let detail = "\(s.count) samples, peak \(String(format: "%.3f", peak)), \(zc) zero crossings"
                ok = check("\(Int(rate)) Hz \(channels) ch 1 s sine -> 16 kHz mono",
                           abs(s.count - 16000) <= 16 && abs(peak - 0.5) < 0.02 && abs(zc - 880) <= 4, detail) && ok
            } catch {
                ok = check("\(Int(rate)) Hz converter", false, error.localizedDescription) && ok
            }
        }
        do {
            let converter = try Mono16kConverter(inputRate: 48000, maxSeconds: 0.25)
            feed(sine(rate: 48000, channels: 2, seconds: 1, amplitude: 0.5, hz: 440), into: converter)
            let s = converter.finish()
            ok = check("memory cap 0.25 s keeps 4000 samples", s.count == 4000 && converter.reachedCap, "\(s.count)") && ok

            let open = try Mono16kConverter(inputRate: 48000, maxSeconds: 600)
            let sink = CaptureSink(converter: open) {}
            sink.append(sine(rate: 48000, channels: 2, seconds: 0.5, amplitude: 0.25, hz: 440))
            let level = sink.takeLevel()
            let kept = sink.close(keep: true)
            sink.append(sine(rate: 48000, channels: 2, seconds: 0.5, amplitude: 0.25, hz: 440))
            ok = check("closed sink drops late buffers; level reads the peak",
                       abs(kept.count - 8000) <= 16 && open.samples.count == kept.count && abs(level - 0.25) < 0.01,
                       "\(kept.count) samples, level \(String(format: "%.3f", level))") && ok
        } catch {
            ok = check("cap converter", false, error.localizedDescription) && ok
        }
        ok = await liveCapture() && ok
        return ok
    }

    /// Two seconds from the system default input, only when access is already granted.
    private static func liveCapture() async -> Bool {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            out("skip live capture not run: needs owner (microphone access not granted to this process)")
            return true
        }
        let capture = DictationCapture()
        var readyAt: Date?
        var failure: String?
        capture.onReady = { readyAt = Date() }
        capture.onFailure = { failure = $0 }
        let began = Date()
        do {
            try capture.start(inputUID: nil, maxSeconds: 600)
        } catch {
            return check("live capture start", false, error.localizedDescription)
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let level = capture.takeLevel()
        let samples = capture.stop()
        let ready = readyAt.map { String(format: "%.0f ms", $0.timeIntervalSince(began) * 1000) } ?? "never"
        return check("live capture 2 s from \(capture.inputName)",
                     failure == nil && readyAt != nil && samples.count > 16000,
                     "\(samples.count) samples, ready after \(ready), level \(String(format: "%.4f", level))\(failure.map { ", failure: \($0)" } ?? "")")
    }
}
