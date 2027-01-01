import Foundation

/// Klare Sätze rund um Werke – ohne Umweg über das Gesprächsmodell, damit es sofort losgeht.
/// Alles, was nicht eindeutig ist oder erst Angaben braucht (Termine, Wetter …), geht ans Modell mit dem Werkzeug `creation`.
enum CreationCommand: Equatable {
    case make(String), open(String), start(String), close, undo, redo, bigger, smaller, list

    /// `open`: Ist gerade ein Werk zu sehen? Nur dann gelten „mach zu“, „größer“, „rückgängig“.
    static func match(_ raw: String, open isOpen: Bool, titles: [String]) -> CreationCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        t = t.replacingOccurrences(of: #"^(hey |ok(ay)? )?oskar[, ]+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[, ]+(bitte|please)$|^(bitte|please)[, ]+|\s+(bitte|mal|wieder|doch)(?=\s)"#, with: "", options: .regularExpression)
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }

        if isOpen {
            let it = #"(das|es|die app|das werk|das fenster|die karte|it|this|that)"#
            if has(#"^((mach|klapp|räum|pack|tu|blend) \#(it) (zu|weg|aus|ein)|(schließ|schliess|schließe|beende) \#(it)|weg damit|fertig damit|close( \#(it))?|schließen|dismiss( \#(it))?)$"#) { return .close }
            if has(#"^((mach|nimm) (\#(it) )?(das )?(rückgängig|zurück)|rückgängig|zurück zur (vorigen|letzten|alten) (version|fassung)|undo( \#(it))?)$"#) { return .undo }
            if has(#"^(wiederholen|wiederherstellen|redo( \#(it))?|zurück zur neue(re)?n (version|fassung)|doch die neue(re)? (version|fassung))$"#) { return .redo }
            if has(#"^((mach|zeig) \#(it) (viel |etwas |noch )?(größer|groß|im vollbild)|größer|vollbild|(make \#(it) )?(bigger|larger|full ?screen))$"#) { return .bigger }
            if has(#"^((mach|zeig) \#(it) (viel |etwas |noch )?(kleiner|klein)|kleiner|(make \#(it) )?smaller)$"#) { return .smaller }
        }
        if has(#"^(zeig|öffne|show|open)( mir| me)? (all |alle )?(deine|meine|die|my|your) (werke|mini-?apps|creations)$"#) { return .list }

        // „Öffne die Urlaubskasse“ – nur, wenn es ein Werk genau dieses Namens gibt
        if let r = t.range(of: #"^(öffne|zeig|zeige|hol|starte|open|show)( mir| me)?( die| den| das| meine?n?| my| the)? "#, options: .regularExpression) {
            let name = plain(String(t[r.upperBound...]).replacingOccurrences(of: #"^(app|mini-?app|werk) | (app|mini-?app|her|auf|an)$"#, with: "", options: .regularExpression))
            if name.count >= 3, let hit = titles.first(where: { plain($0) == name }) { return t.hasPrefix("starte") ? .start(hit) : .open(hit) }
        }

        // Ausdrücklicher Bauauftrag
        let thing = #"(mini-?app|app|web-?app|tool|artefakt|artifact|dashboard|(\p{L}+-?)?(rechner|tracker|planer|zähler|simulator|simulation|diagramm|quiz|trainer|calculator|planner|counter|timer-app|kasse|liste zum abhaken|checkliste|checklist)|spiel|game|visualisierung|visuali[sz]ation)"#
        let build = #"^(kannst du |könntest du |can you |could you |ich (hätte|möchte|brauche|will) |i (want|need) )?(\S+ ){0,3}?(bau|baue|bauen|bastel|bastle|basteln|erstell|erstelle|erstellen|entwirf|entwickel|entwickle|programmier|programmiere|programmieren|generier|generiere|build|create|make|mach|mache)( mir| uns| me| us)?( daraus| damit)? (ein|eine|einen|a|an|ne|nen|'ne|'nen) (\S+ ){0,5}?"#
        let want = #"^(ich (hätte gern|möchte|brauche|will)|i (want|need)) (ein|eine|einen|a|an) (\S+ ){0,4}?"#
        let could = #"^(kannst|könntest|würdest) du (mir |uns )?(ein|eine|einen) (\S+ ){0,4}?"#
        // „… an der Tafel“, „… im Schwarm“: Das zeichnet er selbst, dafür braucht es kein Werk
        if Prefs.swarmBoard, has(#"\btafel\b|\b(im|in den|mit dem) schwarm\b"#), !has(#"\bapp\b"#) { return nil }
        guard has(build + thing + #"\b"#) || has(could + thing + #"\b.*\b(bauen|basteln|erstellen|programmieren|entwickeln|entwerfen|machen)\b"#) || has(want + #"(mini-?app|web-?app)\b"#) else { return nil }
        // Starten statt bauen („mach ein Spiel an“), fremde Programme, oder Angaben aus Kalender & Co. nötig → Modell
        if has(#"\b(an|auf|aus|zu)$"#) && !has(#"\b(um|zum|damit|mit)\b"#) { return nil }
        if has(#"^\S+( mir)? (ein|eine|einen|a|an) (\S+ )?(erinnerung|notiz|termin|nachricht|mail|wecker|reminder|note)\b"#) { return nil }
        if has(#"\b(mein|meine|meinen|meiner|meinem|my|unsere\w*)\b.*\b(termin\w*|kalender|erinnerung\w*|mails?|notizen|nachrichten|wecker|calendar|events?|reminders?|notes)\b|\b(wetter|weather|aktuelle\w*|heutige\w*|xcode|notion|excel|numbers|word|powerpoint|keynote)\b"#) { return nil }
        return .make(text)
    }

    private static func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Was gestartet werden soll („… und starte eine Atemübung“ → „eine atemübung“). nil = nichts.
    /// Die Spracherkennung macht aus „starte eine …“ gern „stoppte eine …“: Etwas Unbestimmtes kann man nicht anhalten, gemeint ist starten.
    static func startWish(_ text: String) -> (what: String, misheard: Bool)? {
        let t = text.lowercased()
        func tail(_ p: String) -> String? {
            guard let r = t.range(of: p, options: .regularExpression) else { return nil }
            let rest = t[r.upperBound...]
            let end = rest.range(of: #"[,.;!?]|\s(und|dann|and|then)\s"#, options: .regularExpression)?.lowerBound ?? rest.endIndex
            let what = rest[..<end].trimmingCharacters(in: .whitespaces)
            return what.count >= 3 ? what : nil
        }
        // „Wann startet …?“, „ich startete …“ sind keine Aufträge
        if let w = tail(#"\b(starte?|beginne?|leg los mit|fang an mit|begin|launch)( mir| uns| mal| bitte| doch| jetzt| wieder| mit| me)*\s"#) { return (w, false) }
        if let w = tail(#"\b(kannst|könntest|würdest|can|could) (du|you)( mir| bitte| mal)*\s(?=.*\b(starten|beginnen|start)\b)"#) { return (w, false) }
        if let w = tail(#"\b(stoppte|stopte|stoppe?|startete)( mir| uns| mal| bitte)*\s(?=(eine?|einen|ne|nen)\s)"#) { return (w, true) }
        return nil
    }

    /// Soll etwas eingetragen, abgehakt oder notiert werden?
    static func wantsEntry(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.range(of: #"\b(trag|trage|tragen|eintragen|einzutragen|eintrag|füg|füge|hinzufügen|notier\w*|erfass\w*|vermerk\w*|hak|hake|abhaken|streich\w*|setz|setze|log|enter|record|add|check off|tick)\b"#, options: .regularExpression) != nil
            && t.range(of: #"\b(kalender\w*|termin\w*|erinnerung\w*|wecker|timer|notiz\w*|mail|calendar|reminders?|alarm|feld|knopf|button|spalte|diagramm|funktion)\b"#, options: .regularExpression) == nil
    }

    /// Gespeicherte Werke, um die es gehen könnte („atemübung“ ↔ „Atemrad“).
    @MainActor static func related(_ what: String) -> [Creation] { CreationStore.shared.related(to: what) }

    /// Braucht die Anfrage das Werkzeug `creation`, das nur die großen Modelle haben?
    @MainActor static func needsStrongModel(_ text: String, open: Bool) -> Bool {
        let t = text.lowercased()
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if has(#"\b(mini-?app|artefakt|artifact|visualisier\w*|visuali[sz]e\w*|dashboard)\b"#) { return true }
        if has(#"\b(bau|bastel|erstell|entwirf|programmier|build|create)\w*\b.*\b(app|tool|übersicht|diagramm|tracker|planer|rechner|chart|overview)\b"#) { return true }
        if open, wantsEntry(text) { return true }
        if let s = startWish(text), !related(s.what).isEmpty { return true }
        return open && has(#"\b(mach|änder\w*|füg\w*|ergänz\w*|bau\w*|entfern\w*|lösch\w*|verschieb\w*|färb\w*|sortier\w*|zeig\w*|statt\w*|lieber|make|add|change|remove|move|sort|instead)\b"#)
            && !has(#"\b(musik|lied|song|wecker|timer|licht|lauter|leiser|music|alarm)\b"#)
    }
}

/// Werkzeug `creation` und die Direktbefehle laufen beide hier hindurch.
@MainActor
enum CreationTool {
    static let description = "Baut dir unbekannte Oberflächen selbst: ein „Werk“, das aus dem Schwarm heraus mitten in OSKAR erscheint – "
        + "Bild zum Anfassen (Vergleich, Diagramm, Zeitachse, Simulation) oder Mini-App, die sich etwas merkt (Kostenteiler, Lernplaner, Checkliste, Tracker). "
        + "make: neu bauen, wenn der Nutzer das möchte oder Sehen klar mehr hilft als Hören; einfache Fragen beantwortest du weiter mit Worten. "
        + "Brauchst du dafür Angaben (Termine, Wetter, Recherche), hol sie zuerst mit den anderen Werkzeugen und gib sie in facts mit – das Werk selbst hat weder Internet noch Zugriff auf Kalender & Co. "
        + "change: das gerade offene Werk umbauen („mach die Balken blau“, „füg ein Feld für Trinkgeld hinzu“). Nur für Aussehen und Funktionen, NIE um Einträge oder Daten hineinzubringen. "
        + "enter: im Werk etwas eintragen, abhaken, einstellen oder drücken, genau wie der Nutzer es täte. steps nennt die Nummern der Bedienelemente aus dem Kontext bzw. aus open/read: erst die Felder füllen, dann den Knopf. "
        + "Nenne nur Nummern, die du gesehen hast. Löschen oder zurücksetzen nur auf ausdrücklichen Wunsch. read: Inhalt und Bedienelemente des offenen Werks lesen (auch für Fragen wie „wie viel habe ich heute?“). "
        + "Soll etwas eingetragen werden und dir fehlt ein Wert (z. B. Kalorien), such ihn und trag ihn in derselben Antwort ein. Gibt es mehrere Werte, nimm den naheliegendsten; frag nicht zurück und bitte den Nutzer nie, es selbst einzutragen. Sag danach kurz, was du eingetragen hast und dass der Wert geschätzt ist, falls er es ist. "
        + "start: ein Werk öffnen (name) und gleich loslaufen lassen, etwa Übung, Timer, Quiz oder Spiel – ein einziger Aufruf genügt, er drückt den Startknopf und prüft, ob es läuft. stop: das Laufende im offenen Werk anhalten. "
        + "„Starte/mach eine Atemübung“ heißt start, nie nur open. Gibt es kein passendes Werk, bau eins mit make. Behaupte nur, dass etwas läuft oder beendet ist, wenn das Ergebnis es sagt. "
        + "Nie, um Videos oder Fotos zu schneiden: Ein Werk kommt nicht an Dateien heran, das macht das Werkzeug video. "
        + "open: gespeichertes Werk zeigen. close, undo, redo, list. Löschen geht nur in der Liste „Werke“. Bauen dauert etwas; schreib nie Code in deine Antwort."

    static func context(for request: String) async -> String? {
        let s = CreationStage.shared
        let start = CreationCommand.startWish(request)
        guard s.isOpen, let c = s.current else {
            if let start, !CreationStore.shared.all.isEmpty {
                let near = CreationCommand.related(start.what).map { "„\($0.title)“" }
                // Ohne passendes Werk und ohne Verhörer geht es um etwas anderes (App, Timer, Musik)
                if !near.isEmpty || start.misheard {
                    return "[Kontext: Gerade ist kein Werk offen und es läuft keins. "
                        + (start.misheard ? "Die Spracherkennung hat „starte“ sehr wahrscheinlich als „stoppte“ verstanden: Gemeint ist STARTE \(start.what). Es gibt nichts zu stoppen oder zu schließen. " : "")
                        + (near.isEmpty ? "Gespeicherte Werke: \(CreationStore.shared.all.prefix(15).map(\.title).joined(separator: ", ")). Passt eines, creation start mit name; sonst bau es mit creation make."
                            : "Dazu passt das gespeicherte Werk \(near.joined(separator: " oder ")): creation start mit diesem name öffnet und startet es in einem Schritt.") + "]"
                }
            }
            // Nichts offen, aber etwas soll eingetragen werden: Er soll wissen, welche Werke es gibt
            guard CreationCommand.wantsEntry(request), !CreationStore.shared.all.isEmpty else { return nil }
            return "[Kontext: Gespeicherte Werke des Nutzers: \(CreationStore.shared.all.prefix(15).map(\.title).joined(separator: ", ")). Gehört der Eintrag in eines davon, erst creation open, dann enter.]"
        }
        return "[Kontext: Auf dem Bildschirm ist gerade OSKARs Werk „\(c.title)“ offen. Aussehen oder Funktion ändern: creation change. Etwas eintragen, abhaken, einstellen: creation enter mit den Nummern hier. Starten oder anhalten: creation start bzw. stop."
            + (await s.describe().map { "\n" + $0 } ?? "") + "]"
    }

    /// Sollte etwas ins offene Werk, und es ist nicht geschehen? Dann weitermachen lassen, statt es dem Nutzer zu überlassen.
    static func forgotEntry(_ answer: String) -> Bool {
        if forgotStart != nil { return true }
        guard CreationStage.shared.phase == .shown, !entered, !ToolBox.declinedThisTurn, CreationCommand.wantsEntry(ToolBox.currentRequest) else { return false }
        // Gehörte der Eintrag woandershin (Kalender, Notiz, Mail …), ist alles gut
        let looking = ["creation", "browser", "web", "get_", "read", "search", "find", "weather", "news"]
        return !ToolBox.callsThisTurn.contains { call in !looking.contains { call.hasPrefix($0) } }
    }
    /// Ein passendes Werk sollte starten, wurde es aber nicht.
    private static var forgotStart: Creation? {
        guard !acted, !ToolBox.declinedThisTurn, let s = CreationCommand.startWish(ToolBox.currentRequest) else { return nil }
        // Timer und Wecker heißen oft wie ein Werk – dann ist es dort schon erledigt
        guard !ToolBox.callsThisTurn.contains(where: { $0.contains("timer") || $0.contains("alarm") || $0 == "open_app" }) else { return nil }
        return CreationCommand.related(s.what).first
    }
    static var forgotNote: String {
        if let c = forgotStart { return "[System: Der Nutzer wollte, dass etwas STARTET. Das ist noch nicht geschehen. Ruf jetzt creation start mit name „\(c.title)“ auf und sag danach in einem kurzen Satz, was läuft.]" }
        return entryNote
    }
    /// In dieser Anfrage wurde schon ein Werk gestartet, angehalten oder gebaut.
    static var acted = false
    private static let entryNote = "[System: Der Nutzer wollte, dass DU es ins offene Werk einträgst. Das ist noch nicht geschehen. Trag es jetzt mit creation enter ein (Nummern aus dem Kontext oder über read), mit dem Wert, den du gefunden hast oder am ehesten für richtig hältst. Nicht zurückfragen. Danach in einem Satz sagen, was drinsteht.]"
    /// In dieser Anfrage wurde schon etwas eingetragen.
    static var entered = false

    static func run(_ input: JSON) async -> ToolOutput {
        let stage = CreationStage.shared, store = CreationStore.shared
        let wish = input["wish"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", facts = input["facts"]?.string ?? ""
        func out(_ o: CreationStage.Outcome, built: Bool = false) -> ToolOutput {
            guard o.ok else { return o.text.hasPrefix("Fehler") ? .error(o.text) : .text(o.text) }
            return .text(built ? "Fertig, der Nutzer sieht es schon. Ruf creation dafür nicht noch einmal auf, auch wenn etwas offen ist – das entscheidet der Nutzer. Sag nur noch sinngemäß: \(o.text)" : o.text)
        }
        func started() async -> ToolOutput {
            let r = await stage.press(start: true)
            // Auch ohne Startknopf ist es jetzt offen; wie es weitergeht, steht im Text
            acted = true
            return r.ok ? .text(r.text) : .error(r.text)
        }
        switch input["action"]?.string ?? "" {
        case "make":
            guard !wish.isEmpty else { return .error("wish fehlt: Was soll gebaut werden?") }
            let r = await stage.build(wish, facts: facts)
            if r.ok { acted = true }
            // „Starte eine Atemübung“, und es gab noch keine: gebaut ist sie erst die halbe Miete
            if r.ok, CreationCommand.startWish(ToolBox.currentRequest) != nil {
                let run = await stage.press(start: true)
                return .text("Gebaut, der Nutzer sieht es schon. Nicht noch einmal bauen. \(r.text)\n\(run.text)")
            }
            return out(r, built: true)
        case "change":
            guard let c = stage.current, stage.phase == .shown else { return .error("Gerade ist kein Werk offen. Erst open mit dem Namen, oder make.") }
            guard !wish.isEmpty else { return .error("wish fehlt: Was soll anders werden?") }
            return out(await stage.build(wish, facts: facts, change: c), built: true)
        case "read":
            guard let now = await stage.describe() else { return .error("Gerade ist kein Werk offen. Erst open mit dem Namen.") }
            return .text(now)
        case "enter":
            guard stage.phase == .shown else { return .error("Gerade ist kein Werk offen. Erst open mit dem Namen.") }
            // Manche Modelle schicken die Liste als Text
            let steps = input["steps"]?.array ?? input["steps"]?.string.flatMap { try? JSON.parse(Data($0.utf8)).array } ?? []
            guard !steps.isEmpty else { return .error("steps fehlt, z. B. [{\"nr\":2,\"value\":\"Apfel\"},{\"nr\":4}]. " + (await stage.describe() ?? "")) }
            let r = await stage.use(steps)
            if r.ok { entered = true }
            return r.ok ? .text(r.text + "\nSteht das Gewünschte da, nicht noch einmal eintragen, sondern kurz antworten.") : .error(r.text)
        case "open":
            let name = input["name"]?.string ?? wish
            guard let c = store.named(name) else {
                return .error("Kein eindeutiges Werk „\(name)“. Vorhanden: " + (store.all.isEmpty ? "noch keine" : store.all.prefix(20).map(\.title).joined(separator: ", ")))
            }
            let r = await stage.open(c)
            guard r.ok else { return out(r) }
            // Wollte der Nutzer genau dieses gestartet haben, reicht Öffnen nicht
            if let s = CreationCommand.startWish(ToolBox.currentRequest), CreationCommand.related(s.what).contains(where: { $0.id == c.id }) { return await started() }
            return .text(r.text + (await stage.describe().map { "\n" + $0 } ?? ""))
        case "start":
            let name = input["name"]?.string ?? wish
            if !name.isEmpty || stage.phase != .shown {
                guard let c = store.named(name) ?? (name.isEmpty ? CreationCommand.startWish(ToolBox.currentRequest).flatMap { CreationCommand.related($0.what).first } : nil) else {
                    return .error("Kein eindeutiges Werk „\(name)“. Vorhanden: " + (store.all.isEmpty ? "noch keine" : store.all.prefix(20).map(\.title).joined(separator: ", ")) + ". Passt keines, bau es mit make.")
                }
                if stage.current?.id != c.id || stage.phase != .shown {
                    let r = await stage.open(c)
                    guard r.ok else { return out(r) }
                }
            }
            return await started()
        case "stop":
            guard stage.phase == .shown else { return .error("Es ist kein Werk offen, also läuft auch keins. Wollte der Nutzer etwas starten, nimm start.") }
            let r = await stage.press(start: false)
            if r.ok { acted = true }
            return r.ok ? .text(r.text) : .error(r.text)
        case "close":
            // Kein Häkchen für etwas, das nicht geschehen ist
            guard stage.isOpen else { return .error("Es war kein Werk offen, es wurde nichts geschlossen oder beendet. Wollte der Nutzer etwas starten, nimm start mit name.") }
            if let n = input["name"]?.string, !n.isEmpty, let c = store.named(n), let now = stage.current, c.id != now.id { return .error("„\(c.title)“ ist nicht offen, sondern „\(now.title)“. Es wurde nichts geschlossen.") }
            stage.close()
            return .text("Ist weg. Du findest es unter „Werke“ wieder.")
        case "undo": return out(await stage.undo())
        case "redo": return out(await stage.redo())
        case "list":
            return .text(store.all.isEmpty ? "Noch keine Werke." : "Werke: " + store.all.prefix(30).map(\.title).joined(separator: ", "))
        default: return .error("action muss make, change, enter, read, open, start, stop, close, undo, redo oder list sein.")
        }
    }
}
