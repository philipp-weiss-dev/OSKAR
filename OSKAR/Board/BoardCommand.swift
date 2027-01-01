import Foundation

/// Klare Sätze rund um die Tafel – sofort, ohne Modell. Alles Inhaltliche („erklär mir …“, „zeichne …“) schreibt das Modell.
enum BoardCommand: Equatable {
    case close, wipe, reopen, write(String)

    static func match(_ raw: String, open: Bool) -> BoardCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Wortwörtlich nur, was in Anführungszeichen steht: „schreib den Satz des Pythagoras an die Tafel“ meint die Formel
        if let m = text.firstMatch(of: /(?i)^(?:(?:hey |ok )?oskar[, ]+)?(?:bitte )?(?:schreib|schreibe|write)\b[^„“"»«]*[„“"»«]([^„“”"»«]{1,240})[“”"»«]\s*(?:bitte )?(?:mal )?(?:an die tafel|auf die tafel|in den schwarm|im schwarm|on the board|in the swarm)[ .!]*$/) {
            return .write(String(m.1))
        }
        var t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        t = t.replacingOccurrences(of: #"^(hey |ok(ay)? )?oskar[, ]+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[, ]+(bitte|please)$|^(bitte|please)[, ]+|\s+(bitte|mal|doch)(?=\s|$)"#, with: "", options: .regularExpression)
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        let board = "(die tafel|the board)"
        if open {
            if has(#"^((mach|räum|pack|tu|blend|nimm|klapp) \#(board) (weg|zu|aus)|(schließ|schließe|schliess|close|hide) \#(board)|tafel (weg|zu|aus)|weg damit|das kann weg)$"#) { return .close }
            if has(#"^((wisch|wische|putz|mach|clear|wipe) \#(board)( ab| sauber| leer| frei)?|tafel (wischen|abwischen|leer))$"#) { return .wipe }
        } else if has(#"^(zeig|öffne|hol|show)( mir| me)? \#(board)( (noch ?mal|wieder|zurück|again|noch ?mal an))?$"#) { return .reopen }
        return nil
    }

    /// Wünsche, für die das kleine lokale Modell nicht reicht: Es kennt die Tafel nicht.
    static func needsStrongModel(_ text: String) -> Bool {
        guard Prefs.swarmBoard else { return false }
        let t = text.lowercased()
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if has(#"\b(an der|an die|auf der|auf die) tafel\b|\b(im|in den|mit dem) schwarm\b|\bon the board\b"#) { return true }
        return has(#"\b(erklär\w*|zeig\w*|zeichne\w*|skizzier\w*|veranschaulich\w*|herleit\w*|leite\b.*\bher|explain|draw|sketch|derive)\b"#)
            && has(#"\b(mathe\w*|formel\w*|gleichung\w*|funktion\w*|ableit\w*|integral\w*|vektor\w*|matri\w*|bruch\w*|brüche|geometrie|dreieck\w*|pythagoras|parabel\w*|graph\w*|wurzel\w*|logarithm\w*|wahrscheinlichkeit\w*|statistik|physik\w*|chemi\w*|equation|function|derivative|triangle|physics|kurve\w*|skizze|diagramm)\b"#)
    }
}

/// Was das Modell über die Tafel weiß.
@MainActor
enum BoardGuide {
    static var prompt: String {
        guard Prefs.swarmBoard else { return "" }
        return #"""
        Tafel: Dein Partikelschwarm kann beim Reden schreiben und zeichnen wie an einer Tafel. Dafür setzt du Blöcke <tafel>…</tafel> mitten in deine Antwort, eine Anweisung je Zeile. \
        Sie werden nicht vorgelesen; der Schwarm schreibt sie genau in dem Moment, in dem deine Stimme dort ankommt. \
        Nutze sie, wenn du etwas erklärst, das man sehen sollte (Mathe, Physik, Chemie, Formeln, Rechenwege, Funktionen, Geometrie, Abläufe, Größenvergleiche), \
        oder wenn der Nutzer Tafel, Zeichnen, Aufschreiben oder den Schwarm verlangt. Bei kurzen Auskünften, Plaudern und ausgeführten Aktionen nie. \
        So geht gutes Erklären: Schritt für Schritt, je Schritt ein kleiner Block von ein bis drei Zeilen und direkt danach ein bis zwei gesprochene Sätze dazu – nie alles in einem Block. \
        Der Block steht immer VOR dem Satz, der ihn erklärt. Eine Erklärung mit Tafel darf länger sein als deine üblichen Antworten. \
        An die Tafel kommt nur das Knappe: Formeln, Stichworte, Skizzen, keine ganzen Absätze und nichts, was die Formel darunter schon zeigt oder du nur ansagst. Sprich Formeln in Worten aus („a Quadrat plus b Quadrat“), LaTeX steht nur im Block. \
        Rechne sorgfältig, was dransteht, muss stimmen. Zum Anfassen und Ausprobieren baust du stattdessen ein Werk, zum Erklären nimmst du die Tafel.
        Nutze die ganze Breite: Zusammengehöriges nebeneinander statt alles untereinander, Gegenüberstellungen links und rechts, eine Nebenrechnung oder Skizze neben ihren Text. \
        Untereinander gehört, was aufeinander folgt, etwa Umformungen einer Gleichung.
        Aufbau einer Zeile: befehl [farbe] [#name] [links|rechts|neben] [gestrichelt|gefüllt|doppelt]: inhalt. Der Platz fehlt meistens, dann teilt die Tafel sinnvoll auf. links und rechts sind Spalten für Gegenüberstellungen, Folgendes schreibt dort weiter; \
        neben setzt es rechts neben das Vorige in dieselbe Zeile (z. B. formel: A = … und danach formel neben: B = …). Farben: weiss gelb orange rot rosa violett blau tuerkis gruen, sparsam und immer mit derselben Bedeutung. Befehle:
        titel: Überschrift, genau eine je Thema, nie für einzelne Schritte („Eintrag 1,1“, „Ergebnis“) · text: Stichwort, Formeln darin in $…$ · formel: LaTeX, Teile färben mit \textcolor{gelb}{x} · neu (alles wegwischen, für den nächsten Gedanken) · weg (Tafel schließen)
        graph: x^2-2; -3..3; f(x) (Funktion; Bereich; Name) · dazu: 2x-1 (weitere Kurve) · punkt: 1; Text (auf der Kurve) oder punkt: 1 2; Text · tangente: 1 · fläche: 0..2
        gitter: 3x3x3; Na+ gelb klein; Cl- gruen (Kristallgitter: Teilchen wechseln sich ab, immer vollständig, mit Legende; 5x4 ist flach, 3x3x3 räumlich) – für regelmäßige Anordnungen immer das, nie einzelne Kreise
        bild (leeres Blatt, x 0 bis 100 nach rechts, y 0 bis 60 nach OBEN), danach kreis #a: x y radius; Name · linie: #a #b; Name oder linie: x1 y1 x2 y2; Name · pfeil: #a #b; Name oder mit Zahlen · \
        vieleck: x1 y1 x2 y2 x3 y3; A; B; C (Namen der Ecken) · winkel: Scheitel-x y, Punkt1-x y, Punkt2-x y; α · bogen: x y radius startgrad endgrad · wort #c: x y; Text
        Mehrere Teilbilder (Comic, vorher/nachher, Schritte): je Teilbild bild: kurze Überschrift, das ergibt einen Rahmen mit Überschrift und eigenem leeren Blatt (wieder x 0 bis 100, y 0 bis 60); danach seine Formen oder ein gitter. Die Tafel ordnet sie selbst an. \
        Zeichne nie selbst Rahmen und nie mehrere Bilder auf ein Blatt. Höchstens sechs Teilbilder mit je höchstens acht Formen.
        Beim Zeichnen: Die Farbe steht vor dem Doppelpunkt (kreis gelb #a: 20 30 6; Na+), nie im Namen. Verbinde Benanntes mit #Namen statt mit Zahlen, dann sitzen Linien genau (doppelt = Doppelbindung, z. B. linie doppelt: #c #o). Namen sind kurz und rücken von selbst an freie Stellen. \
        Zeichne vollständig, alles wovon du sprichst, mit Abstand zwischen den Formen, Kreise ab Radius 5. Zusammengehörige Formen kommen in denselben Block. Was zur Zeichnung gehört (Ladungen wie δ+, Kräfte, Bezeichnungen), schreibst du als wort hinein (wort: #a; δ+ steht neben #a), nie als text oder formel daneben.
        balken: Mo 3; Di 5; Mi 2 · ablauf: Sonne -> Pflanze -> Zucker · markiere #name (gelber Rahmen um eine benannte Zeile) · lösche #name
        Verlangt der Nutzer etwas „an der Tafel“, auch einen Comic, zeichnest du es hier und legst kein Werk und keine Datei an.
        Beispiel: Schauen wir uns die Ableitung an. <tafel>
        titel: Ableitung
        graph: x^2; -2..3; f(x)
        </tafel> Das ist die Normalparabel. <tafel>
        tangente gelb: 1
        </tafel> Bei eins legen wir eine Tangente an. Wie steil ist sie? <tafel>
        formel #a: f'(x) = 2x
        </tafel> Die Ableitung von x Quadrat ist zwei x, also ist die Steigung hier genau zwei.
        """#.replacingOccurrences(of: "\\\n", with: "")
    }

    /// Steht noch etwas an der Tafel, weiß das Modell, worauf sich „der zweite Schritt“ bezieht.
    static var context: String? {
        guard Prefs.swarmBoard, SwarmBoard.shared.isOpen else { return nil }
        let now = SwarmBoard.shared.readable
        return "[Kontext: Deine Tafel ist offen. Es steht daran: \(now.isEmpty ? "nichts" : now.suffix(14).joined(separator: " | ").prefix(900).description). Gehört die Anfrage dazu, mach dort weiter; bei einem neuen Thema beginne mit „neu“, braucht es keine Tafel mehr, schreib <tafel>weg</tafel>.]"
    }
}
