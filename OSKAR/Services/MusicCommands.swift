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
        let obj = "(?: (?:die|den|das|meine) (?:musik|song|lied|titel|wiedergabe|spotify|playlist))?"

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
        // „(ich möchte) meine Playlist Sommer abspielen“, „mach die Playlist Sommer an“
        if let r = t.range(of: "^(?:ich (?:möchte|will|würde gerne?) )?(?:mach(?:e)? )?(?:mir )?(?:bitte |mal )?(?=.*playlist)(.+) (?:abspielen|spielen|hören|starten|anmachen|an)$", options: .regularExpression) {
            let q = String(t[r])
                .replacingOccurrences(of: "^(?:ich (?:möchte|will|würde gerne?) )?(?:mach(?:e)? )?(?:mir )?(?:bitte |mal )?", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?: auf spotify)? (?:abspielen|spielen|hören|starten|anmachen|an)$", with: "", options: .regularExpression)
            if !q.hasPrefix("eine "), PlaylistWish.parse(q, prefixOnly: true) != nil { return .play(q) }
        }
        // „spiele <Song>“ / „play <song>“
        if let r = t.range(of: "^(?:spiel(?:e)?|play|starte?)(?: mir| me)?(?: (?:den song|das lied|den titel|the song))? (.+)$", options: .regularExpression) {
            var q = String(t[r]).replacingOccurrences(of: "^(?:spiel(?:e)?|play|starte?)(?: mir| me)?(?: (?:den song|das lied|den titel|the song))? ", with: "", options: .regularExpression)
            for p in ["bitte ", "mal ", "please "] where q.hasPrefix(p) { q.removeFirst(p.count) }
            for s in [" auf spotify", " on spotify", " in spotify", " ab", " an"] where q.hasSuffix(s) { q.removeLast(s.count) }
            // „was von Pink“ → der Künstler selbst, ohne Modell
            if let artist = ArtistWish.parse(q) { return .play("musik von \(artist)") }
            // Bei Playlists gehört „von“ zum Namen
            if PlaylistWish.parse(q) == nil { q = q.replacingOccurrences(of: " (?:von|by) ", with: " ", options: .regularExpression) }
            q = q.trimmingCharacters(in: .whitespaces)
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

/// „was von Pink“, „Musik von Queen“: irgendetwas von einem Künstler, kein bestimmter Song.
enum ArtistWish {
    static func parse(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard let r = t.range(of: "^(?:mal )?(?:(?:irgend)?(?:et)?was|musik|songs?|lieder|(?:irgend)?ein(?:en)? (?:song|lied|titel)|something|music|songs) (?:von|by) (?=\\S)",
                              options: [.regularExpression, .caseInsensitive]), PlaylistWish.parse(t) == nil else { return nil }
        let name = String(t[r.upperBound...])
        // „was von früher“, „Musik von den 80ern“ ist kein Künstler; mehrere Wünsche übernimmt das Modell
        let first = name.lowercased().split(separator: " ").first.map(String.init) ?? ""
        let notArtist = ["heute", "gestern", "früher", "damals", "den", "dem", "der", "einem", "einer", "meinem", "meiner", "mir", "dir", "uns", "hier", "ihm", "ihr", "ihnen", "denen"]
        guard !notArtist.contains(first), name.range(of: "[,;]|\\b(?:und dann|danach)\\b", options: [.regularExpression, .caseInsensitive]) == nil,
              !name.components(separatedBy: " und ").dropFirst().contains(where: SongList.isOtherCommand) else { return nil }
        return name
    }

    /// Vergleichsform: „P!nk“ = „pink“, „Ke$ha“ = „kesha“, „AC/DC“ = „acdc“.
    static func key(_ s: String) -> String {
        s.replacingOccurrences(of: "!(?=\\w)", with: "i", options: .regularExpression).replacingOccurrences(of: "$", with: "s")
            .replacingOccurrences(of: "\\b(?:und|and)\\b", with: "", options: [.regularExpression, .caseInsensitive]) // „Simon & Garfunkel“
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
}

/// Reiner Musikwunsch, der mit dem Abspielen fertig ist? Dann braucht es keine weitere Modellrunde.
enum MusicTurn {
    /// `played`: Antwort von Spotify, z. B. „Spiele „Try“ von P!nk.“
    static func finished(request: String, query: String?, result: String) -> Bool {
        guard isMusicOnly(request) else { return false }
        guard let query else { return result.hasPrefix("Erledigt.") }
        guard result.hasPrefix("Spiele „"), !result.contains(SpotifyService.problemMark) else { return false }
        // „von Pink“ gewünscht, aber jemand anderes läuft → das Modell darf nachbessern
        let r = request.lowercased()
        if PlaylistWish.parse(query) == nil, ArtistWish.parse(query) == nil,
           let by = r.range(of: "\\b(?:von|by) (?=\\S)", options: .regularExpression), let sung = result.range(of: "“ von ", options: .backwards) {
            let wanted = r[by.upperBound...].replacingOccurrences(of: "\\s+(?:ab|an|bitte|spielen|abspielen|hören|auf spotify)\\b.*$", with: "", options: .regularExpression)
            return ArtistWish.key(String(result[sung.upperBound...])).contains(ArtistWish.key(wanted))
        }
        return true
    }

    static func isMusicOnly(_ request: String) -> Bool {
        let t = request.lowercased()
            .replacingOccurrences(of: "[„“”\"!.]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "^\\s*(?:hey,? )?(?:oskar)?[, ]*", with: "", options: .regularExpression)
            .replacingOccurrences(of: ",\\s*(?:bitte|oskar)", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        // Mehrere Teile oder eine Frage: könnte noch etwas anderes gemeint sein
        if has("[,;]|\\b(?:und|dann|danach|außerdem|and|then)\\b") || has("\\b(?:wie|wer|wann|warum|wieso|welche[rsnm]?|wo|sag|erzähl|timer|wecker|minuten?|uhr|wenn|sobald)\\b") { return false }
        if t.hasSuffix("?"), !has("^(?:kannst|könntest|würdest|magst|can|could)\\b") { return false }
        return has("^(?:spie\\w{1,3}|play|starte?)\\b|\\b(?:ab)?spielen\\b|\\b(?:musik|song|lied|playlist|spotify|music|pausier\\w*|lauter|leiser)\\b")
    }
}

/// Erkennt, dass eine Playlist gemeint ist: „meine Playlist Sommer“, „Sommer-Playlist“ – auch wenn sie selbst „Playlist“ heißt.
struct PlaylistWish: Equatable {
    /// Der Name ohne „meine Playlist“; bei bloßem „Playlist“ ist das der Name.
    let name: String
    /// Der ganze Wunsch – die Playlist kann auch „Meine Playlist“ oder „Sommer Playlist“ heißen.
    let full: String
    /// „meine Playlist …“: nie eine fremde spielen
    var mine = false
    /// Nur „Playlist“ gesagt, kein weiterer Name
    var bare = false

    private static let word = "(?:playlist[es]?|play list|wiedergabeliste)"
    private static let article = "(?:(?:die|der|den|das|diese[rn]?|meine[rn]?|unsere[rn]?|eine[rn]?|my|our|the|a) )?"

    static func parse(_ raw: String, prefixOnly: Bool = false) -> PlaylistWish? {
        let t = raw.replacingOccurrences(of: "[„“”\"]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        func rest(_ pattern: String) -> String? {
            guard let r = t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            var s = t; s.removeSubrange(r)
            return s.trimmingCharacters(in: CharacterSet(charactersIn: " ,:-"))
        }
        let mine = t.range(of: "\\b(?:meine[rn]?|unsere[rn]?|my|our)\\b.*\(word)\\b", options: [.regularExpression, .caseInsensitive]) != nil
        if let name = rest("^(?:(?:lieder|songs|titel|musik|alles|etwas|was) (?:aus|von) )?\(article)(?:eigenen? |spotify[- ])?\(word)(?![\\w])(?:,? (?:namens|mit dem namen|called|named)\\b)?") {
            return .init(name: name.isEmpty ? "Playlist" : name, full: t, mine: mine, bare: name.isEmpty)
        }
        guard !prefixOnly, t.range(of: "[ -]\(word)$", options: [.regularExpression, .caseInsensitive]) != nil,
              let front = rest("[ -]\(word)$") else { return nil }
        let name = front.replacingOccurrences(of: "^\(article)", with: "", options: [.regularExpression, .caseInsensitive])
        return name.isEmpty ? nil : .init(name: name, full: t, mine: mine)
    }

    /// Passende Playlist unter `names`: erst der genaue Name (ohne Groß-/Kleinschreibung und Sonderzeichen), dann alle Wörter enthalten.
    func bestIndex(in names: [String]) -> Int? {
        for wanted in (bare ? [full, name] : [name, full]).map(Self.key) where !wanted.isEmpty {
            if let i = names.firstIndex(where: { Self.key($0) == wanted }) { return i }
        }
        let wanted = Self.words(name)
        guard !wanted.isEmpty else { return nil }
        let hits = names.indices.filter { wanted.isSubset(of: Self.words(names[$0])) }
        // „Playlist“ allein ist nur eindeutig, wenn genau eine so ähnlich heißt
        if bare { return hits.count == 1 ? hits[0] : nil }
        return hits.min { names[$0].count < names[$1].count }
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }
    private static func key(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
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
