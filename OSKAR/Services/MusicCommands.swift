import Foundation

/// Erkennt eindeutige Musikbefehle direkt („spiele …“, „pausiere“, „setze fort“, „nächster Song“) und führt sie
/// ohne Umweg über ein Sprachmodell aus – schneller und zuverlässiger. Unklare Wünsche („spiel was Fröhliches“)
/// gehen weiter an das Modell.
enum MusicCommand: Equatable {
    case play(String)
    case control(String) // pause, resume, next, previous

    static func match(_ raw: String) -> MusicCommand? {
        // Kommas bleiben zunächst stehen – sie trennen Songs in „spiele A, B und C“
        var t = raw.lowercased()
            .replacingOccurrences(of: "[.!?;:„“\"]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+,", with: ",", options: .regularExpression)
            .replacingOccurrences(of: "^\\s*((?:hey,? )?oskar|bitte|please),", with: "$1 ", options: .regularExpression)
            .replacingOccurrences(of: ",\\s*(bitte|mal|please|oskar|jetzt)?\\s*$", with: " $1", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        // Höflichkeiten und Anrede vorne/hinten entfernen
        for p in ["oskar ", "hey oskar ", "bitte ", "kannst du ", "könntest du ", "würdest du ", "mal ", "jetzt ", "please ", "can you "] where t.hasPrefix(p) {
            t.removeFirst(p.count)
        }
        for s in [" bitte", " mal", " please", " oskar", " jetzt"] where t.hasSuffix(s) { t.removeLast(s.count) }
        t = t.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }

        let flat = t.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        func full(_ pattern: String) -> Bool { flat.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
        let obj = "(?: (?:die|den|das) (?:musik|song|lied|titel|wiedergabe|spotify))?"

        if full("(?:pausier(?:e|en)?|pause|stopp?(?:e|en)?|halt(?:e)?\(obj) an|anhalten|stop the music|pause the music|pause music)\(obj)( mal)?")
            || full("(?:mach|schalte?)\(obj) (?:aus|pause)|(?:musik|song|lied|spotify) (?:pausieren|anhalten|stoppen|aus|stopp|pause)") {
            return .control("pause")
        }
        if full("(?:setz(?:e)?\(obj) fort|fortsetzen|weiter ?spielen|spiel(?:e)?\(obj) weiter|mach\(obj) weiter|(?:musik|song|lied|spotify) (?:fortsetzen|weiter|an)|weiter|resume|continue|resume the music|continue the music|play again)") {
            return .control("resume")
        }
        if full("(?:(?:nächste[rns]?|naechste[rns]?) (?:song|lied|titel|track)|überspring(?:e|en)?(?: (?:den|das|diesen|dieses) (?:song|lied|titel))?|skip(?: (?:this|the) (?:song|track))?|next(?: song| track)?)") {
            return .control("next")
        }
        if full("(?:(?:vorherige[rns]?|letzte[rns]?) (?:song|lied|titel|track)|previous(?: song| track)?)") {
            return .control("previous")
        }
        // „spiele <Song>“ / „play <song>“
        if let r = t.range(of: "^(?:spiel(?:e)?|play|starte?)(?: mir| me)?(?: (?:den song|das lied|den titel|the song))? (.+)$", options: .regularExpression) {
            var q = String(t[r]).replacingOccurrences(of: "^(?:spiel(?:e)?|play|starte?)(?: mir| me)?(?: (?:den song|das lied|den titel|the song))? ", with: "", options: .regularExpression)
            for p in ["bitte ", "mal ", "please "] where q.hasPrefix(p) { q.removeFirst(p.count) }
            for s in [" auf spotify", " on spotify", " in spotify", " ab", " an"] where q.hasSuffix(s) { q.removeLast(s.count) }
            q = q.replacingOccurrences(of: " (?:von|by) ", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            // Unklare Wünsche dem Modell überlassen („spiel was Fröhliches“, „spiel Musik zum Aufwachen“)
            let vague = ["was", "etwas", "irgendwas", "irgendein", "irgendeinen", "musik", "einen", "ein", "eine", "mal",
                         "passende", "passendes", "passenden", "something", "some", "music", "a", "weiter"]
            // Mehrere Songs („A und danach B“): jeder Teil muss ein klarer Songwunsch sein, sonst übernimmt das Modell
            // („… und danach was Ruhiges“, „… und dann mach das Licht aus“).
            let songs = SongList.split(q)
            guard !songs.isEmpty, songs.allSatisfy({ song in
                guard let first = song.split(whereSeparator: { $0 == " " || $0 == "," }).first else { return false }
                return !vague.contains(String(first)) && song.count >= 2
            }), !songs.dropFirst().contains(where: SongList.isOtherCommand) else { return nil }
            return .play(songs.joined(separator: "; "))
        }
        return nil
    }

    /// Ausführen; liefert `nil` bei Erfolg (dann kein Kommentar) oder eine Meldung bei Problemen.
    @MainActor
    func run() async -> String? {
        switch self {
        case .play(let q):
            let r = await SpotifyService.play(query: q)
            return r.hasPrefix("Spiele „") && !r.contains(SpotifyService.problemMark) ? nil : r
        case .control(let a):
            let r = await SpotifyService.control(a)
            return r == "Erledigt." ? nil : r
        }
    }
}

/// Zerlegt „pokerface und danach perfect“ in einzelne Songwünsche.
enum SongList {
    /// Eindeutige Reihenfolge-Wörter und „;“ (so übergeben auch die Modelle mehrere Songs).
    private static let sequence = #"\s*;\s*|,?\s+(?:(?:und|and)\s+)?(?:danach|anschließend|anschliessend|daraufhin|hinterher|als nächstes|als naechstes|after that|afterwards)\s+|,?\s+(?:und\s+)?dann\s+|,?\s+and then\s+|,?\s+(?:gefolgt von|followed by)\s+"#
    /// Kann ebenso gut zum Titel gehören („Marmor, Stein und Eisen bricht“) – darüber entscheidet die Spotify-Suche.
    private static let maybe = #"\s*,\s*(?:(?:und|and)\s+)?|\s+(?:und|and)\s+"#

    static func split(_ query: String) -> [String] {
        let parts = cut(query, sequence)
        // „Und dann kam Polly“: davor steht kein Song, also gehört es zum Titel
        return ["und", "and"].contains(parts.first?.lowercased() ?? "") ? [query] : parts
    }
    static func splitLoosely(_ query: String) -> [String] { cut(query, maybe) }

    /// Folgt nach „und dann“ gar kein Song, sondern ein anderer Auftrag?
    static func isOtherCommand(_ part: String) -> Bool {
        part.range(of: #"^(?:mach|stell|schalt|öffne|schick|schreib|erinner|weck|sag|such|zeig|lies|ruf|pausier|stopp|halt|dreh|setz|turn|open|send|remind|set|stop|pause)(?:e|en)?\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func cut(_ query: String, _ pattern: String) -> [String] {
        query.replacingOccurrences(of: pattern, with: "\n", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: "\n")
            .map {
                $0.trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: #"^(?:(?:spiele?|play)\s+)?(?:noch\s+)?(?:(?:den song|das lied|den titel|the song)\s+)?(?=\S)"#, with: "",
                                          options: [.regularExpression, .caseInsensitive])
            }
            .filter { !$0.isEmpty }
    }
}
