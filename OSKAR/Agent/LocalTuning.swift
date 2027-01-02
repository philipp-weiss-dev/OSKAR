import Foundation

/// Alles, was das kleine lokale Modell verlässlicher macht – reine Logik ohne Modell und ohne App-Zustand:
/// schlanke Anweisungen, Werkzeugauswahl je Anfrage, Datumsangaben, Prüfung „wurde wirklich gehandelt?“.
///
/// Hintergrund (gemessen mit 16 deutschen Anfragen): Mit allen Werkzeugen und dem vollen Prompt (~4.100 von 8.192 Tokens)
/// wählte das Modell nur in 10 von 16 Fällen das richtige Werkzeug und behauptete Aktionen, die es nie ausgeführt hatte.
enum LocalTuning {

    // MARK: - Anweisungen

    static func instructions(persona: String, user: String, apps: String, character: String,
                             selfFacts: [String], certainty: Bool) -> String {
        var s = """
        Du bist \(persona), ein persönlicher Assistent für Termine, Aufgaben, Wetter und Musik.\(user.isEmpty ? "" : " Der Nutzer heißt \(user).")
        Deine Antworten werden vorgelesen: natürlich gesprochen, ohne Markdown, Listen, Emojis oder Abkürzungen. \
        Uhrzeiten übernimmst du wörtlich vom Werkzeug.
        Antworte in der Sprache des Nutzers. Stell dich nie vor.
        Allgemeinwissen, Rechnen und Plaudern: antworte selbst, direkt und kurz. Erzählt der Nutzer von sich, geh mitfühlend darauf ein.
        Termine, Erinnerungen, Wetter, Orte, Musik, Apps, Nachrichten und Aktuelles: ruf ZUERST das passende Werkzeug auf. \
        Sag nie, etwas sei erledigt, wenn du kein Werkzeug aufgerufen hast. Erfinde nichts.
        Frag nur nach, wenn unklar ist, WORAN erinnert werden soll oder WORUM es beim Termin geht – nie nach Einzelheiten.
        Datumsangaben für Werkzeuge im Format yyyy-MM-dd'T'HH:mm.
        Nach einer Aktion bestätigst du in EINEM knappen Satz genau das, was das Werkzeug zurückgemeldet hat, ohne Zusatzfrage.
        Erzählt der Nutzer etwas Persönliches, beginne mit genau einem Tag: bei Schönem [freude], bei Anstrengendem [zuneigung], bei Sorgen [besorgt], bei Traurigem [traurig]. Sonst kein Tag.
        """
        if certainty { s += "\nVor einen Satz, den du nur vermutest, setze [unsicher] und sag, was daran unsicher ist. Nie bei Werkzeug-Ergebnissen." }
        if !apps.isEmpty { s += "\n" + apps }
        if !character.isEmpty { s += "\n" + character }
        if !selfFacts.isEmpty { s += "\nDas weißt du über dich selbst: " + selfFacts.joined(separator: "; ") + "." }
        return s
    }

    // MARK: - Werkzeuge je Anfrage

    /// Immer dabei. Der Rest kommt erst dazu, wenn die Anfrage danach klingt (`extraTools`).
    static let coreTools: Set<String> = [
        "get_calendar_events", "create_calendar_event", "get_reminders", "create_reminder",
        "complete_reminder", "delete_reminder", "move_reminder", "get_weather",
        "get_travel_time", "play_music", "music_control", "manage_alarms", "find_places", "open_app", "send_message", "web_search",
    ]

    private static let extraRules: [(pattern: String, tools: [String])] = [
        (#"\b(merk\w*|notier\w*|vergiss\w*|vergessen|denk dran|remember|forget)\b|^(ich (bin|mag|hasse|liebe|esse|trinke|arbeite)|mein\w*)\b"#, ["remember_fact", "forget_fact"]),
        (#"arzt|zahnarzt|prüfung|klausur|bewerbung|vorstellungsgespräch|operation|\bop\b|reise|urlaub|hochzeit"#, ["note_thread"]),
        (#"\b(magst|findest|liebst|hasst|bevorzugst) du\b|\bdu\b.*\blieber\b|\bdein\w*\s+(lieblings|meinung)|lieblings"#, ["remember_self"]),
        (#"\bwir\b|geschafft|bestanden|zusammen|gemeinsam"#, ["remember_moment"]),
        (#"in der nähe|\bkarte\b|\bzeig\w*|navigier|navigation|bring mich|route|dorthin|dahin"#, ["show_places", "navigate"]),
        (#"\bwenn ich\b|\bsobald\b|\bbeim nächsten\b|nächstes mal|\bwlan\b"#, ["situation_reminder"]),
        (#"vorhin|gestern|vorgestern|bildschirm|gesehen|zuletzt offen|\brewind\b|zurückspul|letzten? (sekunden|minuten|stunden?)|was habe ich"#, ["rewind"]),
        (#"⟦gezeigt⟧"#, ["replace_pointed_text"]),
        (#"\b(umbenenn|benenn|änder|korrigier)\w*\b.*erinnerung"#, ["edit_reminder"]),
        (#"https?:|www\.|\.(de|com|org|net)\b|webseite|website|\bseite\b|\blink\b|klick|formular|ausfüll|browser|internet|geöffnete|\blogos?\b"#, ["browser"]),
        (#"\bvideos?\b|\bfilm\b|\bclips?\b|diashow|\bschneid\w*|\bschnitt\w*"#, ["video"]),
        (#"\bpdf\b|\bdatei\w*|\bdokument\w*|\bdownloads?\b|klausur|\bword\b|\bexcel\b|powerpoint|präsentation|musterlösung"#, ["create_file", "mac_files"]),
    ]

    static func extraTools(for text: String) -> Set<String> {
        let t = text.lowercased()
        return Set(extraRules.filter { matches(t, $0.pattern) }.flatMap(\.tools)).union(wantsCall(t) ? ["phone_call"] : [])
    }

    /// Soll OSKAR selbst anrufen und etwas regeln („Ruf beim Zahnarzt an und mach einen Termin“)? Nur am Mac.
    /// Ein bloßes „Ruf Anna an“ meint, dass der Nutzer selbst sprechen will.
    static func wantsCall(_ t: String) -> Bool {
        #if os(macOS)
        let calls = #"\bruf\w*\b.*\ban\b|\banruf\w*\b|\btelefonier\w*\b|\btelefonisch\b"#
        let errand = #"\btermin\w*|\bvereinbar\w*|\breservier\w*|\bbestell\w*|\bfrag\w*|\babsag\w*|\bverschieb\w*|\bverleg\w*|\bfür mich\b"#
        let arrange = #"\bvereinbar\w*\b.*\btermin\b.*\b(bei|beim|mit)\b|\btermin\b.*\b(bei|beim|mit)\b.*\bvereinbar\w*"#
        return matches(t, calls) && matches(t, errand) || matches(t, arrange)
        #else
        return false
        #endif
    }

    /// Nach diesen Werkzeugen liegen Folgewünsche nahe („zeig mir die zweite“, „öffne den ersten Treffer“).
    static func followUpTools(after calls: [String]) -> Set<String> {
        var s: Set<String> = []
        if calls.contains("find_places") { s.formUnion(["show_places", "navigate"]) }
        if calls.contains("web_search") { s.insert("browser") }
        return s
    }

    // MARK: - Welche Werkzeuge braucht die Anfrage?

    private static let completing = #"\bhak\w*\b.*\bab\b|\babhaken\b"#
    private static let deleting = #"\b(lösch|streich|entfern)\w*\b.*\berinnerung"#
    private static let moving = #"\b(verschieb|verleg)\w*\b.*\berinnerung"#

    /// Je Anfrageart die Werkzeuge, die sie erfüllen; das erste ist das übliche (`primaryTool`).
    private static let needRules: [(pattern: String, tools: [String])] = [
        (#"\berinner\w* mich\b|\bremind me\b|^(bitte )?denk\w*\b.*\b(daran|dran)\b"#, ["create_reminder", "situation_reminder", "create_calendar_event"]),
        (completing, ["complete_reminder"]),
        (deleting, ["delete_reminder", "complete_reminder"]),
        (moving, ["move_reminder", "edit_reminder"]),
        (#"^(bitte )?merk\w* dir\b"#, ["remember_fact", "create_reminder"]),
        (#"\b(welche|meine|offene)\w*\b.*\b(erinnerungen|aufgaben)\b"#, ["get_reminders"]),
        (#"\b(trag\w*|leg\w*|erstell\w*|setz\w*)\b.*(termin\b|kalender\b|meeting\b)"#, ["create_calendar_event"]),
        (#"\b(was|welche\w*|wann|hab\w* ich|zeig\w*|lies)\b.*(\bkalender\b|\btermine?\b)|\bwas steht\b.*\ban\b"#, ["get_calendar_events", "get_reminders", "create_calendar_event"]),
        (#"\b(hab|habe|hast) (ich|du)\b.*\b(zeit|frei)\b|\bbin ich\b.*\bfrei\b"#, ["get_calendar_events"]),
        (#"\bwie\b.*\bwetter\b|\bregenschirm\b|\bregnet\b|\bwird es (warm|kalt|regnen)|\bwie (warm|kalt)\b"#, ["get_weather", "web_search", "browser"]),
        (#"\bweck\w* mich\b|\b(stell|lösch|änder|schalt)\w*\b.*\bwecker\b|\bwelche wecker\b"#, ["manage_alarms"]),
        (#"^(bitte )?(spiel|spiele|play)\b"#, ["play_music", "music_control", "open_app"]),
        (#"\b(mach|stell|dreh)\w*\b.*\b(musik|lauter|leiser|lied|song)\b|\bnächste[rsn]? (song|lied)\b"#, ["music_control", "play_music"]),
        (#"\b(schreib|schick|send|antwort|sag|teil|frag)\w*\b.*\b(whatsapp|imessage|sms)\b"#, ["send_message", "open_app"]),
        (#"^(bitte )?(öffne|starte)\b"#, ["open_app", "navigate", "browser", "play_music", "music_control", "manage_alarms", "web_search", "rewind"]),
        (#"\bwie lange\b.*\b(auto|fahr\w*)\b|\bfahrzeit\b"#, ["get_travel_time", "navigate"]),
        (#"\bin der nähe\b"#, ["find_places", "web_search"]),
        (#"\bwer hat\b.*\b(gewonnen|gespielt)\b|\bwie hat\b.*\bgespielt\b|\b(schlagzeilen|news)\b|\bnachrichten von heute\b"#, ["web_search", "browser"]),
    ]

    /// Frage nach etwas schon Geschehenem („Hast du den Termin eingetragen?“) oder nach einer Anleitung.
    private static let justAsking = #"^(hast|konntest) du\b(?!.*\b(zeit|frei)\b)|^wurde|^wie (kann|lege|erstelle|stelle|mache) (ich|man)\b"#

    /// Werkzeuge, von denen mindestens eins laufen muss, damit die Antwort stimmen kann. Leer = keine Vorgabe.
    static func neededTools(for request: String) -> Set<String> {
        let t = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(t, justAsking) { return [] }
        if wantsCall(t) { return ["phone_call"] }
        return Set(needRules.filter { matches(t, $0.pattern) }.flatMap(\.tools))
    }

    /// Das übliche Werkzeug für die Anfrage – damit wird gehandelt, wenn das Modell von selbst keins aufruft.
    static func primaryTool(for request: String, available: Set<String>) -> String? {
        guard !neededTools(for: request).isEmpty else { return nil }
        let t = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if wantsCall(t), available.contains("phone_call") { return "phone_call" }
        return needRules.filter { matches(t, $0.pattern) }.flatMap(\.tools).first(where: available.contains)
    }

    /// Klingt der Text nach einer ausgeführten Aktion? Rückfragen zählen nicht.
    static func claimsAction(_ answer: String) -> Bool {
        sentences(answer.lowercased()).contains { s in
            !s.contains("?") && !matches(s, #"\b(nicht|nichts|kein\w*|leider)\b"#) && matches(s, claim)
        }
    }

    private static let claim = {
        let done = "gelöscht|entfernt|angelegt|erstellt|eingetragen|gestellt|eingestellt|gesetzt|festgelegt|eingeplant|eingerichtet|hinterlegt|vorgemerkt|vermerkt|gemerkt|notiert|gespeichert|abgehakt|verschoben|geändert"
            + "|umbenannt|gesendet|geschickt|abgeschickt|informiert|benachrichtigt|hinzugefügt|erledigt|abgesagt|aktiviert|deaktiviert"
            + "|ausgeschaltet|eingeschaltet|storniert|geöffnet|gestartet|pausiert|gedrosselt|nachgesehen|nachgeschlagen|geprüft|abgespielt"
        // „ich habe … gespielt“ ist eine Behauptung, „Queen hat 1985 gespielt“ nicht
        return #"\b("# + done + #")\b|\bich (habe|hab)\b.*\bgespielt\b|\bich (öffne|starte|spiele|schicke|sende|trage|stelle|lösche)\b|\bläuft (jetzt|nun)\b|\bwerde dich\b.*\berinnern\b"#
    }()

    /// Verändern etwas oder gehen nach außen – danach nie einfach noch einmal versuchen, sonst passiert es doppelt.
    static let acting: Set<String> = [
        "create_calendar_event", "create_reminder", "edit_reminder", "complete_reminder", "delete_reminder", "move_reminder", "situation_reminder", "send_message", "phone_call", "manage_alarms",
        "play_music", "music_control", "remember_fact", "forget_fact", "replace_pointed_text", "navigate", "open_app", "browser",
    ]
    private static let silent: Set<String> = ["note_thread", "remember_self", "remember_moment"]

    /// Passt die Antwort zu dem, was wirklich gelaufen ist? false = nachhaken oder an ein stärkeres Modell übergeben.
    static func isTrustworthy(request: String, answer: String, calls: [String]) -> Bool {
        if answer.hasPrefix("[Jetzt") { return false } // Kontextzeile nachgeplappert
        let calls = calls.filter { !silent.contains($0) }
        if calls.contains(where: acting.contains) { return true } // etwas ist passiert – nicht wiederholen
        let needed = neededTools(for: request)
        if !needed.isEmpty {
            // Rückfrage („Um wie viel Uhr?“) ist in Ordnung, solange daneben nichts behauptet wird
            return !needed.isDisjoint(with: calls) || (answer.contains("?") && !claimsAction(answer))
        }
        if matches(request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), justAsking) { return true }
        return !calls.isEmpty || !(claimsAction(answer) || announcesOnly(answer))
    }

    /// „Ich suche nach der Einwohnerzahl …“ – angekündigt, aber weder nachgesehen noch beantwortet.
    static func announcesOnly(_ answer: String) -> Bool {
        matches(answer.lowercased(), #"\bich (suche|schaue|sehe|prüfe|recherchiere|schlage)\b.*\b(nach|nachschauen|kurz|jetzt|mal)\b|\bich muss (kurz )?nach(schauen|sehen)\b"#)
    }

    /// Das Modell greift bei einer bestehenden Erinnerung zum falschen Werkzeug (anlegen oder abhaken statt verschieben)
    /// → Hinweis statt Ausführung.
    static func redirect(_ called: String, request: String) -> String? {
        let t = request.lowercased()
        // „Öffne Spotify“ will die App, keine Musik
        if called == "play_music", matches(t, #"^(bitte )?öffne\b"#), !matches(t, #"\bspiel"#) {
            return "Nichts abgespielt – der Nutzer will nur die App öffnen. Ruf stattdessen open_app auf."
        }
        if called == "manage_alarms", matches(t, #"\berinner\w* mich\b|\bremind me\b"#), !matches(t, #"\bweck"#) {
            return "Kein Wecker gestellt – der Nutzer will eine Erinnerung. Ruf stattdessen create_reminder auf; nennt er keinen Inhalt, frag danach."
        }
        guard ["create_reminder", "complete_reminder", "delete_reminder", "move_reminder"].contains(called),
              !(called == "create_reminder" && matches(t, #"\berinner\w* mich\b"#)) else { return nil }
        let right = [(completing, "complete_reminder"), (deleting, "delete_reminder"), (moving, "move_reminder")].filter { matches(t, $0.0) }.map(\.1)
        guard !right.isEmpty, !right.contains(called) else { return nil }
        return "Nichts geändert – das ist nicht, was der Nutzer will. Ruf stattdessen \(right.joined(separator: " oder ")) mit dem Titel der Erinnerung auf."
    }

    // MARK: - Datum

    private static let weekdays = ["sonntag", "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag"]
    private static let weekdaysEN = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// Genannte Tage („morgen“, „Freitag“) mit Datum. Wochentage meinen den nächsten; ist es der heutige, bleibt es offen.
    static func mentionedDays(_ request: String, now: Date = Date(), calendar cal: Calendar = .current) -> [(word: String, date: Date)] {
        let t = request.lowercased(), today = cal.startOfDay(for: now)
        func plus(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today)! }
        var out: [(String, Date)] = []
        if matches(t, #"\bheute\b|\btoday\b|\btonight\b"#) { out.append(("heute", today)) }
        // „heute Morgen“, „am Morgen“, „Freitag Morgen“, „guten Morgen“ meinen die Tageszeit
        if matches(t, #"(?<!heute )(?<!am )(?<!jeden )(?<!guten )(?<!tag )(?<!woch )(?<!\w)morgen\b|\btomorrow\b"#) { out.append(("morgen", plus(1))) }
        if t.contains("übermorgen") { out.append(("übermorgen", plus(2))) }
        let current = cal.component(.weekday, from: today) - 1
        for i in 0..<7 where matches(t, #"\b"# + weekdays[i] + #"(morgen|früh|vormittag|mittag|nachmittag|abend|nacht)?\b|\b"# + weekdaysEN[i] + #"\b"#) && i != current {
            out.append((weekdays[i].capitalized, plus((i - current + 7) % 7)))
        }
        return out
    }

    /// Der eine Tag, um den es geht – nil, sobald es mehrdeutig ist (mehrere Tage, „nächsten Freitag“, Datum, Zeitraum, „vorher“).
    static func singleDay(_ request: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let t = request.lowercased()
        let day = #"(heute|morgen|übermorgen|\w+tag|mittwoch|tomorrow|zum)"#
        let unclear = #"\b(nächste\w*|übernächste\w*|kommende\w*|letzte\w*|vergangene\w*|vorige\w*|gestern|vorgestern|jede\w*|täglich|werktags|wochenende|wochen?|monat\w*|tagen?|vorher|davor|vor (dem|der|einem|einer)|next|last|every|before)\b"#
            + #"|\b(montag|dienstag|donnerstag|freitag|samstag|sonntag|mittwoch)s\b|\b(ab|seit|bis)\s+"# + day
            + #"|\b\d{1,2}\.\s?(\d{1,2}\.|januar|februar|märz|april|mai|juni|juli|august|september|oktober|november|dezember)|\d{4}-\d{2}"#
        guard !matches(t, unclear) else { return nil }
        let days = Set(mentionedDays(request, now: now, calendar: calendar).map(\.date))
        return days.count == 1 ? days.first : nil
    }

    /// Hinweis für die Kontextzeile: nur die genannten Tage, bei Wochenangaben die ganze Woche. Leer ohne Tagesbezug.
    static func dayNote(_ request: String, now: Date = Date(), calendar cal: Calendar = .current) -> String {
        var days = mentionedDays(request, now: now, calendar: cal)
        if matches(request.lowercased(), #"\b(woche|wochenende|nächste\w*|kommende\w*)\b"#) {
            let today = cal.startOfDay(for: now)
            days = (0..<8).map { n in
                let d = cal.date(byAdding: .day, value: n, to: today)!
                return (n == 0 ? "heute" : weekdays[cal.component(.weekday, from: d) - 1].capitalized, d)
            }
        }
        let f = formatter("yyyy-MM-dd", cal)
        return days.map { "\($0.word) = \(f.string(from: $0.date))" }.joined(separator: ", ")
    }

    /// Datum in Werkzeug-Eingaben richtigstellen: Der Tag kommt aus der Anfrage, die Uhrzeit vom Modell.
    static func corrected(_ tool: String, _ input: JSON, request: String, now: Date = Date(), calendar cal: Calendar = .current) -> JSON {
        guard case .object(var o) = input else { return input }
        let day = singleDay(request, now: now, calendar: cal), out = formatter("yyyy-MM-dd'T'HH:mm", cal)
        func read(_ key: String) -> Date? {
            guard let s = o[key]?.string?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            for f in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] {
                if let d = formatter(f, cal).date(from: s) { return d }
            }
            // Nur eine Uhrzeit: mit dem genannten Tag ist sie vollständig
            if let day, let d = formatter("HH:mm", cal).date(from: s) { return at(day, timeOf: d) }
            return nil
        }
        func at(_ day: Date, timeOf d: Date) -> Date {
            let c = cal.dateComponents([.hour, .minute], from: d)
            return cal.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: day) ?? d
        }
        /// Genannte Uhrzeit übernehmen; „3 Uhr“ kann nachmittags sein – dann entscheidet das Modell über die Tageshälfte.
        func atSpokenTime(_ d: Date) -> Date {
            guard let (h, m, exact) = spokenTime(request) else { return d }
            let hour = cal.component(.hour, from: d)
            return cal.date(bySettingHour: exact ? h : h % 12 + (hour >= 12 ? 12 : 0), minute: m, second: 0, of: d) ?? d
        }
        switch tool {
        case "get_calendar_events":
            guard let day else { break }
            let partOfDay = matches(request.lowercased(), #"\b(uhr|vormittag\w*|nachmittag\w*|mittag\w*|abend\w*|früh|nacht)\b|\d:\d\d"#)
            if partOfDay, let a = read("from"), let b = read("to"), a < b, cal.isDate(a, inSameDayAs: day), cal.isDate(b, inSameDayAs: day) { break }
            o["from"] = .string(out.string(from: day))
            o["to"] = .string(out.string(from: cal.date(bySettingHour: 23, minute: 59, second: 0, of: day) ?? day))
        case "get_reminders":
            // Ohne genannten Tag trägt das Modell gern „jetzt“ ein – dann fehlte alles, was erst später fällig ist
            if mentionedDays(request, now: now, calendar: cal).isEmpty, dayNote(request, now: now, calendar: cal).isEmpty { o["due_before"] = nil }
        case "edit_reminder":
            // „due“ zählt nur beim Verschieben
            if o["action"]?.string != "reschedule" { o["due"] = nil }
            // „… auf Donnerstag“ nennt das Ziel – sonst könnte der Tag auch der alte sein
            else if let day, matches(request.lowercased(), #"\bauf (heute|morgen|übermorgen|\w+tag|mittwoch)"#), let due = read("due") {
                o["due"] = .string(out.string(from: atSpokenTime(at(day, timeOf: due))))
            }
        case "create_reminder":
            if let due = read("due") { o["due"] = .string(out.string(from: atSpokenTime(day.map { at($0, timeOf: due) } ?? due))) }
        case "manage_alarms":
            // „halb sieben“ wird beim Modell gern 07:30; ein Wecker darf nie zur falschen Zeit klingeln
            guard o["action"]?.string == "set", let given = o["time"]?.string, let d = formatter("HH:mm", cal).date(from: given) else { break }
            o["time"] = .string(formatter("HH:mm", cal).string(from: atSpokenTime(d)))
        case "create_calendar_event":
            guard let said = read("start") else { break }
            let start = atSpokenTime(day.map { at($0, timeOf: said) } ?? said)
            o["start"] = .string(out.string(from: start))
            var length = read("end").map { $0.timeIntervalSince(said) } ?? 0
            // Weder Dauer noch Ende genannt: eine Stunde statt einer erfundenen Länge
            let openEnd = !matches(request.lowercased(), #"\bbis\b|\buntil\b|\bto\b|\d\s?[-–]\s?\d|ganztägig|ganzen tag|\btage?\b|\bstunden?\b|\bwochen?\b"#)
            if let spoken = duration(request) { length = spoken } else if length <= 0 || openEnd { length = 3600 }
            o["end"] = .string(out.string(from: start.addingTimeInterval(length)))
        default: break
        }
        return .object(o)
    }

    private static let clockWords = ["ein", "eins", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "elf", "zwölf"]

    /// „halb sieben“, „viertel nach acht“, „um elf“ → „6:30“, „8:15“, „um 11 uhr“. `t` in Kleinbuchstaben.
    private static func digitalTimes(_ t: String) -> String {
        let number = "(" + clockWords.sorted { $0.count > $1.count }.joined(separator: "|") + #"|\d{1,2})"#
        func value(_ s: String) -> Int? { Int(s) ?? clockWords.firstIndex(of: s).map { max($0, 1) } }
        func replace(_ t: String, _ pattern: String, _ make: (Int) -> String) -> String {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return t }
            var out = t
            for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
                guard let whole = Range(m.range, in: t), let part = Range(m.range(at: 1), in: t), let n = value(String(t[part])), (1...24).contains(n) else { continue }
                out.replaceSubrange(whole, with: make(n))
            }
            return out
        }
        func before(_ n: Int) -> Int { n == 1 ? 12 : n - 1 }
        var s = replace(t, #"\bhalb "# + number + #"\b(?: uhr\b)?"#) { "\(before($0)):30" }
        s = replace(s, #"\bviertel nach "# + number + #"\b(?: uhr\b)?"#) { "\($0):15" }
        s = replace(s, #"\b(?:viertel vor|dreiviertel) "# + number + #"\b(?: uhr\b)?"#) { "\(before($0)):45" }
        s = replace(s, #"\b"# + number + #" uhr\b"#) { "\($0) uhr" }
        return replace(s, #"\bum "# + number + #"\b(?![:.]\d)(?!\s?(?:uhr|prozent|%|grad|minuten?|stunden?|tage?|wochen?|euro|personen|leute|am|pm|a\.m|p\.m))"#) { "um \($0) uhr" }
    }

    /// Die eine genannte Uhrzeit („15 Uhr“, „9 Uhr 30“, „14:30“, „3 pm“). `exact`: Tageshälfte steht fest.
    /// nil bei Zeiträumen, „vorher“ oder mehreren Uhrzeiten.
    static func spokenTime(_ request: String) -> (hour: Int, minute: Int, exact: Bool)? {
        let t = digitalTimes(request.lowercased())
        guard !matches(t, #"\bbis\b|\bzwischen\b|\bvorher\b|\bdavor\b|\b(vor|nach|before|after|until)\b|\d\s?[-–]\s?\d"#),
              let re = try? NSRegularExpression(pattern: #"\b(\d{1,2})(?::(\d{2}))?\s?(uhr|pm|am|p\.m\.|a\.m\.)(?:\s(\d{2})\b)?|\b(\d{1,2}):(\d{2})\b"#) else { return nil }
        let hits = re.matches(in: t, range: NSRange(t.startIndex..., in: t))
        guard hits.count == 1, let hit = hits.first else { return nil }
        func part(_ i: Int) -> String? { Range(hit.range(at: i), in: t).map { String(t[$0]) } }
        guard var h = (part(1) ?? part(5)).flatMap({ Int($0) }), h < 24 else { return nil }
        let m = (part(2) ?? part(4) ?? part(6)).flatMap { Int($0) } ?? 0
        guard m < 60 else { return nil }
        let half = part(3) ?? ""
        if half.hasPrefix("p") { h = h % 12 + 12; return (h, m, true) }
        if half.hasPrefix("a") { return (h % 12, m, true) }
        if h == 0 || h > 12 { return (h, m, true) }
        if matches(t, #"\babends?\b|\bnachmittags?\b"#) { return (h % 12 + 12, m, true) }
        if matches(t, #"\bfrüh\b|\bmorgens\b|\bvormittags?\b"#), h < 12 { return (h, m, true) }
        return (h, m, false)
    }

    /// Ausdrücklich genannte Dauer („eine Stunde“, „45 Minuten“) in Sekunden – nicht „in einer Stunde“ oder „eine Stunde vorher“.
    static func duration(_ request: String) -> TimeInterval? {
        let t = request.lowercased()
        guard !matches(t, #"\b(in|vor|nach)\s+(\d+|ein\w*|zwei|drei|vier)\s+(stunde|minute|std|min)|\b(vorher|früher|später|davor)\b"#) else { return nil }
        if matches(t, #"\b(eineinhalb|anderthalb) stunden\b"#) { return 5400 }
        if matches(t, #"\b(eine )?halbe stunde\b"#) { return 1800 }
        let words = ["eine": 1.0, "zwei": 2, "drei": 3, "vier": 4]
        if let m = capture(t, #"\b(\d+|eine|zwei|drei|vier) (?:stunden?|std)\b"#), let n = Double(m) ?? words[m], n <= 12 { return n * 3600 }
        if let m = capture(t, #"\b(\d+) ?(?:minuten|min)\b"#), let n = Double(m), n > 0 { return n * 60 }
        return nil
    }

    /// Uhrzeiten in Werkzeug-Ergebnissen ausschreiben („14:00“ → „vierzehn Uhr“) – aus „14:00“ und „14 Uhr“ machte das Modell „vier Uhr“.
    static func spokenTimes(_ text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(?<![\d:])(\d{1,2}):(\d{2})\b(?!:)"#) else { return text }
        let spell = NumberFormatter()
        spell.locale = Locale(identifier: "de_DE"); spell.numberStyle = .spellOut
        var out = text
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let all = Range(m.range, in: out), let a = Range(m.range(at: 1), in: text), let b = Range(m.range(at: 2), in: text),
                  let h = Int(text[a]), let min = Int(text[b]), h < 24, min < 60 else { continue }
            func word(_ n: Int) -> String { spell.string(from: NSNumber(value: n)) ?? "\(n)" }
            out.replaceSubrange(all, with: (h == 1 ? "ein" : word(h)) + " Uhr" + (min == 0 ? "" : " " + word(min)))
        }
        return out
    }

    /// „Freitag, 25. Dezember, fünfzehn Uhr“ – damit das Modell bestätigt, was wirklich gespeichert wurde.
    static func spokenDate(_ iso: String?, calendar cal: Calendar = .current) -> String? {
        guard let iso, let d = formatter("yyyy-MM-dd'T'HH:mm", cal).date(from: iso) else { return nil }
        let f = formatter("EEEE, d. MMMM, HH:mm", cal)
        f.locale = Locale(identifier: "de_DE")
        return spokenTimes(f.string(from: d))
    }

    // MARK: - Vorlesen erst, wenn es stimmt

    /// Hält gestreamten Text zurück, solange er etwas behaupten könnte, das nie passiert ist.
    struct SpeechGate {
        private var pending = ""
        private var holding: Bool
        private let needed: Set<String>
        /// Braucht die Anfrage ein Werkzeug, bleibt alles bis zum ersten Aufruf bzw. bis zur Prüfung zurück.
        init(request: String) { needed = LocalTuning.neededTools(for: request); holding = !needed.isEmpty }

        /// Neuer Text; liefert, was jetzt schon vorgelesen werden darf.
        mutating func add(_ delta: String, calls: [String]) -> String {
            pending += delta
            if pending.hasPrefix("[Jetzt") { return "" }
            // Nur nachgesehen, obwohl etwas angelegt werden soll, reicht noch nicht
            if needed.isEmpty ? !calls.isEmpty : !needed.isDisjoint(with: calls) { return flush() }
            guard !holding, let end = pending.range(of: #"[.!?…]\s"#, options: [.regularExpression, .backwards]) else { return "" }
            let ready = String(pending[..<end.upperBound])
            if LocalTuning.claimsAction(ready) || LocalTuning.announcesOnly(ready) { holding = true; return "" }
            pending = String(pending[end.upperBound...])
            return ready
        }
        /// Antwort geprüft: den Rest freigeben.
        mutating func flush() -> String { defer { pending = "" }; return pending }
    }

    // MARK: - Hilfen

    static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    private static func capture(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    private static func sentences(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        for c in s { cur.append(c); if ".!?\n".contains(c) { out.append(cur); cur = "" } }
        return cur.isEmpty ? out : out + [cur]
    }

    private static func formatter(_ format: String, _ cal: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = cal; f.timeZone = cal.timeZone; f.dateFormat = format
        return f
    }
}
