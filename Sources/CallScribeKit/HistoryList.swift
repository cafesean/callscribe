import Foundation

/// What the History screens show (IOS-06): newest first, search, and the "13:16 · Messages · typed"
/// line. Pure, so the app list and its tests use the same rules.
public enum HistoryList {
    /// Newest first; when the query is not blank, only entries whose text or app name contains every
    /// word of it (case and accent insensitive).
    public static func rows(_ entries: [DictationEntry], query: String = "") -> [DictationEntry] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let sorted = entries.sorted { $0.date > $1.date }
        guard !words.isEmpty else { return sorted }
        return sorted.filter { entry in
            let haystack = entry.text + " " + (entry.appName ?? "")
            return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// The outcome as the History line says it.
    public static func outcomeTitle(_ outcome: DictationOutcome) -> String {
        switch outcome {
        case .typed: return "typed"
        case .copiedOnly: return "copied, not typed"
        case .failed: return "could not type"
        case .nothingHeard: return "nothing heard"
        }
    }

    /// True for outcomes the user should notice (the text did not land in the field).
    public static func needsAttention(_ outcome: DictationOutcome) -> Bool {
        outcome == .copiedOnly || outcome == .failed
    }

    /// "13:16" today, "Yesterday 18:20", else "12 Dec 18:20" (in the locale's order).
    public static func timeLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let time = DateFormatter()
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.locale = locale
        time.setLocalizedDateFormatFromTemplate("jm")
        let clock = time.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(clock)"
        }
        let day = DateFormatter()
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.locale = locale
        day.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "dMMM" : "dMMMy")
        return "\(day.string(from: date)) \(clock)"
    }

    /// "13:16 · Messages · typed" (the app part only when the system told which app).
    public static func caption(_ entry: DictationEntry, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        var parts = [timeLabel(entry.date, now: now, calendar: calendar, locale: locale)]
        if let app = entry.appName, !app.isEmpty { parts.append(app) }
        parts.append(outcomeTitle(entry.outcome))
        return parts.joined(separator: " · ")
    }
}
