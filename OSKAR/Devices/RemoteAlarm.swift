import Foundation

// Wecker auf einem anderen gekoppelten Gerät – nur Rechnen und Prüfen, ohne Netzwerk und Oberfläche (einzeln testbar).

/// Ein Weckerauftrag vom Mac ans iPhone. Bewusst nur Zahlen und eine kurze Bezeichnung: Mehr als einen Wecker
/// stellen, ändern oder entfernen kann das Format nicht ausdrücken.
struct RemoteAlarm: Codable, Equatable {
    enum Op: String, Codable { case set, remove }

    /// Kennung des Auftrags – bindet die Bestätigung an genau diesen Stand.
    var id: UUID
    /// Kennung des Weckers; bleibt bei Änderungen gleich.
    var alarmID: UUID
    var op: Op
    /// Zählt je Wecker hoch. Ein verspäteter älterer Auftrag überschreibt so nie einen neueren.
    var revision: Int
    var hour = 0
    var minute = 0
    /// 1 = Montag … 7 = Sonntag, leer = einmalig
    var days: [Int] = []
    /// Einmalig: der Tag als „yyyy-MM-dd“ – als Datum verschöbe er sich zwischen Zeitzonen.
    var day: String?
    var label = ""
    var briefing = false
    var safeWake = false

    static let maxLabel = 60

    /// Empfangenes prüfen: Unpassendes wird ganz abgelehnt, nicht zurechtgebogen.
    func isValid(calendar: Calendar = .current) -> Bool {
        guard revision > 0, revision < 1_000_000_000 else { return false }
        if op == .remove { return true }
        guard (0..<24).contains(hour), (0..<60).contains(minute), label.count <= Self.maxLabel, label.utf8.count <= Self.maxLabel * 4,
              days.count <= 7, Set(days).count == days.count, days.allSatisfy({ (1...7).contains($0) }) else { return false }
        if days.isEmpty { return day.flatMap { Self.date($0, calendar: calendar) } != nil }
        return day == nil
    }

    static func dayText(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ s: String, calendar: Calendar = .current) -> Date? {
        guard s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])), dayText(d, calendar: calendar) == s else { return nil }
        return d
    }
}

/// Welches Gerät meint ein Wecker-Satz? „Weck mich um 7 auf dem iPhone“ → iPhone, Rest „Weck mich um 7“.
enum AlarmPlace {
    static func split(_ raw: String) -> (phone: Bool, rest: String) {
        // „am Handy“ nur bei Weckersätzen – sonst bliebe „erinner mich, am Handy anzurufen“ nicht heil
        guard raw.range(of: #"(?i)\b(\p{L}*wecker\p{L}*|weck\p{L}*|timer|countdown|alarms?|wake me)\b"#, options: .regularExpression) != nil else { return (false, raw) }
        let device = #"(?:iphone|handy|telefon|smartphone|phone)"#
        let p = #"(?i)[ ,]*\b(?:(?:auf|an|über|von|in) (?:dem|das|mein|meinem|meinen)|auf|aufs|am|vom|übers|beim|(?:on|to|from) (?:my|the))\s+"# + device
            + #"\b(?!\s*(?:laden|aufladen|zu |weg|liegt|anrufen|charge))"#
        guard let r = raw.range(of: p, options: .regularExpression) else { return (false, raw) }
        // „auf dem Mac, nicht auf dem iPhone“
        if raw[..<r.lowerBound].range(of: #"(?i)\b(nicht|statt|anstatt|nich|not|instead of)\s*$"#, options: .regularExpression) != nil { return (false, raw) }
        // In einer Bezeichnung („… namens Handy laden“, in Anführungszeichen) gehört das Wort zum Text
        if raw[..<r.lowerBound].range(of: #"(?i)(namens|bezeichnung|titel|[„“"])[^“”"]*$"#, options: .regularExpression) != nil { return (false, raw) }
        var rest = raw.replacingCharacters(in: r, with: "")
        rest = rest.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([.,!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        return (true, rest)
    }
}

/// Was der Mac über einen Wecker auf dem iPhone weiß.
struct RemoteAlarmEntry: Codable, Identifiable, Equatable {
    /// `pending`: der Auftrag wartet; einen neuen oder geänderten Wecker klingelt der Mac so lange selbst (sein Wecker mit
    /// derselben Kennung). `confirmed`: das iPhone hat bestätigt, der Mac schweigt.
    enum State: String, Codable { case pending, confirmed }
    var order: RemoteAlarm
    var peer: String
    var state: State
    /// Bis wann drüben noch etwas von diesem Wecker klingeln könnte – auch ein älterer Stand oder einer, dessen Bestätigung
    /// verloren ging. nil = dort war er nie, `distantFuture` = wiederkehrend.
    var thereUntil: Date?
    /// Zuletzt vom iPhone bestätigter Stand.
    var confirmed: RemoteAlarm?
    /// Dann muss er dort auch wieder entfernt werden.
    var maybeThere: Bool { thereUntil != nil }
    var note = ""
    var id: UUID { order.alarmID }
}

/// Nächster Schritt für einen wartenden Auftrag.
enum RemoteAlarmStep: Equatable {
    case drop, wait, send(RemoteAlarm)

    /// So kurz vor dem Klingeln wird nicht mehr übergeben – sonst könnte er in der Lücke zwischen beiden Geräten ausfallen.
    static let margin: TimeInterval = 45

    /// `mirror`: der Wecker, der so lange am Mac klingelt – er ist maßgeblich, denn dort kann der Nutzer ihn noch ändern.
    /// nil = gelöscht, ausgeschaltet oder abgelaufen. `due`: wann er das nächste Mal klingelt.
    static func next(_ e: RemoteAlarmEntry, mirror: RemoteAlarm?, due: Date?, ringing: Bool, now: Date) -> RemoteAlarmStep {
        guard e.state == .pending else { return .wait }
        var o = e.order
        if o.op == .remove { return e.maybeThere ? .send(o) : .drop }
        if ringing { return .wait }
        guard let mirror, let due else {
            guard e.maybeThere else { return .drop }
            o.op = .remove; o.id = UUID(); o.revision += 1
            return .send(o)
        }
        guard due.timeIntervalSince(now) > margin else { return .wait }
        if !o.sameContent(as: mirror) { let r = o.revision; o = mirror; o.id = UUID(); o.revision = r + 1 }
        return .send(o)
    }
}

extension RemoteAlarm {
    func sameContent(as o: RemoteAlarm) -> Bool {
        var a = self, b = o
        a.id = alarmID; b.id = alarmID; a.revision = 1; b.revision = 1
        return a == b
    }
}

/// Darf der Empfänger diesen Auftrag ausführen? Fremde und eigene Wecker des iPhones sind tabu.
enum RemoteAlarmRule {
    struct Known: Codable, Equatable { var peer: String; var revision: Int; var orderID: UUID; var removed = false }
    enum Verdict: Equatable { case apply, alreadyDone, stale, forbidden }

    static func judge(_ o: RemoteAlarm, from peer: String, known: Known?, existsLocally: Bool) -> Verdict {
        guard let k = known else { return existsLocally ? .forbidden : .apply }
        guard k.peer == peer else { return .forbidden }
        if k.orderID == o.id { return .alreadyDone }
        return o.revision > k.revision ? .apply : .stale
    }
}
