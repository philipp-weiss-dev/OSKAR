import Foundation

/// Ordnungszahlen: „5.“ wird je nach Stelle „Fünftens“ (Aufzählung), „fünfte/fünften/fünfter“ (im Satz) oder bleibt
/// eine normale Zahl am Satzende („Das macht 5.“). Endungen richten sich nach Artikel, Präposition und bekannten Nomen.
enum Ordinals {

    // MARK: Zahlwörter

    private static func cardinal(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        f.locale = Locale(identifier: "de_DE")
        // NumberFormatter setzt weiche Trennstriche – die würden manche Stimmen als Pause lesen
        let word = (f.string(from: NSNumber(value: n)) ?? "\(n)").replacingOccurrences(of: "\u{00AD}", with: "")
        return word.hasPrefix("einhundert") ? String(word.dropFirst(3)) : word
    }

    /// Stamm ohne Endung: 1 → „erst“, 3 → „dritt“, 21 → „einundzwanzigst“, 101 → „hunderterst“.
    static func stem(_ n: Int) -> String {
        let rest = n % 100
        let special = [1: "erst", 3: "dritt", 7: "siebt", 8: "acht"]
        if let s = special[rest] { return (n > 100 ? cardinal(n - rest) : "") + s }
        return cardinal(n) + ((1...19).contains(rest) ? "t" : "st")
    }

    // MARK: Nomen und Begleiter

    private enum Gender { case masculine, feminine, neuter }

    private static let months: Set<String> = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august",
                                              "september", "oktober", "november", "dezember"]
    private static let masculine: Set<String> = ["platz", "stock", "tag", "weltkrieg", "advent", "versuch", "teil", "schritt",
        "punkt", "rang", "akt", "monat", "absatz", "abschnitt", "gang", "grund", "fc", "fsv", "sc", "sieg", "geburtstag"]
    private static let feminine: Set<String> = ["liga", "klasse", "etage", "runde", "woche", "stunde", "halbzeit", "auflage",
        "staffel", "folge", "generation", "reihe", "stufe", "minute", "person", "ausgabe", "aufgabe", "frage", "position", "mannschaft"]
    private static let neuter: Set<String> = ["jahrhundert", "jahrtausend", "kapitel", "mal", "semester", "quartal", "viertel",
        "drittel", "stockwerk", "jahr", "halbjahr", "türchen", "gebot", "spiel", "level", "kind", "buch", "album"]

    private static func gender(_ noun: String) -> Gender? {
        let w = noun.lowercased()
        if months.contains(w) || masculine.contains(w) { return .masculine }
        if feminine.contains(w) { return .feminine }
        if neuter.contains(w) { return .neuter }
        if ["weltkrieg", "geburtstag", "feiertag", "spieltag", "hochzeitstag"].contains(where: w.hasSuffix) { return .masculine }
        if w.hasSuffix("liga") { return .feminine }
        if ["geschoss", "jahrhundert", "lebensjahr", "schuljahr"].contains(where: w.hasSuffix) { return .neuter }
        return nil
    }

    private static let prepositions: Set<String> = ["in", "an", "auf", "mit", "von", "zu", "bei", "nach", "seit", "aus", "vor",
        "unter", "über", "während", "wegen", "trotz", "ab", "bis", "zwischen", "neben", "hinter", "außer", "innerhalb"]
    /// Danach endet die Ordnungszahl immer auf „-n“.
    private static let withN: Set<String> = ["am", "im", "vom", "zum", "zur", "beim", "den", "dem", "des",
        "jeden", "jedem", "diesen", "diesem", "jenen", "jenem"]
    private static let withE: Set<String> = ["die", "das", "ins", "ans", "aufs", "fürs", "jede", "jedes", "diese", "dieses"]
    private static let derLike: Set<String> = ["der", "jeder", "dieser"]
    private static let possessives = ["ein", "kein", "mein", "dein", "sein", "ihr", "unser", "euer", "eur"]

    /// Davor benannte Nummern bleiben Grundzahlen: „Punkt 1.“, „Seite 5.“, „Gleis 7.“
    private static let numbered: Set<String> = ["punkt", "seite", "nummer", "nr", "gleis", "kapitel", "schritt", "regel", "zimmer", "raum",
        "version", "platz", "position", "stufe", "level", "aufgabe", "frage", "teil", "folge", "staffel", "tor", "artikel", "paragraf",
        "linie", "kanal", "option", "variante", "phase", "klasse", "runde", "tag", "woche", "uhr"]

    /// Wörter, mit denen nach einer Zahl am Satzende ein neuer Satz beginnt („Nimm die 5. Danach …“).
    private static let starters: Set<String> = ["Danach", "Dann", "Das", "Der", "Die", "Den", "Dem", "Dazu", "Es", "Ich", "Du", "Er", "Sie",
        "Wir", "Ihr", "Und", "Aber", "Oder", "Also", "Außerdem", "Dabei", "Damit", "Darum", "Deshalb", "Doch", "Ein", "Eine", "Wenn",
        "Was", "Wie", "Wo", "Wer", "Wann", "Soll", "Sollen", "Möchtest", "Willst", "Brauchst", "Hast", "Ist", "Sind", "In", "Im",
        "Am", "An", "Auf", "Bei", "Mit", "Nach", "Vor", "Von", "Zum", "Für", "Heute", "Morgen", "Gestern", "Jetzt", "Hier", "Da",
        "Noch", "Nur", "So", "Ja", "Nein", "Okay", "Sonst", "Übrigens", "Mein", "Dein", "Mehr", "Alles", "Passt"]

    /// Endung nach dem, was davor steht; nil = kein Begleiter, der etwas aussagt.
    private static func ending(before words: [String], noun: Gender?) -> String? {
        guard let w = words.last?.lowercased() else { return nil }
        let previous = words.dropLast().last?.lowercased() ?? ""
        if withN.contains(w) { return "en" }
        if withE.contains(w) { return "e" }
        if derLike.contains(w) { return noun == .feminine || prepositions.contains(previous) ? "en" : "e" }
        for p in possessives where w.hasPrefix(p) {
            switch w.dropFirst(p.count) {
            case "": return noun == .feminine ? "e" : noun == .neuter ? "es" : "er"
            case "e": return "e"
            case "en", "em", "er", "es": return "en"
            default: continue
            }
        }
        return nil
    }

    // MARK: Erkennen

    private static let marker = try! NSRegularExpression(pattern: #"(?<![\p{L}\d.,:/])(\d{1,3})([.)])(?=\s|$|[,;:!?)“"]|\s?[–-]\s?\d)"#)

    private struct Hit {
        let range: NSRange      // Zahl samt Punkt
        let spoken: String
        let endsSentence: Bool
        let list: Bool
    }

    private static func words(_ s: String) -> [String] {
        s.split { !$0.isLetter }.map(String.init)
    }

    private static func hits(_ s: String) -> [Hit] {
        let ns = s as NSString
        let matches = marker.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [] }
        let numbers = Set(matches.compactMap { Int(ns.substring(with: $0.range(at: 1))) })
        var out: [Hit] = []
        /// Endung der vorigen Zahl, für „am 5. und 6. Januar“.
        var carried: (ending: String, end: Int)?

        for m in matches {
            guard let n = Int(ns.substring(with: m.range(at: 1))), n > 0 else { continue }
            let bracket = ns.substring(with: m.range(at: 2)) == ")"
            let end = m.range.location + m.range.length
            let line = ns.lineRange(for: NSRange(location: m.range.location, length: 0))
            let before = ns.substring(with: NSRange(location: line.location, length: m.range.location - line.location))
                .replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)   // Emotions-Tags
            let after = ns.substring(with: NSRange(location: end, length: line.location + line.length - end))
            let clean = before.trimmingCharacters(in: CharacterSet(charactersIn: " \t*_#>-•+"))
            let next = after.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n*_„“\"`"))
            let nextWord = String(next.prefix { $0.isLetter })
            let noun = gender(nextWord)
            let month = months.contains(nextWord.lowercased())

            func add(_ spoken: String, endsSentence: Bool = false, list: Bool = false) {
                out.append(Hit(range: m.range, spoken: spoken, endsSentence: endsSentence, list: list))
            }
            func addList() { add(stem(n).prefix(1).uppercased() + stem(n).dropFirst() + "ens", list: true) }

            if bracket {
                if clean.isEmpty, !next.isEmpty { addList() }
                continue
            }

            let atStart = clean.isEmpty
            // Nur der laufende Satzteil zählt als Begleiter
            let tail = clean.last.map { $0.isLetter } == true ? words(clean) : []
            if let w = tail.last, w.first?.isUppercase == true, numbered.contains(w.lowercased()) { carried = nil; continue }
            let gap = carried.map { ns.substring(with: NSRange(location: $0.end, length: m.range.location - $0.end)).trimmingCharacters(in: .whitespaces) }
            let linked = gap.map { [",", "und", "oder", "bis", "-", "–", "bzw.", "auf", "zum", "bis zum", "auf den"].contains($0) } ?? false

            var form: String?
            if linked, let c = carried {
                form = ending(before: tail, noun: noun) ?? c.ending
            } else if let e = ending(before: tail, noun: noun) {
                form = e
            } else if noun != nil {
                let lastWord = tail.last ?? ""
                let dativeDay = month && clean.range(of: #"(?i)\b(am|vom|zum|bis|ab|seit|nach|vor)\s+\p{L}+,$"#, options: .regularExpression) != nil
                if dativeDay || (month && prepositions.contains(lastWord.lowercased()))
                    || (lastWord.hasSuffix("en") && lastWord.first?.isLowercase == true) {
                    form = "en"     // „ab 5. Januar“, „am Montag, 5. Januar“, „den ganzen 2. Tag“
                } else {
                    form = noun == .feminine ? "e" : noun == .neuter ? "es" : "er"
                }
            }

            // „1.–3. Platz“, „1., 2. und 3. Platz“: Endung steht erst hinter der letzten Zahl
            let chain = after.range(of: #"^\s?(?:[,–-]|und|oder|bis)\s?\d{1,3}\."#, options: .regularExpression) != nil
            let punctuation = next.isEmpty || next.first.map { ".!?".contains($0) } == true
            let newSentence = starters.contains(nextWord)

            if let f = form {
                let determiner = tail.last?.lowercased() ?? ""
                // „Nimm die 5.“ / „Es sind seine 5.“ am Satzende ist die Zahl, „heute ist der 5.“ das Datum
                if punctuation || newSentence, !linked, !withN.contains(determiner), !derLike.contains(determiner) { carried = nil; continue }
                add(stem(n) + f, endsSentence: punctuation || newSentence)
                carried = (f, end)
                continue
            }
            carried = nil
            if punctuation { continue }
            if chain {
                let f = after.range(of: #"\d\.\s+(?:\#(months.joined(separator: "|")))\b"#, options: [.regularExpression, .caseInsensitive]) != nil ? "er" : "e"
                add(stem(n) + f); carried = (f, end)
                continue
            }
            let neighbour = numbers.contains(n - 1) || numbers.contains(n + 1)
            if atStart {
                addList()
            } else if let c = clean.last, ".!?:;,(".contains(c), nextWord.first?.isUppercase == true || neighbour {
                // Aufzählung im Fließtext: „Drei Dinge: 1. Milch, 2. Eier“ – nur mit Nachbarn oder ab 1
                if neighbour || (n == 1 && c != ",") { addList() }
            } else if neighbour, ["und", "oder"].contains(tail.last?.lowercased() ?? ""), nextWord.first?.isUppercase == true {
                addList()
            } else if nextWord.first?.isLowercase == true, clean.last?.isLetter == true {
                add(stem(n) + "er")      // „er wurde 5. und …“
            }
        }
        return out
    }

    // MARK: Anwenden

    /// „5. Milch“ → „Fünftens, Milch“, „im 2. Stock“ → „im zweiten Stock“, „am 5.“ → „am fünften.“
    static func expand(_ text: String) -> String {
        // Abgekürzte Monate: „5. Jan.“ → „5. Januar“
        var s = text
        for (short, long) in [("Jan", "Januar"), ("Feb", "Februar"), ("Mär", "März"), ("Apr", "April"), ("Jun", "Juni"), ("Jul", "Juli"),
                              ("Aug", "August"), ("Sept?", "September"), ("Okt", "Oktober"), ("Nov", "November"), ("Dez", "Dezember")] {
            s = s.replacingOccurrences(of: #"(?<=\d\.)\s?\#(short)\b\.?"#, with: " " + long, options: .regularExpression)
        }
        let found = hits(s)
        guard !found.isEmpty else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for h in found {
            out += ns.substring(with: NSRange(location: last, length: h.range.location - last)) + h.spoken
            last = h.range.location + h.range.length
            let following = last < ns.length ? ns.substring(from: last) : ""
            if h.list {
                out += ","
            } else if h.endsSentence, !following.hasPrefix("!"), !following.hasPrefix("?"), !following.hasPrefix(".") {
                out += "."
            } else if let r = following.range(of: #"^\s?[–-]\s?(?=\d)"#, options: .regularExpression) {
                out += " bis "
                last += following[r].utf16.count
            }
        }
        return out + ns.substring(from: last)
    }

    /// Ist dieser Punkt hinter einer Zahl KEIN Satzende? nil = noch nicht zu entscheiden, das nächste Wort fehlt (Streaming).
    static func continues(_ text: Substring, dot: String.Index, finished: Bool) -> Bool? {
        guard text[dot] == ".", dot > text.startIndex, text[text.index(before: dot)].isNumber else { return false }
        let after = text[text.index(after: dot)...]
        let line = after.prefix { $0 != "\n" }
        let next = line.drop { $0.isWhitespace || "*_„“\"`".contains($0) }
        if line.endIndex == text.endIndex, !finished, !next.contains(where: { $0.isWhitespace }) { return nil }
        let position = text[..<dot].utf16.count
        return hits(String(text[..<line.endIndex])).contains { $0.range.location + $0.range.length == position + 1 && !$0.endsSentence }
    }
}
