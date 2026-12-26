import Foundation

/// Ein einzelner Klang, live aus dem Ton gehört.
struct DanceHit: Sendable, Equatable {
    enum Kind: Sendable { case kick, snare, hat, note }
    var kind: Kind
    /// Wann er gespielt wurde (Sekunden seit dem Referenzdatum).
    var at: Double
    /// Wie stark, gemessen an den lautesten Stellen dieses Songs (0…1).
    var strength: Float
}

/// Wie ein Song klingt – daraus entsteht sein Tanzstil. Alles 0…1, laufend aus dem Ton gelernt.
struct DanceCharacter: Sendable, Equatable {
    /// Gewicht des Basses, Helligkeit (Höhen), Klänge pro Sekunde, Unterschied zwischen laut und leise.
    var depth: Float = 0.4, bright: Float = 0.35, density: Float = 0.35, punch: Float = 0.45
    /// Tongeschlecht: −1 Moll … 1 Dur, 0 = unbekannt.
    var major: Float = 0
    /// Wie viel davon schon gehört ist (0…1).
    var known: Float = 0

    /// Wie sehr der Song antreibt. Ohne bekanntes Tempo zählt nur der Klang.
    func drive(bpm: Double?) -> Float {
        let tempo = bpm.map { Float(min(1, max(0, ($0 - 70) / 80))) } ?? density
        return min(1, max(0, 0.38 * tempo + 0.34 * density + 0.16 * depth + 0.12 * punch))
    }

    /// Bewegung passend zum Klang – stufenlos statt aus wenigen festen Stilen.
    func motion(bpm: Double?) -> MusicMood.Motion {
        let a = drive(bpm: bpm), soft = 1 - a
        var m = MusicMood.Motion()
        m.speed = 0.5 + 1.35 * a
        m.chaos = 0.05 * max(0, a - 0.35)
        m.chaosRate = 0.4 + 1.2 * a
        m.sway = 0.02 + 0.03 * soft + 0.03 * depth
        m.swayRate = 0.14 + 0.9 * a
        m.swirl = 0.15 + 0.75 * soft * (1 - depth) + 0.4 * bright
        m.spread = 0.94 + 0.22 * bright + 0.08 * soft
        m.bob = 0.012 + 0.025 * a
        m.lift = 0.03 * major
        return m
    }
}

/// Die festen Eigenheiten eines Songs. Sie hängen nur am Song selbst: Beim nächsten Hören tanzt OSKAR ihn wieder so.
struct SignatureMoves: Sendable, Equatable {
    /// Gemischter Zufallswert des Songs.
    private(set) var mix: UInt64 = 0
    /// Drehrichtung (−1 / 1) und Zahl der Blütenblätter bzw. Spiralarme (3…6).
    var side: Float = 1
    var lobes: Float = 5

    init() {}
    init(seed: UInt64) {
        // Bits gut durchmischen, damit ähnliche Titel nicht dasselbe ergeben
        var z = seed &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        mix = z
        side = (z >> 24) & 1 == 0 ? 1 : -1
        lobes = Float(3 + (z >> 32) % 4)
    }

    /// Eigene Vorliebe dieses Songs (0 = gern … 1 = ungern).
    func taste(_ f: DanceFormation) -> Float { Float((mix &* UInt64(2 * f.rawValue + 1)) >> 59) / 31 }

    /// Womit dieser Song tanzt: drei Arten, sich in sich selbst zu winden, und drei weitere Schwarm-Bewegungen – oder drei Figuren –, passend zu Stimmung und Antrieb, bei jedem Song anders gemischt.
    func formations(drive: Float, mood: DanceMood, figures: Bool) -> [DanceFormation] {
        func cost(_ f: DanceFormation) -> Float {
            // Ein Herz nur, wenn der Song wirklich romantisch ist
            if f == .heart, mood.likes(f) < 0.3 { return 99 }
            return 0.7 * abs(f.energy - drive) + 1.0 * taste(f) - 0.75 * mood.likes(f)
        }
        func best(_ fits: (DanceFormation) -> Bool) -> [DanceFormation] { Array(DanceFormation.allCases.filter(fits).sorted { cost($0) < cost($1) }.prefix(3)) }
        return figures ? best { $0.isFigure } : best { $0.isWinding } + best { !$0.isWinding && !$0.isFigure }
    }

    /// Fester Wert aus Titel und Interpret (`Hasher` wäre bei jedem Start anders).
    static func seed(title: String, artist: String) -> UInt64 {
        "\(title)|\(artist)".lowercased().utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }
}

/// Was OSKAR aus dem wirklich laufenden Ton heraushört. Alle Zeiten sind Sekunden seit dem Referenzdatum
/// (`Date.timeIntervalSinceReferenceDate`) und meinen den Moment, in dem der Ton abgespielt wurde.
struct DanceState: Sendable {
    /// Taktraster, aus den letzten Sekunden gelernt und in die Zukunft verlängert.
    var grid: BeatGrid?
    /// Letzter Drop und wie groß er ist (0…1: nach langer Pause größer).
    var dropAt: Double?
    var dropSize: Float = 1
    /// Bass und Schlagzeug seit diesem Zeitpunkt weg (nil = sind da oder waren nie da).
    var breakAt: Double?
    /// Wie präsent Gesang, Schlagzeug und Bass gerade sind (0…1).
    var vocals: Float = 0, drums: Float = 0, bass: Float = 0
    /// Klänge der letzten Sekunden, älteste zuerst.
    var hits: [DanceHit] = []
    /// Bass-, Mitten- und Gesamtpegel (0…1, gemessen am Song) und Spannung vor einem Drop, alle 20 ms.
    var levels: [Level] = []
    struct Level: Sendable, Equatable { var at: Double; var low: Float, mid: Float, all: Float, tension: Float }
    var character = DanceCharacter()
    var moves = SignatureMoves()
    /// Zuletzt etwas gehört – danach verfällt alles.
    var heardAt: Double = 0
    /// So viel später kommt der Ton im Ohr an (Kopfhörer, Lautsprecher) – der Tanz wartet so lange.
    var delay: Double = 0

    /// Ohne neuen Ton gilt das Gehörte noch so lange.
    static let memory = 2.5

    /// Ein Bild für den Schwarm. `nil`, wenn gerade nichts zu hören ist.
    func frame(at now: Double) -> DanceFrame? {
        let t = now - delay
        guard t - heardAt < Self.memory else { return nil }
        var f = DanceFrame(at: t, vocals: vocals, drums: drums)
        if let grid { f.beat = (Float(1 / grid.period), t - grid.origin); f.meter = grid.meter }
        if let d = dropAt, t >= d, t - d < DanceFrame.dropLength { f.dropAge = Float(t - d); f.dropSize = dropSize }
        if let d = dropAt, t >= d { f.sinceDrop = Float(t - d) }
        if let b = breakAt, t >= b { f.resting = true }
        // Mit Kopfhörern ist schon mehr zu hören, als gerade im Ohr ankommt – das bleibt bis dahin liegen
        f.hits = hits.filter { $0.at <= t && t - $0.at < 0.25 }
        if let l = levels.last(where: { $0.at <= t }), t - l.at < 0.5 { f.low = l.low; f.mid = l.mid; f.loud = l.all; f.tension = l.tension }
        f.bpm = grid.map { 60 / $0.period }
        f.character = character; f.moves = moves
        return f
    }

    /// Bewegung, falls zum Song keine Stimmung bekannt ist (Apple Music, ohne Spotify-Anmeldung). Der eigentliche Stil
    /// kommt dann aus `character`.
    var mix: MoodMix {
        character.mood(bpm: grid.map { 60 / $0.period })
    }
}

/// Tanz-Vorgaben für genau ein Bild.
struct DanceFrame {
    static let dropLength = 3.0
    /// Moment im Ton, der gerade im Ohr ankommt.
    var at: Double = 0
    /// Schläge pro Sekunde und Sekunden seit einer Takt-Eins.
    var beat: (hz: Float, position: Double)?
    var meter = 4
    var bpm: Double?
    /// Sekunden seit dem Drop (nur kurz danach) und seine Größe.
    var dropAge: Float?
    var dropSize: Float = 1
    /// Sekunden seit dem letzten Drop, solange der Song läuft.
    var sinceDrop: Float?
    /// Break: Bass und Schlagzeug sind weg.
    var resting = false
    var vocals: Float = 0, drums: Float = 0
    /// Klänge der letzten Viertelsekunde – der Schwarm nimmt jeden nur einmal.
    var hits: [DanceHit] = []
    var low: Float = 0, mid: Float = 0, loud: Float = 0, tension: Float = 0
    /// Ist zum Song selbst schon eine Stimmung bekannt (Titel)? Dann prägt sein Klang den Stil nur zur Hälfte.
    var titled = false
    /// Stimmung des laufenden Song-Abschnitts laut Titel; `nil`, wenn unbekannt.
    var mood: MoodMix?
    var character = DanceCharacter()
    var moves = SignatureMoves()
}

/// Gerades Taktraster: eine Takt-Eins, Abstand der Schläge, Schläge pro Takt.
struct BeatGrid: Sendable, Equatable {
    var origin: Double
    var period: Double
    var meter: Int

    var bar: Double { period * Double(meter) }

    /// Legt eine Gerade durch erkannte Schläge. `nil`, wenn sie nicht gleichmäßig genug sind – lieber kein Takt als ein falscher.
    static func fit(beats: [Double], bars: [Double]) -> BeatGrid? {
        let beats = beats.sorted()
        guard beats.count >= 6 else { return nil }
        let gaps = zip(beats.dropFirst(), beats).map { $0 - $1 }.sorted()
        let gap = gaps[gaps.count / 2]
        guard gap > 60.0 / 220, gap < 60.0 / 40 else { return nil }
        // Zählnummer je Schlag; ausgelassene Schläge überspringen
        var k = [0.0]
        for (a, b) in zip(beats.dropFirst(), beats) { k.append(k.last! + max(1, ((a - b) / gap).rounded())) }
        let n = Double(beats.count)
        let mk = k.reduce(0, +) / n, mb = beats.reduce(0, +) / n
        let period = zip(k, beats).reduce(0) { $0 + ($1.0 - mk) * ($1.1 - mb) } / k.reduce(0) { $0 + ($1 - mk) * ($1 - mk) }
        let start = mb - period * mk
        let off = zip(k, beats).map { abs($1 - (start + period * $0)) }.sorted()
        guard period > 0, off[off.count / 2] < period * 0.08 else { return nil }

        // Takt-Eins: der Rest, auf den die meisten erkannten Taktanfänge fallen
        let barGaps = zip(bars.dropFirst(), bars).map { $0 - $1 }.sorted()
        let counted = barGaps.isEmpty ? 4 : Int((barGaps[barGaps.count / 2] / period).rounded())
        let meter = (2...7).contains(counted) ? counted : 4
        var votes = [Int](repeating: 0, count: meter)
        for b in bars {
            let i = Int(((b - start) / period).rounded())
            votes[((i % meter) + meter) % meter] += 1
        }
        let one = votes.indices.max { votes[$0] < votes[$1] } ?? 0
        // Anker nah am Ende des Fensters, damit der Fehler beim Verlängern klein bleibt
        let last = Int(k.last!)
        let anchor = last - (((last - one) % meter) + meter) % meter
        return BeatGrid(origin: start + period * Double(anchor), period: period, meter: meter)
    }

    /// Passen die Schläge (nicht unbedingt die Takt-Eins) von `new` auf dieses Raster?
    func sameBeat(as new: BeatGrid) -> Bool {
        guard abs(new.period - period) < period * 0.02 else { return false }
        let d = (new.origin - origin) / period
        return abs(d - d.rounded()) < 0.2
    }

    /// Neues Raster übernehmen, ohne die Zählung zu verlieren: Bewegungen über zwei Takte springen sonst.
    /// `keepOne`: an der bisherigen Takt-Eins festhalten, auch wenn die neue anders liegt.
    func adopting(_ new: BeatGrid, keepOne: Bool) -> BeatGrid {
        guard sameBeat(as: new), new.meter == meter || keepOne else { return new }
        var g = new
        g.meter = meter
        var beats = Int(((new.origin - origin) / period).rounded())
        if keepOne { let r = ((beats % meter) + meter) % meter; g.origin -= Double(r) * new.period; beats -= r }
        guard beats % meter == 0 else { return new }
        if (beats / meter) % 2 != 0 { g.origin -= g.bar }
        return g
    }
}
