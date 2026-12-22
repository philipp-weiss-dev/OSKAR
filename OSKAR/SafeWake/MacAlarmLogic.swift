#if os(macOS)
import Foundation

// Alles, was der Mac-Wecker entscheiden muss, ohne Uhr, Ton und Fenster – rein und damit prüfbar.
// Ausgeführt wird es in MacAlarms.swift.

// MARK: - Fällig oder verpasst?

enum AlarmPlan {
    /// So viel zu spät darf es noch klingeln; danach wird der Wecker nur noch gemeldet.
    static let grace: TimeInterval = 10 * 60

    struct Hit: Equatable {
        let alarm: UUID
        /// Der letzte verpasste bzw. fällige Zeitpunkt.
        let at: Date
        /// Wie viele Termine dieses Weckers im geprüften Zeitraum lagen.
        var count = 1
    }

    struct Outcome: Equatable {
        var ring: [Hit] = []
        var missed: [Hit] = []
        /// Einmalige Wecker, die schon früher behandelt wurden, aber noch eingeschaltet sind.
        var stale: [UUID] = []
        var next: Date?
    }

    /// Was zwischen `since` (bis dahin ist alles geprüft) und `now` fällig war, und wann es weitergeht.
    static func check(_ alarms: [WakeAlarm], since: Date, now: Date, calendar: Calendar = .current) -> Outcome {
        var out = Outcome()
        for a in alarms where a.enabled {
            if a.isOnce {
                guard let at = once(a, now: now, calendar: calendar) else { continue }
                if at > now { out.next = earlier(out.next, at) }
                else if at <= since { out.stale.append(a.id) }
                else { sort(Hit(alarm: a.id, at: at), now, &out) }
                continue
            }
            // Nach langer Pause reichen die letzten zwei Wochen – gemeldet wird ohnehin nur der letzte Termin
            let past = occurrences(a, after: max(since, now.addingTimeInterval(-14 * 86_400)), through: now, calendar: calendar)
            if let last = past.last { sort(Hit(alarm: a.id, at: last, count: past.count), now, &out) }
            if let n = occurrences(a, after: max(since, now), limit: 1, calendar: calendar).first { out.next = earlier(out.next, n) }
        }
        return out
    }

    private static func sort(_ h: Hit, _ now: Date, _ out: inout Outcome) {
        if now.timeIntervalSince(h.at) <= grace { out.ring.append(h) } else { out.missed.append(h) }
    }

    static func earlier(_ a: Date?, _ b: Date?) -> Date? {
        guard let a else { return b }
        guard let b else { return a }
        return min(a, b)
    }

    /// Der eine Zeitpunkt eines einmaligen Weckers.
    static func once(_ a: WakeAlarm, now: Date, calendar: Calendar = .current) -> Date? {
        a.exact ?? time(a, on: a.date ?? now, calendar)
    }

    /// Termine eines wiederkehrenden Weckers nach `after` – bis `through` oder bis `limit` erreicht ist.
    static func occurrences(_ a: WakeAlarm, after: Date, through: Date? = nil, limit: Int = .max, calendar: Calendar = .current) -> [Date] {
        guard !a.days.isEmpty, limit > 0 else { return [] }
        var out: [Date] = []
        var day = calendar.startOfDay(for: after)
        for _ in 0..<400 {
            if let through, day > through { break }
            // Calendar: 1 = Sonntag … 7 = Samstag → 1 = Montag … 7 = Sonntag
            let wd = (calendar.component(.weekday, from: day) + 5) % 7 + 1
            if a.days.contains(wd), let t = time(a, on: day, calendar), t > after, through.map({ t <= $0 }) ?? true {
                out.append(t)
                if out.count == limit { break }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        return out
    }

    /// Zeitumstellung: Eine übersprungene Uhrzeit (2:30) klingelt um 3:00, eine doppelte nur beim ersten Mal.
    private static func time(_ a: WakeAlarm, on day: Date, _ calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: a.hour, minute: a.minute, second: 0, of: day)
    }

    /// Uhr zurückgestellt? Dann nicht bis zum alten Stand schweigen. Kleine Korrekturen bleiben, sonst klingelte es doppelt.
    static func since(stored: Date?, now: Date) -> Date {
        guard let stored else { return now }
        return stored > now.addingTimeInterval(60) ? now : stored
    }

    /// Neue Zeitzone: „morgen um 7“ bleibt derselbe Kalendertag um 7, ein laufender Timer derselbe Augenblick.
    static func moved(_ a: WakeAlarm, from old: TimeZone, to new: TimeZone) -> WakeAlarm {
        var a = a
        var there = Calendar(identifier: .gregorian), here = there
        there.timeZone = old
        here.timeZone = new
        if let exact = a.exact {
            a.hour = here.component(.hour, from: exact)
            a.minute = here.component(.minute, from: exact)
            a.date = here.startOfDay(for: exact)
        } else if let date = a.date {
            a.date = here.date(from: there.dateComponents([.year, .month, .day], from: date)) ?? date
        }
        return a
    }

    struct Backup: Equatable { let alarm: UUID; let at: Date }

    /// Termine für die Ersatz-Mitteilungen: je Wecker höchstens `perAlarm`, zusammen höchstens `total` (macOS nimmt
    /// nur 64). Der jeweils nächste Termin jedes Weckers hat Vorrang vor den späteren.
    static func backups(_ alarms: [WakeAlarm], now: Date, perAlarm: Int = 7, total: Int = 60, calendar: Calendar = .current) -> [Backup] {
        var ranked: [(rank: Int, item: Backup)] = []
        for a in alarms where a.enabled {
            let dates = a.isOnce ? [once(a, now: now, calendar: calendar)].compactMap { $0 }.filter { $0 > now }
                                 : occurrences(a, after: now, limit: perAlarm, calendar: calendar)
            for (i, d) in dates.enumerated() { ranked.append((i, Backup(alarm: a.id, at: d))) }
        }
        return ranked.sorted { ($0.rank, $0.item.at) < ($1.rank, $1.item.at) }.prefix(total).map(\.item).sorted { $0.at < $1.at }
    }
}

// MARK: - Klingeln, Schlummern, Nachwecker

/// Etwas, das gerade klingelt oder gleich (wieder) klingelt: Wecker, Timer oder Nachwecker.
struct RingSession: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case alarm, timer, followUp }
    var id = UUID()
    var alarm: UUID
    var kind: Kind
    var label = ""
    var briefing = false
    var safeWake = false
    /// Eigentliche Weckzeit.
    var due: Date
    /// Wann es (wieder) klingeln soll.
    var ringAt: Date
    /// Klingelt seit … (nil = wartet).
    var ringingSince: Date?
    /// Wie oft es ohne Reaktion von selbst geschlummert hat.
    var autoSnoozes = 0
    /// 0 = der Wecker selbst, 1 = erster Nachwecker …
    var round = 0
    /// Beim Nachwecker: ab wann Tastatur und Maus als „aufgestanden“ zählen.
    var watchFrom: Date?
    /// Wann `ringAt` festgelegt wurde (Schlummern, Nachwecker) – daran zeigt sich eine zurückgestellte Uhr.
    var setAt: Date?

    var isRinging: Bool { ringingSince != nil }
}

enum RingLogic {
    static let ringFor: TimeInterval = 5 * 60
    static let snoozeMinutes = 9
    static let maxAutoSnoozes = 3
    static let maxRounds = 5   // wie WakeCheck
    /// Ein Nachwecker, der so spät dran wäre, heißt: Der Mac war zu, also hat ihn jemand zugeklappt und wieder geöffnet.
    static let followUpGrace: TimeInterval = 60

    struct Step: Equatable {
        var sessions: [RingSession] = []
        var started: [RingSession] = []
        var snoozed: [RingSession] = []
        /// Während des Schlummerns oder Klingelns verschlafen (Mac zu) – melden.
        var missed: [RingSession] = []
        /// Dreimal von selbst geschlummert, niemand hat reagiert – melden.
        var gaveUp: [RingSession] = []
        /// Ohne Meldung beendet.
        var dropped: [RingSession] = []
        /// Damit sind diese Wecker erledigt.
        var ended: [RingSession] { missed + gaveUp + dropped }
    }

    /// Ein Schritt weiter: Was beginnt, was schlummert von selbst, was ist vorbei? `holdFollowUps`: Das Briefing läuft
    /// noch – der Nachwecker wartet, statt es mitten im Satz abzuschneiden.
    static func advance(_ sessions: [RingSession], now: Date, holdFollowUps: Bool = false) -> Step {
        var out = Step()
        for var s in sessions.map({ clockSetBack($0, now: now) }) {
            if let since = s.ringingSince {
                let lasted = now.timeIntervalSince(since)
                if lasted < ringFor { out.sessions.append(s); continue }
                // Viel länger als vorgesehen: Der Mac hat dazwischen geschlafen, gehört hat es vielleicht niemand
                if lasted > ringFor + 120 {
                    if s.kind == .followUp { out.dropped.append(s) } else { out.missed.append(s) }
                    continue
                }
                guard s.autoSnoozes < maxAutoSnoozes else { out.gaveUp.append(s); continue }
                s.autoSnoozes += 1
                s.ringingSince = nil
                s.ringAt = now.addingTimeInterval(Double(snoozeMinutes) * 60)
                s.setAt = now
                out.snoozed.append(s)
                out.sessions.append(s)
                continue
            }
            let late = now.timeIntervalSince(s.ringAt)
            if late < 0 { out.sessions.append(s); continue }
            if s.kind == .followUp, s.autoSnoozes == 0 {
                if holdFollowUps, now.timeIntervalSince(s.watchFrom ?? now) < AlarmPlan.grace { s.ringAt = now.addingTimeInterval(5); out.sessions.append(s); continue }
                if late > followUpGrace { out.dropped.append(s); continue }
            }
            if late > AlarmPlan.grace { out.missed.append(s); continue }
            s.ringingSince = now
            out.started.append(s)
            out.sessions.append(s)
        }
        return out
    }

    /// Uhr zurückgestellt: Klingeln und Warten dauern trotzdem nur so lange wie vorgesehen. Kleine Korrekturen zählen nicht.
    private static func clockSetBack(_ s: RingSession, now: Date) -> RingSession {
        var s = s
        if let since = s.ringingSince {
            if since > now.addingTimeInterval(5) { s.ringingSince = now }
        } else if let set = s.setAt, set > now.addingTimeInterval(5) {
            let back = now.timeIntervalSince(set)
            s.ringAt = s.ringAt.addingTimeInterval(back)
            s.watchFrom = s.watchFrom?.addingTimeInterval(back)
            s.setAt = now
        }
        return s
    }

    /// Alles, was klingelt, beenden – und bei SafeWake den nächsten Nachwecker stellen (immer nur einen).
    /// Fristen wie bei `WakeCheck`: ab dem ersten Klingeln, mindestens 30 Sekunden; danach jeweils ab „Ich bin wach“.
    static func stop(_ sessions: [RingSession], now: Date, safeWakeMinutes: Int) -> (sessions: [RingSession], stopped: [RingSession]) {
        let stopped = sessions.filter(\.isRinging)
        var rest = sessions.filter { !$0.isRinging }
        let frist = Double(safeWakeMinutes) * 60
        let next: [RingSession] = stopped.compactMap { s in
            let base: Date
            switch s.kind {
            case .followUp: guard s.round < maxRounds else { return nil }; base = now
            case .alarm, .timer: guard s.safeWake else { return nil }; base = min(s.due, now)
            }
            return RingSession(alarm: s.alarm, kind: .followUp, label: s.label, due: s.due,
                               ringAt: max(base.addingTimeInterval(frist), now.addingTimeInterval(30)),
                               round: s.round + 1, watchFrom: now, setAt: now)
        }
        if let f = next.min(by: { $0.ringAt < $1.ringAt }) {
            rest.removeAll { $0.kind == .followUp }
            rest.append(f)
        }
        return (rest, stopped)
    }

    /// Selbst schlummern lassen: Wer reagiert, bekommt die drei Versuche von vorn.
    static func snooze(_ sessions: [RingSession], now: Date, minutes: Int = snoozeMinutes) -> [RingSession] {
        sessions.map { s in
            guard s.isRinging else { return s }
            var s = s
            s.ringingSince = nil
            s.autoSnoozes = 0
            s.ringAt = now.addingTimeInterval(Double(minutes) * 60)
            s.setAt = now
            // Geschlummerte Nachwecker warten nicht mehr auf Tastatur oder Maus
            s.watchFrom = nil
            return s
        }
    }

    static func nextRing(_ sessions: [RingSession]) -> Date? {
        sessions.filter { !$0.isRinging }.map(\.ringAt).min()
    }
}

/// „Wirklich an Tastatur oder Maus gewesen?“ Ein einzelner Stups an die Maus reicht nicht, der Klick auf Stopp auch nicht:
/// Es braucht frische Eingaben in drei verschiedenen Abfragen (alle zwei Sekunden) nach der Schonzeit.
struct AwakeProof {
    static let settle: TimeInterval = 5
    static let needed = 3
    let from: Date
    private(set) var seen = 0
    private var last: Date?

    init(from: Date) { self.from = from }

    /// `input`: Zeitpunkt der letzten Eingabe. Liefert true, sobald es reicht.
    mutating func note(input: Date) -> Bool {
        guard input > from.addingTimeInterval(Self.settle) else { return seen >= Self.needed }
        if let last, input.timeIntervalSince(last) < 1 { return seen >= Self.needed }
        last = input
        seen += 1
        return seen >= Self.needed
    }
}

// MARK: - Wach halten

enum AlarmPower {
    /// Ein ganzer Tag: Sonst schliefe ein Mac, den nachmittags niemand mehr benutzt, vor dem Wecker am nächsten Morgen ein.
    static let onMainsAhead: TimeInterval = 24 * 3600
    static let onBatteryAhead: TimeInterval = 3600

    static func ahead(onMains: Bool) -> TimeInterval { onMains ? onMainsAhead : onBatteryAhead }

    static func keepsAwake(due: Date?, now: Date, onMains: Bool, enabled: Bool) -> Bool {
        guard enabled, let due else { return false }
        return due.timeIntervalSince(now) <= ahead(onMains: onMains)
    }

    /// Wann sich an der Antwort von `keepsAwake` von selbst etwas ändert.
    static func boundary(due: Date?, now: Date, onMains: Bool, enabled: Bool) -> Date? {
        guard enabled, let start = due?.addingTimeInterval(-ahead(onMains: onMains)), start > now else { return nil }
        return start
    }

    /// Ein ehrlicher Satz zur Bestätigung – nur, wenn der Wecker wirklich gefährdet ist.
    static func riskNote(due: Date?, now: Date, onMains: Bool, enabled: Bool) -> String? {
        guard let due, due > now else { return nil }
        if !enabled { return "Der Mac darf bis dahin nicht einschlafen, sonst klingelt es zu spät oder gar nicht." }
        if !onMains, due.timeIntervalSince(now) > onBatteryAhead {
            return "Lass den Mac dafür offen und am Netzteil, sonst kann er es verschlafen."
        }
        if onMains, due.timeIntervalSince(now) > onMainsAhead {
            return "Wach halte ich den Mac erst 24 Stunden vorher. Schläft er schon davor ein, musst du ihn bis dahin einmal aufwecken."
        }
        return nil
    }
}

// MARK: - Lautstärke

struct VolumeState: Codable, Equatable {
    var volume: Float
    var muted: Bool
}

/// Lautstärke eines Ausgabegeräts, die OSKAR nur fürs Klingeln angehoben hat.
struct VolumeHold: Codable, Equatable {
    let original: VolumeState
    var raised: VolumeState

    /// Auf welchen Stand anheben? nil = laut genug.
    static func raise(_ now: VolumeState, quietBelow: Float, to target: Float) -> VolumeState? {
        guard now.muted || now.volume < quietBelow else { return nil }
        return VolumeState(volume: now.volume < quietBelow ? target : now.volume, muted: false)
    }

    /// Zurück auf den alten Stand – außer der Nutzer hat inzwischen selbst etwas verstellt.
    func restore(from now: VolumeState) -> VolumeState? {
        guard now.muted == raised.muted, abs(now.volume - raised.volume) <= 0.02 else { return nil }
        return original
    }
}

// MARK: - Zuruf während des Klingelns

/// „Stopp“, „ich bin wach“, „noch 5 Minuten“ – nur solange etwas klingelt. Der ganze Satz muss passen;
/// alles andere („Stopp die Musik“, „Mach das Licht aus“) geht seinen normalen Weg.
enum RingCommand: Equatable {
    case stop
    case snooze(Int)

    /// `names`: So heißen OSKARs Personas – als Anrede zählen sie nicht mit („Luna, stopp“).
    static func match(_ raw: String, names: [String] = []) -> RingCommand? {
        let t = normalized(raw, names: names)
        guard !t.isEmpty else { return nil }
        if full(t, "(?:\(stops))(?: (?:\(stops)))*") { return .stop }
        if full(t, plainSnooze) { return .snooze(RingLogic.snoozeMinutes) }
        if full(t, timedSnooze), let m = minutes(in: t), (1...120).contains(m) { return .snooze(m) }
        return meansRinging(t) ? .stop : nil
    }

    /// „Mach endlich diesen verdammten Wecker aus“: Wecker oder Timer plus Ausschalten, in beliebigen Worten. Gemeint ist
    /// der, der gerade klingelt – sonst schaltete der Satz ihn als Bearbeitung für immer aus (`AlarmControl.matchEdit`).
    private static func meansRinging(_ t: String) -> Bool {
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        guard has(#"\b(?:wecker\w*|alarm|timer)\b"#), has(#"\b(?:\#(offWords))\b|\b(?:wecker|alarm|timer) (?:aus|ab)\b|\baus$"#) else { return false }
        if has(otherMeant) { return false }
        // „… und starte das Briefing“, „… ohne Briefing“, „… und die Musik“ gehört zum Stopp – außer es geht um die Einstellung
        return !has(#"\b(?:\#(extras))\b"#) || !has(settingMeant)
    }

    /// Was beim Stoppen nur dieses eine Mal anders sein soll.
    struct Wishes: Equatable {
        /// nil = wie beim Wecker eingestellt
        var briefing: Bool?
        /// false = diesmal kein Nachwecker
        var check = true
        var music = false
    }

    static func wishes(_ raw: String, names: [String] = []) -> Wishes {
        let t = normalized(raw, names: names)
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        /// „ohne X“, „X auch aus“, „X und den Wecker aus“, „den Wecker und das X“
        func declined(_ what: String) -> Bool {
            has(#"\b(?:ohne|kein\w*|without|no)\b(?: \w+){0,2} (?:\#(what))\b"#)
                || has(#"\b(?:\#(what))(?: (?:auch|gleich|heute|diesmal|bitte|too|und|and|de[nr]|the|wecker|alarm|timer))* (?:aus\w*|ab\w*|weg|off|stoppen|beenden)\b"#)
                || has(#"\b(?:\#(what)) (?:auch|too)$|\b(?:wecker|alarm|timer) (?:und|and) (?:die|das|the) (?:\#(what))\b"#)
        }
        var w = Wishes(check: !declined(safeWake), music: has(#"\b(?:\#(music))\b"#))
        if has(#"\b(?:ohne|kein\w*|without|no)\b(?: \w+){0,2} briefing\b"#) { w.briefing = false }
        else if has(#"^(?:das |the )?briefing$|\b(?:start\w*|beginn\w*|lies|spiel\w*|play|read)\b(?: \w+){0,3} briefing\b|\bbriefing (?:an|starten|vorlesen|abspielen)\b"#) { w.briefing = true }
        // Zum Briefing gehört Musik: Wer die nicht will, will es nicht (wie `AlarmControl.wantsBriefing`)
        else if declined("briefing|" + music) { w.briefing = false }
        return w
    }

    private static let music = "musik|music"
    private static let safeWake = "safewake|aufstehkontrolle"
    private static let extras = "briefing|\(music)|\(safeWake)"

    /// Briefing, Musik oder SafeWake als Einstellung („das Briefing beim Wecker aus“) oder ohne den Wecker („nur die Musik“).
    private static let settingMeant = #"\b(?:briefing|\#(safeWake))\b.*\b(?:beim|vom|am|im|zum|des|(?:für|for|of|from) \w+)(?: \w+)? (?:wecker\w*|alarm|timer)\b"#
        + #"|\b(?:beim|vom|am|im|zum|(?:für|for) \w+)(?: \w+)? (?:wecker|alarm|timer)\b.*\b(?:briefing|\#(safeWake))\b"#
        + #"|\b(?:nur|only|just) (?:(?:die|das|the) )?(?:\#(extras))\b|\b(?:wecker|alarm|timer) (?:wieder )?(?:an|on|bleibt|soll)\b"#
        + #"|\b(?:immer|künftig|in zukunft|generell|grundsätzlich|nie (?:mehr|wieder)|always|never)\b"#

    private static let offWords = #"stopp?(?:e|en|t)?|beende\w*|deaktivier\w*|(?:aus|ab)(?:mach|schalt|stell)\w*|aus machen|ruhe|ruhig|still|sei leise"#
        + #"|(?:mach|schalt|stell|knips|dreh|geh)\w*\b.*\b(?:aus|ab|weg)|off|silence|dismiss|cancel|shut up"#

    /// Verneint, mit Uhrzeit oder Dauer, für einen anderen Tag, eine Einstellung oder ein Auftrag → nicht das Klingeln.
    private static let otherMeant = #"\b(?:nicht(?! mehr)|not|don't|lass|dauerhaft|permanent|permanently|für immer|forever)\b"#
        + #"|\d|\b(?:halb|viertel|uhr|minuten?|stunden?|minutes?|hours?|o'clock)\b|\b(?:um|auf|von|für|at|for) (?:eins|zwei|drei|vier|fünf|sechs|sieben|acht|neun|zehn|elf|zwölf|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b"#
        + #"|\b(?:morgens?|übermorgen|tomorrow|abends?|nächste\w*|jeden|täglich|werktags|wochenende|(?:mon|diens|donners|frei|sams|sonn)tag\w*|mittwoch\w*)\b"#
        + #"|^(?:schreib|schick|erinner|merk|such|spiel|remind|text)\w*\b|nach ?t? ?wecker|folge ?wecker|\b(?:zweit|weiter|erneut)\w* wecker"#

    static func isEnglish(_ raw: String) -> Bool {
        normalized(raw).range(of: #"\b(i'?m|i am|awake|up|the|off|turn|shut|snooze|minutes?|mins|more|another|me|it|be|quiet|enough|let)\b"#, options: .regularExpression) != nil
    }

    private static func full(_ t: String, _ p: String) -> Bool {
        t.range(of: "^(?:\(p))$", options: .regularExpression) != nil
    }

    private static func plain(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "[’‘`]", with: "'", options: .regularExpression)
            .replacingOccurrences(of: #"[.,!?;:„“”"…–-]"#, with: " ", options: .regularExpression)
    }

    private static func normalized(_ raw: String, names: [String] = []) -> String {
        var t = plain(raw)
        for n in names.map({ plain($0).trimmingCharacters(in: .whitespaces) }) where !n.isEmpty {
            t = t.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: n))\\b", with: " ", options: .regularExpression)
        }
        t = AlarmControl.normalizeSafeWake(t)
            .replacingOccurrences(of: #"\b(?:morgen|morning) ?briefing\b"#, with: "briefing", options: .regularExpression)
            .replacingOccurrences(of: #"\b(guten morgen|good morning)\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\bnoch ?(mal|einmal|mals)\b"#, with: "nochmal", options: .regularExpression)
            // Höflichkeit, Anrede und Füllwörter ändern den Sinn nicht
            .replacingOccurrences(of: #"\b(hey|hallo|oskars?|oscar|bitte|danke|ja+|jaja|okay|ok|och|oh|ach|äh|ähm|hm+|mann|mal|jetzt|sofort|endlich|schon|doch|please|thanks|thank you|yes|yeah|alright|now|already|just)\b"#,
                                  with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static let noun = "(?:(?:de[nr]|das|die|diese[nrs]?|mein(?:en)?|the|this|that|my) )?(?:wecker|alarm|timer|klingeln|gebimmel|krach|lärm|alarm clock|ringing|noise)"
    private static let thing = "(?:\(noun)|das|es|ihn|it|this|that)"
    private static let offVerb = "(?:ausmachen|ausschalten|abschalten|abstellen|stoppen|beenden)"

    private static let stops = [
        "stopp?", "halt", "aus", "aufhören", offVerb, "ruhe", "stille?", "sei (?:still|ruhig|leise)", "genug", "(?:es |das )?reicht",
        "schluss(?: damit)?", "hör auf(?: damit| zu klingeln)?", "off", "(?:be )?quiet", "silence", "enough", "shut up", "dismiss",
        "(?:stopp?e?|beende|deaktiviere?|dismiss|silence|cancel|end) \(thing)",
        "\(noun) (?:aus|stopp?|off|\(offVerb))",
        "(?:mache?|schalte?|stelle?) (?:\(thing) )?(?:aus|ab)",
        "(?:kannst|könntest|würdest) du \(thing) \(offVerb)",
        "(?:ich )?bin (?:wach|auf|aufgestanden|munter)", "wach", "ich stehe? auf",
        "(?:i'?m|i am) (?:awake|up|getting up)", "(?:turn|switch|shut) (?:off(?: \(thing))?|\(thing) off)",
        "(?:can|could) you (?:stop \(thing)|turn (?:off \(thing)|\(thing) off))", "make it stop", "stop ringing",
        // Der Knopf heißt so, wenn der Wecker ein Briefing hat
        "(?:starte? )?(?:das |the )?(?:morning )?briefing(?: starten)?",
    ].joined(separator: "|")

    private static let plainSnooze = "(?:nochmal |weiter ?)?(?:schlummer[n]?|schlafen)|snooze(?: \(thing))?|schlummermodus|später|nochmal später|later"
        + "|lass mich (?:noch )?(?:ein bisschen |kurz )?(?:weiter ?)?(?:schlafen|schlummern)|(?:nur )?noch (?:ein bisschen|ein wenig|kurz|etwas|einen moment)"
        + "|(?:ich )?(?:will|möchte) (?:noch )?(?:ein bisschen |kurz )?(?:weiter ?)?(?:schlafen|schlummern)|let me sleep(?: in)?|a (?:bit|little) (?:longer|more)"

    private static let numbers: [String: Int] = [
        "ein": 1, "eine": 1, "einer": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9,
        "zehn": 10, "elf": 11, "zwölf": 12, "fünfzehn": 15, "zwanzig": 20, "fünfundzwanzig": 25, "dreißig": 30, "dreissig": 30,
        "vierzig": 40, "fünfundvierzig": 45, "one": 1, "a": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30,
    ]
    private static let number = #"(?:\d{1,3}|"# + numbers.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    private static let duration = "(?:\(number) (?:more )?(?:minuten?|minutes?|mins?)|(?:ein )?paar minuten|a few (?:more )?minutes|(?:eine[r]? )?(?:halbe[n]?|viertel|dreiviertel) ?stunde|(?:eine[r]?|1) stunde|half an hour|(?:an|one) hour)"
    private static let timedSnooze = "(?:(?:ich )?(?:will|möchte|brauche?) )?(?:nur )?(?:noch )?(?:weitere )?\(duration)(?: noch| mehr| länger| schlafen| schlummern)*"
        + "|(?:schlummer[n]?|snooze)(?: \(thing))?(?: für| for)? \(duration)"
        + "|(?:(?:weck mich|klinge?le?|wake me(?: up)?|ring) )?(?:nochmal |wieder |erst |again )?in \(duration)(?: nochmal| wieder| again)?"
        + "|(?:give me |i need )?(?:another )?\(duration)(?: more| longer)?"

    static func minutes(in t: String) -> Int? {
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if has("dreiviertel ?stunde") { return 45 }
        if has("viertel ?stunde") { return 15 }
        if has("halbe[n]? ?stunde|half an hour") { return 30 }
        if has(#"\bstunde\b|\bhour\b"#) { return 60 }
        if has(#"\bpaar\b|\bfew\b"#) { return 5 }
        guard let r = t.range(of: "\\b\(number) (?:more )?(?:minuten?|minutes?|mins?)\\b", options: .regularExpression),
              let w = t[r].split(separator: " ").first.map(String.init) else { return nil }
        return Int(w) ?? numbers[w]
    }
}

// MARK: - Sätze

enum AlarmWords {
    /// „heute um 07:00“, „gestern um 07:00“, „am 19.12. um 07:00“
    static func when(_ d: Date, now: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.day, .month, .hour, .minute], from: d)
        let time = String(format: "um %02d:%02d", c.hour ?? 0, c.minute ?? 0)
        if calendar.isDate(d, inSameDayAs: now) { return "heute " + time }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "gestern " + time }
        return "am \(c.day ?? 0).\(c.month ?? 0). " + time
    }

    /// Ein verpasster Wecker, einmal gemeldet. `running`: OSKAR lief zu der Zeit, also hat der Mac geschlafen.
    static func missed(label: String, timer: Bool, at: Date, count: Int, running: Bool, now: Date, calendar: Calendar = .current) -> String {
        let name = label.isEmpty ? "Dein Wecker" : timer ? "„\(label)“" : "Dein Wecker „\(label)“"
        let reason = running ? "der Mac hat geschlafen" : "OSKAR war nicht geöffnet"
        let times = count > 1 ? "\(count)-mal nicht geklingelt, zuletzt \(when(at, now: now, calendar: calendar))"
                              : "\(when(at, now: now, calendar: calendar)) nicht geklingelt"
        return "\(name) hat \(times) – \(reason)."
    }
}
#endif
