#if os(macOS)
import Foundation

/// Kalender fürs Telefonat: Was ist frei, passt ein genannter Zeitpunkt? Rechnet die App selbst – kein Modell.
/// Kennt nur belegte Zeiten, keine Titel: Was im Kalender steht, geht die Gegenseite (und das Modell) nichts an.
struct CallPlanner {
    struct Busy: Equatable { let start: Date; let end: Date }
    enum Verdict: Equatable { case free, busy, past }

    /// Belegte Zeiten samt Weg davor und danach, sortiert und zusammengefasst.
    let busy: [Busy]
    var now = Date()
    var calendar = Calendar.current

    /// Abstand zu anderen Terminen (Weg, Verspätung).
    static let buffer: TimeInterval = 30 * 60
    /// So weit reicht der geladene Kalender.
    static let horizonDays = 200
    /// Zeiten, die OSKAR von sich aus vorschlägt.
    static let dayStart = 8, dayEnd = 18

    init(busy: [Busy], now: Date = Date(), calendar: Calendar = .current) {
        var merged: [Busy] = []
        for b in busy.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, b.start <= last.end {
                merged[merged.count - 1] = Busy(start: last.start, end: max(last.end, b.end))
            } else { merged.append(b) }
        }
        self.busy = merged
        self.now = now
        self.calendar = calendar
    }

    static func load() async throws -> CallPlanner {
        let cal = Calendar.current, now = Date()
        let events = try await CalendarService.shared.events(from: cal.startOfDay(for: now), to: now.addingTimeInterval(Double(horizonDays) * 86_400))
        return CallPlanner(busy: events.compactMap(Self.busy), now: now)
    }

    /// Ganztägige Einträge sind meist nur Hinweise (Geburtstag, Feiertag) – belegt ist der Tag nur, wenn man offenbar weg ist.
    static func busy(_ e: EventInfo) -> Busy? {
        if e.allDay {
            guard e.title.range(of: #"(?i)urlaub|reise|abwesen|verreist|krank|vacation|holiday trip|\booo\b|out of office"#, options: .regularExpression) != nil else { return nil }
            return Busy(start: e.start, end: e.end)
        }
        return Busy(start: e.start.addingTimeInterval(-buffer), end: e.end.addingTimeInterval(buffer))
    }

    func check(_ start: Date, minutes: Int) -> Verdict {
        guard start > now else { return .past }
        let end = start.addingTimeInterval(Double(minutes) * 60)
        return busy.contains { $0.start < end && $0.end > start } ? .busy : .free
    }

    /// Freie Fenster eines Tages in üblichen Zeiten, mindestens so lang wie der Termin.
    func windows(on day: Date, minutes: Int) -> [Busy] {
        guard let open = calendar.date(bySettingHour: Self.dayStart, minute: 0, second: 0, of: day),
              let close = calendar.date(bySettingHour: Self.dayEnd, minute: 0, second: 0, of: day) else { return [] }
        var from = max(open, roundedUp(now)), out: [Busy] = []
        func add(until end: Date) {
            if end.timeIntervalSince(from) >= Double(minutes) * 60 { out.append(Busy(start: from, end: end)) }
        }
        for b in busy where b.end > open && b.start < close {
            add(until: min(b.start, close))
            from = max(from, b.end)
        }
        add(until: close)
        return out
    }

    /// Eine Zeile: „Dienstag, 6. Januar (2026-01-06): frei 08:00–10:30, 13:00–18:00“. Das ISO-Datum erspart dem Modell das Rechnen.
    func line(for day: Date, minutes: Int) -> String {
        let w = windows(on: day, minutes: minutes)
        let head = Self.format("EEEE, d. MMMM", day) + " (" + Self.format("yyyy-MM-dd", day) + "): "
        return head + (w.isEmpty ? "nichts frei" : "frei " + w.map { Self.format("HH:mm", $0.start) + "–" + Self.format("HH:mm", $0.end) }.joined(separator: ", "))
    }

    /// Werktage der nächsten Wochen fürs Modell.
    func overview(days: Int = 28, minutes: Int) -> String {
        (0..<days).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: now)) }
            .filter { !calendar.isDateInWeekend($0) }
            .map { line(for: $0, minutes: minutes) }.joined(separator: "\n")
    }

    private func roundedUp(_ d: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 900).rounded(.up) * 900)
    }

    // MARK: Datum in Worten

    /// „Donnerstag, der 8. Januar, um 10:30 Uhr“ – Wochentag und Datum aus derselben Quelle, sie können nicht auseinanderlaufen.
    static func spoken(_ d: Date) -> String { format("EEEE, 'der' d. MMMM, 'um' HH:mm 'Uhr'", d) }

    static func parse(_ iso: String) -> Date? {
        let s = iso.replacingOccurrences(of: "'", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        for f in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = f; df.isLenient = false
            if let d = df.date(from: s) { return d }
        }
        return nil
    }

    private static func format(_ pattern: String, _ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE"); f.dateFormat = pattern
        return f.string(from: d)
    }
}
#endif
