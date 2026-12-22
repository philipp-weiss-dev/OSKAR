import Foundation
import Observation

/// Stille Gesellschaft: „Leiste mir Gesellschaft“, „arbeite mit mir“. OSKAR ist einfach da – der Schwarm wird ruhiger und
/// atmet langsam, von sich aus sagt OSKAR nur noch, was wirklich wichtig ist. Angesprochen antwortet er wie immer, nur knapper.
/// Endet auf Zuruf, nach der gewählten Zeit oder sobald etwas anderes beginnt (Gespräch, Mitschauen, Simulation …).
@MainActor
@Observable
final class QuietCompany {
    static let shared = QuietCompany()

    struct Session: Equatable {
        let started: Date
        /// nil = offen, bis der Nutzer es beendet.
        let until: Date?
        let english: Bool
    }
    private(set) var session: Session?

    /// Ende nach Ablauf der Zeit: der kurze Schlusssatz (für Chat und Stimme). Bei jedem anderen Ende kommt hier nichts.
    @ObservationIgnored var onEnd: ((String) -> Void)?
    /// Die einzige Uhr – sie schläft bis zum Ende und wird bei jedem anderen Ende abgebrochen.
    @ObservationIgnored private var clock: Task<Void, Never>?

    var isActive: Bool {
        guard let s = session else { return false }
        return s.until.map { $0 > Date() } ?? true
    }

    // MARK: - Was darf OSKAR von sich aus sagen?

    /// Wie wichtig etwas ist, das OSKAR ungefragt sagen will. Antworten auf den Nutzer brauchen keine Erlaubnis.
    enum Importance: Int, Comparable, Sendable {
        /// Begrüßung, „mhm“, „Ich bin da, wenn du mich brauchst“, Gesprächsfaden wieder aufnehmen.
        case casual
        /// Bericht über Erledigtes (z. B. Nachtschicht) – kann warten, steht im Chat.
        case report
        /// Fällige Erinnerung.
        case due
        /// Wecker, Rückfrage vor einer Aktion, Warnung.
        case critical
        static func < (a: Importance, b: Importance) -> Bool { a.rawValue < b.rawValue }
    }

    /// Vor jedem ungefragten Sprechen fragen. In den Chat schreiben darf man immer.
    func allows(_ importance: Importance) -> Bool { !isActive || importance >= .due }

    // MARK: - Beginnen und Beenden

    func start(minutes: Int?, english: Bool = Prefs.language.hasPrefix("en")) {
        clock?.cancel()
        clock = nil
        let now = Date()
        let until = minutes.map { now.addingTimeInterval(Double($0) * 60) }
        session = Session(started: now, until: until, english: english)
        MoodState.refreshSwarm()
        guard let until else { return }
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            self?.timeIsUp(until)
        }
    }

    /// Beenden ohne Worte – auf Zuruf (die Antwort sagt genug) oder weil etwas anderes beginnt. Mehrfach rufen schadet nicht.
    func end() {
        clock?.cancel()
        clock = nil
        guard session != nil else { return }
        session = nil
        MoodState.refreshSwarm()
    }

    private func timeIsUp(_ until: Date) {
        guard let s = session, s.until == until else { return }
        end()
        // War der Mac zwischendurch zugeklappt, käme der Satz Stunden zu spät – dann lieber nichts sagen
        guard Prefs.companyClosing, Date().timeIntervalSince(until) < 300 else { return }
        onEnd?(Self.closing(minutes: Int((until.timeIntervalSince(s.started) / 60).rounded()), english: s.english))
    }

    /// Befehl erkennen und ausführen; liefert die kurze Antwort oder nil, wenn es nicht darum ging.
    func handle(_ text: String) -> String? {
        guard Prefs.quietCompany || isActive else { return nil }
        switch Self.match(text, active: isActive) {
        case .start(let minutes, let english)?:
            start(minutes: minutes, english: english)
            return Self.greeting(minutes: minutes, english: english, formal: Personas.active.personality.formal)
        case .stop(let english)?:
            end()
            return english ? "Alright. Nice working next to you." : "Alles klar. Schön war's."
        case nil: return nil
        }
    }

    /// Zusatz für die Kontextzeile, solange OSKAR still dabei ist.
    nonisolated static let contextNote = "Stille Gesellschaft: Der Nutzer ist beschäftigt, du bist nur ruhig dabei. Antworte in einem kurzen Satz, "
        + "außer er will ausdrücklich mehr; keine Vorschläge, kein Smalltalk, keine Rückfragen außer nötigen"

    // MARK: - Schwarm

    /// Grundstimmung für die Dauer der Gesellschaft: langsamer, gedämpfter, ein ruhiger Atemzug etwa alle zehn Sekunden.
    nonisolated static func calmed(_ f: Emotion.Feel) -> Emotion.Feel {
        var c = f
        c.speed = min(f.speed, 1) * 0.5
        c.bright = f.bright * 0.82
        c.spread = 0.97
        c.lift = 0
        c.waveAmp = 0.028
        c.rate = 0.1
        return c
    }

    /// `feel`, solange niemand still dabei ist, sonst die beruhigte Fassung.
    func mooded(_ feel: Emotion.Feel) -> Emotion.Feel { isActive ? Self.calmed(feel) : feel }

    // MARK: - Sätze

    nonisolated static func greeting(minutes: Int?, english: Bool, formal: Bool) -> String {
        if english { return minutes.map { "Gladly. I'm here for \(duration($0, english: true))." } ?? "Gladly. I'm right here." }
        let you = formal ? "Ihnen" : "dir"
        return minutes.map { "Gern. Ich bin \(duration($0, english: false)) bei \(you)." } ?? "Gern. Ich bin einfach da."
    }

    nonisolated static func closing(minutes: Int, english: Bool) -> String {
        english ? "That was \(duration(minutes, english: true)). Nice working next to you."
                : "Das \(minutes == 60 || minutes == 1 ? "war" : "waren") \(duration(minutes, english: false)). Schön war's."
    }

    nonisolated static func duration(_ m: Int, english: Bool) -> String {
        switch (m, english) {
        case (1, false): return "eine Minute"
        case (1, true): return "a minute"
        case (30, false): return "dreißig Minuten"
        case (30, true): return "half an hour"
        case (60, false): return "eine Stunde"
        case (60, true): return "an hour"
        case (90, false): return "anderthalb Stunden"
        case (90, true): return "an hour and a half"
        default:
            if m % 60 == 0 { return english ? "\(m / 60) hours" : "\(m / 60) Stunden" }
            if m > 120 {
                return english ? "\(m / 60) hours and \(m % 60) minutes" : "\(m / 60) Stunden und \(m % 60) Minuten"
            }
            return english ? "\(m) minutes" : "\(m) Minuten"
        }
    }

    // MARK: - Befehle erkennen

    enum Command: Equatable {
        case start(minutes: Int?, english: Bool)
        case stop(english: Bool)
    }

    /// Nur eindeutige, vollständige Sätze – „arbeite mit mir an der Präsentation“ ist ein Auftrag und geht ans Modell.
    /// Beenden wird nur erkannt, solange OSKAR still dabei ist; ein bloßes „Stopp“ bleibt der Musik und den Weckern.
    nonisolated static func match(_ raw: String, active: Bool, now: Date = Date(), calendar: Calendar = .current) -> Command? {
        var t = raw.lowercased().replacingOccurrences(of: "’", with: "'")
        t = t.replacingOccurrences(of: #"(?<!\d)[.,;:!?„“"]|[.,;:!?„“"](?!\d)"#, with: " ", options: .regularExpression)
        t = squeezed(t)
        t = squeezed(t.replacingOccurrences(of: #"^(?:(?:hey|hallo|ok|okay|so|oskar)\s+)+|\s+oskar$"#, with: "", options: .regularExpression))
        guard !t.isEmpty, t.count <= 140 else { return nil }

        if active {
            let thanks = #"(?:danke(?: dir)?\s+)?"#
            if full(thanks + #"(?:(?:das|es) (?:reicht|genügt)(?: jetzt| für heute)?|das war'?s(?: für heute)?|(?:ich bin|wir sind) (?:jetzt )?fertig(?: für heute)?|(?:ich mach\w*|mach\w* wir) (?:jetzt )?(?:feierabend|schluss)(?: für heute)?|feierabend|du kannst (?:jetzt )?(?:gehen|aufhören)|(?:beende|stopp\w*) (?:die )?(?:stille )?gesellschaft|(?:stille )?gesellschaft (?:beenden|aus)|du (?:musst|brauchst) mir (?:jetzt )?(?:keine|nicht mehr) gesellschaft (?:mehr )?(?:zu )?leisten)"#, t) {
                return .stop(english: false)
            }
            if full(#"(?:thanks?(?: you)?\s+)?(?:that's (?:all|enough)(?: for (?:now|today))?|i'?a?m done(?: for today)?|we'?(?:re| are) done(?: for today)?|you can (?:go|stop)(?: now)?|(?:stop|end) (?:keeping me |the )?company)"#, t) {
                return .stop(english: true)
            }
        }

        let (rest, minutes) = takeDuration(t, now: now, calendar: calendar)
        var core = " " + rest + " "
        for w in ["bitte", "mal", "einfach", "doch", "jetzt", "gerade", "heute", "ein bisschen", "ein wenig", "etwas", "eine weile", "noch", "please", "a bit", "a while", "for", "just", "now"] {
            core = core.replacingOccurrences(of: " \(w) ", with: " ")
        }
        core = squeezed(core)
        let ask = #"(?:kannst|könntest|magst|willst|würdest|möchtest) du\s+"#
        // Wobei – nur bei „Gesellschaft“ und nur kurz („beim Lernen“, „während ich lese“)
        let doing = #"(?:\s+(?:beim|bei der|bei den|während ich|während|solange ich)(?:\s+\S+){1,5})?"#
        if full(#"(?:leiste?|leist) mir gesellschaft"# + doing, core)
            || full(ask + #"mir"# + doing + #" gesellschaft leisten"# + doing, core)
            || full(#"(?:stille |ruhige )gesellschaft|bleib bei mir|sei (?:still )?(?:bei mir|dabei)|"# + ask + #"bei mir bleiben"#, core)
            || full(#"arbeite (?:still |ruhig )?(?:zusammen |gemeinsam )?mit mir(?: zusammen)?|"# + ask + #"(?:still )?mit mir arbeiten"#, core)
            || full(#"lass uns (?:still |zusammen |gemeinsam |nebeneinander )+arbeiten"#, core) {
            return .start(minutes: minutes, english: false)
        }
        let while_ = #"(?:\s+while (?:i|i'm)(?:\s+\S+){1,5})?"#
        if full(#"(?:(?:can|could|would|will) you )?(?:keep me company|stay with me|sit with me)"# + while_, core)
            || full(#"(?:(?:can|could|would|will) you )?work (?:quietly )?(?:with|alongside|next to) me|let's work (?:quietly )?together"#, core) {
            return .start(minutes: minutes, english: true)
        }
        return nil
    }

    private nonisolated static func full(_ pattern: String, _ t: String) -> Bool {
        t.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }

    private nonisolated static func squeezed(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private nonisolated static let numbers: [String: Double] = [
        "ein": 1, "eine": 1, "einer": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8,
        "zehn": 10, "fünfzehn": 15, "zwanzig": 20, "fünfundzwanzig": 25, "dreißig": 30, "vierzig": 40, "fünfundvierzig": 45,
        "fünfzig": 50, "sechzig": 60, "neunzig": 90,
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "ten": 10, "fifteen": 15, "twenty": 20,
        "thirty": 30, "forty": 40, "forty-five": 45, "fifty": 50, "sixty": 60, "ninety": 90,
    ]

    /// Dauer („für eine Stunde“, „die nächsten 45 Minuten“) oder Uhrzeit („bis 15:30 Uhr“, „until 5 pm“) herausnehmen.
    /// Liefert den Satz ohne sie und die Minuten (1 Minute … 12 Stunden; sonst nil = offen).
    nonisolated static func takeDuration(_ t: String, now: Date, calendar: Calendar) -> (rest: String, minutes: Int?) {
        func limited(_ m: Double) -> Int? { m >= 1 && m <= 720 ? Int(m.rounded()) : nil }
        func cut(_ r: Range<String.Index>) -> String { squeezed(t.replacingCharacters(in: r, with: " ")) }
        let pre = #"(?:\b(?:für|for)\s+)?(?:\b(?:die nächsten?|the next)\s+)?"#
        // Feste Wendungen zuerst
        for (pattern, minutes) in [(#"\b(?:eine |einer |ne |'ne )?(?:halbe|halben) stunde\b|\bhalf an hour\b"#, 30.0),
                                   (#"\b(?:eine |einer |ne |'ne )?(?:dreiviertelstunde|dreiviertel stunde)\b"#, 45),
                                   (#"\b(?:eine |einer |ne |'ne )?viertelstunde\b|\ba quarter of an hour\b"#, 15),
                                   (#"\b(?:anderthalb|eineinhalb) stunden\b|\b(?:an hour and a half|one and a half hours)\b"#, 90)] {
            if let r = t.range(of: pre + "(?:\(pattern))", options: .regularExpression) { return (cut(r), limited(minutes)) }
        }
        if let g = groups(pre + #"\b(\d+(?:[.,]\d+)?|\p{L}+(?:-five)?) (stunden?|minuten?|min|std|hours?|minutes?)\b"#, t),
           let n = Double(g.parts[0].replacingOccurrences(of: ",", with: ".")) ?? numbers[g.parts[0]] {
            let hours = g.parts[1].hasPrefix("st") || g.parts[1].hasPrefix("h")
            return (cut(g.range), limited(hours ? n * 60 : n))
        }
        if let g = groups(#"\b(?:bis|until|till)\s+(?:um |ca |etwa )?(\d{1,2})(?:[:.](\d{2}))?(?:\s*(uhr|am|pm|o'clock))?\b"#, t),
           var hour = Int(g.parts[0]), hour <= 24 {
            let minute = Int(g.parts[1]) ?? 0
            if g.parts[2] == "pm", hour < 12 { hour += 12 }
            if g.parts[2] == "am", hour == 12 { hour = 0 }
            // „bis 5“ am Nachmittag meint 17 Uhr: die nächste passende Uhrzeit nehmen
            let fixed = ["am", "pm"].contains(g.parts[2]) || hour > 12
            let candidates = (fixed ? [hour] : [hour, hour + 12]).flatMap { h -> [Date] in
                guard minute < 60, let d = calendar.date(bySettingHour: h % 24, minute: minute, second: 0, of: now) else { return [] }
                return [d, calendar.date(byAdding: .day, value: 1, to: d) ?? d]
            }
            if let next = candidates.filter({ $0 > now }).min() { return (cut(g.range), limited(next.timeIntervalSince(now) / 60)) }
        }
        return (t, nil)
    }

    private nonisolated static func groups(_ pattern: String, _ t: String) -> (range: Range<String.Index>, parts: [String])? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let r = Range(m.range, in: t) else { return nil }
        return (r, (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: t).map { String(t[$0]) } ?? "" })
    }
}

extension Prefs {
    /// „Leiste mir Gesellschaft“ verstehen.
    static var quietCompany: Bool {
        get { UserDefaults.standard.object(forKey: "quietCompanyOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "quietCompanyOn") }
    }
    /// Stille Gesellschaft: nach Ablauf der Zeit einen kurzen Schlusssatz sagen.
    static var companyClosing: Bool {
        get { UserDefaults.standard.object(forKey: "companyClosing") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "companyClosing") }
    }
}
