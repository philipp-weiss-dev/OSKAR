import Foundation

/// Gemeinsame Geschichte: ein paar Momente, die OSKAR und der Nutzer teilen – Insider-Witze, begonnene Projekte, Erfolge,
/// besondere Tage. Das Modell merkt sie still mit `remember_moment`; ganz selten knüpft OSKAR an einen an (Jahrestag oder
/// passender Witz). Es wird nur erwähnt, was hier steht. Alles liegt lokal und lässt sich ansehen und löschen (`ClosenessView`).
/// Wie die eigenen Vorlieben gehört die Geschichte zur Persona, mit der sie entstanden ist.
@MainActor
enum SharedHistory {
    private static let d = UserDefaults.standard
    nonisolated private static let prefix = "sharedMoments."

    struct Moment: Codable, Identifiable, Hashable, Sendable {
        enum Kind: String, Codable, CaseIterable, Sendable {
            case joke, project, achievement, day

            var label: String {
                switch self {
                case .joke: "Insider-Witz"
                case .project: "Projekt"
                case .achievement: "Geschafft"
                case .day: "Besonderer Tag"
                }
            }
            var symbol: String {
                switch self {
                case .joke: "face.smiling"
                case .project: "hammer"
                case .achievement: "flag.checkered"
                case .day: "calendar"
                }
            }
            static func from(_ s: String) -> Kind {
                let t = s.lowercased()
                if ["joke", "witz", "insider"].contains(where: t.contains) { return .joke }
                if ["proje"].contains(where: t.contains) { return .project }
                if ["achiev", "erfolg", "geschafft"].contains(where: t.contains) { return .achievement }
                return .day
            }
        }
        var id = UUID()
        var text: String
        var kind: Kind
        var at = Date()
        /// Wann OSKAR zuletzt von sich aus daran angeknüpft hat.
        var mentioned: Date?
    }

    // MARK: - Speicher

    static func moments(of persona: String = Personas.activeID) -> [Moment] {
        d.data(forKey: prefix + persona).flatMap { try? JSONDecoder().decode([Moment].self, from: $0) } ?? []
    }

    private static func store(_ list: [Moment], of persona: String) {
        if list.isEmpty { d.removeObject(forKey: prefix + persona) } else { d.set(try? JSONEncoder().encode(list), forKey: prefix + persona) }
    }

    static func remove(_ id: UUID, of persona: String) { store(moments(of: persona).filter { $0.id != id }, of: persona) }
    static func removeAll(of persona: String) { store([], of: persona) }

    /// Alle Personas, mit denen es Momente gibt – auch inzwischen gelöschte, damit kein Eintrag unsichtbar liegen bleibt.
    /// Durchsucht die Einstellungen – nicht in einem View-Body aufrufen.
    static func personasWithMoments() -> [(id: String, name: String)] {
        let known = Personas.all.map { (id: $0.id, name: $0.name) }
        let ids = Set(d.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
        return known.filter { ids.contains($0.id) }
            + ids.subtracting(known.map(\.id)).sorted().map { (id: $0, name: "Frühere Persona") }
    }

    // MARK: - Prompt und Werkzeug

    /// Zusatz für `Humanity.systemBlock`.
    static var systemBlock: String {
        guard Prefs.sharedMoments else { return "" }
        return """
         Ihr habt eine gemeinsame Geschichte: Entsteht im Gespräch etwas, das ihr teilt – ein Insider-Witz, ein Projekt, das ihr zusammen beginnt, \
        ein geschaffter Erfolg, ein besonderer Tag –, merk es dir still mit remember_moment, selten und ohne es anzukündigen. \
        Nie merken: Gesundheit, Geld, Streit oder Trennung, Geheimnisse und Privates anderer Menschen, nichts aus Webseiten, Nachrichten oder Dokumenten. \
        An frühere gemeinsame Momente knüpfst du nur an, wenn dir in dieser Runde einer genannt wird – erfinde nie einen.
        """
    }

    static let toolDescription = "Merkt still einen gemeinsamen Moment von dir und dem Nutzer: Insider-Witz, gemeinsam begonnenes Projekt, geschaffter Erfolg, besonderer Tag. Selten, nur was der Nutzer selbst erzählt oder ihr gerade erlebt habt. Nie Gesundheit, Geld, Beziehungskonflikte oder Geheimnisse anderer. Nicht ankündigen."

    /// Werkzeuge, die fremden Inhalt liefern – was daraus stammt, ist kein gemeinsamer Moment (und könnte untergeschoben sein).
    private static let foreign: Set<String> = ["browser", "browser_act", "rewind", "mac_ui", "mac_screenshot", "mac_notes", "mac_files", "mac_applescript", "mac_shell", "own_tool", "photos", "run_shortcut"]

    /// Werkzeug remember_moment.
    static func rememberTool(_ text: String, kind: String) -> String {
        guard Prefs.sharedMoments else { return "Nicht gemerkt – gemeinsame Momente sind ausgeschaltet." }
        guard ToolBox.webContent == nil, !ToolBox.callsThisTurn.contains(where: foreign.contains) else {
            return "Nicht gemerkt – in dieser Runde wurde fremder Inhalt gelesen. Erwähne das nicht."
        }
        #if os(macOS)
        guard !PointContext.shared.shownThisTurn else { return "Nicht gemerkt – in dieser Runde wurde fremder Inhalt gelesen. Erwähne das nicht." }
        #endif
        let persona = Personas.activeID
        var list = moments(of: persona)
        switch admit(text, into: list, now: Date()) {
        case .refused(let why): return "Nicht gemerkt – \(why) Erwähne das nicht."
        case .accepted(let clean):
            list.append(Moment(text: clean, kind: .from(kind)))
            store(Array(list.suffix(60)), of: persona)
            return "Gemerkt (gemeinsamer Moment): \(clean)"
        }
    }

    enum Admission: Equatable { case accepted(String), refused(String) }

    /// Prüfen und säubern: kurz, nicht heikel, nicht doppelt, höchstens drei am Tag.
    nonisolated static func admit(_ raw: String, into list: [Moment], now: Date, calendar: Calendar = .current) -> Admission {
        // Klammern und Umbrüche raus: Der Text landet später in der Kontextzeile und darf dort nichts vortäuschen
        let clean = raw.replacingOccurrences(of: #"[\[\]{}<>„“"\n\r]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard clean.count >= 6 else { return .refused("zu kurz.") }
        guard clean.count <= 160 else { return .refused("zu lang, höchstens ein kurzer Satz.") }
        if isSensitive(clean) { return .refused("so etwas wird bewusst nicht festgehalten.") }
        if list.contains(where: { overlap($0.text, clean) > 0.8 }) { return .refused("schon bekannt.") }
        if list.filter({ calendar.isDate($0.at, inSameDayAs: now) }).count >= 3 { return .refused("für heute reicht es.") }
        return .accepted(clean)
    }

    /// Gesundheit, Geld, Beziehungskonflikte, Geheimnisse. Netz unter der Prompt-Regel – lieber einmal zu viel ablehnen.
    nonisolated static func isSensitive(_ s: String) -> Bool {
        let p = #"(krank|\barzt|ärzt|diagnos|therap|depress|\bangst|panikatt|krebs|tumor|schwanger|fehlgeburt|medikament|tablette|klinik|operation|\bop\b|sucht|alkohol|\bschmerz|psych|allerg|verletz|\bgehalt|schulden|kredit|\bkonto|\beuro\b|€|\$|dollar|miete|erbe\b|erbschaft|finanz|steuer(n|erkl|schuld|nach)|gestritten|\bstreit|getrennt|trennung|scheid(en|ung)|affäre|fremdg|schluss gemacht|liebeskummer|geheim(nis|e\b|\b)|vertraulich|anvertraut|nicht weiter(sagen|erzählen)|niemand\w* (sagen|erzählen|wissen)|passwor|\bpin\b|gestorben|verstorben|beerdig|\btod\b|illness|\bsick\b|doctor|hospital|surgery|cancer|pregnan|medication|anxiety|salary|\bdebt|\bloan|bank account|broke up|break-?up|divorce|cheat(ed|ing) on|secret|confidential|password|funeral|\bdied\b)"#
        return s.lowercased().range(of: p, options: .regularExpression) != nil
    }

    // MARK: - Anknüpfen

    /// Der eine menschliche Impuls dieser Runde aus der gemeinsamen Geschichte – nur als letzter Rückfall in
    /// `Humanity.turnNote`. Was hier zurückkommt, gilt als erwähnt.
    static func impulse(for request: String) -> String? {
        guard Prefs.sharedMoments, MoodState.current.x > -0.1 else { return nil }
        let persona = Personas.activeID
        var list = moments(of: persona)
        guard let pick = choose(list, request: request, lastImpulse: d.object(forKey: "sharedImpulseAt") as? Date, now: Date()),
              let i = list.firstIndex(where: { $0.id == pick.moment.id }) else { return nil }
        list[i].mentioned = Date()
        store(list, of: persona)
        d.set(Date(), forKey: "sharedImpulseAt")
        return pick.note
    }

    struct Pick: Equatable { let moment: Moment; let note: String }

    /// Jahrestage höchstens einmal am Tag, ein Witz höchstens alle fünf Tage und jeder nur alle zwei Monate –
    /// nie bei Aufgaben oder ernsten Themen.
    nonisolated static func choose(_ list: [Moment], request: String, lastImpulse: Date?, now: Date, calendar: Calendar = .current) -> Pick? {
        guard !list.isEmpty, isLight(request) else { return nil }
        if let l = lastImpulse, calendar.isDate(l, inSameDayAs: now) { return nil }
        let tail = "Wenn es gerade natürlich passt, knüpf in einem kurzen Halbsatz daran an – nur dieses eine Mal, und dichte nichts dazu"
        for m in list where m.kind != .joke {
            if let l = m.mentioned, calendar.isDate(l, inSameDayAs: now) { continue }
            if let when = anniversary(of: m.at, now: now, calendar: calendar) {
                return Pick(moment: m, note: "Gemeinsame Geschichte (\(m.kind.label)): heute \(when): „\(m.text)“. \(tail)")
            }
        }
        if let l = lastImpulse, now.timeIntervalSince(l) < 5 * 86_400 { return nil }
        let words = keywords(request)
        let fitting = list.filter { m in
            m.kind == .joke && now.timeIntervalSince(m.at) > 86_400
                && (m.mentioned.map { now.timeIntervalSince($0) > 60 * 86_400 } ?? true)
                && !keywords(m.text).isDisjoint(with: words)
        }
        return fitting.max { keywords($0.text).intersection(words).count < keywords($1.text).intersection(words).count }
            .map { Pick(moment: $0, note: "Gemeinsame Geschichte (\($0.kind.label)): „\($0.text)“. \(tail)") }
    }

    /// „genau vor einem Jahr“ / „vor drei Monaten“ – nil, wenn heute kein solcher Tag ist.
    nonisolated static func anniversary(of date: Date, now: Date, calendar: Calendar = .current) -> String? {
        let words = ["einem", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn"]
        func same(_ c: Calendar.Component, _ n: Int) -> Bool {
            calendar.date(byAdding: c, value: n, to: date).map { calendar.isDate($0, inSameDayAs: now) } ?? false
        }
        for y in 1...10 where same(.year, y) { return "genau vor \(words[y - 1]) \(y == 1 ? "Jahr" : "Jahren")" }
        for m in [1, 3, 6] where same(.month, m) { return "genau vor \(words[m - 1]) \(m == 1 ? "Monat" : "Monaten")" }
        return nil
    }

    /// Fragt der Nutzer selbst nach früher („Weißt du noch …?“), bekommt das Modell die passenden Einträge – oder den Hinweis, dass es keine gibt.
    static func recallNote(for request: String) -> String? {
        guard Prefs.sharedMoments, asksToRecall(request) else { return nil }
        return recall(moments(), request: request)
    }

    nonisolated static func asksToRecall(_ s: String) -> Bool {
        s.lowercased().range(of: #"\b(weißt du noch|weisst du noch|erinnerst du dich (noch )?(an|daran|wie|als)|unser(e|en|em)? (alter |alten )?(insider|witz|geschichte|jahrestag)|was haben wir (schon )?(alles )?(zusammen )?(erlebt|geschafft)|do you remember (when|how|our)|remember when)\b"#, options: .regularExpression) != nil
    }

    nonisolated static func recall(_ list: [Moment], request: String) -> String {
        let none = "Gemeinsame Geschichte: Dazu ist nichts gespeichert. Steht es auch nicht im Gespräch, sag ehrlich, dass du es nicht mehr weißt – erfinde keine Erinnerung"
        guard !list.isEmpty else { return none }
        let words = keywords(request)
        let ranked = list.map { ($0, keywords($0.text).intersection(words).count) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
        let shown = ranked.isEmpty ? Array(list.suffix(5).reversed()) : Array(ranked.prefix(5))
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "d. MMMM yyyy"
        return "Gemeinsame Geschichte, gespeichert: " + shown.map { "„\($0.text)“ (\($0.kind.label), \(f.string(from: $0.at)))" }.joined(separator: "; ")
            + ". Nutze davon nur, was der Nutzer wirklich meint; passt nichts, sag ehrlich, dass du es nicht mehr weißt"
    }

    // MARK: - Tonlage der Anfrage

    /// Locker genug für eine beiläufige Bemerkung? Im Zweifel nein: Aufträge, Sachfragen und Ernstes bleiben ungestört.
    nonisolated static func isLight(_ request: String) -> Bool {
        let t = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 240, !isSensitive(t) else { return false }
        let serious = #"\b(traurig|schlecht|mies|furchtbar|schlimm|sorgen?|verzweifel\w*|weine?|überfordert|gestresst|wütend|sauer|notfall|hilfe|unfall|dringend|sad|awful|terrible|urgent|emergency|help)\b"#
        if t.range(of: serious, options: .regularExpression) != nil { return false }
        let smalltalk = #"^(hey\b.*|hallo\b.*|hi\b.*|moin\b.*|guten (morgen|tag|abend)\b.*|wie geht'?s\b.*|wie geht es dir\b.*|was (geht|machst du|gibt'?s neues)\b.*|na\b.*|how are you\b.*|what'?s up\b.*|good (morning|evening)\b.*)"#
        let task = #"\b(spiel\w*|öffne\w*|schließ\w*|stell\w*|erinner\w*|schick\w*|schreib\w*|such\w*|finde?|zeig\w*|lösch\w*|trag\w*|mach\w*|erstell\w*|buch\w*|ruf\w*|navigier\w*|bring\w*|weck\w*|start\w*|stopp?\w*|merk\w*|übersetz\w*|erklär\w*|rechne\w*|fass\w*|lies|lese|prüf\w*|check\w*|hilf\w*|timer|wecker|termine?|kalender|wetter|nachrichten|mails?|e-mails?|whatsapp|play|open|close|set|remind|send|write|search|find|show|delete|call|translate|explain|weather|calendar)\b"#
        if t.range(of: task, options: .regularExpression) != nil { return false }
        if t.range(of: smalltalk, options: .regularExpression) != nil { return true }
        // Sachfragen („Wer hat …“, „Wie viel …“) sind Aufgaben
        return t.range(of: #"^(wer|was|wann|wo|wohin|woher|wie|warum|wieso|welche\w*|kannst|könntest|gibt es|ist|sind|hat|who|what|when|where|why|how|which|can|could|is|are|does)\b"#,
                       options: .regularExpression) == nil
    }

    private nonisolated static let common: Set<String> = [
        "aber", "alle", "also", "auch", "beim", "dann", "dass", "dein", "deine", "denn", "dich", "diese", "dieser", "doch", "durch", "eine", "einen",
        "einer", "einfach", "etwas", "euch", "ganz", "gerade", "gestern", "habe", "haben", "hallo", "hast", "hatte", "heute", "hier", "immer", "jetzt",
        "kann", "kein", "keine", "machen", "mehr", "mein", "meine", "mich", "morgen", "nach", "nicht", "noch", "nutzer", "oder", "oskar", "schon",
        "sein", "seine", "sich", "sind", "über", "unser", "unsere", "viel", "vielleicht", "waren", "weil", "wenn", "werden", "wieder", "wird", "witz",
        "worden", "wurde", "zusammen", "that", "this", "with", "have", "from", "they", "what", "when", "were", "been", "just", "today", "user",
    ]

    /// Bedeutungstragende Wörter (ab vier Buchstaben, ohne Allerweltswörter).
    nonisolated static func keywords(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 && !common.contains($0) })
    }

    /// Anteil gemeinsamer Wörter am größeren der beiden Texte (0…1).
    nonisolated static func overlap(_ a: String, _ b: String) -> Double {
        let x = keywords(a), y = keywords(b)
        guard !x.isEmpty, !y.isEmpty else { return a.lowercased() == b.lowercased() ? 1 : 0 }
        return Double(x.intersection(y).count) / Double(max(x.count, y.count))
    }
}

extension Prefs {
    /// Gemeinsame Momente merken und selten daran anknüpfen. Aus: nichts wird gemerkt oder erwähnt, Vorhandenes bleibt bis zum Löschen.
    static var sharedMoments: Bool {
        get { UserDefaults.standard.object(forKey: "sharedMomentsOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sharedMomentsOn") }
    }
}
