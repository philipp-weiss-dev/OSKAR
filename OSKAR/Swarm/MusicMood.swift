import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Stimmung des laufenden Songs. Der Schwarm bewegt sich passend dazu,
/// statt auf einzelne Beats zu reagieren.
enum MusicMood: String, CaseIterable, Sendable {
    case entspannt, vertraeumt, elegant, romantisch, froehlich, festlich, episch, energisch, wild, melancholisch

    var label: String {
        switch self {
        case .entspannt: "entspannt"
        case .vertraeumt: "verträumt"
        case .elegant: "elegant"
        case .romantisch: "romantisch"
        case .froehlich: "fröhlich"
        case .festlich: "festlich"
        case .episch: "episch"
        case .energisch: "energisch"
        case .wild: "wild"
        case .melancholisch: "melancholisch"
        }
    }

    /// Wie sich die Wolke bei dieser Stimmung bewegt. Alles wird weich überblendet.
    struct Motion {
        var speed: Float = 1      // Rotationstempo
        var chaos: Float = 0      // ungeordnetes Durcheinanderwirbeln (schnelle, wilde Songs)
        var chaosRate: Float = 1  // wie hektisch das Wirbeln ist
        var sway: Float = 0       // weiches Wogen der Oberfläche
        var swayRate: Float = 0.3 // Hz
        var swirl: Float = 0      // gegenläufig gleitende Bänder (elegant, fließend)
        var spread: Float = 1     // Wolke lockerer (>1) oder dichter (<1)
        var bob: Float = 0        // sanftes Schweben auf und ab
        var lift: Float = 0       // hebt (+) / lässt hängen (−)

        mutating func approach(_ t: Motion, _ k: Float) {
            speed += (t.speed - speed) * k; chaos += (t.chaos - chaos) * k
            chaosRate += (t.chaosRate - chaosRate) * k; sway += (t.sway - sway) * k
            swayRate += (t.swayRate - swayRate) * k; swirl += (t.swirl - swirl) * k
            spread += (t.spread - spread) * k; bob += (t.bob - bob) * k; lift += (t.lift - lift) * k
        }
    }

    var motion: Motion {
        var m = Motion()
        switch self {
        case .entspannt:
            m.speed = 0.5; m.sway = 0.04; m.swayRate = 0.18; m.swirl = 0.15; m.spread = 1.05; m.bob = 0.02
        case .vertraeumt:
            m.speed = 0.55; m.chaos = 0.02; m.chaosRate = 0.3; m.sway = 0.06; m.swayRate = 0.14
            m.swirl = 0.3; m.spread = 1.2; m.bob = 0.03
        case .elegant:
            m.speed = 0.85; m.sway = 0.025; m.swayRate = 0.3; m.swirl = 1.0; m.spread = 0.95
        case .romantisch:
            m.speed = 0.7; m.sway = 0.05; m.swayRate = 0.35; m.swirl = 0.4; m.bob = 0.02
        case .froehlich:
            m.speed = 1.4; m.chaos = 0.04; m.chaosRate = 1.2; m.sway = 0.05; m.swayRate = 0.9
            m.swirl = 0.4; m.spread = 1.1; m.bob = 0.045; m.lift = 0.03
        case .festlich:
            m.speed = 1.1; m.chaos = 0.03; m.chaosRate = 0.9; m.sway = 0.04; m.swayRate = 0.5
            m.swirl = 0.6; m.spread = 1.1; m.bob = 0.03; m.lift = 0.02
        case .episch:
            m.speed = 1.15; m.chaos = 0.04; m.chaosRate = 0.6; m.sway = 0.09; m.swayRate = 0.22
            m.swirl = 0.5; m.spread = 1.25
        case .energisch:
            m.speed = 1.9; m.chaos = 0.12; m.chaosRate = 1.8; m.sway = 0.05; m.swayRate = 1.1
            m.swirl = 0.6; m.spread = 1.15
        case .wild:
            m.speed = 2.6; m.chaos = 0.24; m.chaosRate = 2.6; m.sway = 0.07; m.swayRate = 1.6
            m.swirl = 0.8; m.spread = 1.3
        case .melancholisch:
            m.speed = 0.45; m.sway = 0.03; m.swayRate = 0.15; m.swirl = 0.1; m.spread = 0.95; m.lift = -0.05
        }
        return m
    }

    static func from(_ text: String) -> MusicMood? {
        let t0 = text.lowercased()
        if let exact = MusicMood.allCases.first(where: { $0.rawValue == t0 || $0.label == t0 }) { return exact }
        let t = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
        let keys: [(String, MusicMood)] = [("entspannt", .entspannt), ("vertraeumt", .vertraeumt), ("vertraumt", .vertraeumt),
            ("elegant", .elegant), ("romantisch", .romantisch), ("froehlich", .froehlich), ("frohlich", .froehlich),
            ("festlich", .festlich), ("episch", .episch), ("energisch", .energisch), ("wild", .wild),
            ("melancholisch", .melancholisch)]
        // Das zuerst genannte Wort zählt (Antworten wie „energisch, nicht episch“)
        return keys.compactMap { k in t.range(of: k.0).map { ($0.lowerBound, k.1) } }.min { $0.0 < $1.0 }?.1
    }
}

/// Mischung mehrerer Stimmungen mit Anteilen (z. B. 60 % episch, 40 % energisch).
/// Der Schwarm bewegt sich in der anteiligen Mischung – je Song-Abschnitt (siehe `MoodTimeline`),
/// ohne bekannten Verlauf für den ganzen Song.
struct MoodMix: Sendable, Equatable {
    let parts: [(mood: MusicMood, share: Float)]
    /// Tempo des Songs (Schläge pro Minute), falls bekannt – Emotionen und Wogen laufen dann im Takt.
    var bpm: Float?

    static func == (a: MoodMix, b: MoodMix) -> Bool { a.storage == b.storage }

    init(_ parts: [(MusicMood, Float)]) {
        // Gleiche Stimmungen zusammenfassen, auf 100 % normieren, größte zuerst (bei Gleichstand fest sortiert)
        var sum: [MusicMood: Float] = [:]
        for (m, s) in parts where s > 0 { sum[m, default: 0] += s }
        let total = sum.values.reduce(0, +)
        self.parts = total > 0
            ? sum.map { (mood: $0.key, share: $0.value / total) }
                .sorted { $0.share != $1.share ? $0.share > $1.share : $0.mood.rawValue < $1.mood.rawValue }
            : []
    }

    init(single: MusicMood) { self.init([(single, 1)]) }

    var isEmpty: Bool { parts.isEmpty }

    /// Gewichteter Mittelwert aller Bewegungen.
    var motion: MusicMood.Motion {
        var m = MusicMood.Motion()
        guard !parts.isEmpty else { return m }
        m.speed = 0; m.chaos = 0; m.chaosRate = 0; m.sway = 0; m.swayRate = 0; m.swirl = 0; m.spread = 0; m.bob = 0; m.lift = 0
        for (mood, w) in parts {
            let x = mood.motion
            m.speed += x.speed * w; m.chaos += x.chaos * w; m.chaosRate += x.chaosRate * w
            m.sway += x.sway * w; m.swayRate += x.swayRate * w; m.swirl += x.swirl * w
            m.spread += x.spread * w; m.bob += x.bob * w; m.lift += x.lift * w
        }
        return m
    }

    var label: String {
        parts.map { "\($0.mood.label) \(Int(($0.share * 100).rounded())) %" }.joined(separator: ", ")
            + (bpm.map { " · \(Int($0)) BPM" } ?? "")
    }

    /// Speicherform „episch:60,energisch:40“.
    var storage: String {
        parts.map { "\($0.mood.rawValue):\(Int(($0.share * 100).rounded()))" }.joined(separator: ",")
            + (bpm.map { ",bpm:\(Int($0.rounded()))" } ?? "")
    }

    init?(storage: String) {
        let bpmValue = storage.split(separator: ",").first { $0.hasPrefix("bpm:") }.flatMap { Float($0.dropFirst(4)) }
        let p = storage.split(separator: ",").compactMap { item -> (MusicMood, Float)? in
            let kv = item.split(separator: ":")
            guard kv.count == 2, let m = MusicMood(rawValue: String(kv[0])), let v = Float(kv[1]) else { return nil }
            return (m, v)
        }
        guard !p.isEmpty else { return nil }
        self.init(p)
        bpm = bpmValue
    }

    /// Liest Antworten wie „episch 60, energisch 30, wild 10“ oder „episch: 60 %“. Ohne Zahlen zählt das erste Stimmungswort.
    static func parse(_ text: String) -> MoodMix? {
        let t = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
        var parts: [(MusicMood, Float)] = []
        if let re = try? NSRegularExpression(pattern: #"([a-z]+)\s*[:=\-]?\s*(\d{1,3})\s*%?"#) {
            for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
                guard let wr = Range(m.range(at: 1), in: t), let nr = Range(m.range(at: 2), in: t),
                      let mood = MusicMood.from(String(t[wr])), let v = Float(t[nr]), v > 0 else { continue }
                parts.append((mood, min(v, 100)))
            }
        }
        var mix = !parts.isEmpty ? MoodMix(parts) : MusicMood.from(text).map { MoodMix(single: $0) }
        // Tempo: „… 128 bpm“
        if let r = t.range(of: #"(\d{2,3})\s*bpm"#, options: .regularExpression),
           let v = Float(t[r].filter(\.isNumber)), (40...220).contains(v) { mix?.bpm = v }
        return mix
    }
}

extension MusicMood {
    /// Kurzer Gefühls-Akzent, wenn ein Song abrupt in diese Stimmung umschlägt (Drop, Break).
    var accent: Emotion {
        switch self {
        case .entspannt, .vertraeumt, .elegant: .ruhe
        case .romantisch: .zuneigung
        case .froehlich, .festlich: .freude
        case .episch, .energisch, .wild: .begeistert
        case .melancholisch: .traurig
        }
    }
}

/// Stimmungsverlauf eines Songs: Abschnitte mit eigener Mischung (ruhige Strophe, Drop, Break …).
/// Manche Songs schlagen mittendrin um – der Schwarm tanzt dann den Abschnitt, der gerade läuft.
struct MoodTimeline: Sendable, Equatable {
    struct Section: Sendable, Equatable {
        /// Beginn im Song (Sekunden).
        var start: Double
        /// Stimmung dieses Abschnitts; `mix.bpm` nur, wenn sich das Tempo hier ändert.
        var mix: MoodMix
        /// Abrupter Umschwung (Drop, Break, plötzlich laut/leise) – der Schwarm wechselt dann schnell statt weich.
        var sharp = false
    }

    /// Nach Beginn sortiert, der erste beginnt bei 0. Nie leer.
    private(set) var sections: [Section]
    /// Songlänge (Sekunden), falls bekannt.
    var duration: Double?
    /// Stimmung des ganzen Songs (Rückfall, solange die Position unbekannt ist).
    var overall: MoodMix

    init(single mix: MoodMix, duration: Double? = nil) {
        var m = mix; m.bpm = nil
        sections = [Section(start: 0, mix: m)]; overall = mix; self.duration = duration
    }

    /// Gemessenes Song-Tempo übernehmen; Abschnitte, die nur das alte Gesamttempo wiederholen, folgen mit.
    mutating func setTempo(_ bpm: Float) {
        let old = overall.bpm
        overall.bpm = bpm
        for i in sections.indices where sections[i].mix.bpm != nil && sections[i].mix.bpm == old { sections[i].mix.bpm = nil }
    }

    /// Ordnet die Abschnitte: sortieren, hinter dem Songende verwerfen, fast gleichzeitige zusammenfassen,
    /// Wiederholungen ohne echte Änderung weglassen. `nil`, wenn gar keine Stimmung bekannt ist.
    init?(overall: MoodMix?, sections raw: [Section], duration: Double?) {
        let d = duration.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        var list: [Section] = []
        for var s in raw.filter({ !$0.mix.isEmpty && $0.start.isFinite }).sorted(by: { $0.start < $1.start }) {
            s.start = max(0, s.start)
            if let d, s.start >= d - 1 { continue }  // hinter dem Songende: Zeitangabe unbrauchbar
            if let last = list.last, s.start - last.start < 3 {
                // fast gleicher Zeitpunkt → ein Abschnitt
                var merged = MoodMix(last.mix.parts.map { ($0.mood, $0.share) } + s.mix.parts.map { ($0.mood, $0.share) })
                merged.bpm = s.mix.bpm ?? last.mix.bpm
                list[list.count - 1].mix = merged
                list[list.count - 1].sharp = last.sharp || s.sharp
                continue
            }
            if let last = list.last, last.mix == s.mix { continue }  // keine echte Änderung
            list.append(s)
        }
        if !list.isEmpty { list[0].start = 0; list[0].sharp = false }
        let given = overall.flatMap { $0.isEmpty ? nil : $0 }
        guard var all = given ?? Self.average(list, duration: d) else { return nil }
        if all.bpm == nil { all.bpm = list.first?.mix.bpm }
        // Abschnitts-Tempo nur, wenn es vom Song-Tempo abweicht
        for i in list.indices where list[i].mix.bpm == all.bpm { list[i].mix.bpm = nil }
        // Nur ein Abschnitt = ganzer Song → die Gesamtangabe zählt
        if list.count <= 1 { var m = all; m.bpm = nil; list = [Section(start: 0, mix: m)] }
        sections = Array(list.prefix(12)); self.overall = all; self.duration = d
    }

    /// Nach Abschnittslänge gewichtete Mischung (wenn das Modell keine Gesamtstimmung nennt).
    private static func average(_ list: [Section], duration: Double?) -> MoodMix? {
        guard !list.isEmpty else { return nil }
        var parts: [(MusicMood, Float)] = []
        for (i, s) in list.enumerated() {
            let end = i + 1 < list.count ? list[i + 1].start : max(duration ?? 0, s.start + 30)
            let w = Float(max(1, end - s.start))
            parts += s.mix.parts.map { ($0.mood, $0.share * w) }
        }
        var m = MoodMix(parts)
        m.bpm = list.first?.mix.bpm
        return m
    }

    // MARK: Abfrage (jedes Frame)

    /// Abschnitt an einer Songposition – davor der erste, hinter dem Ende der letzte.
    func index(at t: Double) -> Int {
        var i = 0
        while i + 1 < sections.count, sections[i + 1].start <= t { i += 1 }
        return i
    }

    func section(at t: Double) -> Section { sections[index(at: t)] }

    /// Tempo im Abschnitt (eigenes oder das des Songs).
    func bpm(at i: Int) -> Float? { sections[i].mix.bpm ?? overall.bpm }

    /// Wo das Taktraster des in Abschnitt `i` geltenden Tempos beginnt: Songanfang, bei eigenem Tempo dessen Einsatz.
    func beatOrigin(_ i: Int) -> Double {
        guard let b = sections[i].mix.bpm else { return 0 }
        var j = i
        while j > 0, sections[j - 1].mix.bpm == b { j -= 1 }
        return j == 0 ? 0 : sections[j].start
    }

    // MARK: Anzeige und Speicherform

    static func clock(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    /// Lesbarer Verlauf: „gesamt … – 0:00 melancholisch 80 %, … | 1:05! wild 70 % · 170 BPM“.
    var label: String {
        guard sections.count > 1 else { return overall.label }
        return "gesamt \(overall.label) – "
            + sections.map { "\(Self.clock($0.start))\($0.sharp ? "!" : "") \($0.mix.label)" }.joined(separator: " | ")
    }

    /// Anzeige für eine Songstelle: Stimmung des Abschnitts, der dort läuft.
    func label(at t: Double?) -> String {
        guard let t, sections.count > 1 else { return overall.label }
        let i = index(at: t)
        return "\(sections[i].mix.label) (Abschnitt \(i + 1)/\(sections.count))"
    }

    private static func num(_ x: Double) -> String {
        let r = (x * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    /// Speicherform „episch:60,energisch:40,bpm:128|d=213|0=melancholisch:80,vertraeumt:20|65!=wild:70,bpm:170“.
    var storage: String {
        ([overall.storage] + (duration.map { ["d=\(Self.num($0))"] } ?? [])
         + sections.map { "\(Self.num($0.start))\($0.sharp ? "!" : "")=\($0.mix.storage)" }).joined(separator: "|")
    }

    init?(storage: String) {
        let items = storage.split(separator: "|").map(String.init)
        guard let first = items.first, let o = MoodMix(storage: first) else { return nil }
        var d: Double?
        var secs: [Section] = []
        for it in items.dropFirst() {
            if it.hasPrefix("d=") { d = Double(it.dropFirst(2)); continue }
            guard let eq = it.firstIndex(of: "=") else { continue }
            let head = it[..<eq]
            guard let start = Double(head.filter { $0 != "!" }),
                  let m = MoodMix(storage: String(it[it.index(after: eq)...])) else { continue }
            secs.append(Section(start: start, mix: m, sharp: head.hasSuffix("!")))
        }
        self.init(overall: o, sections: secs, duration: d)
    }

    // MARK: Modell-Antwort lesen

    private static let clockTime = try! NSRegularExpression(pattern:
        #"^(?:\d{1,2}[.)]\s+)?(?:(?:ab|bei|from|at)\s+)?!?\s*(\d{1,2}):(\d{2})(?:[.,]\d+)?(?:\s*(?:-|–|—|bis|to)\s*\d{1,2}:\d{2}(?:[.,]\d+)?)?"#)
    private static let secondsTime = try! NSRegularExpression(pattern:
        #"^(?:(?:ab|bei|from|at)\s+)?!?\s*(\d{1,4}(?:[.,]\d+)?)\s*(?:s|sek|sec|sekunden|seconds)?\b(?:\s*(?:-|–|—|bis|to)\s*\d{1,4}(?:[.,]\d+)?\s*(?:s|sek|sec)?\b)?"#)
    private static let overallHead = try! NSRegularExpression(pattern: #"^(?:gesamt|insgesamt|overall|ganzer song)\b"#)
    private static let sharpWords = ["!", "drop", "abrupt", "plotzlich", "ploetzlich", "umschwung", "break"]

    private static func fold(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
    }

    /// Startzeit am Zeilenanfang (m:ss oder Sekunden) und der Rest der Zeile.
    private static func leadingTime(_ line: String) -> (Double, String)? {
        let ns = line as NSString
        let all = NSRange(location: 0, length: ns.length)
        if let m = clockTime.firstMatch(in: line, range: all),
           let mm = Double(ns.substring(with: m.range(at: 1))), let ss = Double(ns.substring(with: m.range(at: 2))) {
            return (mm * 60 + ss, ns.substring(from: m.range.upperBound))
        }
        if let m = secondsTime.firstMatch(in: line, range: all),
           let s = Double(ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: ".")) {
            let rest = ns.substring(from: m.range.upperBound)
            let r = rest.drop { " !:-–—=>".contains($0) }
            // „128 bpm“ oder „60 %“ ist keine Zeitangabe
            guard let c = r.first, c.isLetter, !r.hasPrefix("bpm"), !r.hasPrefix("prozent") else { return nil }
            return (s, rest)
        }
        return nil
    }

    /// Liest Modell-Antworten wie
    /// „gesamt: episch 60, energisch 40, 128 bpm“ / „0:00 melancholisch 80, vertraeumt 20“ / „1:05! wild 70, 170 bpm“.
    /// Zeiten als m:ss oder Sekunden, „!“ (oder „Drop“, „abrupt“ …) markiert einen harten Umschwung.
    /// Startzeiten nahe einer gemessenen Grenze (`boundaries`, z. B. von Spotify) rasten dort ein.
    /// Ohne brauchbaren Verlauf bleibt es bei einer Mischung für den ganzen Song.
    static func parse(_ text: String, duration: Double? = nil, boundaries: [Double] = []) -> MoodTimeline? {
        // Alles in einer Zeile („…, 0:00 x 80, 1:05 y 70“) → vor jeder Zeitangabe nach Komma/Semikolon trennen
        let split = text.replacingOccurrences(of: #"(?<=[,;|])\s*(?=!?\d{1,2}:\d{2})"#, with: "\n", options: .regularExpression)
        var overall: MoodMix?
        var secs: [Section] = []
        var loose: [String] = []
        for raw in split.components(separatedBy: CharacterSet(charactersIn: "\n;|")) {
            var line = fold(raw).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            line = String(line.drop { " \t-*•#>[(".contains($0) })
            guard !line.isEmpty else { continue }
            let ns = line as NSString
            if overall == nil, let m = overallHead.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                overall = MoodMix.parse(ns.substring(from: m.range.upperBound))
                continue
            }
            if let (t, rest) = leadingTime(line), let mix = MoodMix.parse(rest) {
                var start = t
                if let b = boundaries.min(by: { abs($0 - t) < abs($1 - t) }), abs(b - t) <= 4 { start = b }
                secs.append(Section(start: start, mix: mix, sharp: sharpWords.contains { line.contains($0) }))
                continue
            }
            loose.append(line)
        }
        if overall == nil, secs.isEmpty { overall = MoodMix.parse(text) }  // altes Format: eine Mischung
        if overall != nil, overall?.bpm == nil,
           let r = loose.joined(separator: " ").range(of: #"(\d{2,3})\s*bpm"#, options: .regularExpression) {
            let v = Float(loose.joined(separator: " ")[r].filter(\.isNumber))
            if let v, (40...220).contains(v) { overall?.bpm = v }
        }
        return MoodTimeline(overall: overall, sections: secs, duration: duration)
    }
}

/// Bestimmt die Stimmung eines Songs – insgesamt und im Verlauf – mit dem gerade verfügbaren Modell
/// (lokal, KIT oder Claude) und merkt sie sich, damit jeder Song nur einmal nachgefragt wird.
/// Darf die App Spotifys Audio-Analyse abrufen, liefern deren Abschnitte echte Grenzen.
@MainActor
enum SongMoodClassifier {
    private static let cacheKey = "songMoods6"

    /// Gesamtstimmung (ohne Verlauf).
    static func mood(uri: String, name: String, artist: String) async -> MoodMix? {
        await timeline(uri: uri, name: name, artist: artist)?.overall
    }

    static func timeline(uri: String, name: String, artist: String, duration: Double? = nil) async -> MoodTimeline? {
        UserDefaults.standard.removeObject(forKey: "songMoods5")  // Vorgänger ohne Verlauf
        var cache = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String] ?? [:]
        if let raw = cache[uri], var t = MoodTimeline(storage: raw) {
            if let duration, duration > 0 { t.duration = duration }
            return t
        }
        let analysis = await SpotifyService.audioAnalysis(uri: uri)
        let length = duration ?? analysis?.duration
        let spotify = analysis.flatMap { $0.sections.count > 1 ? $0 : nil }.map {
            "\nSpotify hat den Song so in Abschnitte geteilt (Beginn, Lautstärke, Tonart, Tempo): \($0.promptText). "
            + "Nimm diese Zeiten als Abschnittsgrenzen und fasse ähnliche Nachbarn zusammen."
        } ?? ""
        let prompt = """
        Welche Stimmungen hat der Song „\(name)“ von \(artist)\(length.map { " (Länge \(MoodTimeline.clock($0)))" } ?? "") – \
        insgesamt und im Verlauf? Stimmungen: \(MusicMood.allCases.map(\.rawValue).joined(separator: ", ")). \
        entspannt = ruhig und gelassen, vertraeumt = schwebend, elegant = edel und fließend (z. B. Klassik, Jazz-Balladen), \
        romantisch = Liebeslied, froehlich = gut gelaunt, festlich = feierlich (z. B. Weihnachten), \
        episch = groß und dramatisch, energisch = schnell und treibend, wild = sehr schnell und chaotisch (Metal, Drum and Bass), \
        melancholisch = traurig. \
        Am wichtigsten ist das Tempo: schnelle, laute, treibende Songs (Rock, Dance, Metal) sind energisch oder wild, \
        nicht episch; episch nur für langsam aufbauende, große Stücke (Filmmusik, Hymnen).\(spotify)
        Antworte nur in diesem Format, ohne weiteren Text:
        gesamt: <stimmung> 60, <stimmung> 40, <zahl> bpm
        0:00 <stimmung> 80, <stimmung> 20
        1:05! <stimmung> 70, <stimmung> 30, <zahl> bpm
        Erste Zeile: 100 Prozent verteilt auf die ein bis vier passendsten Stimmungen des ganzen Songs, dazu sein Tempo. \
        Danach je Abschnitt eine Zeile: Startzeit (m:ss) und seine Stimmungen in Prozent; ein Tempo nur, wenn es sich dort deutlich ändert. \
        Ein „!“ direkt nach der Zeit markiert einen abrupten Umschwung (Drop, Break, plötzlich laut oder still). \
        Einen neuen Abschnitt nur bei einem echten Stimmungswechsel – ein bis acht Abschnitte, die meisten Songs haben nur zwei oder drei. \
        Kennst du den Verlauf nicht, gib nach der ersten Zeile nur „0:00 …“ an.
        """
        guard let plan = try? Assistant.plan() else { return nil }
        for backend in plan {
            let reply: String?
            switch backend {
            case .claude:
                var c = ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: Prefs.model)
                c.effort = "low"
                reply = (try? await c.send(system: "Du ordnest Songs und ihre Abschnitte einer Stimmung zu.",
                                           messages: [["role": "user", "content": .string(prompt)]], maxTokens: 700))
                    .map { ClaudeClient.text(of: $0) }
            case .kit:
                reply = try? await KitToolboxAgent.quick(prompt)
            case .local:
                #if canImport(FoundationModels)
                if #available(iOS 26.0, macOS 26.0, *) {
                    reply = try? await LanguageModelSession().respond(to: prompt).content
                } else { reply = nil }
                #else
                reply = nil
                #endif
            }
            if let reply {
                SpotifyService.log("Stimmungs-Antwort (\(backend.rawValue)): \(reply.replacingOccurrences(of: "\n", with: " / ").prefix(400))")
            }
            if let reply, var t = MoodTimeline.parse(reply, duration: length, boundaries: analysis?.sections.map(\.start) ?? []) {
                // Gemessenes Tempo schlägt geschätztes
                if let tempo = analysis?.tempo { t.setTempo(tempo) }
                cache[uri] = t.storage
                if cache.count > 300 { cache = [uri: t.storage] }
                UserDefaults.standard.set(cache, forKey: cacheKey)
                return t
            }
        }
        return nil
    }
}
