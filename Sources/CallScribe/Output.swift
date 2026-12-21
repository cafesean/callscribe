import Foundation

/// Writes `transcript.md` into the recording folder and, when a notes folder is set,
/// a note with YAML frontmatter.
enum Output {
    static func timestamp(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded()))
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    static func duration(_ meta: SessionMeta) -> String {
        let end = meta.ended ?? meta.started
        let s = max(0, Int(end.timeIntervalSince(meta.started).rounded()))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        return f.string(from: date)
    }

    /// Joins consecutive lines from the same speaker into one paragraph.
    static func body(_ lines: [TranscriptLine]) -> String {
        var paragraphs: [(speaker: String, start: TimeInterval, text: [String])] = []
        for line in lines {
            if var last = paragraphs.last, last.speaker == line.speaker {
                last.text.append(line.text)
                paragraphs[paragraphs.count - 1] = last
            } else {
                paragraphs.append((line.speaker, line.start, [line.text]))
            }
        }
        if paragraphs.isEmpty { return "_No speech was transcribed._\n" }
        return paragraphs
            .map { "**\($0.speaker)** [\(timestamp($0.start))]: \($0.text.joined(separator: " "))" }
            .joined(separator: "\n\n") + "\n"
    }

    static func transcript(_ meta: SessionMeta, lines: [TranscriptLine], folder: URL) -> String {
        var md = "# \(meta.app) call, \(format(meta.started, "yyyy-MM-dd HH:mm"))\n\n"
        md += "- App: \(meta.app)\(meta.bundleID.map { " (\($0))" } ?? "")\n"
        md += "- Started: \(format(meta.started, "yyyy-MM-dd HH:mm:ss"))\n"
        md += "- Duration: \(duration(meta))\n"
        md += "- Recording: \(folder.path)\n"
        for note in meta.notes where note.contains("not recorded") || note.contains("error") {
            md += "- Note: \(note)\n"
        }
        md += "\n## Transcript\n\n" + body(lines)
        return md
    }

    static func noteFileName(_ meta: SessionMeta) -> String {
        let template = Prefs.string(Prefs.Key.noteNameTemplate)
        var name = (template.isEmpty ? "{date} {app} call {time}" : template)
            .replacingOccurrences(of: "{date}", with: format(meta.started, "yyyy-MM-dd"))
            .replacingOccurrences(of: "{time}", with: format(meta.started, "HHmm"))
            .replacingOccurrences(of: "{app}", with: meta.app)
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return name.hasSuffix(".md") ? name : name + ".md"
    }

    static func note(_ meta: SessionMeta, lines: [TranscriptLine], folder: URL) -> String {
        var fm = "---\n"
        fm += "date: \(format(meta.started, "yyyy-MM-dd"))\n"
        fm += "time: \"\(format(meta.started, "HH:mm"))\"\n"
        fm += "app: \"\(meta.app)\"\n"
        fm += "duration: \"\(duration(meta))\"\n"
        let tags = Prefs.lines(Prefs.Key.noteTags)
        if !tags.isEmpty {
            fm += "tags:\n" + tags.map { "  - \($0)\n" }.joined()
        }
        let extra = Prefs.string(Prefs.Key.noteFrontmatter)
        if !extra.isEmpty { fm += extra + "\n" }
        fm += "---\n\n"
        var md = fm
        md += "Recording: \(folder.path)\n\n"
        md += "## Transcript\n\n" + body(lines)
        return md
    }

    struct Result {
        var transcript: URL
        var note: URL?
    }

    static func write(meta: SessionMeta, lines: [TranscriptLine], folder: URL, writeNote: Bool) throws -> Result {
        let transcriptURL = folder.appendingPathComponent("transcript.md")
        try transcript(meta, lines: lines, folder: folder).write(to: transcriptURL, atomically: true, encoding: .utf8)
        var result = Result(transcript: transcriptURL)
        if writeNote, let notes = Prefs.notesFolder {
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            var url = notes.appendingPathComponent(noteFileName(meta))
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = notes.appendingPathComponent(noteFileName(meta).replacingOccurrences(of: ".md", with: " \(n).md"))
                n += 1
            }
            try note(meta, lines: lines, folder: folder).write(to: url, atomically: true, encoding: .utf8)
            result.note = url
        }
        return result
    }

    /// Transcribes a finished recording folder and writes the outputs.
    static func process(folder: URL, writeNote: Bool, log: @escaping @Sendable (String) -> Void) async throws -> Result {
        let meta = try SessionMeta.load(from: folder)
        let lines = try await Transcriber.shared.transcribe(folder: folder, meta: meta, log: log)
        return try write(meta: meta, lines: lines, folder: folder, writeNote: writeNote)
    }
}
